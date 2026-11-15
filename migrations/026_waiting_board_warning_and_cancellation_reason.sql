ALTER TABLE rides
    ADD COLUMN waiting_board_entered_at TIMESTAMPTZ,
    ADD COLUMN cancellation_reason TEXT;

ALTER TABLE rides
    ADD CONSTRAINT rides_cancellation_reason_check
    CHECK (
        cancellation_reason IS NULL
        OR cancellation_reason IN ('customer_cancelled', 'no_vehicle_found')
    );

CREATE FUNCTION set_rides_waiting_board_entered_at()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.status = 'waitingForVehicle' THEN
            NEW.waiting_board_entered_at := clock_timestamp();
        ELSE
            NEW.waiting_board_entered_at := NULL;
        END IF;
    ELSE
        -- The timestamp is database-owned and immutable after first entry.
        NEW.waiting_board_entered_at := OLD.waiting_board_entered_at;
        IF NEW.status = 'waitingForVehicle'
           AND OLD.status IS DISTINCT FROM NEW.status
           AND OLD.waiting_board_entered_at IS NULL THEN
            NEW.waiting_board_entered_at := clock_timestamp();
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER rides_set_waiting_board_entered_at
BEFORE INSERT OR UPDATE ON rides
FOR EACH ROW
EXECUTE FUNCTION set_rides_waiting_board_entered_at();
