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

-- --- import_season ---------------------------------------------------------------

INSERT INTO competitions (code, name, country) VALUES ('TEST', 'Test League', 'Testland');
INSERT INTO seasons (start_year) VALUES (2098), (2099);

-- football-data calls this team 'Test Short', we already know it under another name
INSERT INTO teams (name) VALUES ('Test Full Name');
INSERT INTO team_aliases (data_source_id, alias, team_id)
SELECT d.data_source_id, 'Test Short', t.team_id
FROM data_sources d, teams t
WHERE d.code = 'football-data' AND t.name = 'Test Full Name';

-- The same fixture twice on different dates (play-offs), and a match without half-time score
INSERT INTO staging.football_data
    (start_year, league_code, line_number, "Div", "Date", "Time", "HomeTeam", "AwayTeam", "FTHG", "FTAG", "HTHG", "HTAG")
VALUES (2099, 'TEST', 2, 'TEST', '09/08/2099', '19:45', 'Test A',     'Test B',     '2', '1', '1',  '0'),
       (2099, 'TEST', 3, 'TEST', '01/05/2100', '19:45', 'Test A',     'Test B',     '0', '0', '0',  '0'),
       (2099, 'TEST', 4, 'TEST', '16/08/2099', '14:00', 'Test Short', 'Test A',     '5', '0', NULL, NULL);

-- Only the first match has statistics. All values differ, so a swapped column is noticed
UPDATE staging.football_data
SET "HS" = '15', "AS" = '12', "HST" = '7', "AST" = '5', "HC" = '11', "AC" = '2',
    "HF" = '9',  "AF" = '10', "HY" = '3',  "AY" = '4',  "HR" = '0',  "AR" = '1'
WHERE start_year = 2099 AND line_number = 2;

-- must_stop() calls the procedure and expects an error with the given text. The block with
-- EXCEPTION undoes everything the procedure did, just like a ROLLBACK of one file.
CREATE PROCEDURE pg_temp.must_stop(p_start_year integer, p_league_code text, p_expected_error text)
LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        CALL import_season(p_start_year, p_league_code);
    EXCEPTION WHEN OTHERS THEN
        IF position(p_expected_error IN SQLERRM) = 0 THEN
            RAISE EXCEPTION 'expected an error with "%" but got "%"', p_expected_error, SQLERRM;
        END IF;
        RETURN;
    END;
    RAISE EXCEPTION 'import_season(%, %) did not stop', p_start_year, p_league_code;
END;
$$;

-- The normal case, called twice: the second call must not add or change anything
CALL import_season(2099, 'TEST');
CREATE TEMP TABLE first_result ON COMMIT DROP AS SELECT * FROM matches;
CREATE TEMP TABLE first_stats ON COMMIT DROP AS SELECT * FROM match_team_stats;
CALL import_season(2099, 'TEST');

DO $$
DECLARE
    v_found text;
BEGIN
    SELECT string_agg(concat_ws(' ', m.match_date, m.kickoff_time, h.name, '-', a.name, m.home_goals, m.away_goals,
                                'ht', m.ht_home_goals, m.ht_away_goals), '; ' ORDER BY m.match_date) INTO v_found
    FROM matches m
    JOIN teams h ON h.team_id = m.home_team_id
    JOIN teams a ON a.team_id = m.away_team_id
    JOIN competitions c ON c.competition_id = m.competition_id
    WHERE c.code = 'TEST';
    IF v_found IS DISTINCT FROM '2099-08-09 19:45:00 Test A - Test B 2 1 ht 1 0; '
                             || '2099-08-16 14:00:00 Test Full Name - Test A 5 0 ht; '
                             || '2100-05-01 19:45:00 Test A - Test B 0 0 ht 0 0' THEN
        RAISE EXCEPTION 'wrong matches: %', v_found;
    END IF;

    -- 'Test Short' must use the team we already had, not create a new one
    IF EXISTS (SELECT 1 FROM teams WHERE name = 'Test Short') THEN
        RAISE EXCEPTION 'a team was created for a name that is already an alias';
    END IF;

    IF EXISTS (SELECT * FROM matches EXCEPT SELECT * FROM first_result)
       OR (SELECT count(*) FROM matches) <> (SELECT count(*) FROM first_result) THEN
        RAISE EXCEPTION 'the second call changed matches';
    END IF;

    -- Two rows per match, also when the source gives no statistics
    SELECT string_agg(concat_ws(' ', CASE WHEN s.is_home THEN 'home' ELSE 'away' END, s.shots, s.shots_on_target,
                                s.corners, s.fouls, s.yellow_cards, s.red_cards), '; '
                      ORDER BY m.match_date, s.is_home DESC) INTO v_found
    FROM match_team_stats s
    JOIN matches m ON m.match_id = s.match_id
    JOIN competitions c ON c.competition_id = m.competition_id
    WHERE c.code = 'TEST';
    IF v_found IS DISTINCT FROM 'home 15 7 11 9 3 0; away 12 5 2 10 4 1; home; away; home; away' THEN
        RAISE EXCEPTION 'wrong statistics: %', v_found;
    END IF;

    IF EXISTS (SELECT * FROM match_team_stats EXCEPT SELECT * FROM first_stats)
       OR (SELECT count(*) FROM match_team_stats) <> (SELECT count(*) FROM first_stats) THEN
        RAISE EXCEPTION 'the second call changed match_team_stats';
    END IF;
END;
$$;

-- Files that must be refused
CALL pg_temp.must_stop(1900, 'TEST', 'season 1900 is not in table seasons');
CALL pg_temp.must_stop(2099, 'NOPE', 'league NOPE is not in table competitions');
CALL pg_temp.must_stop(2098, 'TEST', 'no lines in staging');

INSERT INTO staging.football_data
    (start_year, league_code, line_number, "Div", "Date", "Time", "HomeTeam", "AwayTeam", "FTHG", "FTAG")
VALUES (2098, 'TEST', 2, 'TEST', '09/08/2098', '19:45', 'Test New', 'Test B', '2', '1'),
       (2098, 'TEST', 3, 'TEST', '16/08/2098', '19:45', 'Test B', 'Test New', '1', 'x');
CALL pg_temp.must_stop(2098, 'TEST', 'invalid input syntax for type smallint: "x"');

-- Line 2 was good, but nothing of the file may stay behind, also not the new team
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM teams WHERE name = 'Test New')
       OR EXISTS (SELECT 1 FROM matches m JOIN seasons s ON s.season_id = m.season_id WHERE s.start_year = 2098) THEN
        RAISE EXCEPTION 'a failed file left rows behind';
    END IF;
END;
$$;

UPDATE staging.football_data SET "FTAG" = '1', "Div" = 'E0' WHERE start_year = 2098 AND line_number = 3;
CALL pg_temp.must_stop(2098, 'TEST', '1 line(s) in 2098 TEST belong to another league or season');

UPDATE staging.football_data SET "Div" = 'TEST', "Date" = '16/08/98' WHERE start_year = 2098 AND line_number = 3;
CALL pg_temp.must_stop(2098, 'TEST', '1 line(s) in 2098 TEST belong to another league or season');

-- The same match twice in one file
UPDATE staging.football_data SET "Date" = '09/08/2098', "HomeTeam" = 'Test New', "AwayTeam" = 'Test B'
WHERE start_year = 2098 AND line_number = 3;
CALL pg_temp.must_stop(2098, 'TEST', '2 lines in staging but 1 matches');

ROLLBACK;
