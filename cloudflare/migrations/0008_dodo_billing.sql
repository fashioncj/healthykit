-- Dodo Payments web billing and unified entitlements for hosted workspaces.
-- Keeps slot 0005 reserved for the live paywall migration (entitlements table) and
-- creates entitlements with IF NOT EXISTS so fresh dev/test databases support Apple IAP too.

CREATE TABLE IF NOT EXISTS entitlements (
    original_transaction_id TEXT NOT NULL,
    workspace_id TEXT NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
    product_id TEXT NOT NULL,
    environment TEXT NOT NULL CHECK(environment IN ('Production','Sandbox')),
    expires_at TEXT,
    revoked_at TEXT,
    signed_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    PRIMARY KEY(original_transaction_id, workspace_id)
);

CREATE INDEX IF NOT EXISTS entitlements_workspace ON entitlements(workspace_id);

CREATE TABLE workspace_billing (
    workspace_id TEXT PRIMARY KEY NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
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

CREATE INDEX workspace_billing_customer ON workspace_billing(dodo_customer_id);
CREATE INDEX workspace_billing_subscription ON workspace_billing(dodo_subscription_id);

CREATE TABLE billing_checkout_sessions (
    session_id TEXT PRIMARY KEY NOT NULL,
    workspace_id TEXT NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE,
    original_workspace_id TEXT NOT NULL,
    plan_slug TEXT NOT NULL CHECK(plan_slug IN ('hosted_monthly', 'hosted_yearly')),
    product_id TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'created' CHECK(status IN ('created', 'succeeded', 'failed', 'expired')),
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE INDEX billing_checkout_sessions_workspace ON billing_checkout_sessions(workspace_id, created_at DESC);
CREATE INDEX billing_checkout_sessions_original_workspace ON billing_checkout_sessions(original_workspace_id, created_at DESC);

CREATE TABLE billing_webhook_events (
    webhook_id TEXT PRIMARY KEY NOT NULL,
    event_type TEXT NOT NULL,
    subscription_id TEXT,
    workspace_id TEXT,
    received_at TEXT NOT NULL
);
