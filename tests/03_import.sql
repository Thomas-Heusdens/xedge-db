-- Tests for sql/04_import.sql. Uses its own made-up values, so it works with and without real data.

BEGIN;

-- --- parse_odd -----------------------------------------------------------------

DO $$
DECLARE
    test record;
BEGIN
    FOR test IN
        SELECT * FROM (VALUES
            ('1.85',  1.85),
            ('23',    23),
            ('1.01',  1.01),     -- the lowest valid odd
            ('1',     NULL),     -- must be higher than 1
            ('1.004', NULL),     -- would be stored as 1.00
            ('0.42',  NULL),
            ('0',     NULL),
            ('-2.5',  NULL),
            ('#',     NULL),
            ('',      NULL),
            (NULL,    NULL)
        ) AS t (input, expected)
    LOOP
        IF parse_odd(test.input) IS DISTINCT FROM test.expected THEN
            RAISE EXCEPTION 'parse_odd(%): expected % but got %', test.input, test.expected, parse_odd(test.input);
        END IF;
    END LOOP;
END;
$$;

ROLLBACK;
