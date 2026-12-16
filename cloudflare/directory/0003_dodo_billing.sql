-- Dodo Payments web billing tables in the DIRECTORY database, keyed by the same
-- stable billing_workspaces(id) that Apple IAP entitlements use across resets and shards.

CREATE TABLE dodo_subscriptions (
    billing_id TEXT PRIMARY KEY NOT NULL REFERENCES billing_workspaces(id) ON DELETE CASCADE,
    billing_status TEXT NOT NULL CHECK(billing_status IN (
        'unpaid',
        'grace',
        'active',
        'past_due',
        'on_hold',
        'paused',
        'cancelled',
        'expired'
    )),
    plan_slug TEXT CHECK(plan_slug IS NULL OR plan_slug IN ('hosted_monthly', 'hosted_yearly')),
    dodo_customer_id TEXT,
    dodo_subscription_id TEXT UNIQUE,
    dodo_product_id TEXT,
    grace_ends_at TEXT,
    current_period_end TEXT,
    cancel_at_period_end INTEGER NOT NULL DEFAULT 0 CHECK(cancel_at_period_end IN (0, 1)),
    updated_at TEXT NOT NULL
);

CREATE INDEX dodo_subscriptions_customer ON dodo_subscriptions(dodo_customer_id);
CREATE INDEX dodo_subscriptions_sub ON dodo_subscriptions(dodo_subscription_id);

CREATE TABLE dodo_checkout_sessions (
    session_id TEXT PRIMARY KEY NOT NULL,
    billing_id TEXT NOT NULL REFERENCES billing_workspaces(id) ON DELETE CASCADE,
    plan_slug TEXT NOT NULL CHECK(plan_slug IN ('hosted_monthly', 'hosted_yearly')),
    product_id TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'created' CHECK(status IN ('created', 'succeeded', 'failed', 'expired')),
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE INDEX dodo_checkout_sessions_billing ON dodo_checkout_sessions(billing_id, created_at DESC);

CREATE TABLE dodo_webhook_events (
    webhook_id TEXT PRIMARY KEY NOT NULL,
    event_type TEXT NOT NULL,
    subscription_id TEXT,
    billing_id TEXT,
    received_at TEXT NOT NULL
);
