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

-- --- calculate_elo ---------------------------------------------------------------

-- The seasons are older than the real ones, so 1990 is the first season with and without real data
INSERT INTO competitions (code, name, country) VALUES ('TEST', 'Test League', 'Testland');
INSERT INTO seasons (start_year) VALUES (1990), (1991), (1992), (1993);
INSERT INTO teams (name) VALUES ('Test A'), ('Test B'), ('Test C');

-- The matches are not added in date order, to prove that the procedure sorts them
INSERT INTO matches (competition_id, season_id, home_team_id, away_team_id, match_date, home_goals, away_goals)
SELECT c.competition_id, s.season_id, h.team_id, a.team_id, m.match_date, m.home_goals, m.away_goals
FROM (VALUES
    (1991, 'Test A', 'Test C', DATE '1991-08-01', 0,    3),       -- C is promoted
    (1990, 'Test B', 'Test A', DATE '1990-08-08', 1,    1),
    (1990, 'Test A', 'Test B', DATE '1990-08-01', 2,    1),
    (1993, 'Test B', 'Test A', DATE '1993-08-01', NULL, NULL)     -- both come back, not played yet
) AS m (start_year, home, away, match_date, home_goals, away_goals)
JOIN competitions c ON c.code = 'TEST'
JOIN seasons s ON s.start_year = m.start_year
JOIN teams h ON h.name = m.home
JOIN teams a ON a.name = m.away;

-- Called twice: the second call must give exactly the same ratings
CALL calculate_elo();
CREATE TEMP TABLE first_ratings ON COMMIT DROP AS SELECT * FROM team_ratings;
CALL calculate_elo();

DO $$
DECLARE
    v_found text;
BEGIN
    -- The expected ratings were calculated outside the database
    SELECT string_agg(concat_ws(' ', t.name, r.valid_from, r.rating), '; ' ORDER BY t.name, r.valid_from) INTO v_found
    FROM team_ratings r
    JOIN teams t ON t.team_id = r.team_id
    JOIN data_sources d ON d.data_source_id = r.data_source_id
    WHERE d.code = 'elo' AND t.name IN ('Test A', 'Test B', 'Test C');
    IF v_found IS DISTINCT FROM 'Test A 1990-08-01 1500.00; Test A 1990-08-02 1508.85; '
                             || 'Test A 1990-08-09 1509.49; Test A 1991-08-02 1495.43; '
                             || 'Test A 1993-08-01 1400.00; '
                             || 'Test B 1990-08-01 1500.00; Test B 1990-08-02 1491.15; '
                             || 'Test B 1990-08-09 1490.51; Test B 1993-08-01 1400.00; '
                             || 'Test C 1991-08-01 1400.00; Test C 1991-08-02 1414.06' THEN
        RAISE EXCEPTION 'wrong ratings: %', v_found;
    END IF;

    IF EXISTS (SELECT * FROM team_ratings EXCEPT SELECT * FROM first_ratings)
       OR (SELECT count(*) FROM team_ratings) <> (SELECT count(*) FROM first_ratings) THEN
        RAISE EXCEPTION 'the second call gave other ratings';
    END IF;
END;
$$;

ROLLBACK;
