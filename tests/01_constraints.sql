-- Proves that every constraint in sql/01_schema.sql rejects bad data.
--
-- How it works:
--   1. Everything runs in one transaction that is rolled back at the end.
--   2. Each table first gets valid rows with negative ids, which real data never uses.
--      If a valid row is refused, the file stops and the test fails.
--   3. must_fail() runs a statement that has to be refused, and checks that the
--      expected constraint refused it and not another one.
--   4. At the end, every constraint in the database must have been tested.

BEGIN;

CREATE TEMP TABLE tested (rule text PRIMARY KEY) ON COMMIT DROP;

CREATE PROCEDURE pg_temp.must_fail(expected_rule text, statement text)
LANGUAGE plpgsql AS $$
DECLARE
    broken_constraint text;
    broken_table      text;
    broken_column     text;
BEGIN
    BEGIN
        EXECUTE statement;
    EXCEPTION WHEN integrity_constraint_violation THEN
        GET STACKED DIAGNOSTICS
            broken_constraint = CONSTRAINT_NAME,
            broken_table      = TABLE_NAME,
            broken_column     = COLUMN_NAME;
        -- NOT NULL has no constraint name in PostgreSQL 16, so use table.column
        IF broken_constraint = '' THEN
            broken_constraint := broken_table || '.' || broken_column;
        END IF;
        IF broken_constraint <> expected_rule THEN
            RAISE EXCEPTION 'expected % but % refused: %', expected_rule, broken_constraint, statement;
        END IF;
        INSERT INTO tested VALUES (expected_rule) ON CONFLICT DO NOTHING;
        RETURN;
    END;
    RAISE EXCEPTION '% did not refuse: %', expected_rule, statement;
END;
$$;

-- --- Competitions, seasons, stadiums and teams ------------------------------

INSERT INTO competitions (competition_id, code, name, country) OVERRIDING SYSTEM VALUE
VALUES (-1, 'TEST', 'Test League', 'Testland');

INSERT INTO seasons (season_id, start_year) OVERRIDING SYSTEM VALUE
VALUES (-1, 2099);

INSERT INTO stadiums (stadium_id, wikidata_id, name, latitude, longitude, capacity) OVERRIDING SYSTEM VALUE
VALUES (-1, 'Q999999999991', 'Shared Stadium', 51.015800, 3.734100, 20000),
       (-2, 'Q999999999992', 'Stadium without details', NULL, NULL, NULL);

-- Two teams in one stadium, and a team without a stadium
INSERT INTO teams (team_id, name, stadium_id) OVERRIDING SYSTEM VALUE
VALUES (-1, 'Test Home', -1), (-2, 'Test Away', -1), (-3, 'Test Homeless', NULL);

CALL pg_temp.must_fail('pk_competitions_competition_id',
    $$INSERT INTO competitions (competition_id, code, name, country) OVERRIDING SYSTEM VALUE VALUES (-1, 'TEST2', 'x', 'x')$$);
CALL pg_temp.must_fail('uq_competitions_code',
    $$INSERT INTO competitions (code, name, country) VALUES ('TEST', 'x', 'x')$$);

CALL pg_temp.must_fail('pk_seasons_season_id',
    $$INSERT INTO seasons (season_id, start_year) OVERRIDING SYSTEM VALUE VALUES (-1, 2098)$$);
CALL pg_temp.must_fail('uq_seasons_start_year', $$INSERT INTO seasons (start_year) VALUES (2099)$$);
CALL pg_temp.must_fail('chk_seasons_start_year', $$INSERT INTO seasons (start_year) VALUES (19)$$);

CALL pg_temp.must_fail('pk_stadiums_stadium_id',
    $$INSERT INTO stadiums (stadium_id, wikidata_id, name) OVERRIDING SYSTEM VALUE VALUES (-1, 'Q999999999993', 'x')$$);
CALL pg_temp.must_fail('uq_stadiums_wikidata_id',
    $$INSERT INTO stadiums (wikidata_id, name) VALUES ('Q999999999991', 'x')$$);
CALL pg_temp.must_fail('chk_stadiums_wikidata_id',
    $$INSERT INTO stadiums (wikidata_id, name) VALUES ('Old Trafford', 'x')$$);
CALL pg_temp.must_fail('chk_stadiums_latitude', $$UPDATE stadiums SET latitude = 90.1 WHERE stadium_id = -1$$);
CALL pg_temp.must_fail('chk_stadiums_longitude', $$UPDATE stadiums SET longitude = -180.1 WHERE stadium_id = -1$$);
CALL pg_temp.must_fail('chk_stadiums_coordinates', $$UPDATE stadiums SET longitude = NULL WHERE stadium_id = -1$$);
CALL pg_temp.must_fail('chk_stadiums_capacity', $$UPDATE stadiums SET capacity = 0 WHERE stadium_id = -1$$);

CALL pg_temp.must_fail('pk_teams_team_id',
    $$INSERT INTO teams (team_id, name) OVERRIDING SYSTEM VALUE VALUES (-1, 'x')$$);
CALL pg_temp.must_fail('uq_teams_name', $$INSERT INTO teams (name) VALUES ('Test Home')$$);
CALL pg_temp.must_fail('fk_teams_stadium_id', $$INSERT INTO teams (name, stadium_id) VALUES ('x', -99)$$);
-- A foreign key also works the other way: a parent that is still in use cannot be deleted
CALL pg_temp.must_fail('fk_teams_stadium_id', $$DELETE FROM stadiums WHERE stadium_id = -1$$);

-- --- Matches and statistics --------------------------------------------------

-- The same fixture twice on different dates (play-offs), and a match not played yet
INSERT INTO matches (match_id, competition_id, season_id, home_team_id, away_team_id, match_date, kickoff_time,
                     home_goals, away_goals, ht_home_goals, ht_away_goals) OVERRIDING SYSTEM VALUE
VALUES (-1, -1, -1, -1, -2, '2099-08-01', '19:45', 2, 1, 2, 0),
       (-2, -1, -1, -1, -2, '2100-04-01', '19:45', 0, 0, NULL, NULL),
       (-3, -1, -1, -2, -1, '2100-05-01', NULL, NULL, NULL, NULL, NULL);

-- More shots on target than shots is accepted: stored as delivered
INSERT INTO match_team_stats (match_id, is_home, shots, shots_on_target, corners, fouls, yellow_cards, red_cards, expected_goals)
VALUES (-1, true, 8, 9, 0, 0, 0, 0, 1.25),
       (-1, false, NULL, NULL, NULL, NULL, NULL, NULL, NULL);

CALL pg_temp.must_fail('pk_matches_match_id',
    $$INSERT INTO matches (match_id, competition_id, season_id, home_team_id, away_team_id, match_date)
      OVERRIDING SYSTEM VALUE VALUES (-1, -1, -1, -1, -3, '2099-09-01')$$);
CALL pg_temp.must_fail('uq_matches_home_away_date',
    $$INSERT INTO matches (competition_id, season_id, home_team_id, away_team_id, match_date) VALUES (-1, -1, -1, -2, '2099-08-01')$$);
CALL pg_temp.must_fail('fk_matches_competition_id', $$UPDATE matches SET competition_id = -99 WHERE match_id = -1$$);
CALL pg_temp.must_fail('fk_matches_season_id', $$UPDATE matches SET season_id = -99 WHERE match_id = -1$$);
CALL pg_temp.must_fail('fk_matches_home_team_id', $$UPDATE matches SET home_team_id = -99 WHERE match_id = -1$$);
CALL pg_temp.must_fail('fk_matches_away_team_id', $$UPDATE matches SET away_team_id = -99 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_matches_teams_differ', $$UPDATE matches SET away_team_id = home_team_id WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_matches_home_goals', $$UPDATE matches SET home_goals = -1 WHERE match_id = -2$$);
CALL pg_temp.must_fail('chk_matches_away_goals', $$UPDATE matches SET away_goals = -1 WHERE match_id = -2$$);
CALL pg_temp.must_fail('chk_matches_goals_complete', $$UPDATE matches SET home_goals = 1 WHERE match_id = -3$$);
CALL pg_temp.must_fail('chk_matches_ht_home_goals', $$UPDATE matches SET ht_home_goals = 3 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_matches_ht_home_goals', $$UPDATE matches SET ht_home_goals = -1 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_matches_ht_away_goals', $$UPDATE matches SET ht_away_goals = 2 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_matches_ht_goals_complete', $$UPDATE matches SET ht_home_goals = 0 WHERE match_id = -2$$);

CALL pg_temp.must_fail('pk_match_team_stats_match_is_home',
    $$INSERT INTO match_team_stats (match_id, is_home) VALUES (-1, true)$$);
CALL pg_temp.must_fail('fk_match_team_stats_match_id',
    $$INSERT INTO match_team_stats (match_id, is_home) VALUES (-99, true)$$);
CALL pg_temp.must_fail('chk_match_team_stats_shots', $$UPDATE match_team_stats SET shots = -1 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_match_team_stats_shots_on_target', $$UPDATE match_team_stats SET shots_on_target = -1 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_match_team_stats_corners', $$UPDATE match_team_stats SET corners = -1 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_match_team_stats_fouls', $$UPDATE match_team_stats SET fouls = -1 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_match_team_stats_yellow_cards', $$UPDATE match_team_stats SET yellow_cards = -1 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_match_team_stats_red_cards', $$UPDATE match_team_stats SET red_cards = -1 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_match_team_stats_expected_goals', $$UPDATE match_team_stats SET expected_goals = -0.01 WHERE match_id = -1$$);

-- --- Odds --------------------------------------------------------------------

INSERT INTO odds_sources (odds_source_id, code, name) OVERRIDING SYSTEM VALUE VALUES (-1, 'TEST', 'Test bookmaker');

-- The outcome code X exists in market -1 only
INSERT INTO markets (market_id, code, name) OVERRIDING SYSTEM VALUE
VALUES (-1, 'TEST1', 'Test market 1'), (-2, 'TEST2', 'Test market 2');
INSERT INTO outcomes (market_id, outcome_code, name) VALUES (-1, 'X', 'Test outcome'), (-2, 'Y', 'Test outcome');

-- The lowest odd that is allowed, and the pre-match odd next to the closing odd
INSERT INTO odds (match_id, market_id, outcome_code, odds_source_id, is_closing, odd)
VALUES (-1, -1, 'X', -1, false, 1.01), (-1, -1, 'X', -1, true, 80);

CALL pg_temp.must_fail('pk_odds_sources_odds_source_id',
    $$INSERT INTO odds_sources (odds_source_id, code, name) OVERRIDING SYSTEM VALUE VALUES (-1, 'TEST2', 'x')$$);
CALL pg_temp.must_fail('uq_odds_sources_code', $$INSERT INTO odds_sources (code, name) VALUES ('TEST', 'x')$$);
CALL pg_temp.must_fail('pk_markets_market_id',
    $$INSERT INTO markets (market_id, code, name) OVERRIDING SYSTEM VALUE VALUES (-1, 'TEST3', 'x')$$);
CALL pg_temp.must_fail('uq_markets_code', $$INSERT INTO markets (code, name) VALUES ('TEST1', 'x')$$);
CALL pg_temp.must_fail('pk_outcomes_market_outcome',
    $$INSERT INTO outcomes (market_id, outcome_code, name) VALUES (-1, 'X', 'x')$$);
CALL pg_temp.must_fail('fk_outcomes_market_id',
    $$INSERT INTO outcomes (market_id, outcome_code, name) VALUES (-99, 'X', 'x')$$);

CALL pg_temp.must_fail('pk_odds_match_market_outcome_source_closing',
    $$INSERT INTO odds (match_id, market_id, outcome_code, odds_source_id, is_closing, odd) VALUES (-1, -1, 'X', -1, true, 2)$$);
CALL pg_temp.must_fail('fk_odds_match_id',
    $$INSERT INTO odds (match_id, market_id, outcome_code, odds_source_id, is_closing, odd) VALUES (-99, -1, 'X', -1, true, 2)$$);
-- Outcome X exists, but not in market -2
CALL pg_temp.must_fail('fk_odds_outcome',
    $$INSERT INTO odds (match_id, market_id, outcome_code, odds_source_id, is_closing, odd) VALUES (-1, -2, 'X', -1, true, 2)$$);
CALL pg_temp.must_fail('fk_odds_odds_source_id',
    $$INSERT INTO odds (match_id, market_id, outcome_code, odds_source_id, is_closing, odd) VALUES (-1, -1, 'X', -99, true, 2)$$);
CALL pg_temp.must_fail('chk_odds_odd', $$UPDATE odds SET odd = 1 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_odds_odd', $$UPDATE odds SET odd = 0.42 WHERE match_id = -1$$);

-- --- Data sources, team aliases and ratings ----------------------------------

INSERT INTO data_sources (data_source_id, code, name) OVERRIDING SYSTEM VALUE
VALUES (-1, 'TEST1', 'Test source 1'), (-2, 'TEST2', 'Test source 2');

-- Two sources may use the same alias, and one source may use two aliases for a team
INSERT INTO team_aliases (data_source_id, alias, team_id)
VALUES (-1, 'T. Home', -1), (-1, 'Home FC', -1), (-2, 'T. Home', -1);
INSERT INTO team_ratings (team_id, data_source_id, valid_from, rating)
VALUES (-1, -1, '2099-08-01', 1500), (-1, -1, '2099-08-08', 1512.35);

CALL pg_temp.must_fail('pk_data_sources_data_source_id',
    $$INSERT INTO data_sources (data_source_id, code, name) OVERRIDING SYSTEM VALUE VALUES (-1, 'TEST3', 'x')$$);
CALL pg_temp.must_fail('uq_data_sources_code', $$INSERT INTO data_sources (code, name) VALUES ('TEST1', 'x')$$);
-- Within one source the same alias cannot point to a second team
CALL pg_temp.must_fail('pk_team_aliases_source_alias',
    $$INSERT INTO team_aliases (data_source_id, alias, team_id) VALUES (-1, 'T. Home', -2)$$);
CALL pg_temp.must_fail('fk_team_aliases_data_source_id',
    $$INSERT INTO team_aliases (data_source_id, alias, team_id) VALUES (-99, 'x', -1)$$);
CALL pg_temp.must_fail('fk_team_aliases_team_id',
    $$INSERT INTO team_aliases (data_source_id, alias, team_id) VALUES (-1, 'x', -99)$$);
CALL pg_temp.must_fail('pk_team_ratings_team_source_from',
    $$INSERT INTO team_ratings (team_id, data_source_id, valid_from, rating) VALUES (-1, -1, '2099-08-01', 1600)$$);
CALL pg_temp.must_fail('fk_team_ratings_team_id',
    $$INSERT INTO team_ratings (team_id, data_source_id, valid_from, rating) VALUES (-99, -1, '2099-08-01', 1500)$$);
CALL pg_temp.must_fail('fk_team_ratings_data_source_id',
    $$INSERT INTO team_ratings (team_id, data_source_id, valid_from, rating) VALUES (-1, -99, '2099-08-01', 1500)$$);
CALL pg_temp.must_fail('chk_team_ratings_rating', $$UPDATE team_ratings SET rating = 0 WHERE team_id = -1$$);

-- --- Model versions and predictions ------------------------------------------

INSERT INTO model_versions (model_version_id, name, description) OVERRIDING SYSTEM VALUE
VALUES (-1, 'test', 'Test model');

-- Not settled yet with probability 0, and settled with probability 1
INSERT INTO predictions (match_id, market_id, outcome_code, model_version_id, probability, outcome_occurred, brier_score)
VALUES (-3, -1, 'X', -1, 0, NULL, NULL), (-1, -1, 'X', -1, 1, true, 0);

CALL pg_temp.must_fail('pk_model_versions_model_version_id',
    $$INSERT INTO model_versions (model_version_id, name, description) OVERRIDING SYSTEM VALUE VALUES (-1, 'test2', 'x')$$);
CALL pg_temp.must_fail('uq_model_versions_name', $$INSERT INTO model_versions (name, description) VALUES ('test', 'x')$$);
CALL pg_temp.must_fail('pk_predictions_match_market_outcome_version',
    $$INSERT INTO predictions (match_id, market_id, outcome_code, model_version_id, probability) VALUES (-1, -1, 'X', -1, 0.5)$$);
CALL pg_temp.must_fail('fk_predictions_match_id',
    $$INSERT INTO predictions (match_id, market_id, outcome_code, model_version_id, probability) VALUES (-99, -1, 'X', -1, 0.5)$$);
CALL pg_temp.must_fail('fk_predictions_outcome',
    $$INSERT INTO predictions (match_id, market_id, outcome_code, model_version_id, probability) VALUES (-1, -2, 'X', -1, 0.5)$$);
CALL pg_temp.must_fail('fk_predictions_model_version_id',
    $$INSERT INTO predictions (match_id, market_id, outcome_code, model_version_id, probability) VALUES (-1, -1, 'X', -99, 0.5)$$);
CALL pg_temp.must_fail('chk_predictions_probability', $$UPDATE predictions SET probability = 1.00001 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_predictions_probability', $$UPDATE predictions SET probability = -0.1 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_predictions_brier_score', $$UPDATE predictions SET brier_score = 1.1 WHERE match_id = -1$$);
CALL pg_temp.must_fail('chk_predictions_settled', $$UPDATE predictions SET outcome_occurred = true WHERE match_id = -3$$);

-- --- Users, followed matches and bets ----------------------------------------

INSERT INTO app_users (user_id, email, display_name) OVERRIDING SYSTEM VALUE
VALUES (-1, 'one@example.test', 'User one'), (-2, 'two@example.test', 'User two');
INSERT INTO followed_matches (user_id, match_id) VALUES (-1, -1), (-2, -1);
INSERT INTO bets (bet_id, user_id, match_id, market_id, outcome_code, stake, odd) OVERRIDING SYSTEM VALUE
VALUES (-1, -1, -1, -1, 'X', 5, 1.85), (-2, -2, -1, -1, 'X', 0.01, 1.01);

CALL pg_temp.must_fail('pk_app_users_user_id',
    $$INSERT INTO app_users (user_id, email, display_name) OVERRIDING SYSTEM VALUE VALUES (-1, 'three@example.test', 'x')$$);
CALL pg_temp.must_fail('uq_app_users_email', $$INSERT INTO app_users (email, display_name) VALUES ('one@example.test', 'x')$$);
CALL pg_temp.must_fail('chk_app_users_email', $$INSERT INTO app_users (email, display_name) VALUES ('ONE@example.test', 'x')$$);
CALL pg_temp.must_fail('chk_app_users_email', $$INSERT INTO app_users (email, display_name) VALUES ('no-at-sign', 'x')$$);
CALL pg_temp.must_fail('pk_followed_matches_user_match', $$INSERT INTO followed_matches (user_id, match_id) VALUES (-1, -1)$$);
CALL pg_temp.must_fail('fk_followed_matches_user_id', $$INSERT INTO followed_matches (user_id, match_id) VALUES (-99, -1)$$);
CALL pg_temp.must_fail('fk_followed_matches_match_id', $$INSERT INTO followed_matches (user_id, match_id) VALUES (-1, -99)$$);
CALL pg_temp.must_fail('pk_bets_bet_id',
    $$INSERT INTO bets (bet_id, user_id, match_id, market_id, outcome_code, stake, odd) OVERRIDING SYSTEM VALUE VALUES (-1, -1, -1, -1, 'X', 5, 2)$$);
CALL pg_temp.must_fail('fk_bets_user_id', $$UPDATE bets SET user_id = -99 WHERE bet_id = -1$$);
CALL pg_temp.must_fail('fk_bets_match_id', $$UPDATE bets SET match_id = -99 WHERE bet_id = -1$$);
CALL pg_temp.must_fail('fk_bets_outcome', $$UPDATE bets SET outcome_code = 'Y' WHERE bet_id = -1$$);
CALL pg_temp.must_fail('chk_bets_stake', $$UPDATE bets SET stake = 0 WHERE bet_id = -1$$);
CALL pg_temp.must_fail('chk_bets_odd', $$UPDATE bets SET odd = 1 WHERE bet_id = -1$$);

-- Deleting a user also deletes that user's rows, and nobody else's
DO $$
BEGIN
    DELETE FROM app_users WHERE user_id = -2;
    ASSERT NOT EXISTS (SELECT 1 FROM bets WHERE user_id = -2), 'bets of a deleted user must be gone';
    ASSERT NOT EXISTS (SELECT 1 FROM followed_matches WHERE user_id = -2), 'followed matches of a deleted user must be gone';
    ASSERT EXISTS (SELECT 1 FROM bets WHERE user_id = -1), 'bets of another user must stay';
END;
$$;

-- --- Every NOT NULL column ----------------------------------------------------

-- Each table has at least one row now, so setting any required column to NULL must fail.
-- Identity columns are skipped: PostgreSQL never lets a user change them.
DO $$
DECLARE
    col record;
BEGIN
    FOR col IN
        SELECT c.relname AS table_name, a.attname AS column_name
        FROM pg_attribute a
        JOIN pg_class c ON c.oid = a.attrelid
        WHERE c.relnamespace = 'public'::regnamespace
          AND c.relkind = 'r'
          AND a.attnum > 0
          AND a.attnotnull
          AND a.attidentity = ''
        ORDER BY c.relname, a.attnum
    LOOP
        CALL pg_temp.must_fail(
            col.table_name || '.' || col.column_name,
            format('UPDATE %I SET %I = NULL', col.table_name, col.column_name));
    END LOOP;
END;
$$;

-- --- Nothing forgotten ---------------------------------------------------------

DO $$
DECLARE
    forgotten text;
BEGIN
    SELECT string_agg(conname, ', ' ORDER BY conname) INTO forgotten
    FROM pg_constraint
    WHERE connamespace = 'public'::regnamespace
      AND conname NOT IN (SELECT rule FROM tested);
    IF forgotten IS NOT NULL THEN
        RAISE EXCEPTION 'constraints without a test: %', forgotten;
    END IF;

    -- Only these columns may be empty. Any other column that accepts NULL is a mistake.
    SELECT string_agg(table_name || '.' || column_name, ', ') INTO forgotten
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND is_nullable = 'YES'
      AND table_name || '.' || column_name NOT IN (
          'stadiums.latitude', 'stadiums.longitude', 'stadiums.capacity',
          'teams.stadium_id',
          'matches.kickoff_time', 'matches.home_goals', 'matches.away_goals',
          'matches.ht_home_goals', 'matches.ht_away_goals',
          'match_team_stats.shots', 'match_team_stats.shots_on_target', 'match_team_stats.corners',
          'match_team_stats.fouls', 'match_team_stats.yellow_cards', 'match_team_stats.red_cards',
          'match_team_stats.expected_goals',
          'predictions.outcome_occurred', 'predictions.brier_score');
    IF forgotten IS NOT NULL THEN
        RAISE EXCEPTION 'columns that should be NOT NULL: %', forgotten;
    END IF;

    SELECT string_agg(relname, ', ' ORDER BY relname) INTO forgotten
    FROM pg_class
    WHERE relnamespace = 'public'::regnamespace
      AND relkind = 'r'
      AND obj_description(oid, 'pg_class') IS NULL;
    IF forgotten IS NOT NULL THEN
        RAISE EXCEPTION 'tables without a comment: %', forgotten;
    END IF;
END;
$$;

SELECT count(*) FILTER (WHERE rule NOT LIKE '%.%') AS constraints_tested,
       count(*) FILTER (WHERE rule LIKE '%.%')     AS not_null_columns_tested
FROM tested;

ROLLBACK;
