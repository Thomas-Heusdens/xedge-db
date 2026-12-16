-- Import: moves the football-data.co.uk lines from staging to the real tables.

CREATE FUNCTION parse_odd(p_value text) RETURNS numeric
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
    v_odd odds.odd%TYPE;
BEGIN
    -- Only digits, with or without decimals. This stops values like '#'
    IF p_value ~ '^[0-9]+(\.[0-9]+)?$' THEN
        v_odd := p_value;
        -- The same rule as chk_odds_odd on the table odds
        IF v_odd > 1 THEN
            RETURN v_odd;
        END IF;
    END IF;
    RETURN NULL;
END;
$$;

COMMENT ON FUNCTION parse_odd(text) IS 'Turns the text of an odd into a number. Gives NULL when the text is not a valid odd, so the import can skip it';

-- Moves one file (one league in one season) from staging to the real tables.
-- It does not COMMIT: the caller decides. When one step fails, everything is undone.
-- Existing rows are left alone, so calling it again changes nothing.
CREATE PROCEDURE import_season(p_start_year integer, p_league_code text)
LANGUAGE plpgsql AS $$
DECLARE
    v_season_id      seasons.season_id%TYPE;
    v_competition_id competitions.competition_id%TYPE;
    v_data_source_id data_sources.data_source_id%TYPE;
    v_lines          integer;
    v_wrong_lines    integer;
    v_matches        integer;
BEGIN
    -- 1. Look up the ids, and check that the lines belong to this season and league

    SELECT season_id INTO v_season_id FROM seasons WHERE start_year = p_start_year;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'season % is not in table seasons', p_start_year;
    END IF;

    SELECT competition_id INTO v_competition_id FROM competitions WHERE code = p_league_code;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'league % is not in table competitions', p_league_code;
    END IF;

    SELECT data_source_id INTO STRICT v_data_source_id FROM data_sources WHERE code = 'football-data';

    -- A season runs over two years, so a date must end in one of them
    SELECT count(*),
           count(*) FILTER (WHERE "Div" IS DISTINCT FROM p_league_code
                               OR right("Date", 4) NOT IN (p_start_year::text, (p_start_year + 1)::text))
    INTO v_lines, v_wrong_lines
    FROM staging.football_data
    WHERE start_year = p_start_year AND league_code = p_league_code;

    IF v_lines = 0 THEN
        RAISE EXCEPTION 'no lines in staging for % %', p_start_year, p_league_code;
    END IF;
    IF v_wrong_lines > 0 THEN
        RAISE EXCEPTION '% line(s) in % % belong to another league or season', v_wrong_lines, p_start_year, p_league_code;
    END IF;

    -- 2. Teams. A name that is already an alias belongs to a team we know

    INSERT INTO teams (name)
    SELECT n.name
    FROM (SELECT "HomeTeam" AS name FROM staging.football_data
          WHERE start_year = p_start_year AND league_code = p_league_code
          UNION      -- UNION removes duplicates, UNION ALL would not
          SELECT "AwayTeam" FROM staging.football_data
          WHERE start_year = p_start_year AND league_code = p_league_code) AS n
    WHERE NOT EXISTS (SELECT 1 FROM team_aliases a
                      WHERE a.data_source_id = v_data_source_id AND a.alias = n.name)
    ON CONFLICT (name) DO NOTHING;

    INSERT INTO team_aliases (data_source_id, alias, team_id)
    SELECT v_data_source_id, t.name, t.team_id
    FROM teams t
    WHERE t.name IN (SELECT "HomeTeam" FROM staging.football_data
                     WHERE start_year = p_start_year AND league_code = p_league_code
                     UNION
                     SELECT "AwayTeam" FROM staging.football_data
                     WHERE start_year = p_start_year AND league_code = p_league_code)
    ON CONFLICT (data_source_id, alias) DO NOTHING;

    -- 3. Matches. A value that is not a date, time or number gives an error here

    INSERT INTO matches (competition_id, season_id, home_team_id, away_team_id, match_date, kickoff_time,
                         home_goals, away_goals, ht_home_goals, ht_away_goals)
    SELECT v_competition_id, v_season_id, home.team_id, away.team_id,
           to_date(f."Date", 'DD/MM/YYYY'), f."Time"::time,
           f."FTHG"::smallint, f."FTAG"::smallint, f."HTHG"::smallint, f."HTAG"::smallint
    FROM staging.football_data f
    JOIN team_aliases home ON home.data_source_id = v_data_source_id AND home.alias = f."HomeTeam"
    JOIN team_aliases away ON away.data_source_id = v_data_source_id AND away.alias = f."AwayTeam"
    WHERE f.start_year = p_start_year AND f.league_code = p_league_code
    ORDER BY f.line_number
    ON CONFLICT (home_team_id, away_team_id, match_date) DO NOTHING;

    -- Every line must now be a match. A line that is in the file twice would be noticed here
    SELECT count(*) INTO v_matches
    FROM matches
    WHERE season_id = v_season_id AND competition_id = v_competition_id;

    IF v_matches <> v_lines THEN
        RAISE EXCEPTION '% %: % lines in staging but % matches', p_start_year, p_league_code, v_lines, v_matches;
    END IF;

    -- 4. Statistics. In the file both teams are on one line, here every team gets its own row.
    --    LATERAL means: make these two rows again for every line, with the values of that line

    INSERT INTO match_team_stats (match_id, is_home, shots, shots_on_target, corners, fouls, yellow_cards, red_cards)
    SELECT m.match_id, s.is_home, s.shots::smallint, s.shots_on_target::smallint, s.corners::smallint,
           s.fouls::smallint, s.yellow_cards::smallint, s.red_cards::smallint
    FROM staging.football_data f
    JOIN team_aliases home ON home.data_source_id = v_data_source_id AND home.alias = f."HomeTeam"
    JOIN team_aliases away ON away.data_source_id = v_data_source_id AND away.alias = f."AwayTeam"
    JOIN matches m ON m.home_team_id = home.team_id
                  AND m.away_team_id = away.team_id
                  AND m.match_date = to_date(f."Date", 'DD/MM/YYYY')
    CROSS JOIN LATERAL (VALUES
        (true,  f."HS", f."HST", f."HC", f."HF", f."HY", f."HR"),
        (false, f."AS", f."AST", f."AC", f."AF", f."AY", f."AR")
    ) AS s (is_home, shots, shots_on_target, corners, fouls, yellow_cards, red_cards)
    WHERE f.start_year = p_start_year AND f.league_code = p_league_code
    ON CONFLICT (match_id, is_home) DO NOTHING;
END;
$$;

COMMENT ON PROCEDURE import_season(integer, text) IS 'Moves one league season from staging.football_data to the real tables. Everything or nothing, and safe to call twice';
