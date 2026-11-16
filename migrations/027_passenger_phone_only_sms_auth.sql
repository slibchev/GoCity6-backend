-- Phone-only Passenger authentication. Existing username/password profiles and
-- ride ownership remain intact; no existing identity is migrated or rewritten.
ALTER TABLE passengers
    ALTER COLUMN username DROP NOT NULL,
    ALTER COLUMN password_hash DROP NOT NULL,
    ADD CONSTRAINT passengers_authentication_method_check
        CHECK (
            (username IS NOT NULL AND password_hash IS NOT NULL)
            OR
            (phone_e164 IS NOT NULL AND phone_verified_at IS NOT NULL)
        ),
    ADD CONSTRAINT passengers_legacy_credentials_pair_check
        CHECK ((username IS NULL) = (password_hash IS NULL));

CREATE TABLE passenger_sms_verification_challenges (
    challenge_id UUID PRIMARY KEY,
    phone_e164 TEXT
        CHECK (phone_e164 ~ '^\+[1-9][0-9]{1,14}$'),
    region_code CHAR(2) NOT NULL,
    status TEXT NOT NULL CHECK (status IN (
        'sending', 'pending', 'checking', 'send_unknown', 'check_unknown',
        'consumed', 'expired', 'locked', 'suppressed', 'provider_failed'
    )),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    expires_at TIMESTAMPTZ NOT NULL,
    last_sent_at TIMESTAMPTZ,
    send_attempts SMALLINT NOT NULL DEFAULT 1
        CHECK (send_attempts BETWEEN 1 AND 3),
    verification_attempts SMALLINT NOT NULL DEFAULT 0
        CHECK (verification_attempts BETWEEN 0 AND 5),
    resolved_at TIMESTAMPTZ,
    CONSTRAINT passenger_sms_challenge_expiry_check
        CHECK (expires_at > created_at),
    CONSTRAINT passenger_sms_challenge_resolution_check
        CHECK (
            (status IN ('sending', 'pending', 'checking', 'send_unknown')
                AND resolved_at IS NULL)
            OR
            (status NOT IN ('sending', 'pending', 'checking', 'send_unknown')
                AND resolved_at IS NOT NULL)
    ),
    CONSTRAINT passenger_sms_challenge_phone_retention_check
        CHECK (
            (status IN ('sending', 'pending', 'checking', 'send_unknown')
                AND phone_e164 IS NOT NULL)
            OR
            (status NOT IN ('sending', 'pending', 'checking', 'send_unknown')
                AND phone_e164 IS NULL)
        )
);

CREATE UNIQUE INDEX passenger_sms_one_active_challenge_per_phone_idx
    ON passenger_sms_verification_challenges (phone_e164)
    WHERE status IN ('sending', 'pending', 'checking', 'send_unknown');

CREATE INDEX passenger_sms_challenge_expiry_idx
    ON passenger_sms_verification_challenges (expires_at)
    WHERE status IN ('sending', 'pending', 'checking', 'send_unknown');

-- Only keyed HMAC digests are retained here; phone numbers and client IPs are
-- never stored in this rate-limit table.
CREATE TABLE passenger_sms_rate_limit_buckets (
    limit_scope TEXT NOT NULL CHECK (limit_scope IN (
        'phone_hour', 'phone_day', 'ip_hour', 'ip_day', 'global_hour',
        'phone_verify_hour', 'phone_verify_day', 'ip_verify_hour',
        'ip_verify_day', 'global_verify_hour'
    )),
    subject_hash CHAR(64) NOT NULL
        CHECK (subject_hash ~ '^[0-9a-f]{64}$'),
    window_started_at TIMESTAMPTZ NOT NULL,
    request_count INTEGER NOT NULL CHECK (request_count > 0),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (limit_scope, subject_hash, window_started_at)
);

CREATE INDEX passenger_sms_rate_limit_cleanup_idx
    ON passenger_sms_rate_limit_buckets (window_started_at);

CREATE TABLE passenger_phone_verification_audit (
    audit_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    challenge_id UUID REFERENCES passenger_sms_verification_challenges(challenge_id)
        ON DELETE SET NULL,
    passenger_id TEXT REFERENCES passengers(id) ON DELETE RESTRICT,
    phone_hash CHAR(64) NOT NULL
        CHECK (phone_hash ~ '^[0-9a-f]{64}$'),
    ip_hash CHAR(64)
        CHECK (ip_hash IS NULL OR ip_hash ~ '^[0-9a-f]{64}$'),
    action TEXT NOT NULL CHECK (action IN (
        'requested', 'resent', 'send_suppressed', 'send_failed', 'send_unknown',
        'verification_approved', 'verification_rejected', 'verification_unknown',
        'verification_expired', 'verification_locked',
        'verification_restricted', 'verification_identity_conflict'
    )),
    occurred_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX passenger_phone_verification_audit_time_idx
    ON passenger_phone_verification_audit (occurred_at DESC);

CREATE INDEX passenger_phone_verification_audit_passenger_idx
    ON passenger_phone_verification_audit (passenger_id, occurred_at DESC)
    WHERE passenger_id IS NOT NULL;
