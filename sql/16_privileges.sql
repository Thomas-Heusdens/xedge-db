-- Privileges: every role gets only what it needs (least privilege).
-- The roles are made in 15_roles.sql. A summary of who may do what is in docs/security.md.

-- --- 1. Owner -------------------------------------------------------------------------
-- The files before this one ran as the superuser postgres, so it owns everything. A superuser skips every
-- check, row-level security included, and so does everything that runs with its rights, like a view.
-- xedge_admin takes over every table, view, function and procedure. It cannot log in.
-- Indexes, sequences of identity columns, triggers and policies follow their table by themselves.
-- A file after this one that makes a new object must give it to xedge_admin too: tests/08_security.sql checks it.

ALTER SCHEMA staging OWNER TO xedge_admin;

DO $$
DECLARE
    obj record;
BEGIN
    FOR obj IN
        SELECT c.oid::regclass AS name,
               CASE c.relkind WHEN 'v' THEN 'VIEW' WHEN 'm' THEN 'MATERIALIZED VIEW' ELSE 'TABLE' END AS kind
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('public', 'staging')
          AND c.relkind IN ('r', 'p', 'v', 'm')
    LOOP
        EXECUTE format('ALTER %s %s OWNER TO xedge_admin', obj.kind, obj.name);
    END LOOP;

    FOR obj IN
        SELECT p.oid::regprocedure AS name,
               CASE p.prokind WHEN 'p' THEN 'PROCEDURE' ELSE 'FUNCTION' END AS kind
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname IN ('public', 'staging')
    LOOP
        EXECUTE format('ALTER %s %s OWNER TO xedge_admin', obj.kind, obj.name);
    END LOOP;
END;
$$;

-- --- 2. Nothing for everybody ---------------------------------------------------------
-- PUBLIC means every role, also one made later. By default PostgreSQL lets PUBLIC connect to a new
-- database, make temporary tables in it, use the schema public and run every function.

DO $$
BEGIN
    -- The name of the database comes from .env, so it is filled in here
    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO xedge_importer, xedge_model, xedge_webapp', current_database());
    -- REFRESH MATERIALIZED VIEW CONCURRENTLY puts the difference between the old and the new result in a temporary
    -- table. refresh_track_record runs as xedge_admin (SECURITY DEFINER, part 6), so only xedge_admin gets TEMPORARY.
    -- Nobody can log in as xedge_admin and it has no members, so no program can make temporary tables itself.
    EXECUTE format('GRANT TEMPORARY ON DATABASE %I TO xedge_admin', current_database());
END;
$$;

REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA staging FROM PUBLIC;

-- PostgreSQL can also store files, called large objects, and lets every role make them. xEdge does not use them, and
-- a hacked program could fill the disk with them. These are the three functions that make a new one.
REVOKE EXECUTE ON FUNCTION pg_catalog.lo_creat(integer), pg_catalog.lo_create(oid),
                           pg_catalog.lo_from_bytea(oid, bytea) FROM PUBLIC;

-- USAGE on a schema = may look inside it. Without it, the rights on its tables are of no use.
-- xedge_admin needs it for the functions that run with its rights (part 6): the schema public belongs
-- to the database owner, not to xedge_admin.
GRANT USAGE ON SCHEMA public TO xedge_admin, xedge_importer, xedge_model, xedge_webapp;
GRANT USAGE ON SCHEMA staging TO xedge_importer;

-- --- 3. Importer ----------------------------------------------------------------------
-- load_football_data.sh and load_wikidata.sh: empty and fill staging, then import_season and import_stadiums.
-- A procedure runs with the rights of the role that calls it, so the importer needs every table the
-- procedures read or write. The lookup tables (leagues, seasons, markets, sources) are only read:
-- a new league or season is added by the owner.

GRANT SELECT, INSERT, DELETE ON staging.football_data, staging.wikidata_stadiums TO xedge_importer;
GRANT SELECT, INSERT         ON staging.rejected_values TO xedge_importer;
GRANT SELECT ON staging.wikidata_clubs, staging.v_football_data_odds,
                staging.v_wikidata_stadiums, staging.v_club_stadiums TO xedge_importer;

GRANT SELECT ON competitions, seasons, data_sources, markets, odds_sources TO xedge_importer;
GRANT SELECT, INSERT ON teams, team_aliases, stadiums, matches, match_team_stats, odds TO xedge_importer;

-- Only these columns may change: linking a team to its stadium, and correcting a score.
-- Changing a team name or the date of a match stays with the owner.
GRANT UPDATE (stadium_id) ON teams TO xedge_importer;
GRANT UPDATE (home_goals, away_goals, ht_home_goals, ht_away_goals) ON matches TO xedge_importer;

GRANT EXECUTE ON PROCEDURE import_season(integer, text), import_stadiums() TO xedge_importer;
GRANT EXECUTE ON FUNCTION parse_odd(text) TO xedge_importer;     -- used by staging.v_football_data_odds

-- --- 4. Model -------------------------------------------------------------------------
-- calculate_elo, compute_baseline_v0 and refresh_track_record. It reads results, never changes them.

GRANT SELECT ON matches, seasons, markets, outcomes, model_versions, data_sources TO xedge_model;
GRANT SELECT, INSERT, DELETE ON predictions, team_ratings TO xedge_model;
GRANT SELECT ON mv_track_record TO xedge_model;

GRANT EXECUTE ON PROCEDURE calculate_elo(), compute_baseline_v0(), refresh_track_record() TO xedge_model;
-- calculate_elo calls elo_expected_score. The trigger on predictions calls did_outcome_occur with the
-- rights of the role that writes the prediction. A trigger function itself needs no EXECUTE right.
GRANT EXECUTE ON FUNCTION elo_expected_score(numeric, numeric),
                          did_outcome_occur(text, text, integer, integer) TO xedge_model;

-- --- 5. Web app -----------------------------------------------------------------------
-- Only views, never the tables behind them (course 4.3). A view reads its tables with the rights of its
-- owner, so SELECT on the view is enough. A function in a view is different: it runs with the rights
-- of the role that reads the view, so the web app needs EXECUTE on those three.

GRANT SELECT ON v_matches, v_market_probabilities, v_match_probabilities, mv_track_record TO xedge_webapp;
GRANT SELECT, INSERT, DELETE ON v_my_followed_matches TO xedge_webapp;
GRANT EXECUTE ON FUNCTION implied_probability(numeric),
                          remove_margin(numeric, numeric[], integer),
                          did_outcome_occur(text, text, integer, integer) TO xedge_webapp;

-- --- 6. Functions that run with the rights of their owner ------------------------------
-- SECURITY DEFINER: the function runs as xedge_admin, whoever calls it. The caller only gets this one
-- action, not the rights behind it. search_path is fixed, so a caller cannot slip in his own table or
-- function with the same name; pg_temp last, so temporary objects are never found first.

-- A corrected score settles the predictions again. Without this the importer would need UPDATE on
-- predictions, and could then also change the probabilities of the model.
ALTER FUNCTION settle_match_predictions() SECURITY DEFINER SET search_path = public, pg_temp;

-- REFRESH MATERIALIZED VIEW is only allowed for the owner. The model may run this one refresh, and
-- nothing else as the owner.
ALTER PROCEDURE refresh_track_record() SECURITY DEFINER SET search_path = public, pg_temp;
