-- Tests for sql/08_elo.sql

BEGIN;

-- --- elo_expected_score ----------------------------------------------------------

DO $$
DECLARE
    test record;
BEGIN
    FOR test IN
        SELECT * FROM (VALUES
            (1500, 1540, 0.5000),    -- 40 points behind, which the home advantage makes up for
            (1860, 1500, 0.9091),    -- 360 + 40 = 400 points ahead: 10 / 11
            (1500, 1940, 0.0909),    -- 440 - 40 = 400 points behind: 1 / 11
            (1500, 1500, 0.5573),    -- equal teams: 1 / (1 + 10 ^ -0.1)
            (1000, 1000, 0.5573),    -- only the difference counts
            (NULL, 1500, NULL)
        ) AS t (home, away, expected)
    LOOP
        IF round(elo_expected_score(test.home, test.away), 4) IS DISTINCT FROM test.expected THEN
            RAISE EXCEPTION 'elo_expected_score(%, %): expected % but got %',
                test.home, test.away, test.expected, elo_expected_score(test.home, test.away);
        END IF;
    END LOOP;
END;
$$;

ROLLBACK;
