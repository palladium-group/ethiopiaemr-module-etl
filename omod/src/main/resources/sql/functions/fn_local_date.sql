CREATE FUNCTION fn_local_date(dt DATETIME)
RETURNS DATE
DETERMINISTIC
BEGIN
    -- OpenMRS stores every datetime in UTC, but a date belongs to the facility's
    -- day in Ethiopia (EAT, UTC+03:00). A date picked as "9 Jan" is local midnight,
    -- saved as 2026-01-08 21:00, so a bare DATE() lands it on the previous day —
    -- the previous EC month too, when the date is the 21st reporting boundary.
    -- Shifting to EAT first fixes those, and leaves values stored at 00:00 (older
    -- date-only obs) on the same day. Ethiopia has no daylight saving, so a fixed
    -- offset is exact and needs no MySQL time-zone tables.
    IF dt IS NULL THEN
        RETURN NULL;
    END IF;
    RETURN DATE(dt + INTERVAL 3 HOUR);
END
