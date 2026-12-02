-- Independent, persistent authentication state for the single Admin profile.
-- This migration does not alter or backfill any existing application tables.

CREATE TABLE admin_accounts (
    id SMALLINT PRIMARY KEY CHECK (id = 1),
    username TEXT NOT NULL CHECK (length(btrim(username)) BETWEEN 1 AND 255),
    username_normalized TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL
        CHECK (password_hash LIKE '$argon2id$v=19$m=%'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    password_changed_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT admin_username_normalization_check
        CHECK (username_normalized = lower(btrim(username)))
);

CREATE TABLE admin_sessions (
    session_id UUID PRIMARY KEY,
    admin_id SMALLINT NOT NULL
        REFERENCES admin_accounts(id) ON DELETE RESTRICT,
    token_digest CHAR(64) NOT NULL UNIQUE
        CHECK (token_digest ~ '^[0-9a-f]{64}$'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    last_seen_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    revoked_at TIMESTAMPTZ,
    revoke_reason TEXT
        CHECK (revoke_reason IS NULL OR revoke_reason IN (
            'logout', 'password_recovery', 'administrative'
        )),
    CONSTRAINT admin_session_revocation_pair_check
        CHECK ((revoked_at IS NULL) = (revoke_reason IS NULL))
);

CREATE INDEX admin_sessions_active_admin_idx
    ON admin_sessions (admin_id, created_at)
    WHERE revoked_at IS NULL;

CREATE TABLE admin_audit_events (
    event_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    event_type TEXT NOT NULL CHECK (event_type IN (
        'login_succeeded',
        'login_failed',
        'account_bootstrapped',
        'password_recovered',
        'session_logged_out',
        'session_revoked'
    )),
    admin_id SMALLINT REFERENCES admin_accounts(id) ON DELETE RESTRICT,
    session_id UUID REFERENCES admin_sessions(session_id) ON DELETE RESTRICT,
    occurred_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX admin_audit_events_occurred_at_idx
    ON admin_audit_events (occurred_at DESC, event_id DESC);
