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

-- From wide to long: in the file every odd has its own column, here every odd is a row.
-- Empty values are left out. The column odd is NULL when the value is not a valid odd.
CREATE VIEW staging.v_football_data_odds AS
SELECT f.start_year, f.league_code, f.line_number,
       o.column_name, o.odds_source_code, o.market_code, o.outcome_code, o.is_closing, o.value,
       parse_odd(o.value) AS odd
FROM staging.football_data f
CROSS JOIN LATERAL (VALUES
    ('B365H',     'B365', '1X2',  'H', false, f."B365H"),
    ('B365D',     'B365', '1X2',  'D', false, f."B365D"),
    ('B365A',     'B365', '1X2',  'A', false, f."B365A"),
    ('B365>2.5',  'B365', 'OU25', 'O', false, f."B365>2.5"),
    ('B365<2.5',  'B365', 'OU25', 'U', false, f."B365<2.5"),
    ('B365CH',    'B365', '1X2',  'H', true,  f."B365CH"),
    ('B365CD',    'B365', '1X2',  'D', true,  f."B365CD"),
    ('B365CA',    'B365', '1X2',  'A', true,  f."B365CA"),
    ('B365C>2.5', 'B365', 'OU25', 'O', true,  f."B365C>2.5"),
    ('B365C<2.5', 'B365', 'OU25', 'U', true,  f."B365C<2.5"),
    ('BFEH',      'BFE',  '1X2',  'H', false, f."BFEH"),
    ('BFED',      'BFE',  '1X2',  'D', false, f."BFED"),
    ('BFEA',      'BFE',  '1X2',  'A', false, f."BFEA"),
    ('BFE>2.5',   'BFE',  'OU25', 'O', false, f."BFE>2.5"),
    ('BFE<2.5',   'BFE',  'OU25', 'U', false, f."BFE<2.5"),
    ('BFECH',     'BFE',  '1X2',  'H', true,  f."BFECH"),
    ('BFECD',     'BFE',  '1X2',  'D', true,  f."BFECD"),
    ('BFECA',     'BFE',  '1X2',  'A', true,  f."BFECA"),
    ('BFEC>2.5',  'BFE',  'OU25', 'O', true,  f."BFEC>2.5"),
    ('BFEC<2.5',  'BFE',  'OU25', 'U', true,  f."BFEC<2.5"),
    ('AvgH',      'Avg',  '1X2',  'H', false, f."AvgH"),
    ('AvgD',      'Avg',  '1X2',  'D', false, f."AvgD"),
    ('AvgA',      'Avg',  '1X2',  'A', false, f."AvgA"),
    ('Avg>2.5',   'Avg',  'OU25', 'O', false, f."Avg>2.5"),
    ('Avg<2.5',   'Avg',  'OU25', 'U', false, f."Avg<2.5"),
    ('AvgCH',     'Avg',  '1X2',  'H', true,  f."AvgCH"),
    ('AvgCD',     'Avg',  '1X2',  'D', true,  f."AvgCD"),
    ('AvgCA',     'Avg',  '1X2',  'A', true,  f."AvgCA"),
    ('AvgC>2.5',  'Avg',  'OU25', 'O', true,  f."AvgC>2.5"),
    ('AvgC<2.5',  'Avg',  'OU25', 'U', true,  f."AvgC<2.5"),
    ('MaxH',      'Max',  '1X2',  'H', false, f."MaxH"),
    ('MaxD',      'Max',  '1X2',  'D', false, f."MaxD"),
    ('MaxA',      'Max',  '1X2',  'A', false, f."MaxA"),
    ('Max>2.5',   'Max',  'OU25', 'O', false, f."Max>2.5"),
    ('Max<2.5',   'Max',  'OU25', 'U', false, f."Max<2.5"),
    ('MaxCH',     'Max',  '1X2',  'H', true,  f."MaxCH"),
    ('MaxCD',     'Max',  '1X2',  'D', true,  f."MaxCD"),
    ('MaxCA',     'Max',  '1X2',  'A', true,  f."MaxCA"),
    ('MaxC>2.5',  'Max',  'OU25', 'O', true,  f."MaxC>2.5"),
    ('MaxC<2.5',  'Max',  'OU25', 'U', true,  f."MaxC<2.5")
) AS o (column_name, odds_source_code, market_code, outcome_code, is_closing, value)
WHERE o.value IS NOT NULL;

COMMENT ON VIEW staging.v_football_data_odds IS 'The odds of football_data as one row per odd, with the meaning of the CSV column written out';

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
    v_valid_odds     integer;
    v_odds           integer;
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

    -- 5. Odds. The valid ones go to odds, the invalid ones to rejected_values

    INSERT INTO odds (match_id, market_id, outcome_code, odds_source_id, is_closing, odd)
    SELECT m.match_id, mk.market_id, o.outcome_code, os.odds_source_id, o.is_closing, o.odd
    FROM staging.v_football_data_odds o
    JOIN staging.football_data f ON f.start_year = o.start_year
                                AND f.league_code = o.league_code
                                AND f.line_number = o.line_number
    JOIN team_aliases home ON home.data_source_id = v_data_source_id AND home.alias = f."HomeTeam"
    JOIN team_aliases away ON away.data_source_id = v_data_source_id AND away.alias = f."AwayTeam"
    JOIN matches m ON m.home_team_id = home.team_id
                  AND m.away_team_id = away.team_id
                  AND m.match_date = to_date(f."Date", 'DD/MM/YYYY')
    JOIN markets mk ON mk.code = o.market_code
    JOIN odds_sources os ON os.code = o.odds_source_code
    WHERE o.start_year = p_start_year AND o.league_code = p_league_code
      AND o.odd IS NOT NULL
    ON CONFLICT (match_id, market_id, outcome_code, odds_source_id, is_closing) DO NOTHING;

    INSERT INTO staging.rejected_values (start_year, league_code, line_number, column_name, value)
    SELECT start_year, league_code, line_number, column_name, value
    FROM staging.v_football_data_odds
    WHERE start_year = p_start_year AND league_code = p_league_code
      AND odd IS NULL
    ON CONFLICT (start_year, league_code, line_number, column_name) DO NOTHING;

    -- Every valid odd must now be in the table, so none can get lost in the joins
    SELECT count(*) INTO v_valid_odds
    FROM staging.v_football_data_odds
    WHERE start_year = p_start_year AND league_code = p_league_code
      AND odd IS NOT NULL;

    SELECT count(*) INTO v_odds
    FROM odds o
    JOIN matches m ON m.match_id = o.match_id
    WHERE m.season_id = v_season_id AND m.competition_id = v_competition_id;

    IF v_odds <> v_valid_odds THEN
        RAISE EXCEPTION '% %: % valid odds in staging but % in odds', p_start_year, p_league_code, v_valid_odds, v_odds;
    END IF;
END;
$$;

COMMENT ON PROCEDURE import_season(integer, text) IS 'Moves one league season from staging.football_data to the real tables. Everything or nothing, and safe to call twice';
