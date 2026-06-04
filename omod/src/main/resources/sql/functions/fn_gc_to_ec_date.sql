CREATE FUNCTION fn_gc_to_ec_date(gc_date DATE)
RETURNS VARCHAR(10)
DETERMINISTIC
BEGIN
    DECLARE gc_y   INT;
    DECLARE gc_m   INT;
    DECLARE gc_d   INT;
    DECLARE jdn    INT;
    DECLARE ec_y   INT;
    DECLARE ec_m   INT;
    DECLARE ec_d   INT;
    DECLARE r      INT;

    IF gc_date IS NULL THEN
        RETURN NULL;
    END IF;

    SET gc_y = YEAR(gc_date);
    SET gc_m = MONTH(gc_date);
    SET gc_d = DAY(gc_date);

    -- Julian Day Number for the Gregorian date
    SET jdn = gc_d
            - 32075
            + 1461 * (gc_y + 4800 + (gc_m - 14) DIV 12) DIV 4
            + 367  * (gc_m - 2 - (gc_m - 14) DIV 12 * 12) DIV 12
            - 3    * ((gc_y + 4900 + (gc_m - 14) DIV 12) DIV 100) DIV 4;

    -- Convert JDN to Ethiopian date
    -- Ethiopian epoch offset: JDN of Meskerem 1, 1 EC = 1723855
    SET r = jdn - 1723855;

    SET ec_y = (4 * r + 3) DIV 1461;
    SET r    = r - 365 * ec_y - ec_y DIV 4;
    -- After subtracting full years, r is the day-of-year in [0, 365], so ec_m
    -- stays in [1, 13]. r = 365 (leap-year Pagume 6) lands as ec_m = 13,
    -- ec_d = 6 directly — no overflow branch needed.
    SET ec_m = r DIV 30 + 1;
    SET ec_d = r MOD 30 + 1;

    RETURN CONCAT(
        LPAD(ec_d, 2, '0'), '/',
        LPAD(ec_m, 2, '0'), '/',
        ec_y
    );
END
