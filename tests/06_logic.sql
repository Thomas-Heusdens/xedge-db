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

-- --- remove_margin ---------------------------------------------------------------

DO $$
DECLARE
    test record;
BEGIN
    FOR test IN
        SELECT * FROM (VALUES
            -- 1X2: 0.8 + 0.25 + 0.2 = 1.25, and for example 0.8 / 1.25 = 0.64
            (1.25, ARRAY[1.25, 4.00, 5.00], 3, 0.64),
            (4.00, ARRAY[1.25, 4.00, 5.00], 3, 0.2),
            (5.00, ARRAY[1.25, 4.00, 5.00], 3, 0.16),
            -- Over/under: 0.8 + 0.4 = 1.2
            (1.25, ARRAY[1.25, 2.50],       2, 0.66667),
            (2.50, ARRAY[1.25, 2.50],       2, 0.33333),
            -- A total below 1, which happens with the market maximum: 3 x 0.25 = 0.75
            (4.00, ARRAY[4.00, 4.00, 4.00], 3, 0.33333),
            -- Markets that are not complete
            (4.00, ARRAY[4.00, 5.00],       3, NULL),
            (4.00, ARRAY[NULL, 4.00, 5.00], 3, NULL),
            (4.00, ARRAY[]::numeric[],      3, NULL),
            (4.00, NULL,                    3, NULL),
            (NULL, ARRAY[1.25, 4.00, 5.00], 3, NULL),
            -- Too many odds, for example from two sources
            (4.00, ARRAY[1.25, 4.00, 5.00, 4.00], 3, NULL)
        ) AS t (odd, market_odds, outcome_count, expected)
    LOOP
        IF round(remove_margin(test.odd, test.market_odds, test.outcome_count), 5) IS DISTINCT FROM test.expected THEN
            RAISE EXCEPTION 'remove_margin(%, %, %): expected % but got %',
                test.odd, test.market_odds, test.outcome_count, test.expected,
                remove_margin(test.odd, test.market_odds, test.outcome_count);
        END IF;
    END LOOP;
END;
$$;

ROLLBACK;
