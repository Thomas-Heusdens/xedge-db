-- Tests for the views in sql/12_views.sql, the track record in sql/13_track_record.sql and the web app
-- view in sql/14_webapp_views.sql.
-- Made-up rows in league TEST, rolled back at the end.
-- The expected values were calculated by hand.

BEGIN;

-- --- Test data -------------------------------------------------------------------

INSERT INTO competitions (code, name, country) VALUES ('TEST', 'Test League', 'Testland');
INSERT INTO seasons (start_year) VALUES (2099);
INSERT INTO stadiums (wikidata_id, name) VALUES ('Q999999999', 'Test Stadium');
INSERT INTO teams (name, stadium_id)
SELECT 'Test A', stadium_id FROM stadiums WHERE wikidata_id = 'Q999999999';
INSERT INTO teams (name) VALUES ('Test B');            -- no stadium, like RWD Molenbeek
INSERT INTO model_versions (name, description) VALUES ('test', 'Test model');

-- Match 1 is played (2-1), match 2 not yet
INSERT INTO matches (competition_id, season_id, home_team_id, away_team_id, match_date, home_goals, away_goals)
SELECT c.competition_id, s.season_id, h.team_id, a.team_id, t.match_date, t.home_goals, t.away_goals
FROM (VALUES ('Test A', 'Test B', DATE '2099-08-01', 2,    1),
             ('Test B', 'Test A', DATE '2099-08-08', NULL, NULL)) AS t (home, away, match_date, home_goals, away_goals)
JOIN competitions c ON c.code = 'TEST'
JOIN seasons s      ON s.start_year = 2099
JOIN teams h        ON h.name = t.home
JOIN teams a        ON a.name = t.away;

-- Odds of match 1. Bet365 closing 1X2: 1/1.25 + 1/4 + 1/5 = 0.8 + 0.25 + 0.2 = 1.25,
-- so without the margin 0.64, 0.2 and 0.16. Bet365 pre-match has other odds, to check that only closing is used.
-- The market average misses the draw, so its probabilities must be empty. Bet365 over/under: 2.00 and 2.00, so 0.5 each.
INSERT INTO odds (match_id, market_id, outcome_code, odds_source_id, is_closing, odd)
SELECT m.match_id, mk.market_id, t.outcome_code, os.odds_source_id, t.is_closing, t.odd
FROM (VALUES ('1X2',  'H', 'B365', true,  1.25),
             ('1X2',  'D', 'B365', true,  4.00),
             ('1X2',  'A', 'B365', true,  5.00),
             ('1X2',  'H', 'B365', false, 2.00),
             ('1X2',  'D', 'B365', false, 3.00),
             ('1X2',  'A', 'B365', false, 4.00),
             ('1X2',  'H', 'Avg',  true,  1.30),
             ('1X2',  'A', 'Avg',  true,  5.50),
             ('1X2',  'H', 'Max',  true,  1.40),
             ('1X2',  'D', 'Max',  true,  4.50),
             ('1X2',  'A', 'Max',  true,  6.00),
             ('OU25', 'O', 'B365', true,  2.00),
             ('OU25', 'U', 'B365', true,  2.00)) AS t (market_code, outcome_code, source_code, is_closing, odd)
JOIN matches m       ON m.match_date = DATE '2099-08-01'
JOIN competitions c  ON c.competition_id = m.competition_id AND c.code = 'TEST'
JOIN markets mk      ON mk.code = t.market_code
JOIN odds_sources os ON os.code = t.source_code;

-- The test model predicts 1X2 for match 1 only
INSERT INTO predictions (match_id, market_id, outcome_code, model_version_id, probability)
SELECT m.match_id, mk.market_id, t.outcome_code, v.model_version_id, t.probability
FROM (VALUES ('H', 0.5), ('D', 0.3), ('A', 0.2)) AS t (outcome_code, probability)
JOIN matches m          ON m.match_date = DATE '2099-08-01'
JOIN competitions c     ON c.competition_id = m.competition_id AND c.code = 'TEST'
JOIN markets mk         ON mk.code = '1X2'
JOIN model_versions v   ON v.name = 'test';

-- --- v_matches -------------------------------------------------------------------

DO $$
DECLARE
    v_result text;
BEGIN
    SELECT string_agg(concat_ws(' | ', season, home_team, away_team, coalesce(stadium, '-'),
                                coalesce(home_goals || '-' || away_goals, 'not played')), '; ' ORDER BY match_date)
    INTO v_result
    FROM v_matches
    WHERE competition_code = 'TEST';

    -- Match 2 must be there although Test B has no stadium
    IF v_result IS DISTINCT FROM '2099/00 | Test A | Test B | Test Stadium | 2-1; 2099/00 | Test B | Test A | - | not played' THEN
        RAISE EXCEPTION 'v_matches: got %', v_result;
    END IF;
END;
$$;

-- --- v_market_probabilities ------------------------------------------------------

DO $$
DECLARE
    v_result text;
BEGIN
    SELECT string_agg(concat_ws(' ', source_code, CASE WHEN is_closing THEN 'closing' ELSE 'pre' END, outcome_code,
                                coalesce(round(margin_free_probability, 5)::text, 'NULL')),
                      '; ' ORDER BY source_code, is_closing, outcome_code)
    INTO v_result
    FROM v_market_probabilities mp
    JOIN matches m      ON m.match_id = mp.match_id AND m.match_date = DATE '2099-08-01'
    JOIN competitions c ON c.competition_id = m.competition_id AND c.code = 'TEST'
    JOIN markets mk     ON mk.market_id = mp.market_id AND mk.code = '1X2'
    WHERE source_code IN ('B365', 'Avg');

    -- Avg misses the draw: NULL. B365 pre-match: 0.5 + 0.33333 + 0.25 = 1.08333, so 0.46154, 0.30769 and 0.23077
    IF v_result IS DISTINCT FROM
       'Avg closing A NULL; Avg closing H NULL; '
       'B365 pre A 0.23077; B365 pre D 0.30769; B365 pre H 0.46154; '
       'B365 closing A 0.16000; B365 closing D 0.20000; B365 closing H 0.64000' THEN
        RAISE EXCEPTION 'v_market_probabilities: got %', v_result;
    END IF;
END;
$$;

-- --- v_match_probabilities -------------------------------------------------------

DO $$
DECLARE
    v_result text;
    v_rows   integer;
BEGIN
    SELECT string_agg(concat_ws(' ', to_char(match_date, 'MM-DD'), market_code, outcome_code,
                                coalesce(outcome_occurred::text, 'NULL'),
                                coalesce(model_probability::text, 'NULL'),
                                coalesce(b365_odd::text, 'NULL'), coalesce(b365_probability::text, 'NULL'),
                                coalesce(avg_odd::text, 'NULL'), coalesce(avg_probability::text, 'NULL')),
                      '; ' ORDER BY match_date, market_code, outcome_code),
           count(*)
    INTO v_result, v_rows
    FROM v_match_probabilities
    WHERE competition_code = 'TEST' AND model_version = 'test';

    -- 2 matches x 5 outcomes. Match 1: closing odds only, Avg empty because it misses the draw.
    -- Match 2: no score, no prediction and no odds, but its rows are still there.
    IF v_rows <> 10 OR v_result IS DISTINCT FROM
       '08-01 1X2 A false 0.20000 5.00 0.16000 5.50 NULL; '
       '08-01 1X2 D false 0.30000 4.00 0.20000 NULL NULL; '
       '08-01 1X2 H true 0.50000 1.25 0.64000 1.30 NULL; '
       '08-01 OU25 O true NULL 2.00 0.50000 NULL NULL; '
       '08-01 OU25 U false NULL 2.00 0.50000 NULL NULL; '
       '08-08 1X2 A NULL NULL NULL NULL NULL NULL; '
       '08-08 1X2 D NULL NULL NULL NULL NULL NULL; '
       '08-08 1X2 H NULL NULL NULL NULL NULL NULL; '
       '08-08 OU25 O NULL NULL NULL NULL NULL NULL; '
       '08-08 OU25 U NULL NULL NULL NULL NULL NULL' THEN
        RAISE EXCEPTION 'v_match_probabilities: got % rows: %', v_rows, v_result;
    END IF;
END;
$$;

-- --- mv_track_record and refresh_track_record ------------------------------------

-- Two more played matches and more predictions of the test model:
--   match 1 (2-1, H):  1X2 H 0.5 D 0.3 A 0.2, top pick H happened: right. Brier 0.25 + 0.09 + 0.04 = 0.38
--                      OU25 O 0.6 U 0.4, 3 goals so over, top pick right. Brier 0.16 + 0.16 = 0.32
--   match 3 (0-0, D):  H 0.5 D 0.3 A 0.2, top pick H did not happen: wrong. Brier 0.25 + 0.49 + 0.04 = 0.78
--   match 4 (1-1, D):  H 0.4 D 0.4 A 0.2, tie for the top: wrong, although D happened. Brier 0.16 + 0.36 + 0.04 = 0.56
--   match 2 (not played): H 0.6 D 0.2 A 0.2, not judged
INSERT INTO matches (competition_id, season_id, home_team_id, away_team_id, match_date, home_goals, away_goals)
SELECT c.competition_id, s.season_id, h.team_id, a.team_id, t.match_date, t.home_goals, t.away_goals
FROM (VALUES ('Test A', 'Test B', DATE '2099-08-15', 0, 0),
             ('Test B', 'Test A', DATE '2099-08-22', 1, 1)) AS t (home, away, match_date, home_goals, away_goals)
JOIN competitions c ON c.code = 'TEST'
JOIN seasons s      ON s.start_year = 2099
JOIN teams h        ON h.name = t.home
JOIN teams a        ON a.name = t.away;

INSERT INTO predictions (match_id, market_id, outcome_code, model_version_id, probability)
SELECT m.match_id, mk.market_id, t.outcome_code, v.model_version_id, t.probability
FROM (VALUES (DATE '2099-08-01', 'OU25', 'O', 0.6), (DATE '2099-08-01', 'OU25', 'U', 0.4),
             (DATE '2099-08-15', '1X2',  'H', 0.5), (DATE '2099-08-15', '1X2',  'D', 0.3), (DATE '2099-08-15', '1X2', 'A', 0.2),
             (DATE '2099-08-22', '1X2',  'H', 0.4), (DATE '2099-08-22', '1X2',  'D', 0.4), (DATE '2099-08-22', '1X2', 'A', 0.2),
             (DATE '2099-08-08', '1X2',  'H', 0.6), (DATE '2099-08-08', '1X2',  'D', 0.2), (DATE '2099-08-08', '1X2', 'A', 0.2))
     AS t (match_date, market_code, outcome_code, probability)
JOIN matches m        ON m.match_date = t.match_date
JOIN competitions c   ON c.competition_id = m.competition_id AND c.code = 'TEST'
JOIN markets mk       ON mk.code = t.market_code
JOIN model_versions v ON v.name = 'test';

-- The track record of the test model as text, for example '1X2 3 0.33333 0.19111; OU25 ...'
CREATE FUNCTION pg_temp.test_track_record() RETURNS text
LANGUAGE sql AS $$
    SELECT string_agg(concat_ws(' ', market_code, matches, accuracy, brier_score), '; ' ORDER BY market_code)
    FROM mv_track_record
    WHERE model_version = 'test' AND competition_code = 'TEST' AND season = '2099/00';
$$;

DO $$
BEGIN
    -- Stored, not calculated when read: before a refresh the new predictions are not in it
    IF pg_temp.test_track_record() IS NOT NULL THEN
        RAISE EXCEPTION 'mv_track_record changed without a refresh: %', pg_temp.test_track_record();
    END IF;

    CALL refresh_track_record();

    -- 1X2: 1 of 3 right, Brier (0.38 + 0.78 + 0.56) / 9 = 0.19111. OU25: 1 of 1 right, Brier 0.32 / 2 = 0.16
    IF pg_temp.test_track_record() IS DISTINCT FROM '1X2 3 0.33333 0.19111; OU25 1 1.00000 0.16000' THEN
        RAISE EXCEPTION 'mv_track_record after refresh: got %', pg_temp.test_track_record();
    END IF;
END;
$$;

-- A corrected score: match 3 becomes 1-0. The triggers settle its predictions again at once,
-- but the stored track record only follows after a refresh.
UPDATE matches SET home_goals = 1, away_goals = 0
WHERE match_date = DATE '2099-08-15'
  AND competition_id = (SELECT competition_id FROM competitions WHERE code = 'TEST');

DO $$
BEGIN
    IF pg_temp.test_track_record() IS DISTINCT FROM '1X2 3 0.33333 0.19111; OU25 1 1.00000 0.16000' THEN
        RAISE EXCEPTION 'mv_track_record changed without a refresh: %', pg_temp.test_track_record();
    END IF;

    CALL refresh_track_record();

    -- Match 3 is now right too: 2 of 3, Brier (0.38 + 0.38 + 0.56) / 9 = 0.14667
    IF pg_temp.test_track_record() IS DISTINCT FROM '1X2 3 0.66667 0.14667; OU25 1 1.00000 0.16000' THEN
        RAISE EXCEPTION 'mv_track_record after the corrected score: got %', pg_temp.test_track_record();
    END IF;
END;
$$;

-- --- Read-only views -------------------------------------------------------------

-- Views with a join or an aggregate cannot pass changes on to one table, so they are read-only by themselves
DO $$
DECLARE
    v_updatable text;
BEGIN
    SELECT string_agg(table_name, ', ' ORDER BY table_name) INTO v_updatable
    FROM information_schema.views
    WHERE table_schema = 'public' AND (is_updatable = 'YES' OR is_insertable_into = 'YES');

    IF v_updatable IS DISTINCT FROM 'v_my_followed_matches' THEN
        RAISE EXCEPTION 'only v_my_followed_matches may accept changes, but these do: %', v_updatable;
    END IF;
END;
$$;

-- --- v_my_followed_matches -------------------------------------------------------

-- Anna follows match 1, Ben follows matches 1 and 3. Nobody follows match 2 yet: the refused changes
-- below use it, so that only WITH CHECK OPTION can refuse them, not the primary key
INSERT INTO app_users (email, display_name) VALUES ('anna@test.invalid', 'Anna'), ('ben@test.invalid', 'Ben');
INSERT INTO followed_matches (user_id, match_id)
SELECT u.user_id, m.match_id
FROM (VALUES ('anna@test.invalid', DATE '2099-08-01'),
             ('ben@test.invalid',  DATE '2099-08-01'),
             ('ben@test.invalid',  DATE '2099-08-15')) AS t (email, match_date)
JOIN app_users u    ON u.email = t.email
JOIN matches m      ON m.match_date = t.match_date
JOIN competitions c ON c.competition_id = m.competition_id AND c.code = 'TEST';

-- The followed TEST matches of whoever is in xedge.user_id, as text, for example 'Anna 08-01'
CREATE FUNCTION pg_temp.test_followed() RETURNS text
LANGUAGE sql AS $$
    SELECT string_agg(u.display_name || ' ' || to_char(m.match_date, 'MM-DD'), '; ' ORDER BY m.match_date)
    FROM v_my_followed_matches f
    JOIN app_users u ON u.user_id = f.user_id
    JOIN matches m   ON m.match_id = f.match_id;
$$;

DO $$
DECLARE
    v_anna    integer := (SELECT user_id FROM app_users WHERE email = 'anna@test.invalid');
    v_ben     integer := (SELECT user_id FROM app_users WHERE email = 'ben@test.invalid');
    v_match_2 integer := (SELECT m.match_id FROM matches m JOIN competitions c USING (competition_id)
                          WHERE c.code = 'TEST' AND m.match_date = DATE '2099-08-08');
    v_match_1 integer := (SELECT m.match_id FROM matches m JOIN competitions c USING (competition_id)
                          WHERE c.code = 'TEST' AND m.match_date = DATE '2099-08-01');
    v_refused boolean;
    v_rows    integer;
BEGIN
    -- Nobody logged in: no rows
    IF pg_temp.test_followed() IS NOT NULL THEN
        RAISE EXCEPTION 'without xedge.user_id the view shows %', pg_temp.test_followed();
    END IF;

    -- Anna sees only her own row
    PERFORM set_config('xedge.user_id', v_anna::text, true);
    IF pg_temp.test_followed() IS DISTINCT FROM 'Anna 08-01' THEN
        RAISE EXCEPTION 'Anna sees %', pg_temp.test_followed();
    END IF;

    -- Anna follows match 2 by giving only the match: user_id comes from the default
    INSERT INTO v_my_followed_matches (match_id) VALUES (v_match_2);
    IF pg_temp.test_followed() IS DISTINCT FROM 'Anna 08-01; Anna 08-08' THEN
        RAISE EXCEPTION 'after following match 2 Anna sees %', pg_temp.test_followed();
    END IF;

    -- Anna may not add a row for Ben (WITH CHECK OPTION)
    v_refused := false;
    BEGIN
        INSERT INTO v_my_followed_matches (user_id, match_id) VALUES (v_ben, v_match_2);
    EXCEPTION WHEN with_check_option_violation THEN
        v_refused := true;
    END;
    IF NOT v_refused THEN
        RAISE EXCEPTION 'Anna added a row for Ben through the view';
    END IF;

    -- Anna may not move her row to Ben either
    v_refused := false;
    BEGIN
        UPDATE v_my_followed_matches SET user_id = v_ben WHERE match_id = v_match_2;
    EXCEPTION WHEN with_check_option_violation THEN
        v_refused := true;
    END;
    IF NOT v_refused THEN
        RAISE EXCEPTION 'Anna moved a row to Ben through the view';
    END IF;

    -- Anna stops following match 1: only her row goes, the row of Ben for match 1 stays
    DELETE FROM v_my_followed_matches WHERE match_id = v_match_1;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 OR NOT EXISTS (SELECT 1 FROM followed_matches WHERE user_id = v_ben AND match_id = v_match_1) THEN
        RAISE EXCEPTION 'deleting through the view removed % rows, or removed the row of Ben', v_rows;
    END IF;
    IF pg_temp.test_followed() IS DISTINCT FROM 'Anna 08-08' THEN
        RAISE EXCEPTION 'after the delete Anna sees %', pg_temp.test_followed();
    END IF;

    -- Ben sees only the rows of Ben, not those of Anna
    PERFORM set_config('xedge.user_id', v_ben::text, true);
    IF pg_temp.test_followed() IS DISTINCT FROM 'Ben 08-01; Ben 08-15' THEN
        RAISE EXCEPTION 'Ben sees %', pg_temp.test_followed();
    END IF;

    -- An empty setting, as after a RESET, gives no rows instead of an error
    PERFORM set_config('xedge.user_id', '', true);
    IF pg_temp.test_followed() IS NOT NULL THEN
        RAISE EXCEPTION 'with an empty xedge.user_id the view shows %', pg_temp.test_followed();
    END IF;
END;
$$;

ROLLBACK;
