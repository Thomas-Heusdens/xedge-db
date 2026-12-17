-- Tests for sql/09_probability.sql. The expected values were calculated by hand.

BEGIN;

-- --- implied_probability ---------------------------------------------------------

DO $$
DECLARE
    test record;
BEGIN
    FOR test IN
        SELECT * FROM (VALUES
            (2.00, 0.5),         -- 1 / 2
            (4.00, 0.25),        -- 1 / 4
            (1.25, 0.8),         -- 1 / 1.25
            (3.00, 0.33333),     -- 1 / 3
            (NULL, NULL)         -- no odd, so no probability
        ) AS t (odd, expected)
    LOOP
        IF round(implied_probability(test.odd), 5) IS DISTINCT FROM test.expected THEN
            RAISE EXCEPTION 'implied_probability(%): expected % but got %',
                test.odd, test.expected, implied_probability(test.odd);
        END IF;
    END LOOP;
END;
$$;

-- An odd of 1 or lower must give our own error, also 0, which cannot be used to divide
DO $$
DECLARE
    v_odd     numeric;
    v_refused boolean;
BEGIN
    FOREACH v_odd IN ARRAY ARRAY[1, 0.5, 0, -2] LOOP
        v_refused := false;
        BEGIN
            PERFORM implied_probability(v_odd);
        EXCEPTION WHEN raise_exception THEN
            v_refused := true;
        END;
        IF NOT v_refused THEN
            RAISE EXCEPTION 'implied_probability(%) was accepted', v_odd;
        END IF;
    END LOOP;
END;
$$;

ROLLBACK;
