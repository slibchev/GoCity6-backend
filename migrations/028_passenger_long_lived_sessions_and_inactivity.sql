-- Passenger refresh sessions and six-calendar-month inactivity lifecycle.
-- Existing passengers receive a migration-time activity baseline so deployment
-- does not deactivate accounts without a reliable historical activity record.
ALTER TABLE passengers
    ADD COLUMN last_meaningful_activity_at TIMESTAMPTZ,
    ADD COLUMN deactivation_reason TEXT,
    ADD COLUMN deactivated_at TIMESTAMPTZ;

WITH migration_time AS MATERIALIZED (
    SELECT clock_timestamp() AS baseline
)
UPDATE passengers
SET last_meaningful_activity_at = migration_time.baseline
FROM migration_time
WHERE passengers.last_meaningful_activity_at IS NULL;

ALTER TABLE passengers
    ALTER COLUMN last_meaningful_activity_at SET DEFAULT clock_timestamp(),
    ALTER COLUMN last_meaningful_activity_at SET NOT NULL,
    ADD CONSTRAINT passengers_deactivation_reason_check
        CHECK (deactivation_reason IS NULL OR deactivation_reason IN (
            'inactivity', 'administrative'
        )),
    ADD CONSTRAINT passengers_deactivation_state_check
        CHECK (
            (status = 'active'
                AND deactivation_reason IS NULL
                AND deactivated_at IS NULL)
            OR
            (status = 'disabled' AND (
                (deactivation_reason IS NULL AND deactivated_at IS NULL)
                OR
                (deactivation_reason IN ('inactivity', 'administrative')
                    AND deactivated_at IS NOT NULL)
            ))
        );

ALTER TABLE passengers
    DROP CONSTRAINT passengers_authentication_method_check,
    ADD CONSTRAINT passengers_authentication_method_check
        CHECK (
            (username IS NOT NULL AND password_hash IS NOT NULL)
            OR
            (phone_e164 IS NOT NULL AND phone_verified_at IS NOT NULL)
            OR
            (status = 'disabled'
                AND deactivation_reason = 'inactivity'
                AND username IS NULL
                AND password_hash IS NULL
                AND phone_e164 IS NULL
                AND phone_verified_at IS NULL)
        );

CREATE INDEX passengers_inactive_cleanup_idx
    ON passengers (last_meaningful_activity_at, id)
    WHERE status = 'active';

CREATE TABLE passenger_sessions (
    session_id UUID PRIMARY KEY,
    passenger_id TEXT NOT NULL
        REFERENCES passengers(id) ON DELETE RESTRICT,
    auth_method TEXT NOT NULL CHECK (auth_method IN ('phone', 'password')),
    current_generation BIGINT NOT NULL DEFAULT 0
        CHECK (current_generation >= 0),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    last_rotated_at TIMESTAMPTZ,
    revoked_at TIMESTAMPTZ,
    revoke_reason TEXT
        CHECK (revoke_reason IS NULL OR revoke_reason IN (
            'logout', 'inactivity', 'refresh_replay'
        )),
    CONSTRAINT passenger_session_revocation_pair_check
        CHECK ((revoked_at IS NULL) = (revoke_reason IS NULL))
);

CREATE INDEX passenger_sessions_active_passenger_idx
    ON passenger_sessions (passenger_id, created_at)
    WHERE revoked_at IS NULL;

-- Only keyed digests are retained. Keeping generation digests enables detection
-- of replayed tokens older than the single idempotent retry generation.
CREATE TABLE passenger_refresh_token_history (
    token_digest CHAR(64) PRIMARY KEY
        CHECK (token_digest ~ '^[0-9a-f]{64}$'),
    session_id UUID NOT NULL
        REFERENCES passenger_sessions(session_id) ON DELETE RESTRICT,
    generation BIGINT NOT NULL CHECK (generation >= 0),
    issued_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    consumed_at TIMESTAMPTZ,
    consumed_by_request_id UUID,
    CONSTRAINT passenger_refresh_generation_unique
        UNIQUE (session_id, generation),
    CONSTRAINT passenger_refresh_consumption_pair_check
        CHECK ((consumed_at IS NULL) = (consumed_by_request_id IS NULL))
);

CREATE UNIQUE INDEX passenger_refresh_one_current_token_idx
    ON passenger_refresh_token_history (session_id)
    WHERE consumed_at IS NULL;

CREATE INDEX passenger_refresh_history_session_generation_idx
    ON passenger_refresh_token_history (session_id, generation DESC);

CREATE UNIQUE INDEX passenger_refresh_request_id_unique_idx
    ON passenger_refresh_token_history (session_id, consumed_by_request_id)
    WHERE consumed_by_request_id IS NOT NULL;

CREATE TABLE passenger_activity_events (
    event_id UUID PRIMARY KEY,
    passenger_id TEXT NOT NULL
        REFERENCES passengers(id) ON DELETE RESTRICT,
    session_id UUID
        REFERENCES passenger_sessions(session_id) ON DELETE RESTRICT,
    activity_type TEXT NOT NULL
        CHECK (activity_type IN ('foreground', 'interaction')),
    recorded_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX passenger_activity_events_passenger_time_idx
    ON passenger_activity_events (passenger_id, recorded_at DESC);

CREATE TABLE passenger_lifecycle_events (
    event_id UUID PRIMARY KEY,
    passenger_id TEXT NOT NULL
        REFERENCES passengers(id) ON DELETE RESTRICT,
    event_type TEXT NOT NULL
        CHECK (event_type IN ('deactivated_inactivity')),
    last_meaningful_activity_at TIMESTAMPTZ NOT NULL,
    occurred_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX passenger_lifecycle_events_passenger_time_idx
    ON passenger_lifecycle_events (passenger_id, occurred_at DESC);
