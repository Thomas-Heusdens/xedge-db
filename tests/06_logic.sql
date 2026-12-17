-- Tests for sql/09_probability.sql, sql/10_settlement.sql and sql/11_baseline.sql. The expected values were
-- calculated by hand.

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

-- --- did_outcome_occur -----------------------------------------------------------

DO $$
DECLARE
    test record;
    v_found text;
BEGIN
    -- The outcomes that happen with each score
    FOR test IN
        SELECT * FROM (VALUES
            (2, 1, 'H O'),       -- 3 goals: just over 2.5
            (2, 0, 'H U'),       -- 2 goals: just under 2.5
            (0, 0, 'D U'),
            (2, 2, 'D O'),
            (0, 1, 'A U'),
            (1, 3, 'A O')
        ) AS t (home_goals, away_goals, expected)
    LOOP
        SELECT string_agg(o.outcome_code, ' ' ORDER BY o.position) INTO v_found
        FROM (VALUES (1, '1X2', 'H'), (2, '1X2', 'D'), (3, '1X2', 'A'), (4, 'OU25', 'O'), (5, 'OU25', 'U'))
             AS o (position, market_code, outcome_code)
        WHERE did_outcome_occur(o.market_code, o.outcome_code, test.home_goals, test.away_goals);
        IF v_found IS DISTINCT FROM test.expected THEN
            RAISE EXCEPTION 'score %-%: expected % but got %',
                test.home_goals, test.away_goals, test.expected, v_found;
        END IF;
    END LOOP;

    -- Every outcome in the lookup table has a rule, and gives NULL when there is no score
    IF EXISTS (SELECT 1 FROM outcomes o JOIN markets m ON m.market_id = o.market_id
               WHERE did_outcome_occur(m.code, o.outcome_code, NULL, NULL) IS NOT NULL) THEN
        RAISE EXCEPTION 'an outcome is known without a score';
    END IF;
END;
$$;

-- An outcome that does not belong to the market must give an error
DO $$
DECLARE
    v_refused boolean := false;
BEGIN
    BEGIN
        PERFORM did_outcome_occur('1X2', 'O', 2, 1);
    EXCEPTION WHEN raise_exception THEN
        v_refused := true;
    END;
    IF NOT v_refused THEN
        RAISE EXCEPTION 'an outcome without a rule was accepted';
    END IF;
END;
$$;

-- --- Settling predictions --------------------------------------------------------

INSERT INTO competitions (code, name, country) VALUES ('TEST', 'Test League', 'Testland');
INSERT INTO seasons (start_year) VALUES (2098), (2099);
INSERT INTO teams (name) VALUES ('Test A'), ('Test B');
INSERT INTO model_versions (name, description) VALUES ('test', 'Test model');

-- One match that is played and one that is not
INSERT INTO matches (competition_id, season_id, home_team_id, away_team_id, match_date, home_goals, away_goals)
SELECT c.competition_id, s.season_id, h.team_id, a.team_id, m.match_date, m.home_goals, m.away_goals
FROM (VALUES
    (DATE '2099-08-01', 2,    1),
    (DATE '2099-08-08', NULL, NULL)
) AS m (match_date, home_goals, away_goals)
JOIN competitions c ON c.code = 'TEST'
JOIN seasons s ON s.start_year = 2099
JOIN teams h ON h.name = 'Test A'
JOIN teams a ON a.name = 'Test B';

-- Both matches get the same predictions. The settled values are wrong on purpose: the trigger must replace them
INSERT INTO predictions (match_id, market_id, outcome_code, model_version_id, probability, outcome_occurred, brier_score)
SELECT m.match_id, mk.market_id, p.outcome_code, v.model_version_id, p.probability, p.outcome_code = 'A', 0.99
FROM (VALUES ('1X2', 'H', 0.6), ('1X2', 'D', 0.3), ('1X2', 'A', 0.1), ('OU25', 'O', 0.55), ('OU25', 'U', 0.45))
     AS p (market_code, outcome_code, probability)
JOIN markets mk ON mk.code = p.market_code
JOIN model_versions v ON v.name = 'test'
JOIN matches m ON m.match_date IN ('2099-08-01', '2099-08-08')
JOIN competitions c ON c.competition_id = m.competition_id AND c.code = 'TEST';

-- The settled predictions of one test match as text, for example 'H true 0.16; D false 0.09'
CREATE FUNCTION pg_temp.settled(p_match_date date) RETURNS text
LANGUAGE sql AS $$
    SELECT string_agg(concat_ws(' ', p.outcome_code, coalesce(p.outcome_occurred::text, 'unknown'),
                                trim_scale(p.brier_score)), '; '
                      ORDER BY array_position(ARRAY['H', 'D', 'A', 'O', 'U'], p.outcome_code))
    FROM predictions p
    JOIN matches m ON m.match_id = p.match_id
    JOIN competitions c ON c.competition_id = m.competition_id
    JOIN model_versions v ON v.model_version_id = p.model_version_id
    WHERE c.code = 'TEST' AND v.name = 'test' AND m.match_date = p_match_date;
$$;

CREATE PROCEDURE pg_temp.must_be_settled(p_match_date date, p_expected text)
LANGUAGE plpgsql AS $$
BEGIN
    IF pg_temp.settled(p_match_date) IS DISTINCT FROM p_expected THEN
        RAISE EXCEPTION 'match of %: expected % but got %', p_match_date, p_expected, pg_temp.settled(p_match_date);
    END IF;
END;
$$;

-- 2-1: (0.6 - 1)^2 = 0.16, 0.3^2 = 0.09, 0.1^2 = 0.01, (0.55 - 1)^2 = 0.2025, 0.45^2 = 0.2025
CALL pg_temp.must_be_settled('2099-08-01', 'H true 0.16; D false 0.09; A false 0.01; O true 0.2025; U false 0.2025');
CALL pg_temp.must_be_settled('2099-08-08', 'H unknown; D unknown; A unknown; O unknown; U unknown');

-- Another probability gives another score: (0.8 - 1)^2 = 0.04. A user cannot change the settled values
UPDATE predictions p SET probability = 0.8, outcome_occurred = false, brier_score = 0
FROM matches m
WHERE m.match_id = p.match_id AND m.match_date = '2099-08-01' AND p.outcome_code = 'H'
  AND p.model_version_id = (SELECT model_version_id FROM model_versions WHERE name = 'test');
CALL pg_temp.must_be_settled('2099-08-01', 'H true 0.04; D false 0.09; A false 0.01; O true 0.2025; U false 0.2025');

-- An outcome of another market is still refused by the foreign key, not by the trigger
DO $$
DECLARE
    v_refused boolean := false;
BEGIN
    BEGIN
        INSERT INTO predictions (match_id, market_id, outcome_code, model_version_id, probability)
        SELECT m.match_id, mk.market_id, 'O', v.model_version_id, 0.5
        FROM matches m, markets mk, model_versions v
        WHERE m.match_date = '2099-08-08' AND mk.code = '1X2' AND v.name = 'test';
    EXCEPTION WHEN foreign_key_violation THEN
        v_refused := true;
    END;
    IF NOT v_refused THEN
        RAISE EXCEPTION 'over 2.5 was accepted in the market 1X2';
    END IF;
END;
$$;

-- One statement changes both matches: the first score is corrected to 0-1, the second match ends 0-0
UPDATE matches m SET home_goals = 0, away_goals = CASE WHEN m.match_date = '2099-08-01' THEN 1 ELSE 0 END
FROM competitions c
WHERE c.competition_id = m.competition_id AND c.code = 'TEST';
CALL pg_temp.must_be_settled('2099-08-01', 'H false 0.64; D false 0.09; A true 0.81; O false 0.3025; U true 0.3025');
CALL pg_temp.must_be_settled('2099-08-08', 'H false 0.36; D true 0.49; A false 0.01; O false 0.3025; U true 0.3025');

-- The score is removed again, for example because the match must be replayed
UPDATE matches m SET home_goals = NULL, away_goals = NULL
FROM competitions c
WHERE c.competition_id = m.competition_id AND c.code = 'TEST' AND m.match_date = '2099-08-08';
CALL pg_temp.must_be_settled('2099-08-08', 'H unknown; D unknown; A unknown; O unknown; U unknown');
CALL pg_temp.must_be_settled('2099-08-01', 'H false 0.64; D false 0.09; A true 0.81; O false 0.3025; U true 0.3025');

-- --- compute_baseline_v0 ---------------------------------------------------------

INSERT INTO competitions (code, name, country) VALUES ('TEST2', 'Second Test League', 'Testland');
INSERT INTO seasons (start_year) VALUES (2097);

INSERT INTO matches (competition_id, season_id, home_team_id, away_team_id, match_date, home_goals, away_goals)
SELECT c.competition_id, s.season_id, h.team_id, a.team_id, m.match_date, m.home_goals, m.away_goals
FROM (VALUES
    ('TEST2', 2097, DATE '2097-08-01', 2,    1),        -- H, over
    ('TEST2', 2097, DATE '2097-08-08', 0,    0),        -- D, under
    ('TEST2', 2098, DATE '2098-08-01', 1,    0),        -- H, under
    ('TEST2', 2098, DATE '2098-08-08', 0,    3),        -- A, over
    ('TEST2', 2098, DATE '2098-08-15', 1,    2),        -- A, over
    ('TEST2', 2098, DATE '2098-08-22', NULL, NULL),     -- not played, so it does not count
    ('TEST2', 2099, DATE '2099-09-01', 4,    4),
    ('TEST',  2097, DATE '2097-09-01', 5,    0)         -- another league, so it does not count either
) AS m (league, start_year, match_date, home_goals, away_goals)
JOIN competitions c ON c.code = m.league
JOIN seasons s ON s.start_year = m.start_year
JOIN teams h ON h.name = 'Test A'
JOIN teams a ON a.name = 'Test B';

-- The v0 probabilities of one match in the second test league as text, NULL when there are none
CREATE FUNCTION pg_temp.baseline(p_match_date date) RETURNS text
LANGUAGE sql AS $$
    SELECT string_agg(p.outcome_code || ' ' || trim_scale(p.probability), '; '
                      ORDER BY array_position(ARRAY['H', 'D', 'A', 'O', 'U'], p.outcome_code))
    FROM predictions p
    JOIN matches m ON m.match_id = p.match_id
    JOIN competitions c ON c.competition_id = m.competition_id
    JOIN model_versions v ON v.model_version_id = p.model_version_id
    WHERE c.code = 'TEST2' AND v.name = 'v0' AND m.match_date = p_match_date;
$$;

CREATE PROCEDURE pg_temp.must_be_baseline(p_match_date date, p_expected text)
LANGUAGE plpgsql AS $$
BEGIN
    IF pg_temp.baseline(p_match_date) IS DISTINCT FROM p_expected THEN
        RAISE EXCEPTION 'baseline of %: expected % but got %', p_match_date, p_expected, pg_temp.baseline(p_match_date);
    END IF;
END;
$$;

-- Called twice: the second call must replace the rows of the first one
CALL compute_baseline_v0();
CALL compute_baseline_v0();

-- The first season has nothing to look back on
CALL pg_temp.must_be_baseline('2097-08-01', NULL);
-- From 2 matches, also for the match that is not played yet
CALL pg_temp.must_be_baseline('2098-08-01', 'H 0.5; D 0.5; A 0; O 0.5; U 0.5');
CALL pg_temp.must_be_baseline('2098-08-22', 'H 0.5; D 0.5; A 0; O 0.5; U 0.5');
-- From 2 + 3 = 5 matches, and not the average of two percentages: that would give H 0.41667
CALL pg_temp.must_be_baseline('2099-09-01', 'H 0.4; D 0.2; A 0.4; O 0.6; U 0.4');

-- The predictions of another model are left alone
CALL pg_temp.must_be_settled('2099-08-01', 'H false 0.64; D false 0.09; A true 0.81; O false 0.3025; U true 0.3025');

-- A corrected score counts after the next call: 0-0 becomes 1-0
UPDATE matches m SET home_goals = 1
FROM competitions c
WHERE c.competition_id = m.competition_id AND c.code = 'TEST2' AND m.match_date = '2097-08-08';
CALL compute_baseline_v0();
CALL pg_temp.must_be_baseline('2098-08-01', 'H 1; D 0; A 0; O 0.5; U 0.5');

-- In real and made-up data: all probabilities of a market add up to 1, apart from rounding to 5 decimals,
-- and a prediction is settled exactly when its match is played
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM predictions p JOIN model_versions v ON v.model_version_id = p.model_version_id
               WHERE v.name = 'v0'
               GROUP BY p.match_id, p.market_id
               HAVING abs(sum(p.probability) - 1) > 0.00002) THEN
        RAISE EXCEPTION 'the probabilities of a market do not add up to 1';
    END IF;
    IF EXISTS (SELECT 1 FROM predictions p JOIN matches m ON m.match_id = p.match_id
               WHERE (p.brier_score IS NULL) <> (m.home_goals IS NULL)) THEN
        RAISE EXCEPTION 'a played match has predictions that are not settled, or the other way around';
    END IF;
END;
$$;

ROLLBACK;
