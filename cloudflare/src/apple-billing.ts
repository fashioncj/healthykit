import { HttpError } from './store';

// Apple App Store Server API / StoreKit 2 JWS verification, ported from the live
// healthsync-api Worker so iOS IAP transactions and Server Notifications V2 feed
// the same workspace entitlement as web Dodo Payments subscriptions.

export const appleConfig = {
    rootSha256: '63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179',
    bundleId: 'com.megabyte0x.HealthSync',
    products: [
        'com.megabyte0x.HealthSync.hosted.monthly',
        'com.megabyte0x.HealthSync.hosted.yearly',
        'com.megabyte0x.HealthSync.plus.yearly',
        'com.megabyte0x.HealthSync.plus.lifetime',
    ],
    lifetimeProduct: 'com.megabyte0x.HealthSync.plus.lifetime',
    workspacesPerSubscription: 5,
} as const;

export type AppleEntitlementRecord = {
    original_transaction_id: string;
    product_id: string;
    environment: 'Production' | 'Sandbox';
    expires_at: string | null;
    revoked_at: string | null;
    signed_at: string;
};

type DerNode = {
    tag: number;
    value: Uint8Array;
    whole: Uint8Array;
    end: number;
};

const encoder = new TextEncoder();
const decoder = new TextDecoder();
const badAppleData = () => new HttpError(400, 'Invalid signed App Store data');

const curves: Record<string, readonly [string, number]> = {
    '2a8648ce3d030107': ['P-256', 32],
    '2b81040022': ['P-384', 48],
};

const hashes: Record<string, string> = {
    '2a8648ce3d040302': 'SHA-256',
    '2a8648ce3d040303': 'SHA-384',
};

function der(buf: Uint8Array, at = 0): DerNode {
    let length = buf[at + 1];
    let head = 2;
    if (length & 128) {
        const count = length & 127;
        if (count < 1 || count > 4) {
            throw badAppleData();
        }
        length = 0;
        for (let i = 0; i < count; i++) {
            length = length * 256 + buf[at + 2 + i];
        }
        head += count;
    }
    const end = at + head + length;
    if (at + head > buf.length || end > buf.length) {
        throw badAppleData();
    }
    return {
        tag: buf[at],
        value: buf.subarray(at + head, end),
        whole: buf.subarray(at, end),
        end,
    };
}

function children(node: Uint8Array): DerNode[] {
    const out: DerNode[] = [];
    for (let at = 0; at < node.length; at = out[out.length - 1].end) {
        out.push(der(node, at));
    }
    return out;
}

function asn1Time(node: DerNode): number {
    const raw = decoder.decode(node.value);
    const full = node.tag === 23
        ? (Number(raw.slice(0, 2)) < 50 ? '20' : '19') + raw
        : raw;
    return Date.UTC(
        +full.slice(0, 4),
        +full.slice(4, 6) - 1,
        +full.slice(6, 8),
        +full.slice(8, 10),
        +full.slice(10, 12),
        +full.slice(12, 14),
    );
}

function parseCertificate(bytes: Uint8Array) {
    const [tbs, algorithm, signature] = children(der(bytes).value);
    const fields = children(tbs.value);
    const offset = fields[0].tag === 160 ? 1 : 0;
    const validity = children(fields[offset + 3].value);
    return {
        tbs: tbs.whole,
        algorithm: algorithm.value,
        signature: signature.value.subarray(1),
        spki: fields[offset + 5].whole,
        notBefore: asn1Time(validity[0]),
        notAfter: asn1Time(validity[1]),
        extensions: fields.find((f) => f.tag === 163)?.value ?? new Uint8Array(),
    };
}

async function importCertPublicKey(cert: ReturnType<typeof parseCertificate>) {
    const curveOid = children(children(der(cert.spki).value)[0].value)[1]?.value.toHex();
    const curve = curveOid ? curves[curveOid] : undefined;
    if (!curve) {
        throw badAppleData();
    }
    const key = await crypto.subtle.importKey(
        'spki',
        cert.spki,
        { name: 'ECDSA', namedCurve: curve[0] },
        false,
        ['verify'],
    );
    return { key, size: curve[1] };
}

function rawEcdsaSignature(signature: Uint8Array, size: number): Uint8Array {
    const out = new Uint8Array(size * 2);
    children(der(signature).value).forEach(({ value }, index) => {
        const leading = Math.max(0, value.length - size);
        if (index > 1 || value.subarray(0, leading).some((byte) => byte !== 0)) {
            throw badAppleData();
        }
        const tail = value.subarray(leading);
        out.set(tail, index * size + size - tail.length);
    });
    return out;
}

function hasOid(extensions: Uint8Array, oidHex: string): boolean {
    const hex = extensions.toHex();
    return [...hex.matchAll(new RegExp('060a' + oidHex, 'g'))].some((m) => (m.index ?? 1) % 2 === 0);
}

async function verifyAppleCertChain(ders: Uint8Array[], atMs: number) {
    const certs = ders.map(parseCertificate);
    const rootDigest = new Uint8Array(
        await crypto.subtle.digest('SHA-256', ders[ders.length - 1]),
    ).toHex();
    if (rootDigest !== appleConfig.rootSha256) {
        throw badAppleData();
    }
    for (const [index, cert] of certs.entries()) {
        if (atMs < cert.notBefore || atMs > cert.notAfter) {
            throw badAppleData();
        }
        const issuer = certs[Math.min(index + 1, certs.length - 1)];
        const hash = hashes[children(cert.algorithm)[0].value.toHex()];
        const { key, size } = await importCertPublicKey(issuer);
        const ok = hash
            ? await crypto.subtle.verify(
                { name: 'ECDSA', hash },
                key,
                rawEcdsaSignature(cert.signature, size),
                cert.tbs,
            )
            : false;
        if (!ok) {
            throw badAppleData();
        }
    }
    return certs;
}

export async function verifyAppleJws(jws: unknown): Promise<Record<string, unknown>> {
    try {
        const parts = typeof jws === 'string' ? jws.split('.') : [];
        if (parts.length !== 3) {
            throw badAppleData();
        }
        const header = JSON.parse(
            decoder.decode(Uint8Array.fromBase64(parts[0], { alphabet: 'base64url' })),
        );
        const payload = JSON.parse(
            decoder.decode(Uint8Array.fromBase64(parts[1], { alphabet: 'base64url' })),
        );
        if (
            header.alg !== 'ES256' ||
            !Array.isArray(header.x5c) ||
            header.x5c.length !== 3 ||
            typeof payload !== 'object' ||
            payload === null
        ) {
            throw badAppleData();
        }
        const signedDate = Number(payload.signedDate);
        const ders = header.x5c.map((cert: string) => Uint8Array.fromBase64(cert));
        const [leaf, intermediate] = await verifyAppleCertChain(
            ders,
            Number.isFinite(signedDate) ? signedDate : Date.now(),
        );
        if (
            !hasOid(leaf.extensions, '2a864886f76364060b01') ||
            !hasOid(intermediate.extensions, '2a864886f76364060201')
        ) {
            throw badAppleData();
        }
        const signature = Uint8Array.fromBase64(parts[2], { alphabet: 'base64url' });
        const { key } = await importCertPublicKey(leaf);
        const valid = signature.length === 64 && await crypto.subtle.verify(
            { name: 'ECDSA', hash: 'SHA-256' },
            key,
            signature,
            encoder.encode(parts[0] + '.' + parts[1]),
        );
        if (!valid) {
            throw badAppleData();
        }
        return payload as Record<string, unknown>;
    } catch (error) {
        throw error instanceof HttpError ? error : badAppleData();
    }
}

function isoFromMs(ms: unknown): string | null {
    if (ms === null || ms === undefined) {
        return null;
    }
    const value = Number(ms);
    if (!Number.isFinite(value)) {
        return null;
    }
    return new Date(value).toISOString().slice(0, 19) + 'Z';
}

export function parseAppleEntitlement(
    transaction: Record<string, unknown>,
): AppleEntitlementRecord {
    const productId = typeof transaction.productId === 'string' ? transaction.productId : '';
    const lifetime = productId === appleConfig.lifetimeProduct;
    const env = transaction.environment;
    if (
        transaction.bundleId !== appleConfig.bundleId ||
        !(appleConfig.products as readonly string[]).includes(productId) ||
        (env !== 'Production' && env !== 'Sandbox') ||
        typeof transaction.originalTransactionId !== 'string' ||
        !Number.isFinite(Number(transaction.signedDate)) ||
        (!lifetime && !Number.isFinite(Number(transaction.expiresDate)))
    ) {
        throw badAppleData();
    }
    return {
        original_transaction_id: transaction.originalTransactionId,
        product_id: productId,
        environment: env,
        expires_at: lifetime ? null : isoFromMs(transaction.expiresDate),
        revoked_at: isoFromMs(transaction.revocationDate),
        signed_at: isoFromMs(transaction.signedDate)!,
    };
}
