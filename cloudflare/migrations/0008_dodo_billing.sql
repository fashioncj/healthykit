-- Dodo Payments billing and server-verified entitlements for hosted workspaces.
-- Keeps slot 0005 reserved for the legacy paywall migration and uses dedicated tables.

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
