-- xEdge database: export of the structure (DDL), without data.
-- Made by scripts/export_ddl.sh. Do not edit by hand: change the numbered files in sql/ and run the script again.
--
-- Run it as a superuser in an empty database, with the psql in the container: pg_dump writes a \restrict line
-- that an older psql does not know.
--   docker compose exec -T db psql -X -v ON_ERROR_STOP=1 -U postgres -d <empty database> < sql/ddl_export.sql
--
-- Not in this file: the rows of the lookup tables (sql/02_lookup_data.sql) and the list of clubs
-- (sql/06_wikidata_clubs.sql). To load data, build the database with scripts/reset_db.sh instead.

-- ============================================================================================================
-- Part 1: roles (copied from sql/15_roles.sql)
-- ============================================================================================================

-- Roles: who may work with the database.
-- A group role is a set of rights and cannot log in. A login role is one program that connects, and gets
-- the rights of its group by being a member of it. A new program only needs one GRANT of its group.
--
-- Roles belong to the whole server, not to one database: reset_db.sh drops the database but the roles
-- stay. So a role is only created when it does not exist yet, and running this file again changes nothing.
-- The rights themselves are given in 16_privileges.sql.
--
-- No passwords here: they would end up in Git. Inside the container a connection is trusted without one.
-- A program that connects from outside needs a password set by hand: ALTER ROLE ... PASSWORD.

DO $$
BEGIN
    -- Group roles
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'xedge_admin') THEN
        CREATE ROLE xedge_admin NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'xedge_importer') THEN
        CREATE ROLE xedge_importer NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'xedge_model') THEN
        CREATE ROLE xedge_model NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'xedge_webapp') THEN
        CREATE ROLE xedge_webapp NOLOGIN;
    END IF;

    -- Login roles: one per program
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'xedge_import_job') THEN
        CREATE ROLE xedge_import_job LOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'xedge_model_job') THEN
        CREATE ROLE xedge_model_job LOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'xedge_webapp_app') THEN
        CREATE ROLE xedge_webapp_app LOGIN;
    END IF;
END;
$$;

-- Each program gets the rights of its group. xedge_admin has no members: it only owns the objects, and
-- nobody logs in as the owner. The superuser postgres builds the database and can act as it.
-- Running this again only gives a notice that the role is already a member.
GRANT xedge_importer TO xedge_import_job;
GRANT xedge_model    TO xedge_model_job;
GRANT xedge_webapp   TO xedge_webapp_app;

COMMENT ON ROLE xedge_admin      IS 'xEdge group role: owns every table, view, function and procedure. Cannot log in';
COMMENT ON ROLE xedge_importer   IS 'xEdge group role: loads the CSV files into staging and moves them to matches, statistics, odds and stadiums';
COMMENT ON ROLE xedge_model      IS 'xEdge group role: reads the data and writes predictions and Elo ratings';
COMMENT ON ROLE xedge_webapp     IS 'xEdge group role: reads the views and changes only the followed matches of its own user';
COMMENT ON ROLE xedge_import_job IS 'xEdge login role of the import scripts, member of xedge_importer';
COMMENT ON ROLE xedge_model_job  IS 'xEdge login role of the model calculations, member of xedge_model';
COMMENT ON ROLE xedge_webapp_app IS 'xEdge login role of the web app, member of xedge_webapp';

-- Limits for the web app: it is the only program that strangers can reach, so a mistake or an attack in it must not
-- stop the other programs. They stand on the login role, because a role does not inherit settings from its group.
-- The values are explained and tested in docs/security.md.
--
-- Two hard limits: only a superuser can change them.
-- 50 of the 100 connections of the server, so the importer and the model can always connect.
ALTER ROLE xedge_webapp_app CONNECTION LIMIT 50;
-- Disk space for one big sort. No page of the web app needs any.
ALTER ROLE xedge_webapp_app SET temp_file_limit = '50MB';
-- Three time limits against mistakes. The web app can change these itself, so they do not stop an attacker.
ALTER ROLE xedge_webapp_app SET statement_timeout = '5s';                       -- a query that never ends
ALTER ROLE xedge_webapp_app SET lock_timeout = '1s';                            -- waiting for a lock of somebody else
ALTER ROLE xedge_webapp_app SET idle_in_transaction_session_timeout = '5s';     -- a transaction that was never closed

-- ============================================================================================================
-- Part 2: structure (pg_dump --schema-only)
-- ============================================================================================================

--
-- PostgreSQL database dump
--

\restrict xedgeddlexport

-- Dumped from database version 16.16 (Debian 16.16-1.pgdg13+1)
-- Dumped by pg_dump version 16.16 (Debian 16.16-1.pgdg13+1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: staging; Type: SCHEMA; Schema: -; Owner: xedge_admin
--

CREATE SCHEMA staging;


ALTER SCHEMA staging OWNER TO xedge_admin;

--
-- Name: SCHEMA staging; Type: COMMENT; Schema: -; Owner: xedge_admin
--

COMMENT ON SCHEMA staging IS 'Raw source data, kept apart from the real tables in schema public';


--
-- Name: calculate_elo(); Type: PROCEDURE; Schema: public; Owner: xedge_admin
--

CREATE PROCEDURE public.calculate_elo()
    LANGUAGE plpgsql
    AS $$
DECLARE
    c_k            CONSTANT numeric := 20;      -- how fast a rating changes
    c_start_first  CONSTANT numeric := 1500;    -- start rating in the first season
    c_start_later  CONSTANT numeric := 1400;    -- start rating of a team that joins later
    v_data_source_id data_sources.data_source_id%TYPE;
    v_first_year     seasons.start_year%TYPE;
    v_match          record;
    v_home_rating    team_ratings.rating%TYPE;
    v_away_rating    team_ratings.rating%TYPE;
    v_change         team_ratings.rating%TYPE;
BEGIN
    SELECT data_source_id INTO STRICT v_data_source_id FROM data_sources WHERE code = 'elo';

    DELETE FROM team_ratings WHERE data_source_id = v_data_source_id;

    -- 1. Start ratings. A team gets one in every season in which it plays but did not play the
    --    season before: in the first season, after a promotion, and when it comes back

    SELECT min(s.start_year) INTO v_first_year
    FROM matches m
    JOIN seasons s ON s.season_id = m.season_id;

    WITH team_seasons AS (
        SELECT t.team_id, s.start_year, min(m.match_date) AS first_match
        FROM matches m
        JOIN seasons s ON s.season_id = m.season_id
        CROSS JOIN LATERAL (VALUES (m.home_team_id), (m.away_team_id)) AS t (team_id)
        GROUP BY t.team_id, s.start_year
    )
    INSERT INTO team_ratings (team_id, data_source_id, valid_from, rating)
    SELECT ts.team_id, v_data_source_id, ts.first_match,
           CASE WHEN ts.start_year = v_first_year THEN c_start_first ELSE c_start_later END
    FROM team_seasons ts
    WHERE NOT EXISTS (SELECT 1 FROM team_seasons previous
                      WHERE previous.team_id = ts.team_id
                        AND previous.start_year = ts.start_year - 1);

    -- 2. All played matches, from old to new, because every match needs the ratings before it

    FOR v_match IN
        SELECT match_date, home_team_id, away_team_id,
               CASE WHEN home_goals > away_goals THEN 1
                    WHEN home_goals = away_goals THEN 0.5
                    ELSE 0 END AS home_score
        FROM matches
        WHERE home_goals IS NOT NULL
        ORDER BY match_date, match_id
    LOOP
        -- The rating that counts on the day of the match is the last one that has started
        SELECT rating INTO STRICT v_home_rating
        FROM team_ratings
        WHERE team_id = v_match.home_team_id AND data_source_id = v_data_source_id
          AND valid_from <= v_match.match_date
        ORDER BY valid_from DESC
        LIMIT 1;

        SELECT rating INTO STRICT v_away_rating
        FROM team_ratings
        WHERE team_id = v_match.away_team_id AND data_source_id = v_data_source_id
          AND valid_from <= v_match.match_date
        ORDER BY valid_from DESC
        LIMIT 1;

        -- v_change has the type of the column rating, so it is rounded to 2 decimals here
        v_change := c_k * (v_match.home_score - elo_expected_score(v_home_rating, v_away_rating));

        -- What one team wins, the other one loses. The new ratings count from the day after, so
        -- a match never uses its own result
        INSERT INTO team_ratings (team_id, data_source_id, valid_from, rating)
        VALUES (v_match.home_team_id, v_data_source_id, v_match.match_date + 1, v_home_rating + v_change),
               (v_match.away_team_id, v_data_source_id, v_match.match_date + 1, v_away_rating - v_change);
    END LOOP;
END;
$$;


ALTER PROCEDURE public.calculate_elo() OWNER TO xedge_admin;

--
-- Name: PROCEDURE calculate_elo(); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON PROCEDURE public.calculate_elo() IS 'Calculates the Elo ratings of all teams again from all played matches and stores them in team_ratings. Call it after loading matches';


--
-- Name: compute_baseline_v0(); Type: PROCEDURE; Schema: public; Owner: xedge_admin
--

CREATE PROCEDURE public.compute_baseline_v0()
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_model_version_id model_versions.model_version_id%TYPE;
BEGIN
    SELECT model_version_id INTO STRICT v_model_version_id FROM model_versions WHERE name = 'v0';

    DELETE FROM predictions WHERE model_version_id = v_model_version_id;

    -- 1. Count per league and season how many matches were played, and how often each outcome happened
    WITH season_counts AS (
        SELECT m.competition_id, s.start_year, o.market_id, o.outcome_code,
               count(*) AS played,
               count(*) FILTER (WHERE did_outcome_occur(mk.code, o.outcome_code, m.home_goals, m.away_goals)) AS occurred
        FROM matches m
        JOIN seasons s ON s.season_id = m.season_id
        CROSS JOIN outcomes o
        JOIN markets mk ON mk.market_id = o.market_id
        WHERE m.home_goals IS NOT NULL
        GROUP BY m.competition_id, s.start_year, o.market_id, o.outcome_code
    ),
    -- 2. Add up the earlier seasons for every season. The first season has none, so it gets no row
    frequencies AS (
        SELECT s.season_id, c.competition_id, c.market_id, c.outcome_code,
               sum(c.occurred) / sum(c.played) AS probability
        FROM seasons s
        JOIN season_counts c ON c.start_year < s.start_year     -- never the season itself: no look-ahead
        GROUP BY s.season_id, c.competition_id, c.market_id, c.outcome_code
    )
    -- 3. Every match gets the frequencies of its league and season. The trigger settles the rows
    INSERT INTO predictions (match_id, market_id, outcome_code, model_version_id, probability)
    SELECT m.match_id, f.market_id, f.outcome_code, v_model_version_id, f.probability
    FROM matches m
    JOIN frequencies f ON f.season_id = m.season_id AND f.competition_id = m.competition_id;
END;
$$;


ALTER PROCEDURE public.compute_baseline_v0() OWNER TO xedge_admin;

--
-- Name: PROCEDURE compute_baseline_v0(); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON PROCEDURE public.compute_baseline_v0() IS 'Calculates the predictions of model v0 again from the results of earlier seasons. Call it after loading matches';


--
-- Name: did_outcome_occur(text, text, integer, integer); Type: FUNCTION; Schema: public; Owner: xedge_admin
--

CREATE FUNCTION public.did_outcome_occur(p_market_code text, p_outcome_code text, p_home_goals integer, p_away_goals integer) RETURNS boolean
    LANGUAGE plpgsql IMMUTABLE
    AS $$
BEGIN
    -- Without goals the comparisons give NULL: not known yet
    CASE p_market_code || ' ' || p_outcome_code
        WHEN '1X2 H'  THEN RETURN p_home_goals > p_away_goals;
        WHEN '1X2 D'  THEN RETURN p_home_goals = p_away_goals;
        WHEN '1X2 A'  THEN RETURN p_home_goals < p_away_goals;
        WHEN 'OU25 O' THEN RETURN p_home_goals + p_away_goals > 2.5;
        WHEN 'OU25 U' THEN RETURN p_home_goals + p_away_goals < 2.5;
        -- A new market needs its own rule here. Without this error its predictions would never be settled
        ELSE RAISE EXCEPTION 'no rule for outcome % of market %', p_outcome_code, p_market_code;
    END CASE;
END;
$$;


ALTER FUNCTION public.did_outcome_occur(p_market_code text, p_outcome_code text, p_home_goals integer, p_away_goals integer) OWNER TO xedge_admin;

--
-- Name: FUNCTION did_outcome_occur(p_market_code text, p_outcome_code text, p_home_goals integer, p_away_goals integer); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON FUNCTION public.did_outcome_occur(p_market_code text, p_outcome_code text, p_home_goals integer, p_away_goals integer) IS 'Did this outcome happen with this final score? NULL when the match is not played yet';


--
-- Name: elo_expected_score(numeric, numeric); Type: FUNCTION; Schema: public; Owner: xedge_admin
--

CREATE FUNCTION public.elo_expected_score(p_home_rating numeric, p_away_rating numeric) RETURNS numeric
    LANGUAGE plpgsql IMMUTABLE
    AS $$
DECLARE
    -- Home teams score 0.557 on average in our matches. That equals 40 points
    c_home_advantage CONSTANT numeric := 40;
BEGIN
    -- With a lead of 400 points, a team scores 10 times as much as its opponent
    RETURN 1 / (1 + 10 ^ ((p_away_rating - p_home_rating - c_home_advantage) / 400));
END;
$$;


ALTER FUNCTION public.elo_expected_score(p_home_rating numeric, p_away_rating numeric) OWNER TO xedge_admin;

--
-- Name: FUNCTION elo_expected_score(p_home_rating numeric, p_away_rating numeric); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON FUNCTION public.elo_expected_score(p_home_rating numeric, p_away_rating numeric) IS 'Score that the home team gets on average: win = 1, draw = 0.5, loss = 0. The away team gets the rest. Includes the home advantage';


--
-- Name: implied_probability(numeric); Type: FUNCTION; Schema: public; Owner: xedge_admin
--

CREATE FUNCTION public.implied_probability(p_odd numeric) RETURNS numeric
    LANGUAGE plpgsql IMMUTABLE
    AS $$
BEGIN
    -- The table odds already refuses such a value, so here it is a mistake of the caller
    IF p_odd <= 1 THEN
        RAISE EXCEPTION 'an odd must be higher than 1, not %', p_odd;
    END IF;
    RETURN 1 / p_odd;
END;
$$;


ALTER FUNCTION public.implied_probability(p_odd numeric) OWNER TO xedge_admin;

--
-- Name: FUNCTION implied_probability(p_odd numeric); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON FUNCTION public.implied_probability(p_odd numeric) IS 'Probability according to the source of the odd: 1 divided by the odd. The margin of the source is still included';


--
-- Name: import_season(integer, text); Type: PROCEDURE; Schema: public; Owner: xedge_admin
--

CREATE PROCEDURE public.import_season(IN p_start_year integer, IN p_league_code text)
    LANGUAGE plpgsql
    AS $$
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


ALTER PROCEDURE public.import_season(IN p_start_year integer, IN p_league_code text) OWNER TO xedge_admin;

--
-- Name: PROCEDURE import_season(IN p_start_year integer, IN p_league_code text); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON PROCEDURE public.import_season(IN p_start_year integer, IN p_league_code text) IS 'Moves one league season from staging.football_data to the real tables. Everything or nothing, and safe to call twice';


--
-- Name: import_stadiums(); Type: PROCEDURE; Schema: public; Owner: xedge_admin
--

CREATE PROCEDURE public.import_stadiums()
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_data_source_id data_sources.data_source_id%TYPE;
    v_unknown_teams  integer;
BEGIN
    SELECT data_source_id INTO STRICT v_data_source_id FROM data_sources WHERE code = 'wikidata';

    IF NOT EXISTS (SELECT 1 FROM staging.wikidata_stadiums) THEN
        RAISE EXCEPTION 'no lines in staging.wikidata_stadiums';
    END IF;

    -- The teams come from football-data, so that import has to be done first
    SELECT count(*) INTO v_unknown_teams
    FROM staging.wikidata_clubs c
    WHERE NOT EXISTS (SELECT 1 FROM teams t WHERE t.name = c.team_name);

    IF v_unknown_teams > 0 THEN
        RAISE EXCEPTION '% club(s) in staging.wikidata_clubs are not in table teams', v_unknown_teams;
    END IF;

    -- 1. The Q-ID of every club, also when Wikidata has no stadium for it

    INSERT INTO team_aliases (data_source_id, alias, team_id)
    SELECT v_data_source_id, c.wikidata_id, t.team_id
    FROM staging.wikidata_clubs c
    JOIN teams t ON t.name = c.team_name
    ON CONFLICT (data_source_id, alias) DO NOTHING;

    -- 2. The stadiums. DISTINCT, because two clubs can share one

    INSERT INTO stadiums (wikidata_id, name, latitude, longitude, capacity)
    SELECT DISTINCT wikidata_id, name, latitude, longitude, capacity
    FROM staging.v_club_stadiums
    ON CONFLICT (wikidata_id) DO NOTHING;

    -- 3. Link the teams. The stadiums must exist first, because of the foreign key

    UPDATE teams t
    SET stadium_id = s.stadium_id
    FROM staging.v_club_stadiums c
    JOIN stadiums s ON s.wikidata_id = c.wikidata_id
    WHERE t.name = c.team_name
      AND t.stadium_id IS NULL;
END;
$$;


ALTER PROCEDURE public.import_stadiums() OWNER TO xedge_admin;

--
-- Name: PROCEDURE import_stadiums(); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON PROCEDURE public.import_stadiums() IS 'Moves the stadiums of our clubs from staging to stadiums, and links teams and team_aliases to Wikidata. Safe to call twice';


--
-- Name: parse_odd(text); Type: FUNCTION; Schema: public; Owner: xedge_admin
--

CREATE FUNCTION public.parse_odd(p_value text) RETURNS numeric
    LANGUAGE plpgsql IMMUTABLE
    AS $_$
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
$_$;


ALTER FUNCTION public.parse_odd(p_value text) OWNER TO xedge_admin;

--
-- Name: FUNCTION parse_odd(p_value text); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON FUNCTION public.parse_odd(p_value text) IS 'Turns the text of an odd into a number. Gives NULL when the text is not a valid odd, so the import can skip it';


--
-- Name: refresh_track_record(); Type: PROCEDURE; Schema: public; Owner: xedge_admin
--

CREATE PROCEDURE public.refresh_track_record()
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
    REFRESH MATERIALIZED VIEW CONCURRENTLY mv_track_record;
END;
$$;


ALTER PROCEDURE public.refresh_track_record() OWNER TO xedge_admin;

--
-- Name: PROCEDURE refresh_track_record(); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON PROCEDURE public.refresh_track_record() IS 'Refreshes mv_track_record without blocking its readers. Run it after new predictions or corrected scores';


--
-- Name: remove_margin(numeric, numeric[], integer); Type: FUNCTION; Schema: public; Owner: xedge_admin
--

CREATE FUNCTION public.remove_margin(p_odd numeric, p_market_odds numeric[], p_outcome_count integer) RETURNS numeric
    LANGUAGE plpgsql IMMUTABLE
    AS $$
DECLARE
    v_market_odd numeric;
    v_total      numeric := 0;
BEGIN
    -- With a missing odd the total is too low, and every probability would be too high
    IF cardinality(p_market_odds) IS DISTINCT FROM p_outcome_count THEN
        RETURN NULL;
    END IF;

    -- An odd that is NULL makes the total NULL, and then the result is NULL too
    FOREACH v_market_odd IN ARRAY p_market_odds LOOP
        v_total := v_total + implied_probability(v_market_odd);
    END LOOP;

    RETURN implied_probability(p_odd) / v_total;
END;
$$;


ALTER FUNCTION public.remove_margin(p_odd numeric, p_market_odds numeric[], p_outcome_count integer) OWNER TO xedge_admin;

--
-- Name: FUNCTION remove_margin(p_odd numeric, p_market_odds numeric[], p_outcome_count integer); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON FUNCTION public.remove_margin(p_odd numeric, p_market_odds numeric[], p_outcome_count integer) IS 'Probability of one outcome without the margin of the source. Gives NULL when the market does not have an odd for every outcome';


--
-- Name: settle_match_predictions(); Type: FUNCTION; Schema: public; Owner: xedge_admin
--

CREATE FUNCTION public.settle_match_predictions() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public', 'pg_temp'
    AS $$
BEGIN
    UPDATE predictions SET probability = probability WHERE match_id = NEW.match_id;
    RETURN NULL;     -- an AFTER trigger cannot change the row any more, so this value is ignored
END;
$$;


ALTER FUNCTION public.settle_match_predictions() OWNER TO xedge_admin;

--
-- Name: FUNCTION settle_match_predictions(); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON FUNCTION public.settle_match_predictions() IS 'Trigger function: settles all predictions of a match again';


--
-- Name: settle_prediction(); Type: FUNCTION; Schema: public; Owner: xedge_admin
--

CREATE FUNCTION public.settle_prediction() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    -- A match or outcome that does not exist gives no row and so NULL. The foreign key then refuses it
    SELECT did_outcome_occur(mk.code, o.outcome_code, m.home_goals, m.away_goals)
    INTO NEW.outcome_occurred
    FROM matches m
    CROSS JOIN outcomes o
    JOIN markets mk ON mk.market_id = o.market_id
    WHERE m.match_id = NEW.match_id
      AND o.market_id = NEW.market_id AND o.outcome_code = NEW.outcome_code;

    -- As a number, true is 1 and false is 0. NULL stays NULL
    NEW.brier_score := (NEW.probability - NEW.outcome_occurred::integer) ^ 2;
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.settle_prediction() OWNER TO xedge_admin;

--
-- Name: FUNCTION settle_prediction(); Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON FUNCTION public.settle_prediction() IS 'Trigger function: fills in outcome_occurred and brier_score of a prediction from the score of its match';


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: app_users; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.app_users (
    user_id integer NOT NULL,
    email text NOT NULL,
    display_name text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT chk_app_users_email CHECK (((email = lower(email)) AND (email ~~ '%_@_%'::text)))
);


ALTER TABLE public.app_users OWNER TO xedge_admin;

--
-- Name: TABLE app_users; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.app_users IS 'Accounts of the web app. Holds no passwords';


--
-- Name: COLUMN app_users.email; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.app_users.email IS 'Always in lower case, so one address cannot register twice with different capitals';


--
-- Name: app_users_user_id_seq; Type: SEQUENCE; Schema: public; Owner: xedge_admin
--

ALTER TABLE public.app_users ALTER COLUMN user_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.app_users_user_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: competitions; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.competitions (
    competition_id smallint NOT NULL,
    code text NOT NULL,
    name text NOT NULL,
    country text NOT NULL
);


ALTER TABLE public.competitions OWNER TO xedge_admin;

--
-- Name: TABLE competitions; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.competitions IS 'Football leagues, one row per league';


--
-- Name: COLUMN competitions.code; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.competitions.code IS 'League code used by football-data.co.uk, e.g. E0 or B1';


--
-- Name: competitions_competition_id_seq; Type: SEQUENCE; Schema: public; Owner: xedge_admin
--

ALTER TABLE public.competitions ALTER COLUMN competition_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.competitions_competition_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: data_sources; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.data_sources (
    data_source_id smallint NOT NULL,
    code text NOT NULL,
    name text NOT NULL
);


ALTER TABLE public.data_sources OWNER TO xedge_admin;

--
-- Name: TABLE data_sources; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.data_sources IS 'Where team names and ratings come from. Separate from odds_sources, so an odd can never point to a source without odds';


--
-- Name: data_sources_data_source_id_seq; Type: SEQUENCE; Schema: public; Owner: xedge_admin
--

ALTER TABLE public.data_sources ALTER COLUMN data_source_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.data_sources_data_source_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: followed_matches; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.followed_matches (
    user_id integer NOT NULL,
    match_id integer NOT NULL,
    followed_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.followed_matches OWNER TO xedge_admin;

--
-- Name: TABLE followed_matches; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.followed_matches IS 'Which user follows which match. Deleted together with the user';


--
-- Name: markets; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.markets (
    market_id smallint NOT NULL,
    code text NOT NULL,
    name text NOT NULL
);


ALTER TABLE public.markets OWNER TO xedge_admin;

--
-- Name: TABLE markets; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.markets IS 'What an odd or a prediction is about, e.g. the full-time result (1X2) or over/under 2.5 goals';


--
-- Name: markets_market_id_seq; Type: SEQUENCE; Schema: public; Owner: xedge_admin
--

ALTER TABLE public.markets ALTER COLUMN market_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.markets_market_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: match_team_stats; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.match_team_stats (
    match_id integer NOT NULL,
    is_home boolean NOT NULL,
    shots smallint,
    shots_on_target smallint,
    corners smallint,
    fouls smallint,
    yellow_cards smallint,
    red_cards smallint,
    expected_goals numeric(4,2),
    CONSTRAINT chk_match_team_stats_corners CHECK ((corners >= 0)),
    CONSTRAINT chk_match_team_stats_expected_goals CHECK ((expected_goals >= (0)::numeric)),
    CONSTRAINT chk_match_team_stats_fouls CHECK ((fouls >= 0)),
    CONSTRAINT chk_match_team_stats_red_cards CHECK ((red_cards >= 0)),
    CONSTRAINT chk_match_team_stats_shots CHECK ((shots >= 0)),
    CONSTRAINT chk_match_team_stats_shots_on_target CHECK ((shots_on_target >= 0)),
    CONSTRAINT chk_match_team_stats_yellow_cards CHECK ((yellow_cards >= 0))
);


ALTER TABLE public.match_team_stats OWNER TO xedge_admin;

--
-- Name: TABLE match_team_stats; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.match_team_stats IS 'Statistics, one row per team per match. Empty values were not delivered by the source';


--
-- Name: COLUMN match_team_stats.is_home; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.match_team_stats.is_home IS 'True for the home team, false for the away team. The team itself follows from matches';


--
-- Name: COLUMN match_team_stats.shots_on_target; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.match_team_stats.shots_on_target IS 'Stored as delivered: in one source row it is higher than shots';


--
-- Name: COLUMN match_team_stats.expected_goals; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.match_team_stats.expected_goals IS 'xG. Empty where no source provides it';


--
-- Name: matches; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.matches (
    match_id integer NOT NULL,
    competition_id smallint NOT NULL,
    season_id smallint NOT NULL,
    home_team_id integer NOT NULL,
    away_team_id integer NOT NULL,
    match_date date NOT NULL,
    kickoff_time time without time zone,
    home_goals smallint,
    away_goals smallint,
    ht_home_goals smallint,
    ht_away_goals smallint,
    CONSTRAINT chk_matches_away_goals CHECK ((away_goals >= 0)),
    CONSTRAINT chk_matches_goals_complete CHECK (((home_goals IS NULL) = (away_goals IS NULL))),
    CONSTRAINT chk_matches_home_goals CHECK ((home_goals >= 0)),
    CONSTRAINT chk_matches_ht_away_goals CHECK (((ht_away_goals >= 0) AND (ht_away_goals <= away_goals))),
    CONSTRAINT chk_matches_ht_goals_complete CHECK (((ht_home_goals IS NULL) = (ht_away_goals IS NULL))),
    CONSTRAINT chk_matches_ht_home_goals CHECK (((ht_home_goals >= 0) AND (ht_home_goals <= home_goals))),
    CONSTRAINT chk_matches_teams_differ CHECK ((home_team_id <> away_team_id))
);


ALTER TABLE public.matches OWNER TO xedge_admin;

--
-- Name: TABLE matches; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.matches IS 'One row per match. The result (home win, draw, away win) follows from the goals and is not stored';


--
-- Name: COLUMN matches.match_date; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.matches.match_date IS 'Part of the unique key: in the Belgian play-offs the same fixture can occur twice in a season';


--
-- Name: COLUMN matches.kickoff_time; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.matches.kickoff_time IS 'Kick-off in UK time, for every league, as delivered by the source';


--
-- Name: COLUMN matches.home_goals; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.matches.home_goals IS 'Full-time goals. Empty until the match is played';


--
-- Name: COLUMN matches.away_goals; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.matches.away_goals IS 'Full-time goals. Empty until the match is played';


--
-- Name: COLUMN matches.ht_home_goals; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.matches.ht_home_goals IS 'Half-time goals. Empty when the source does not give them';


--
-- Name: COLUMN matches.ht_away_goals; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.matches.ht_away_goals IS 'Half-time goals. Empty when the source does not give them';


--
-- Name: matches_match_id_seq; Type: SEQUENCE; Schema: public; Owner: xedge_admin
--

ALTER TABLE public.matches ALTER COLUMN match_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.matches_match_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: model_versions; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.model_versions (
    model_version_id smallint NOT NULL,
    name text NOT NULL,
    description text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL
);


ALTER TABLE public.model_versions OWNER TO xedge_admin;

--
-- Name: TABLE model_versions; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.model_versions IS 'Versions of the prediction model, so old predictions stay comparable with new ones';


--
-- Name: model_versions_model_version_id_seq; Type: SEQUENCE; Schema: public; Owner: xedge_admin
--

ALTER TABLE public.model_versions ALTER COLUMN model_version_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.model_versions_model_version_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: predictions; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.predictions (
    match_id integer NOT NULL,
    market_id smallint NOT NULL,
    outcome_code text NOT NULL,
    model_version_id smallint NOT NULL,
    probability numeric(6,5) NOT NULL,
    outcome_occurred boolean,
    brier_score numeric(11,10),
    CONSTRAINT chk_predictions_brier_score CHECK (((brier_score >= (0)::numeric) AND (brier_score <= (1)::numeric))),
    CONSTRAINT chk_predictions_probability CHECK (((probability >= (0)::numeric) AND (probability <= (1)::numeric))),
    CONSTRAINT chk_predictions_settled CHECK (((outcome_occurred IS NULL) = (brier_score IS NULL)))
);


ALTER TABLE public.predictions OWNER TO xedge_admin;

--
-- Name: TABLE predictions; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.predictions IS 'Calculated probability per match, outcome and model version';


--
-- Name: COLUMN predictions.outcome_occurred; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.predictions.outcome_occurred IS 'Did this outcome happen? Empty until the match is played. Can be derived from the goals, stored on purpose for fast track records';


--
-- Name: COLUMN predictions.brier_score; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.predictions.brier_score IS 'Squared error: (probability - 1)^2 if the outcome happened, probability^2 if not. Lower is better. Stored on purpose, like outcome_occurred';


--
-- Name: seasons; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.seasons (
    season_id smallint NOT NULL,
    start_year smallint NOT NULL,
    CONSTRAINT chk_seasons_start_year CHECK (((start_year >= 1990) AND (start_year <= 2100)))
);


ALTER TABLE public.seasons OWNER TO xedge_admin;

--
-- Name: TABLE seasons; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.seasons IS 'Football seasons, one row per season';


--
-- Name: COLUMN seasons.start_year; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.seasons.start_year IS 'Year in which the season starts: 2019 means 2019/20';


--
-- Name: mv_track_record; Type: MATERIALIZED VIEW; Schema: public; Owner: xedge_admin
--

CREATE MATERIALIZED VIEW public.mv_track_record AS
 WITH top_probabilities AS (
         SELECT predictions.model_version_id,
            predictions.match_id,
            predictions.market_id,
            max(predictions.probability) AS top_probability
           FROM public.predictions
          GROUP BY predictions.model_version_id, predictions.match_id, predictions.market_id
        ), per_match AS (
         SELECT p.model_version_id,
            p.match_id,
            p.market_id,
            count(*) FILTER (WHERE (p.probability = t.top_probability)) AS top_count,
            bool_or((p.outcome_occurred AND (p.probability = t.top_probability))) AS top_occurred,
            sum(p.brier_score) AS brier_sum,
            count(*) AS outcome_rows
           FROM (public.predictions p
             JOIN top_probabilities t ON (((t.model_version_id = p.model_version_id) AND (t.match_id = p.match_id) AND (t.market_id = p.market_id))))
          WHERE (p.outcome_occurred IS NOT NULL)
          GROUP BY p.model_version_id, p.match_id, p.market_id
        )
 SELECT mv.name AS model_version,
    c.code AS competition_code,
    s.start_year AS season_start_year,
    ((s.start_year || '/'::text) || lpad((((s.start_year + 1) % 100))::text, 2, '0'::text)) AS season,
    mk.code AS market_code,
    count(*) AS matches,
    round(avg((((pm.top_count = 1) AND pm.top_occurred))::integer), 5) AS accuracy,
    round((sum(pm.brier_sum) / sum(pm.outcome_rows)), 5) AS brier_score,
    now() AS refreshed_at
   FROM (((((per_match pm
     JOIN public.model_versions mv ON ((mv.model_version_id = pm.model_version_id)))
     JOIN public.matches m ON ((m.match_id = pm.match_id)))
     JOIN public.competitions c ON ((c.competition_id = m.competition_id)))
     JOIN public.seasons s ON ((s.season_id = m.season_id)))
     JOIN public.markets mk ON ((mk.market_id = pm.market_id)))
  GROUP BY mv.name, c.code, s.start_year, mk.code
  WITH NO DATA;


ALTER MATERIALIZED VIEW public.mv_track_record OWNER TO xedge_admin;

--
-- Name: MATERIALIZED VIEW mv_track_record; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON MATERIALIZED VIEW public.mv_track_record IS 'Stored track record per model version, league, season and market. Only changes when refresh_track_record() runs';


--
-- Name: COLUMN mv_track_record.matches; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.mv_track_record.matches IS 'Number of played matches with a prediction of this model in this market';


--
-- Name: COLUMN mv_track_record.accuracy; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.mv_track_record.accuracy IS 'Share of matches in which the outcome with the highest probability happened. A tie for the highest probability counts as wrong';


--
-- Name: COLUMN mv_track_record.brier_score; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.mv_track_record.brier_score IS 'Average Brier score per outcome row. 0 is perfect, lower is better';


--
-- Name: COLUMN mv_track_record.refreshed_at; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.mv_track_record.refreshed_at IS 'When the stored result was calculated: everything that changed later is not in it yet';


--
-- Name: odds; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.odds (
    match_id integer NOT NULL,
    market_id smallint NOT NULL,
    outcome_code text NOT NULL,
    odds_source_id smallint NOT NULL,
    is_closing boolean NOT NULL,
    odd numeric(6,2) NOT NULL,
    CONSTRAINT chk_odds_odd CHECK ((odd > (1)::numeric))
);


ALTER TABLE public.odds OWNER TO xedge_admin;

--
-- Name: TABLE odds; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.odds IS 'One row per odd. The primary key blocks duplicate odds';


--
-- Name: COLUMN odds.is_closing; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.odds.is_closing IS 'True for the last odd before kick-off, false for the earlier pre-match odd';


--
-- Name: COLUMN odds.odd; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.odds.odd IS 'Decimal odd, always higher than 1. 1 divided by the odd is the probability according to the source, with its margin still included';


--
-- Name: odds_sources; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.odds_sources (
    odds_source_id smallint NOT NULL,
    code text NOT NULL,
    name text NOT NULL
);


ALTER TABLE public.odds_sources OWNER TO xedge_admin;

--
-- Name: TABLE odds_sources; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.odds_sources IS 'Where an odd comes from: a bookmaker, an exchange, or the market average or maximum';


--
-- Name: COLUMN odds_sources.code; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.odds_sources.code IS 'Column prefix used by football-data.co.uk, e.g. B365 or Avg';


--
-- Name: odds_sources_odds_source_id_seq; Type: SEQUENCE; Schema: public; Owner: xedge_admin
--

ALTER TABLE public.odds_sources ALTER COLUMN odds_source_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.odds_sources_odds_source_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: outcomes; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.outcomes (
    market_id smallint NOT NULL,
    outcome_code text NOT NULL,
    name text NOT NULL
);


ALTER TABLE public.outcomes OWNER TO xedge_admin;

--
-- Name: TABLE outcomes; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.outcomes IS 'Possible outcomes per market. A code only has a meaning together with its market';


--
-- Name: COLUMN outcomes.outcome_code; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.outcomes.outcome_code IS 'Short code within the market, e.g. H, D and A for 1X2';


--
-- Name: seasons_season_id_seq; Type: SEQUENCE; Schema: public; Owner: xedge_admin
--

ALTER TABLE public.seasons ALTER COLUMN season_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.seasons_season_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: stadiums; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.stadiums (
    stadium_id integer NOT NULL,
    wikidata_id text NOT NULL,
    name text NOT NULL,
    latitude numeric(8,6),
    longitude numeric(9,6),
    capacity integer,
    CONSTRAINT chk_stadiums_capacity CHECK ((capacity > 0)),
    CONSTRAINT chk_stadiums_coordinates CHECK (((latitude IS NULL) = (longitude IS NULL))),
    CONSTRAINT chk_stadiums_latitude CHECK (((latitude >= ('-90'::integer)::numeric) AND (latitude <= (90)::numeric))),
    CONSTRAINT chk_stadiums_longitude CHECK (((longitude >= ('-180'::integer)::numeric) AND (longitude <= (180)::numeric))),
    CONSTRAINT chk_stadiums_wikidata_id CHECK ((wikidata_id ~ '^Q[1-9][0-9]*$'::text))
);


ALTER TABLE public.stadiums OWNER TO xedge_admin;

--
-- Name: TABLE stadiums; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.stadiums IS 'Stadiums from Wikidata. Separate from teams because two teams can share one stadium';


--
-- Name: COLUMN stadiums.wikidata_id; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.stadiums.wikidata_id IS 'Wikidata Q-ID of the stadium, e.g. Q123';


--
-- Name: COLUMN stadiums.latitude; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.stadiums.latitude IS 'Degrees north. Filled together with longitude, or both empty';


--
-- Name: COLUMN stadiums.longitude; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.stadiums.longitude IS 'Degrees east. Filled together with latitude, or both empty';


--
-- Name: stadiums_stadium_id_seq; Type: SEQUENCE; Schema: public; Owner: xedge_admin
--

ALTER TABLE public.stadiums ALTER COLUMN stadium_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.stadiums_stadium_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: team_aliases; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.team_aliases (
    data_source_id smallint NOT NULL,
    alias text NOT NULL,
    team_id integer NOT NULL
);


ALTER TABLE public.team_aliases OWNER TO xedge_admin;

--
-- Name: TABLE team_aliases; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.team_aliases IS 'How each source names a team. Within one source an alias points to exactly one team';


--
-- Name: COLUMN team_aliases.alias; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.team_aliases.alias IS 'Team name or identifier in that source. For Wikidata this is the Q-ID of the club';


--
-- Name: team_ratings; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.team_ratings (
    team_id integer NOT NULL,
    data_source_id smallint NOT NULL,
    valid_from date NOT NULL,
    rating numeric(6,2) NOT NULL,
    CONSTRAINT chk_team_ratings_rating CHECK ((rating > (0)::numeric))
);


ALTER TABLE public.team_ratings OWNER TO xedge_admin;

--
-- Name: TABLE team_ratings; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.team_ratings IS 'Strength of a team over time (Elo). A rating ends when the next one starts, so ratings cannot overlap';


--
-- Name: COLUMN team_ratings.valid_from; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.team_ratings.valid_from IS 'First day on which this rating counts';


--
-- Name: teams; Type: TABLE; Schema: public; Owner: xedge_admin
--

CREATE TABLE public.teams (
    team_id integer NOT NULL,
    name text NOT NULL,
    stadium_id integer
);


ALTER TABLE public.teams OWNER TO xedge_admin;

--
-- Name: TABLE teams; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TABLE public.teams IS 'Football clubs. Spellings used by other sources are in team_aliases';


--
-- Name: COLUMN teams.stadium_id; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.teams.stadium_id IS 'Home stadium. Empty when Wikidata has no usable stadium for the club';


--
-- Name: teams_team_id_seq; Type: SEQUENCE; Schema: public; Owner: xedge_admin
--

ALTER TABLE public.teams ALTER COLUMN team_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.teams_team_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: v_market_probabilities; Type: VIEW; Schema: public; Owner: xedge_admin
--

CREATE VIEW public.v_market_probabilities AS
 SELECT o.match_id,
    o.market_id,
    o.outcome_code,
    o.odds_source_id,
    os.code AS source_code,
    o.is_closing,
    o.odd,
    public.implied_probability(o.odd) AS implied_probability,
    public.remove_margin(o.odd, array_agg(o.odd) OVER market_odds, oc.outcome_count) AS margin_free_probability
   FROM ((public.odds o
     JOIN public.odds_sources os ON ((os.odds_source_id = o.odds_source_id)))
     JOIN ( SELECT outcomes.market_id,
            (count(*))::integer AS outcome_count
           FROM public.outcomes
          GROUP BY outcomes.market_id) oc ON ((oc.market_id = o.market_id)))
  WINDOW market_odds AS (PARTITION BY o.match_id, o.market_id, o.odds_source_id, o.is_closing);


ALTER VIEW public.v_market_probabilities OWNER TO xedge_admin;

--
-- Name: VIEW v_market_probabilities; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON VIEW public.v_market_probabilities IS 'One row per odd, with its implied probability and its probability without the margin of the source. For the market maximum the total is often below 1: it mixes bookmakers, so it has no real margin';


--
-- Name: COLUMN v_market_probabilities.implied_probability; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.v_market_probabilities.implied_probability IS '1 divided by the odd, margin still included';


--
-- Name: COLUMN v_market_probabilities.margin_free_probability; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.v_market_probabilities.margin_free_probability IS 'The outcomes of one market add up to 1. Empty when the market misses an odd';


--
-- Name: v_matches; Type: VIEW; Schema: public; Owner: xedge_admin
--

CREATE VIEW public.v_matches AS
 SELECT m.match_id,
    c.code AS competition_code,
    c.name AS competition_name,
    s.start_year AS season_start_year,
    ((s.start_year || '/'::text) || lpad((((s.start_year + 1) % 100))::text, 2, '0'::text)) AS season,
    m.match_date,
    m.kickoff_time,
    m.home_team_id,
    ht.name AS home_team,
    m.away_team_id,
    at.name AS away_team,
    st.name AS stadium,
    m.home_goals,
    m.away_goals,
    m.ht_home_goals,
    m.ht_away_goals
   FROM (((((public.matches m
     JOIN public.competitions c ON ((c.competition_id = m.competition_id)))
     JOIN public.seasons s ON ((s.season_id = m.season_id)))
     JOIN public.teams ht ON ((ht.team_id = m.home_team_id)))
     JOIN public.teams at ON ((at.team_id = m.away_team_id)))
     LEFT JOIN public.stadiums st ON ((st.stadium_id = ht.stadium_id)));


ALTER VIEW public.v_matches OWNER TO xedge_admin;

--
-- Name: VIEW v_matches; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON VIEW public.v_matches IS 'One row per match, with the names of the league, season, teams and home stadium instead of ids';


--
-- Name: COLUMN v_matches.season; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.v_matches.season IS 'Season as people write it, e.g. 2019/20';


--
-- Name: COLUMN v_matches.stadium; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.v_matches.stadium IS 'Stadium of the home team. Empty when the team has no known stadium';


--
-- Name: v_match_probabilities; Type: VIEW; Schema: public; Owner: xedge_admin
--

CREATE VIEW public.v_match_probabilities AS
 SELECT m.match_id,
    m.competition_code,
    m.season,
    m.match_date,
    m.home_team,
    m.away_team,
    m.home_goals,
    m.away_goals,
    mk.code AS market_code,
    o.outcome_code,
    o.name AS outcome_name,
    public.did_outcome_occur(mk.code, o.outcome_code, (m.home_goals)::integer, (m.away_goals)::integer) AS outcome_occurred,
    mv.name AS model_version,
    p.probability AS model_probability,
    mp.b365_odd,
    round(mp.b365_probability, 5) AS b365_probability,
    mp.avg_odd,
    round(mp.avg_probability, 5) AS avg_probability
   FROM (((((public.v_matches m
     CROSS JOIN public.outcomes o)
     JOIN public.markets mk ON ((mk.market_id = o.market_id)))
     CROSS JOIN public.model_versions mv)
     LEFT JOIN public.predictions p ON (((p.match_id = m.match_id) AND (p.market_id = o.market_id) AND (p.outcome_code = o.outcome_code) AND (p.model_version_id = mv.model_version_id))))
     LEFT JOIN LATERAL ( SELECT max(vmp.odd) FILTER (WHERE (vmp.source_code = 'B365'::text)) AS b365_odd,
            max(vmp.margin_free_probability) FILTER (WHERE (vmp.source_code = 'B365'::text)) AS b365_probability,
            max(vmp.odd) FILTER (WHERE (vmp.source_code = 'Avg'::text)) AS avg_odd,
            max(vmp.margin_free_probability) FILTER (WHERE (vmp.source_code = 'Avg'::text)) AS avg_probability
           FROM public.v_market_probabilities vmp
          WHERE ((vmp.match_id = m.match_id) AND (vmp.market_id = o.market_id) AND vmp.is_closing AND (vmp.outcome_code = o.outcome_code))) mp ON (true));


ALTER VIEW public.v_match_probabilities OWNER TO xedge_admin;

--
-- Name: VIEW v_match_probabilities; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON VIEW public.v_match_probabilities IS 'One row per match, outcome and model version: the probability of the model next to the closing odds of Bet365 and the market average, without their margin. Historical comparison only';


--
-- Name: COLUMN v_match_probabilities.outcome_occurred; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.v_match_probabilities.outcome_occurred IS 'Did this outcome happen? Empty when the match is not played yet';


--
-- Name: COLUMN v_match_probabilities.model_probability; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.v_match_probabilities.model_probability IS 'Empty when this model version has no prediction for the match, e.g. v0 in 2019/20';


--
-- Name: COLUMN v_match_probabilities.b365_probability; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.v_match_probabilities.b365_probability IS 'Bet365 closing odd turned into a probability without the margin. Empty when Bet365 misses an odd of this market';


--
-- Name: COLUMN v_match_probabilities.avg_probability; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.v_match_probabilities.avg_probability IS 'Market average closing odd turned into a probability without the margin';


--
-- Name: v_my_followed_matches; Type: VIEW; Schema: public; Owner: xedge_admin
--

CREATE VIEW public.v_my_followed_matches WITH (security_invoker='true') AS
 SELECT user_id,
    match_id,
    followed_at
   FROM public.followed_matches
  WHERE (user_id = (NULLIF(current_setting('xedge.user_id'::text, true), ''::text))::integer)
  WITH CASCADED CHECK OPTION;


ALTER VIEW public.v_my_followed_matches OWNER TO xedge_admin;

--
-- Name: VIEW v_my_followed_matches; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON VIEW public.v_my_followed_matches IS 'Followed matches of the user in the setting xedge.user_id. Rows can be added and deleted through it, but only for that user (WITH CHECK OPTION)';


--
-- Name: COLUMN v_my_followed_matches.user_id; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON COLUMN public.v_my_followed_matches.user_id IS 'Filled in from xedge.user_id when it is left out';


--
-- Name: football_data; Type: TABLE; Schema: staging; Owner: xedge_admin
--

CREATE TABLE staging.football_data (
    start_year smallint NOT NULL,
    league_code text NOT NULL,
    line_number integer NOT NULL,
    "Div" text,
    "Date" text,
    "Time" text,
    "HomeTeam" text,
    "AwayTeam" text,
    "FTHG" text,
    "FTAG" text,
    "FTR" text,
    "HTHG" text,
    "HTAG" text,
    "HTR" text,
    "Referee" text,
    "HS" text,
    "AS" text,
    "HST" text,
    "AST" text,
    "HF" text,
    "AF" text,
    "HC" text,
    "AC" text,
    "HY" text,
    "AY" text,
    "HR" text,
    "AR" text,
    "B365H" text,
    "B365D" text,
    "B365A" text,
    "BFDH" text,
    "BFDD" text,
    "BFDA" text,
    "BMGMH" text,
    "BMGMD" text,
    "BMGMA" text,
    "BVH" text,
    "BVD" text,
    "BVA" text,
    "BWH" text,
    "BWD" text,
    "BWA" text,
    "CLH" text,
    "CLD" text,
    "CLA" text,
    "LBH" text,
    "LBD" text,
    "LBA" text,
    "BFH" text,
    "BFD" text,
    "BFA" text,
    "IWH" text,
    "IWD" text,
    "IWA" text,
    "PSH" text,
    "PSD" text,
    "PSA" text,
    "WHH" text,
    "WHD" text,
    "WHA" text,
    "1XBH" text,
    "1XBD" text,
    "1XBA" text,
    "VCH" text,
    "VCD" text,
    "VCA" text,
    "MaxH" text,
    "MaxD" text,
    "MaxA" text,
    "AvgH" text,
    "AvgD" text,
    "AvgA" text,
    "BFEH" text,
    "BFED" text,
    "BFEA" text,
    "B365>2.5" text,
    "B365<2.5" text,
    "P>2.5" text,
    "P<2.5" text,
    "Max>2.5" text,
    "Max<2.5" text,
    "Avg>2.5" text,
    "Avg<2.5" text,
    "BFE>2.5" text,
    "BFE<2.5" text,
    "AHh" text,
    "B365AHH" text,
    "B365AHA" text,
    "PAHH" text,
    "PAHA" text,
    "MaxAHH" text,
    "MaxAHA" text,
    "AvgAHH" text,
    "AvgAHA" text,
    "BFEAHH" text,
    "BFEAHA" text,
    "B365CH" text,
    "B365CD" text,
    "B365CA" text,
    "BFDCH" text,
    "BFDCD" text,
    "BFDCA" text,
    "BMGMCH" text,
    "BMGMCD" text,
    "BMGMCA" text,
    "BVCH" text,
    "BVCD" text,
    "BVCA" text,
    "BWCH" text,
    "BWCD" text,
    "BWCA" text,
    "CLCH" text,
    "CLCD" text,
    "CLCA" text,
    "LBCH" text,
    "LBCD" text,
    "LBCA" text,
    "BFCH" text,
    "BFCD" text,
    "BFCA" text,
    "IWCH" text,
    "IWCD" text,
    "IWCA" text,
    "PSCH" text,
    "PSCD" text,
    "PSCA" text,
    "WHCH" text,
    "WHCD" text,
    "WHCA" text,
    "1XBCH" text,
    "1XBCD" text,
    "1XBCA" text,
    "VCCH" text,
    "VCCD" text,
    "VCCA" text,
    "MaxCH" text,
    "MaxCD" text,
    "MaxCA" text,
    "AvgCH" text,
    "AvgCD" text,
    "AvgCA" text,
    "BFECH" text,
    "BFECD" text,
    "BFECA" text,
    "B365C>2.5" text,
    "B365C<2.5" text,
    "PC>2.5" text,
    "PC<2.5" text,
    "MaxC>2.5" text,
    "MaxC<2.5" text,
    "AvgC>2.5" text,
    "AvgC<2.5" text,
    "BFEC>2.5" text,
    "BFEC<2.5" text,
    "AHCh" text,
    "B365CAHH" text,
    "B365CAHA" text,
    "PCAHH" text,
    "PCAHA" text,
    "MaxCAHH" text,
    "MaxCAHA" text,
    "AvgCAHH" text,
    "AvgCAHA" text,
    "BFECAHH" text,
    "BFECAHA" text,
    unnamed_1 text,
    unnamed_2 text
);


ALTER TABLE staging.football_data OWNER TO xedge_admin;

--
-- Name: TABLE football_data; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON TABLE staging.football_data IS 'One row per line of a football-data.co.uk CSV file, all values as text. A column that is not in a file stays NULL';


--
-- Name: COLUMN football_data.start_year; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.football_data.start_year IS 'Year in which the season of the file starts: 2019 for the folder 2019-20';


--
-- Name: COLUMN football_data.league_code; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.football_data.league_code IS 'Name of the file without .csv, e.g. E0';


--
-- Name: COLUMN football_data.line_number; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.football_data.line_number IS 'Line in the CSV file. The header is line 1, so the first match is line 2';


--
-- Name: rejected_values; Type: TABLE; Schema: staging; Owner: xedge_admin
--

CREATE TABLE staging.rejected_values (
    start_year smallint NOT NULL,
    league_code text NOT NULL,
    line_number integer NOT NULL,
    column_name text NOT NULL,
    value text NOT NULL
);


ALTER TABLE staging.rejected_values OWNER TO xedge_admin;

--
-- Name: TABLE rejected_values; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON TABLE staging.rejected_values IS 'Odds that the import skipped because they are not valid, with the exact place in the CSV file';


--
-- Name: COLUMN rejected_values.column_name; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.rejected_values.column_name IS 'Column in the CSV file, e.g. B365CH';


--
-- Name: wikidata_stadiums; Type: TABLE; Schema: staging; Owner: xedge_admin
--

CREATE TABLE staging.wikidata_stadiums (
    file_name text NOT NULL,
    line_number integer NOT NULL,
    club text,
    "clubLabel" text,
    venue text,
    "venueLabel" text,
    coord text,
    capacity text,
    "from" text,
    until text
);


ALTER TABLE staging.wikidata_stadiums OWNER TO xedge_admin;

--
-- Name: TABLE wikidata_stadiums; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON TABLE staging.wikidata_stadiums IS 'One row per line of a Wikidata CSV file, all values as text. A club has several lines when it had several stadiums, or when Wikidata gives several values for one stadium';


--
-- Name: COLUMN wikidata_stadiums.file_name; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.wikidata_stadiums.file_name IS 'Name of the file, e.g. stadiums_E0.csv';


--
-- Name: COLUMN wikidata_stadiums.line_number; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.wikidata_stadiums.line_number IS 'Line in the CSV file. The header is line 1, so the first stadium is line 2';


--
-- Name: COLUMN wikidata_stadiums.club; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.wikidata_stadiums.club IS 'Web address of the club in Wikidata. It ends with the Q-ID';


--
-- Name: COLUMN wikidata_stadiums.venue; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.wikidata_stadiums.venue IS 'Web address of the stadium in Wikidata. It ends with the Q-ID';


--
-- Name: COLUMN wikidata_stadiums.coord; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.wikidata_stadiums.coord IS 'Text like Point(4.298333 50.834167): first the longitude, then the latitude';


--
-- Name: COLUMN wikidata_stadiums."from"; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.wikidata_stadiums."from" IS 'Since when the club plays there. Often empty';


--
-- Name: COLUMN wikidata_stadiums.until; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.wikidata_stadiums.until IS 'Until when the club played there. Empty when it still does, or when Wikidata does not know';


--
-- Name: v_wikidata_stadiums; Type: VIEW; Schema: staging; Owner: xedge_admin
--

CREATE VIEW staging.v_wikidata_stadiums AS
 SELECT venue,
    "substring"(venue, 'Q[0-9]+$'::text) AS wikidata_id,
    min("venueLabel") AS name,
    ("substring"(min((coord COLLATE "C")), '^Point\((-?[0-9.]+) -?[0-9.]+\)$'::text))::numeric AS longitude,
    ("substring"(min((coord COLLATE "C")), '^Point\(-?[0-9.]+ (-?[0-9.]+)\)$'::text))::numeric AS latitude,
        CASE
            WHEN ((count(DISTINCT capacity) = 1) AND (min(capacity) ~ '^[1-9][0-9]*$'::text)) THEN (min(capacity))::integer
            ELSE NULL::integer
        END AS capacity,
    max(
        CASE
            WHEN (capacity ~ '^[1-9][0-9]*$'::text) THEN (capacity)::integer
            ELSE NULL::integer
        END) AS largest_capacity
   FROM staging.wikidata_stadiums
  GROUP BY venue;


ALTER VIEW staging.v_wikidata_stadiums OWNER TO xedge_admin;

--
-- Name: VIEW v_wikidata_stadiums; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON VIEW staging.v_wikidata_stadiums IS 'The stadiums in wikidata_stadiums as one row per stadium, with the text turned into numbers';


--
-- Name: COLUMN v_wikidata_stadiums.capacity; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.v_wikidata_stadiums.capacity IS 'NULL when Wikidata gives no capacity, several different ones, or one that is not a whole number';


--
-- Name: COLUMN v_wikidata_stadiums.largest_capacity; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.v_wikidata_stadiums.largest_capacity IS 'Highest capacity that Wikidata gives. Only used to choose between two stadiums';


--
-- Name: wikidata_clubs; Type: TABLE; Schema: staging; Owner: xedge_admin
--

CREATE TABLE staging.wikidata_clubs (
    team_name text NOT NULL,
    wikidata_id text NOT NULL,
    CONSTRAINT chk_wikidata_clubs_wikidata_id CHECK ((wikidata_id ~ '^Q[1-9][0-9]*$'::text))
);


ALTER TABLE staging.wikidata_clubs OWNER TO xedge_admin;

--
-- Name: TABLE wikidata_clubs; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON TABLE staging.wikidata_clubs IS 'Our own list, not delivered by a source, so it does have rules. The import turns it into rows in team_aliases';


--
-- Name: COLUMN wikidata_clubs.team_name; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.wikidata_clubs.team_name IS 'Name in football-data.co.uk, the same as teams.name';


--
-- Name: COLUMN wikidata_clubs.wikidata_id; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON COLUMN staging.wikidata_clubs.wikidata_id IS 'Q-ID of the club in Wikidata, e.g. Q9617 for Arsenal';


--
-- Name: v_club_stadiums; Type: VIEW; Schema: staging; Owner: xedge_admin
--

CREATE VIEW staging.v_club_stadiums AS
 SELECT DISTINCT ON (c.team_name) c.team_name,
    v.wikidata_id,
    v.name,
    v.latitude,
    v.longitude,
    v.capacity
   FROM ((staging.wikidata_clubs c
     JOIN staging.wikidata_stadiums s ON (("substring"(s.club, 'Q[0-9]+$'::text) = c.wikidata_id)))
     JOIN staging.v_wikidata_stadiums v ON ((v.venue = s.venue)))
  WHERE ((s.until IS NULL) AND (v.latitude IS NOT NULL))
  ORDER BY c.team_name, v.largest_capacity DESC NULLS LAST, v.wikidata_id;


ALTER VIEW staging.v_club_stadiums OWNER TO xedge_admin;

--
-- Name: VIEW v_club_stadiums; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON VIEW staging.v_club_stadiums IS 'The stadium chosen for each of our clubs. A club without a usable stadium is not in it';


--
-- Name: v_football_data_odds; Type: VIEW; Schema: staging; Owner: xedge_admin
--

CREATE VIEW staging.v_football_data_odds AS
 SELECT f.start_year,
    f.league_code,
    f.line_number,
    o.column_name,
    o.odds_source_code,
    o.market_code,
    o.outcome_code,
    o.is_closing,
    o.value,
    public.parse_odd(o.value) AS odd
   FROM (staging.football_data f
     CROSS JOIN LATERAL ( VALUES ('B365H'::text,'B365'::text,'1X2'::text,'H'::text,false,f."B365H"), ('B365D'::text,'B365'::text,'1X2'::text,'D'::text,false,f."B365D"), ('B365A'::text,'B365'::text,'1X2'::text,'A'::text,false,f."B365A"), ('B365>2.5'::text,'B365'::text,'OU25'::text,'O'::text,false,f."B365>2.5"), ('B365<2.5'::text,'B365'::text,'OU25'::text,'U'::text,false,f."B365<2.5"), ('B365CH'::text,'B365'::text,'1X2'::text,'H'::text,true,f."B365CH"), ('B365CD'::text,'B365'::text,'1X2'::text,'D'::text,true,f."B365CD"), ('B365CA'::text,'B365'::text,'1X2'::text,'A'::text,true,f."B365CA"), ('B365C>2.5'::text,'B365'::text,'OU25'::text,'O'::text,true,f."B365C>2.5"), ('B365C<2.5'::text,'B365'::text,'OU25'::text,'U'::text,true,f."B365C<2.5"), ('BFEH'::text,'BFE'::text,'1X2'::text,'H'::text,false,f."BFEH"), ('BFED'::text,'BFE'::text,'1X2'::text,'D'::text,false,f."BFED"), ('BFEA'::text,'BFE'::text,'1X2'::text,'A'::text,false,f."BFEA"), ('BFE>2.5'::text,'BFE'::text,'OU25'::text,'O'::text,false,f."BFE>2.5"), ('BFE<2.5'::text,'BFE'::text,'OU25'::text,'U'::text,false,f."BFE<2.5"), ('BFECH'::text,'BFE'::text,'1X2'::text,'H'::text,true,f."BFECH"), ('BFECD'::text,'BFE'::text,'1X2'::text,'D'::text,true,f."BFECD"), ('BFECA'::text,'BFE'::text,'1X2'::text,'A'::text,true,f."BFECA"), ('BFEC>2.5'::text,'BFE'::text,'OU25'::text,'O'::text,true,f."BFEC>2.5"), ('BFEC<2.5'::text,'BFE'::text,'OU25'::text,'U'::text,true,f."BFEC<2.5"), ('AvgH'::text,'Avg'::text,'1X2'::text,'H'::text,false,f."AvgH"), ('AvgD'::text,'Avg'::text,'1X2'::text,'D'::text,false,f."AvgD"), ('AvgA'::text,'Avg'::text,'1X2'::text,'A'::text,false,f."AvgA"), ('Avg>2.5'::text,'Avg'::text,'OU25'::text,'O'::text,false,f."Avg>2.5"), ('Avg<2.5'::text,'Avg'::text,'OU25'::text,'U'::text,false,f."Avg<2.5"), ('AvgCH'::text,'Avg'::text,'1X2'::text,'H'::text,true,f."AvgCH"), ('AvgCD'::text,'Avg'::text,'1X2'::text,'D'::text,true,f."AvgCD"), ('AvgCA'::text,'Avg'::text,'1X2'::text,'A'::text,true,f."AvgCA"), ('AvgC>2.5'::text,'Avg'::text,'OU25'::text,'O'::text,true,f."AvgC>2.5"), ('AvgC<2.5'::text,'Avg'::text,'OU25'::text,'U'::text,true,f."AvgC<2.5"), ('MaxH'::text,'Max'::text,'1X2'::text,'H'::text,false,f."MaxH"), ('MaxD'::text,'Max'::text,'1X2'::text,'D'::text,false,f."MaxD"), ('MaxA'::text,'Max'::text,'1X2'::text,'A'::text,false,f."MaxA"), ('Max>2.5'::text,'Max'::text,'OU25'::text,'O'::text,false,f."Max>2.5"), ('Max<2.5'::text,'Max'::text,'OU25'::text,'U'::text,false,f."Max<2.5"), ('MaxCH'::text,'Max'::text,'1X2'::text,'H'::text,true,f."MaxCH"), ('MaxCD'::text,'Max'::text,'1X2'::text,'D'::text,true,f."MaxCD"), ('MaxCA'::text,'Max'::text,'1X2'::text,'A'::text,true,f."MaxCA"), ('MaxC>2.5'::text,'Max'::text,'OU25'::text,'O'::text,true,f."MaxC>2.5"), ('MaxC<2.5'::text,'Max'::text,'OU25'::text,'U'::text,true,f."MaxC<2.5")) o(column_name, odds_source_code, market_code, outcome_code, is_closing, value))
  WHERE (o.value IS NOT NULL);


ALTER VIEW staging.v_football_data_odds OWNER TO xedge_admin;

--
-- Name: VIEW v_football_data_odds; Type: COMMENT; Schema: staging; Owner: xedge_admin
--

COMMENT ON VIEW staging.v_football_data_odds IS 'The odds of football_data as one row per odd, with the meaning of the CSV column written out';


--
-- Name: v_my_followed_matches user_id; Type: DEFAULT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.v_my_followed_matches ALTER COLUMN user_id SET DEFAULT (NULLIF(current_setting('xedge.user_id'::text, true), ''::text))::integer;


--
-- Name: app_users pk_app_users_user_id; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.app_users
    ADD CONSTRAINT pk_app_users_user_id PRIMARY KEY (user_id);


--
-- Name: competitions pk_competitions_competition_id; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.competitions
    ADD CONSTRAINT pk_competitions_competition_id PRIMARY KEY (competition_id);


--
-- Name: data_sources pk_data_sources_data_source_id; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.data_sources
    ADD CONSTRAINT pk_data_sources_data_source_id PRIMARY KEY (data_source_id);


--
-- Name: followed_matches pk_followed_matches_user_match; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.followed_matches
    ADD CONSTRAINT pk_followed_matches_user_match PRIMARY KEY (user_id, match_id);


--
-- Name: markets pk_markets_market_id; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.markets
    ADD CONSTRAINT pk_markets_market_id PRIMARY KEY (market_id);


--
-- Name: match_team_stats pk_match_team_stats_match_is_home; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.match_team_stats
    ADD CONSTRAINT pk_match_team_stats_match_is_home PRIMARY KEY (match_id, is_home);


--
-- Name: matches pk_matches_match_id; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT pk_matches_match_id PRIMARY KEY (match_id);


--
-- Name: model_versions pk_model_versions_model_version_id; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.model_versions
    ADD CONSTRAINT pk_model_versions_model_version_id PRIMARY KEY (model_version_id);


--
-- Name: odds pk_odds_match_market_outcome_source_closing; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.odds
    ADD CONSTRAINT pk_odds_match_market_outcome_source_closing PRIMARY KEY (match_id, market_id, outcome_code, odds_source_id, is_closing);


--
-- Name: odds_sources pk_odds_sources_odds_source_id; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.odds_sources
    ADD CONSTRAINT pk_odds_sources_odds_source_id PRIMARY KEY (odds_source_id);


--
-- Name: outcomes pk_outcomes_market_outcome; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.outcomes
    ADD CONSTRAINT pk_outcomes_market_outcome PRIMARY KEY (market_id, outcome_code);


--
-- Name: predictions pk_predictions_match_market_outcome_version; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.predictions
    ADD CONSTRAINT pk_predictions_match_market_outcome_version PRIMARY KEY (match_id, market_id, outcome_code, model_version_id);


--
-- Name: seasons pk_seasons_season_id; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.seasons
    ADD CONSTRAINT pk_seasons_season_id PRIMARY KEY (season_id);


--
-- Name: stadiums pk_stadiums_stadium_id; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.stadiums
    ADD CONSTRAINT pk_stadiums_stadium_id PRIMARY KEY (stadium_id);


--
-- Name: team_aliases pk_team_aliases_source_alias; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.team_aliases
    ADD CONSTRAINT pk_team_aliases_source_alias PRIMARY KEY (data_source_id, alias);


--
-- Name: team_ratings pk_team_ratings_team_source_from; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.team_ratings
    ADD CONSTRAINT pk_team_ratings_team_source_from PRIMARY KEY (team_id, data_source_id, valid_from);


--
-- Name: teams pk_teams_team_id; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT pk_teams_team_id PRIMARY KEY (team_id);


--
-- Name: app_users uq_app_users_email; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.app_users
    ADD CONSTRAINT uq_app_users_email UNIQUE (email);


--
-- Name: competitions uq_competitions_code; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.competitions
    ADD CONSTRAINT uq_competitions_code UNIQUE (code);


--
-- Name: data_sources uq_data_sources_code; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.data_sources
    ADD CONSTRAINT uq_data_sources_code UNIQUE (code);


--
-- Name: markets uq_markets_code; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.markets
    ADD CONSTRAINT uq_markets_code UNIQUE (code);


--
-- Name: matches uq_matches_home_away_date; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT uq_matches_home_away_date UNIQUE (home_team_id, away_team_id, match_date);


--
-- Name: model_versions uq_model_versions_name; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.model_versions
    ADD CONSTRAINT uq_model_versions_name UNIQUE (name);


--
-- Name: odds_sources uq_odds_sources_code; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.odds_sources
    ADD CONSTRAINT uq_odds_sources_code UNIQUE (code);


--
-- Name: seasons uq_seasons_start_year; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.seasons
    ADD CONSTRAINT uq_seasons_start_year UNIQUE (start_year);


--
-- Name: stadiums uq_stadiums_wikidata_id; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.stadiums
    ADD CONSTRAINT uq_stadiums_wikidata_id UNIQUE (wikidata_id);


--
-- Name: teams uq_teams_name; Type: CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT uq_teams_name UNIQUE (name);


--
-- Name: football_data pk_football_data_year_league_line; Type: CONSTRAINT; Schema: staging; Owner: xedge_admin
--

ALTER TABLE ONLY staging.football_data
    ADD CONSTRAINT pk_football_data_year_league_line PRIMARY KEY (start_year, league_code, line_number);


--
-- Name: rejected_values pk_rejected_values_line_column; Type: CONSTRAINT; Schema: staging; Owner: xedge_admin
--

ALTER TABLE ONLY staging.rejected_values
    ADD CONSTRAINT pk_rejected_values_line_column PRIMARY KEY (start_year, league_code, line_number, column_name);


--
-- Name: wikidata_clubs pk_wikidata_clubs_team_name; Type: CONSTRAINT; Schema: staging; Owner: xedge_admin
--

ALTER TABLE ONLY staging.wikidata_clubs
    ADD CONSTRAINT pk_wikidata_clubs_team_name PRIMARY KEY (team_name);


--
-- Name: wikidata_stadiums pk_wikidata_stadiums_file_line; Type: CONSTRAINT; Schema: staging; Owner: xedge_admin
--

ALTER TABLE ONLY staging.wikidata_stadiums
    ADD CONSTRAINT pk_wikidata_stadiums_file_line PRIMARY KEY (file_name, line_number);


--
-- Name: wikidata_clubs uq_wikidata_clubs_wikidata_id; Type: CONSTRAINT; Schema: staging; Owner: xedge_admin
--

ALTER TABLE ONLY staging.wikidata_clubs
    ADD CONSTRAINT uq_wikidata_clubs_wikidata_id UNIQUE (wikidata_id);


--
-- Name: ix_matches_competition_date; Type: INDEX; Schema: public; Owner: xedge_admin
--

CREATE INDEX ix_matches_competition_date ON public.matches USING btree (competition_id, match_date);


--
-- Name: INDEX ix_matches_competition_date; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON INDEX public.ix_matches_competition_date IS 'Use case 2 (perf/02_matchday.sql): the matches of one league on one day. Measured in docs/performance.md';


--
-- Name: ix_matches_season; Type: INDEX; Schema: public; Owner: xedge_admin
--

CREATE INDEX ix_matches_season ON public.matches USING btree (season_id);


--
-- Name: INDEX ix_matches_season; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON INDEX public.ix_matches_season IS 'Use case 1 (perf/01_team_season.sql): the matches of one season, stored next to each other. Measured in docs/performance.md';


--
-- Name: ix_matches_total_goals; Type: INDEX; Schema: public; Owner: xedge_admin
--

CREATE INDEX ix_matches_total_goals ON public.matches USING btree (((home_goals + away_goals)), match_date);


--
-- Name: INDEX ix_matches_total_goals; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON INDEX public.ix_matches_total_goals IS 'Use case 5 (perf/05_most_goals.sql): the matches with the most goals, newest first. Measured in docs/performance.md';


--
-- Name: uq_mv_track_record_version_league_season_market; Type: INDEX; Schema: public; Owner: xedge_admin
--

CREATE UNIQUE INDEX uq_mv_track_record_version_league_season_market ON public.mv_track_record USING btree (model_version, competition_code, season_start_year, market_code);


--
-- Name: INDEX uq_mv_track_record_version_league_season_market; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON INDEX public.uq_mv_track_record_version_league_season_market IS 'Use case 3 (perf/03_track_record_stored.sql): lets refresh_track_record() refresh without blocking readers. Also guarantees one row per version, league, season and market';


--
-- Name: matches trg_matches_settle_predictions; Type: TRIGGER; Schema: public; Owner: xedge_admin
--

CREATE TRIGGER trg_matches_settle_predictions AFTER UPDATE OF home_goals, away_goals ON public.matches FOR EACH ROW WHEN (((old.home_goals IS DISTINCT FROM new.home_goals) OR (old.away_goals IS DISTINCT FROM new.away_goals))) EXECUTE FUNCTION public.settle_match_predictions();


--
-- Name: TRIGGER trg_matches_settle_predictions ON matches; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TRIGGER trg_matches_settle_predictions ON public.matches IS 'Settles the predictions of a match when it gets a final score, and again when the score is corrected';


--
-- Name: predictions trg_predictions_settle; Type: TRIGGER; Schema: public; Owner: xedge_admin
--

CREATE TRIGGER trg_predictions_settle BEFORE INSERT OR UPDATE ON public.predictions FOR EACH ROW EXECUTE FUNCTION public.settle_prediction();


--
-- Name: TRIGGER trg_predictions_settle ON predictions; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON TRIGGER trg_predictions_settle ON public.predictions IS 'Settles every prediction when it is written, also when the match was already played';


--
-- Name: followed_matches fk_followed_matches_match_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.followed_matches
    ADD CONSTRAINT fk_followed_matches_match_id FOREIGN KEY (match_id) REFERENCES public.matches(match_id);


--
-- Name: followed_matches fk_followed_matches_user_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.followed_matches
    ADD CONSTRAINT fk_followed_matches_user_id FOREIGN KEY (user_id) REFERENCES public.app_users(user_id) ON DELETE CASCADE;


--
-- Name: match_team_stats fk_match_team_stats_match_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.match_team_stats
    ADD CONSTRAINT fk_match_team_stats_match_id FOREIGN KEY (match_id) REFERENCES public.matches(match_id);


--
-- Name: matches fk_matches_away_team_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT fk_matches_away_team_id FOREIGN KEY (away_team_id) REFERENCES public.teams(team_id);


--
-- Name: matches fk_matches_competition_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT fk_matches_competition_id FOREIGN KEY (competition_id) REFERENCES public.competitions(competition_id);


--
-- Name: matches fk_matches_home_team_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT fk_matches_home_team_id FOREIGN KEY (home_team_id) REFERENCES public.teams(team_id);


--
-- Name: matches fk_matches_season_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.matches
    ADD CONSTRAINT fk_matches_season_id FOREIGN KEY (season_id) REFERENCES public.seasons(season_id);


--
-- Name: odds fk_odds_match_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.odds
    ADD CONSTRAINT fk_odds_match_id FOREIGN KEY (match_id) REFERENCES public.matches(match_id);


--
-- Name: odds fk_odds_odds_source_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.odds
    ADD CONSTRAINT fk_odds_odds_source_id FOREIGN KEY (odds_source_id) REFERENCES public.odds_sources(odds_source_id);


--
-- Name: odds fk_odds_outcome; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.odds
    ADD CONSTRAINT fk_odds_outcome FOREIGN KEY (market_id, outcome_code) REFERENCES public.outcomes(market_id, outcome_code);


--
-- Name: outcomes fk_outcomes_market_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.outcomes
    ADD CONSTRAINT fk_outcomes_market_id FOREIGN KEY (market_id) REFERENCES public.markets(market_id);


--
-- Name: predictions fk_predictions_match_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.predictions
    ADD CONSTRAINT fk_predictions_match_id FOREIGN KEY (match_id) REFERENCES public.matches(match_id);


--
-- Name: predictions fk_predictions_model_version_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.predictions
    ADD CONSTRAINT fk_predictions_model_version_id FOREIGN KEY (model_version_id) REFERENCES public.model_versions(model_version_id);


--
-- Name: predictions fk_predictions_outcome; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.predictions
    ADD CONSTRAINT fk_predictions_outcome FOREIGN KEY (market_id, outcome_code) REFERENCES public.outcomes(market_id, outcome_code);


--
-- Name: team_aliases fk_team_aliases_data_source_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.team_aliases
    ADD CONSTRAINT fk_team_aliases_data_source_id FOREIGN KEY (data_source_id) REFERENCES public.data_sources(data_source_id);


--
-- Name: team_aliases fk_team_aliases_team_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.team_aliases
    ADD CONSTRAINT fk_team_aliases_team_id FOREIGN KEY (team_id) REFERENCES public.teams(team_id);


--
-- Name: team_ratings fk_team_ratings_data_source_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.team_ratings
    ADD CONSTRAINT fk_team_ratings_data_source_id FOREIGN KEY (data_source_id) REFERENCES public.data_sources(data_source_id);


--
-- Name: team_ratings fk_team_ratings_team_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.team_ratings
    ADD CONSTRAINT fk_team_ratings_team_id FOREIGN KEY (team_id) REFERENCES public.teams(team_id);


--
-- Name: teams fk_teams_stadium_id; Type: FK CONSTRAINT; Schema: public; Owner: xedge_admin
--

ALTER TABLE ONLY public.teams
    ADD CONSTRAINT fk_teams_stadium_id FOREIGN KEY (stadium_id) REFERENCES public.stadiums(stadium_id);


--
-- Name: rejected_values fk_rejected_values_line; Type: FK CONSTRAINT; Schema: staging; Owner: xedge_admin
--

ALTER TABLE ONLY staging.rejected_values
    ADD CONSTRAINT fk_rejected_values_line FOREIGN KEY (start_year, league_code, line_number) REFERENCES staging.football_data(start_year, league_code, line_number) ON DELETE CASCADE;


--
-- Name: followed_matches; Type: ROW SECURITY; Schema: public; Owner: xedge_admin
--

ALTER TABLE public.followed_matches ENABLE ROW LEVEL SECURITY;

--
-- Name: followed_matches pol_followed_matches_own_rows; Type: POLICY; Schema: public; Owner: xedge_admin
--

CREATE POLICY pol_followed_matches_own_rows ON public.followed_matches TO xedge_webapp USING ((user_id = (NULLIF(current_setting('xedge.user_id'::text, true), ''::text))::integer)) WITH CHECK ((user_id = (NULLIF(current_setting('xedge.user_id'::text, true), ''::text))::integer));


--
-- Name: POLICY pol_followed_matches_own_rows ON followed_matches; Type: COMMENT; Schema: public; Owner: xedge_admin
--

COMMENT ON POLICY pol_followed_matches_own_rows ON public.followed_matches IS 'The web app sees, adds and deletes only the followed matches of the user in the setting xedge.user_id';


--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: pg_database_owner
--

REVOKE USAGE ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO xedge_admin;
GRANT USAGE ON SCHEMA public TO xedge_importer;
GRANT USAGE ON SCHEMA public TO xedge_model;
GRANT USAGE ON SCHEMA public TO xedge_webapp;


--
-- Name: SCHEMA staging; Type: ACL; Schema: -; Owner: xedge_admin
--

GRANT USAGE ON SCHEMA staging TO xedge_importer;


--
-- Name: FUNCTION lo_creat(integer); Type: ACL; Schema: pg_catalog; Owner: postgres
--

REVOKE ALL ON FUNCTION pg_catalog.lo_creat(integer) FROM PUBLIC;


--
-- Name: FUNCTION lo_create(oid); Type: ACL; Schema: pg_catalog; Owner: postgres
--

REVOKE ALL ON FUNCTION pg_catalog.lo_create(oid) FROM PUBLIC;


--
-- Name: FUNCTION lo_from_bytea(oid, bytea); Type: ACL; Schema: pg_catalog; Owner: postgres
--

REVOKE ALL ON FUNCTION pg_catalog.lo_from_bytea(oid, bytea) FROM PUBLIC;


--
-- Name: PROCEDURE calculate_elo(); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON PROCEDURE public.calculate_elo() FROM PUBLIC;
GRANT ALL ON PROCEDURE public.calculate_elo() TO xedge_model;


--
-- Name: PROCEDURE compute_baseline_v0(); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON PROCEDURE public.compute_baseline_v0() FROM PUBLIC;
GRANT ALL ON PROCEDURE public.compute_baseline_v0() TO xedge_model;


--
-- Name: FUNCTION did_outcome_occur(p_market_code text, p_outcome_code text, p_home_goals integer, p_away_goals integer); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON FUNCTION public.did_outcome_occur(p_market_code text, p_outcome_code text, p_home_goals integer, p_away_goals integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.did_outcome_occur(p_market_code text, p_outcome_code text, p_home_goals integer, p_away_goals integer) TO xedge_model;
GRANT ALL ON FUNCTION public.did_outcome_occur(p_market_code text, p_outcome_code text, p_home_goals integer, p_away_goals integer) TO xedge_webapp;


--
-- Name: FUNCTION elo_expected_score(p_home_rating numeric, p_away_rating numeric); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON FUNCTION public.elo_expected_score(p_home_rating numeric, p_away_rating numeric) FROM PUBLIC;
GRANT ALL ON FUNCTION public.elo_expected_score(p_home_rating numeric, p_away_rating numeric) TO xedge_model;


--
-- Name: FUNCTION implied_probability(p_odd numeric); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON FUNCTION public.implied_probability(p_odd numeric) FROM PUBLIC;
GRANT ALL ON FUNCTION public.implied_probability(p_odd numeric) TO xedge_webapp;


--
-- Name: PROCEDURE import_season(IN p_start_year integer, IN p_league_code text); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON PROCEDURE public.import_season(IN p_start_year integer, IN p_league_code text) FROM PUBLIC;
GRANT ALL ON PROCEDURE public.import_season(IN p_start_year integer, IN p_league_code text) TO xedge_importer;


--
-- Name: PROCEDURE import_stadiums(); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON PROCEDURE public.import_stadiums() FROM PUBLIC;
GRANT ALL ON PROCEDURE public.import_stadiums() TO xedge_importer;


--
-- Name: FUNCTION parse_odd(p_value text); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON FUNCTION public.parse_odd(p_value text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.parse_odd(p_value text) TO xedge_importer;


--
-- Name: PROCEDURE refresh_track_record(); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON PROCEDURE public.refresh_track_record() FROM PUBLIC;
GRANT ALL ON PROCEDURE public.refresh_track_record() TO xedge_model;


--
-- Name: FUNCTION remove_margin(p_odd numeric, p_market_odds numeric[], p_outcome_count integer); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON FUNCTION public.remove_margin(p_odd numeric, p_market_odds numeric[], p_outcome_count integer) FROM PUBLIC;
GRANT ALL ON FUNCTION public.remove_margin(p_odd numeric, p_market_odds numeric[], p_outcome_count integer) TO xedge_webapp;


--
-- Name: FUNCTION settle_match_predictions(); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON FUNCTION public.settle_match_predictions() FROM PUBLIC;


--
-- Name: FUNCTION settle_prediction(); Type: ACL; Schema: public; Owner: xedge_admin
--

REVOKE ALL ON FUNCTION public.settle_prediction() FROM PUBLIC;


--
-- Name: TABLE competitions; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT ON TABLE public.competitions TO xedge_importer;


--
-- Name: TABLE data_sources; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT ON TABLE public.data_sources TO xedge_importer;
GRANT SELECT ON TABLE public.data_sources TO xedge_model;


--
-- Name: TABLE followed_matches; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT,INSERT,DELETE ON TABLE public.followed_matches TO xedge_webapp;


--
-- Name: TABLE markets; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT ON TABLE public.markets TO xedge_importer;
GRANT SELECT ON TABLE public.markets TO xedge_model;


--
-- Name: TABLE match_team_stats; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT,INSERT ON TABLE public.match_team_stats TO xedge_importer;


--
-- Name: TABLE matches; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT,INSERT ON TABLE public.matches TO xedge_importer;
GRANT SELECT ON TABLE public.matches TO xedge_model;


--
-- Name: COLUMN matches.home_goals; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT UPDATE(home_goals) ON TABLE public.matches TO xedge_importer;


--
-- Name: COLUMN matches.away_goals; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT UPDATE(away_goals) ON TABLE public.matches TO xedge_importer;


--
-- Name: COLUMN matches.ht_home_goals; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT UPDATE(ht_home_goals) ON TABLE public.matches TO xedge_importer;


--
-- Name: COLUMN matches.ht_away_goals; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT UPDATE(ht_away_goals) ON TABLE public.matches TO xedge_importer;


--
-- Name: TABLE model_versions; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT ON TABLE public.model_versions TO xedge_model;


--
-- Name: TABLE predictions; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT,INSERT,DELETE ON TABLE public.predictions TO xedge_model;


--
-- Name: TABLE seasons; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT ON TABLE public.seasons TO xedge_importer;
GRANT SELECT ON TABLE public.seasons TO xedge_model;


--
-- Name: TABLE mv_track_record; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT ON TABLE public.mv_track_record TO xedge_model;
GRANT SELECT ON TABLE public.mv_track_record TO xedge_webapp;


--
-- Name: TABLE odds; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT,INSERT ON TABLE public.odds TO xedge_importer;


--
-- Name: TABLE odds_sources; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT ON TABLE public.odds_sources TO xedge_importer;


--
-- Name: TABLE outcomes; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT ON TABLE public.outcomes TO xedge_model;


--
-- Name: TABLE stadiums; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT,INSERT ON TABLE public.stadiums TO xedge_importer;


--
-- Name: TABLE team_aliases; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT,INSERT ON TABLE public.team_aliases TO xedge_importer;


--
-- Name: TABLE team_ratings; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT,INSERT,DELETE ON TABLE public.team_ratings TO xedge_model;


--
-- Name: TABLE teams; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT,INSERT ON TABLE public.teams TO xedge_importer;


--
-- Name: COLUMN teams.stadium_id; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT UPDATE(stadium_id) ON TABLE public.teams TO xedge_importer;


--
-- Name: TABLE v_market_probabilities; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT ON TABLE public.v_market_probabilities TO xedge_webapp;


--
-- Name: TABLE v_matches; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT ON TABLE public.v_matches TO xedge_webapp;


--
-- Name: TABLE v_match_probabilities; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT ON TABLE public.v_match_probabilities TO xedge_webapp;


--
-- Name: TABLE v_my_followed_matches; Type: ACL; Schema: public; Owner: xedge_admin
--

GRANT SELECT,INSERT,DELETE ON TABLE public.v_my_followed_matches TO xedge_webapp;


--
-- Name: TABLE football_data; Type: ACL; Schema: staging; Owner: xedge_admin
--

GRANT SELECT,INSERT,DELETE ON TABLE staging.football_data TO xedge_importer;


--
-- Name: TABLE rejected_values; Type: ACL; Schema: staging; Owner: xedge_admin
--

GRANT SELECT,INSERT ON TABLE staging.rejected_values TO xedge_importer;


--
-- Name: TABLE wikidata_stadiums; Type: ACL; Schema: staging; Owner: xedge_admin
--

GRANT SELECT,INSERT,DELETE ON TABLE staging.wikidata_stadiums TO xedge_importer;


--
-- Name: TABLE v_wikidata_stadiums; Type: ACL; Schema: staging; Owner: xedge_admin
--

GRANT SELECT ON TABLE staging.v_wikidata_stadiums TO xedge_importer;


--
-- Name: TABLE wikidata_clubs; Type: ACL; Schema: staging; Owner: xedge_admin
--

GRANT SELECT ON TABLE staging.wikidata_clubs TO xedge_importer;


--
-- Name: TABLE v_club_stadiums; Type: ACL; Schema: staging; Owner: xedge_admin
--

GRANT SELECT ON TABLE staging.v_club_stadiums TO xedge_importer;


--
-- Name: TABLE v_football_data_odds; Type: ACL; Schema: staging; Owner: xedge_admin
--

GRANT SELECT ON TABLE staging.v_football_data_odds TO xedge_importer;


--
-- PostgreSQL database dump complete
--

\unrestrict xedgeddlexport


-- ============================================================================================================
-- Part 3: rights on the database itself (the same as in sql/16_privileges.sql)
-- ============================================================================================================

DO $$
BEGIN
    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO xedge_importer, xedge_model, xedge_webapp', current_database());
    EXECUTE format('GRANT TEMPORARY ON DATABASE %I TO xedge_admin', current_database());
END;
$$;
