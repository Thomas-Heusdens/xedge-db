-- Tests for the roles in sql/15_roles.sql, the privileges in sql/16_privileges.sql and the row-level
-- security in sql/17_row_level_security.sql.
-- Everything runs in one transaction that is rolled back at the end.
--
-- Three kinds of checks:
--   1. The roles, the owner and PUBLIC, read from the data dictionary.
--   2. The full privilege matrix: every right of every role must be on the expected list, and every right
--      on the list must exist. A forgotten GRANT and one too many are both found.
--   3. Real statements as the login roles: what a role should do works, the rest gives "permission denied".
--   4. Row-level security: two made-up users of the web app each see and change only their own rows.

BEGIN;

-- --- 1a. Roles -------------------------------------------------------------------------

-- Every role exists, only the login roles can log in, and none of them has a right that skips the checks
DO $$
DECLARE
    wrong text;
BEGIN
    SELECT string_agg(t.name, ', ') INTO wrong
    FROM (VALUES ('xedge_admin', false), ('xedge_importer', false), ('xedge_model', false), ('xedge_webapp', false),
                 ('xedge_import_job', true), ('xedge_model_job', true), ('xedge_webapp_app', true)) AS t (name, can_login)
    -- pg_authid instead of pg_roles: pg_roles always shows ******** as the password, set or not
    LEFT JOIN pg_authid r ON r.rolname = t.name
    WHERE r.rolname IS NULL
       OR r.rolcanlogin <> t.can_login
       OR r.rolsuper OR r.rolbypassrls OR r.rolcreaterole OR r.rolcreatedb
       OR r.rolpassword IS NOT NULL;          -- no password stored in Git, so none in the database either
    IF wrong IS NOT NULL THEN
        RAISE EXCEPTION 'missing or wrong roles: %', wrong;
    END IF;
END;
$$;

-- Each login role is a member of exactly its own group, and nobody is a member of xedge_admin
DO $$
DECLARE
    memberships text;
BEGIN
    SELECT string_agg(member.rolname || ' in ' || grp.rolname, ', ' ORDER BY member.rolname) INTO memberships
    FROM pg_auth_members am
    JOIN pg_roles grp    ON grp.oid = am.roleid
    JOIN pg_roles member ON member.oid = am.member
    WHERE grp.rolname LIKE 'xedge\_%' OR member.rolname LIKE 'xedge\_%';
    IF memberships IS DISTINCT FROM
       'xedge_import_job in xedge_importer, xedge_model_job in xedge_model, xedge_webapp_app in xedge_webapp' THEN
        RAISE EXCEPTION 'unexpected memberships: %', memberships;
    END IF;
END;
$$;

-- The web app has its limits, and no other xEdge role has a setting. tests/11_webapp_limits.sh checks that they work
DO $$
DECLARE
    limits text;
BEGIN
    SELECT string_agg(rolname || ' ' || rolconnlimit || ' ' || coalesce(settings, '-'), '; ' ORDER BY rolname) INTO limits
    FROM (SELECT rolname, rolconnlimit, (SELECT string_agg(s, ', ' ORDER BY s) FROM unnest(rolconfig) AS s) AS settings
          FROM pg_roles
          WHERE rolname LIKE 'xedge\_%' AND (rolconnlimit <> -1 OR rolconfig IS NOT NULL)) AS r;
    IF limits IS DISTINCT FROM
       'xedge_webapp_app 50 idle_in_transaction_session_timeout=5s, lock_timeout=1s, statement_timeout=5s, temp_file_limit=50MB' THEN
        RAISE EXCEPTION 'unexpected limits: %', limits;
    END IF;
END;
$$;

-- --- 1b. Owner ---------------------------------------------------------------------------

-- xedge_admin owns every table, view, function and procedure, and the schema staging
DO $$
DECLARE
    wrong text;
BEGIN
    SELECT string_agg(name || ' (' || owner || ')', ', ') INTO wrong
    FROM (SELECT c.oid::regclass::text AS name, pg_get_userbyid(c.relowner) AS owner
          FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
          WHERE n.nspname IN ('public', 'staging')
          UNION ALL
          SELECT p.oid::regprocedure::text, pg_get_userbyid(p.proowner)
          FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname IN ('public', 'staging')
          UNION ALL
          SELECT nspname, pg_get_userbyid(nspowner) FROM pg_namespace WHERE nspname = 'staging') AS o
    WHERE owner <> 'xedge_admin';
    IF wrong IS NOT NULL THEN
        RAISE EXCEPTION 'not owned by xedge_admin: %', wrong;
    END IF;
END;
$$;

-- --- 1c. PUBLIC --------------------------------------------------------------------------

-- PUBLIC is every role, also one made later. A role made now may not connect, look in a schema or run a function
CREATE ROLE xedge_test_stranger LOGIN;

DO $$
DECLARE
    allowed text;
BEGIN
    SELECT string_agg(what, ', ') INTO allowed
    FROM (SELECT 'CONNECT' AS what WHERE has_database_privilege('xedge_test_stranger', current_database(), 'CONNECT')
          UNION ALL
          SELECT 'TEMPORARY' WHERE has_database_privilege('xedge_test_stranger', current_database(), 'TEMPORARY')
          UNION ALL
          SELECT 'USAGE ' || nspname FROM pg_namespace
          WHERE nspname IN ('public', 'staging') AND has_schema_privilege('xedge_test_stranger', oid, 'USAGE')
          UNION ALL
          SELECT 'EXECUTE ' || p.oid::regprocedure FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
          WHERE n.nspname IN ('public', 'staging') AND has_function_privilege('xedge_test_stranger', p.oid, 'EXECUTE')
          UNION ALL
          SELECT 'table ' || c.oid::regclass FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
          WHERE n.nspname IN ('public', 'staging') AND c.relkind IN ('r', 'p', 'v', 'm')
            AND has_table_privilege('xedge_test_stranger', c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
         ) AS t;
    IF allowed IS NOT NULL THEN
        RAISE EXCEPTION 'a new role may already: %', allowed;
    END IF;
END;
$$;

-- --- 1d. Rights on the database -----------------------------------------------------------

-- The three groups (and so their login roles) may connect. Only xedge_admin may make temporary tables: REFRESH ...
-- CONCURRENTLY in refresh_track_record needs one, and that procedure runs as xedge_admin. No program may make them
DO $$
DECLARE
    rights text;
BEGIN
    SELECT string_agg(r.rolname || ' ' || p.privilege, ', ' ORDER BY r.rolname, p.privilege) INTO rights
    FROM pg_roles r
    CROSS JOIN unnest(ARRAY['CONNECT', 'TEMPORARY']) AS p (privilege)
    WHERE r.rolname LIKE 'xedge\_%' AND r.rolname <> 'xedge_test_stranger'
      AND has_database_privilege(r.rolname, current_database(), p.privilege);
    IF rights IS DISTINCT FROM
       'xedge_admin TEMPORARY, xedge_import_job CONNECT, xedge_importer CONNECT, xedge_model CONNECT, '
       'xedge_model_job CONNECT, xedge_webapp CONNECT, xedge_webapp_app CONNECT' THEN
        RAISE EXCEPTION 'unexpected rights on the database: %', rights;
    END IF;
END;
$$;

-- --- 2. Privilege matrix -------------------------------------------------------------------

CREATE TEMP TABLE expected_rights (role text, object text, privilege text) ON COMMIT DROP;

-- Rights on whole tables and views
INSERT INTO expected_rights
SELECT t.role, t.object, trim(p.privilege)
FROM (VALUES
    ('xedge_importer', 'staging.football_data',       'SELECT, INSERT, DELETE'),
    ('xedge_importer', 'staging.wikidata_stadiums',   'SELECT, INSERT, DELETE'),
    ('xedge_importer', 'staging.rejected_values',     'SELECT, INSERT'),
    ('xedge_importer', 'staging.wikidata_clubs',      'SELECT'),
    ('xedge_importer', 'staging.v_football_data_odds','SELECT'),
    ('xedge_importer', 'staging.v_wikidata_stadiums', 'SELECT'),
    ('xedge_importer', 'staging.v_club_stadiums',     'SELECT'),
    ('xedge_importer', 'competitions',                'SELECT'),
    ('xedge_importer', 'seasons',                     'SELECT'),
    ('xedge_importer', 'data_sources',                'SELECT'),
    ('xedge_importer', 'markets',                     'SELECT'),
    ('xedge_importer', 'odds_sources',                'SELECT'),
    ('xedge_importer', 'teams',                       'SELECT, INSERT'),
    ('xedge_importer', 'team_aliases',                'SELECT, INSERT'),
    ('xedge_importer', 'stadiums',                    'SELECT, INSERT'),
    ('xedge_importer', 'matches',                     'SELECT, INSERT'),
    ('xedge_importer', 'match_team_stats',            'SELECT, INSERT'),
    ('xedge_importer', 'odds',                        'SELECT, INSERT'),
    ('xedge_model',    'matches',                     'SELECT'),
    ('xedge_model',    'seasons',                     'SELECT'),
    ('xedge_model',    'markets',                     'SELECT'),
    ('xedge_model',    'outcomes',                    'SELECT'),
    ('xedge_model',    'model_versions',              'SELECT'),
    ('xedge_model',    'data_sources',                'SELECT'),
    ('xedge_model',    'predictions',                 'SELECT, INSERT, DELETE'),
    ('xedge_model',    'team_ratings',                'SELECT, INSERT, DELETE'),
    ('xedge_model',    'mv_track_record',             'SELECT'),
    ('xedge_webapp',   'v_matches',                   'SELECT'),
    ('xedge_webapp',   'v_market_probabilities',      'SELECT'),
    ('xedge_webapp',   'v_match_probabilities',       'SELECT'),
    ('xedge_webapp',   'mv_track_record',             'SELECT'),
    ('xedge_webapp',   'v_my_followed_matches',       'SELECT, INSERT, DELETE'),
    ('xedge_webapp',   'followed_matches',            'SELECT, INSERT, DELETE')    -- limited by RLS, part 4
) AS t (role, object, privileges)
CROSS JOIN LATERAL unnest(string_to_array(t.privileges, ',')) AS p (privilege);

-- Rights on single columns
INSERT INTO expected_rights VALUES
    ('xedge_importer', 'teams.stadium_id',      'UPDATE'),
    ('xedge_importer', 'matches.home_goals',    'UPDATE'),
    ('xedge_importer', 'matches.away_goals',    'UPDATE'),
    ('xedge_importer', 'matches.ht_home_goals', 'UPDATE'),
    ('xedge_importer', 'matches.ht_away_goals', 'UPDATE');

-- Functions and procedures
INSERT INTO expected_rights VALUES
    ('xedge_importer', 'import_season',        'EXECUTE'),
    ('xedge_importer', 'import_stadiums',      'EXECUTE'),
    ('xedge_importer', 'parse_odd',            'EXECUTE'),
    ('xedge_model',    'calculate_elo',        'EXECUTE'),
    ('xedge_model',    'compute_baseline_v0',  'EXECUTE'),
    ('xedge_model',    'refresh_track_record', 'EXECUTE'),
    ('xedge_model',    'elo_expected_score',   'EXECUTE'),
    ('xedge_model',    'did_outcome_occur',    'EXECUTE'),
    ('xedge_webapp',   'implied_probability',  'EXECUTE'),
    ('xedge_webapp',   'remove_margin',        'EXECUTE'),
    ('xedge_webapp',   'did_outcome_occur',    'EXECUTE');

-- What the database really allows the three groups
CREATE TEMP TABLE actual_rights ON COMMIT DROP AS
SELECT r.role, c.oid::regclass::text AS object, p.privilege
FROM (VALUES ('xedge_importer'), ('xedge_model'), ('xedge_webapp')) AS r (role)
CROSS JOIN pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
CROSS JOIN unnest(ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER']) AS p (privilege)
WHERE n.nspname IN ('public', 'staging')
  AND c.relkind IN ('r', 'p', 'v', 'm')
  AND has_table_privilege(r.role, c.oid, p.privilege)
UNION ALL
-- Column rights are stored per column, in attacl. Rights on the whole table are already counted above
SELECT acl.grantee::regrole::text, a.attrelid::regclass::text || '.' || a.attname, acl.privilege_type
FROM pg_attribute a
JOIN pg_class c ON c.oid = a.attrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
CROSS JOIN LATERAL aclexplode(a.attacl) AS acl
WHERE n.nspname IN ('public', 'staging')
UNION ALL
SELECT r.role, p.proname, 'EXECUTE'
FROM (VALUES ('xedge_importer'), ('xedge_model'), ('xedge_webapp')) AS r (role)
CROSS JOIN pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname IN ('public', 'staging')
  AND has_function_privilege(r.role, p.oid, 'EXECUTE');

DO $$
DECLARE
    too_much text;
    missing  text;
BEGIN
    SELECT string_agg(format('%s %s on %s', role, privilege, object), '; ') INTO too_much
    FROM (SELECT * FROM actual_rights EXCEPT SELECT * FROM expected_rights) AS t;
    SELECT string_agg(format('%s %s on %s', role, privilege, object), '; ') INTO missing
    FROM (SELECT * FROM expected_rights EXCEPT SELECT * FROM actual_rights) AS t;
    IF too_much IS NOT NULL OR missing IS NOT NULL THEN
        RAISE EXCEPTION 'rights that should not exist: %. Rights that are missing: %', too_much, missing;
    END IF;
END;
$$;

-- A login role gets the rights of its group, and only those
DO $$
BEGIN
    IF NOT has_table_privilege('xedge_webapp_app', 'v_matches', 'SELECT')
       OR has_table_privilege('xedge_webapp_app', 'matches', 'SELECT')
       OR NOT has_table_privilege('xedge_import_job', 'odds', 'INSERT')
       OR NOT has_function_privilege('xedge_model_job', 'refresh_track_record()', 'EXECUTE') THEN
        RAISE EXCEPTION 'a login role does not get exactly the rights of its group';
    END IF;
END;
$$;

-- --- 3. Real statements as the login roles ----------------------------------------------

-- as_role() runs a statement as a role, and it must work: an error stops the test
CREATE PROCEDURE pg_temp.as_role(p_role text, p_statement text)
LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE format('SET ROLE %I', p_role);
    EXECUTE p_statement;
    RESET ROLE;
END;
$$;

-- must_be_denied() runs a statement as a role, and it must be refused with "permission denied"
-- (SQLSTATE 42501). Any other error, or no error, stops the test.
CREATE PROCEDURE pg_temp.must_be_denied(p_role text, p_statement text)
LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE format('SET ROLE %I', p_role);
    BEGIN
        EXECUTE p_statement;
    EXCEPTION WHEN insufficient_privilege THEN
        RESET ROLE;
        RETURN;
    END;
    RESET ROLE;
    RAISE EXCEPTION '% was allowed to: %', p_role, p_statement;
END;
$$;

-- The owner adds a league and two seasons: the importer may not
INSERT INTO competitions (code, name, country) VALUES ('TEST', 'Test League', 'Testland');
INSERT INTO seasons (start_year) VALUES (2098), (2099);

-- Importer: fill staging and import, like load_football_data.sh
CALL pg_temp.as_role('xedge_import_job', $$
    INSERT INTO staging.football_data
        (start_year, league_code, line_number, "Div", "Date", "Time", "HomeTeam", "AwayTeam", "FTHG", "FTAG", "HTHG", "HTAG")
    VALUES (2098, 'TEST', 2, 'TEST', '08/08/2098', '15:00', 'Test A', 'Test B', '1', '1', '0', '0'),
           (2099, 'TEST', 2, 'TEST', '08/08/2099', '15:00', 'Test A', 'Test B', '2', '1', '1', '0')$$);
CALL pg_temp.as_role('xedge_import_job', $$CALL import_season(2098, 'TEST')$$);
CALL pg_temp.as_role('xedge_import_job', $$CALL import_season(2099, 'TEST')$$);

CALL pg_temp.must_be_denied('xedge_import_job', $$INSERT INTO seasons (start_year) VALUES (2097)$$);
CALL pg_temp.must_be_denied('xedge_import_job', $$UPDATE matches SET match_date = match_date + 1 WHERE season_id < 0$$);
CALL pg_temp.must_be_denied('xedge_import_job', $$DELETE FROM odds WHERE match_id < 0$$);
CALL pg_temp.must_be_denied('xedge_import_job', $$TRUNCATE staging.football_data$$);
CALL pg_temp.must_be_denied('xedge_import_job', $$SELECT count(*) FROM predictions$$);
CALL pg_temp.must_be_denied('xedge_import_job', $$CALL compute_baseline_v0()$$);

-- Model: Elo, the baseline and the refresh, in the order of the setup steps. The baseline predicts
-- the 2099 match from the 2098 draw, so all three 1X2 outcomes get a probability
CALL pg_temp.as_role('xedge_model_job', $$CALL calculate_elo()$$);
CALL pg_temp.as_role('xedge_model_job', $$CALL compute_baseline_v0()$$);
CALL pg_temp.as_role('xedge_model_job', $$CALL refresh_track_record()$$);

CALL pg_temp.must_be_denied('xedge_model_job', $$UPDATE matches SET home_goals = 9 WHERE season_id < 0$$);
CALL pg_temp.must_be_denied('xedge_model_job', $$INSERT INTO odds_sources (code, name) VALUES ('X', 'X')$$);
CALL pg_temp.must_be_denied('xedge_model_job', $$SELECT count(*) FROM odds$$);
CALL pg_temp.must_be_denied('xedge_model_job', $$CALL import_stadiums()$$);
CALL pg_temp.must_be_denied('xedge_model_job', $$REFRESH MATERIALIZED VIEW mv_track_record$$);

-- Importer corrects the 2099 score from 2-1 (half-time 1-0) to 0-1 (half-time 0-0). It has no right on
-- predictions, but the trigger runs as the owner (SECURITY DEFINER), so the predictions follow the new score
CALL pg_temp.must_be_denied('xedge_import_job', $$UPDATE predictions SET probability = 0.99 WHERE match_id < 0$$);
CALL pg_temp.as_role('xedge_import_job', $$
    UPDATE matches SET home_goals = 0, ht_home_goals = 0
    WHERE match_date = DATE '2099-08-08' AND competition_id = (SELECT competition_id FROM competitions WHERE code = 'TEST')$$);

DO $$
DECLARE
    settled text;
BEGIN
    SELECT string_agg(p.outcome_code || '=' || p.outcome_occurred, ' ' ORDER BY p.outcome_code) INTO settled
    FROM predictions p
    JOIN matches m      ON m.match_id = p.match_id
    JOIN competitions c ON c.competition_id = m.competition_id
    JOIN markets mk     ON mk.market_id = p.market_id
    WHERE c.code = 'TEST' AND mk.code = '1X2';
    IF settled IS DISTINCT FROM 'A=true D=false H=false' THEN
        RAISE EXCEPTION 'after the correction to 0-1 expected A=true D=false H=false, got %', settled;
    END IF;
END;
$$;

-- Web app: the views, never the tables
CALL pg_temp.as_role('xedge_webapp_app', $$SELECT count(*) FROM v_matches WHERE competition_code = 'TEST'$$);
CALL pg_temp.as_role('xedge_webapp_app', $$SELECT model_probability, b365_probability FROM v_match_probabilities WHERE competition_code = 'TEST'$$);
CALL pg_temp.as_role('xedge_webapp_app', $$SELECT margin_free_probability FROM v_market_probabilities WHERE match_id < 0$$);
CALL pg_temp.as_role('xedge_webapp_app', $$SELECT accuracy FROM mv_track_record WHERE competition_code = 'TEST'$$);

CALL pg_temp.must_be_denied('xedge_webapp_app', $$SELECT count(*) FROM matches$$);
CALL pg_temp.must_be_denied('xedge_webapp_app', $$SELECT count(*) FROM app_users$$);
CALL pg_temp.must_be_denied('xedge_webapp_app', $$SELECT count(*) FROM staging.football_data$$);
CALL pg_temp.must_be_denied('xedge_webapp_app', $$UPDATE v_my_followed_matches SET match_id = match_id$$);
CALL pg_temp.must_be_denied('xedge_webapp_app', $$CALL refresh_track_record()$$);
CALL pg_temp.must_be_denied('xedge_webapp_app', $$CREATE TABLE my_own_table (id integer)$$);
CALL pg_temp.must_be_denied('xedge_webapp_app', $$CREATE TEMP TABLE my_temp_table (id integer)$$);

-- No program can store large objects, or lift a hard limit
CALL pg_temp.must_be_denied('xedge_webapp_app', $$SELECT lo_from_bytea(0, 'x')$$);
CALL pg_temp.must_be_denied('xedge_webapp_app', $$SELECT lo_create(0)$$);
CALL pg_temp.must_be_denied('xedge_import_job', $$SELECT lo_creat(-1)$$);
CALL pg_temp.must_be_denied('xedge_webapp_app', $$SET temp_file_limit = -1$$);
CALL pg_temp.must_be_denied('xedge_webapp_app', $$ALTER ROLE xedge_webapp_app CONNECTION LIMIT -1$$);

-- --- 4. Row-level security ------------------------------------------------------------

-- RLS is on for followed_matches only, with exactly one policy, and the view reads with the rights of its user
DO $$
BEGIN
    IF (SELECT string_agg(c.relname, ', ') FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname IN ('public', 'staging') AND c.relrowsecurity) IS DISTINCT FROM 'followed_matches' THEN
        RAISE EXCEPTION 'row-level security must be on for followed_matches only';
    END IF;
    IF (SELECT string_agg(tablename || '.' || policyname || ' for ' || array_to_string(roles, ','), ', ') FROM pg_policies)
       IS DISTINCT FROM 'followed_matches.pol_followed_matches_own_rows for xedge_webapp' THEN
        RAISE EXCEPTION 'unexpected policies';
    END IF;
    IF NOT (SELECT 'security_invoker=true' = ANY (reloptions) FROM pg_class WHERE oid = 'v_my_followed_matches'::regclass) THEN
        RAISE EXCEPTION 'v_my_followed_matches must be security_invoker, or the policy does not count through it';
    END IF;
END;
$$;

-- must_break_policy() runs a statement as a role, and RLS must refuse the new row
CREATE PROCEDURE pg_temp.must_break_policy(p_role text, p_statement text)
LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE format('SET ROLE %I', p_role);
    BEGIN
        EXECUTE p_statement;
    EXCEPTION WHEN insufficient_privilege THEN
        RESET ROLE;
        IF SQLERRM NOT LIKE '%row-level security policy%' THEN
            RAISE EXCEPTION 'expected the policy to refuse, got: %', SQLERRM;
        END IF;
        RETURN;
    END;
    RESET ROLE;
    RAISE EXCEPTION 'the policy did not refuse: %', p_statement;
END;
$$;

-- Two made-up users, made by the owner. Anna follows both TEST matches, Ben one of them
INSERT INTO app_users (email, display_name) VALUES ('anna@test.invalid', 'Test Anna'), ('ben@test.invalid', 'Test Ben');
CREATE TEMP TABLE test_ids ON COMMIT DROP AS
SELECT (SELECT user_id FROM app_users WHERE email = 'anna@test.invalid') AS anna,
       (SELECT user_id FROM app_users WHERE email = 'ben@test.invalid') AS ben,
       (SELECT m.match_id FROM matches m JOIN competitions c USING (competition_id)
        WHERE c.code = 'TEST' AND m.match_date = DATE '2098-08-08') AS match_2098,
       (SELECT m.match_id FROM matches m JOIN competitions c USING (competition_id)
        WHERE c.code = 'TEST' AND m.match_date = DATE '2099-08-08') AS match_2099;
GRANT SELECT ON test_ids TO xedge_webapp, xedge_admin;      -- a temporary table, gone at the ROLLBACK
INSERT INTO followed_matches (user_id, match_id)
SELECT anna, match_2098 FROM test_ids UNION ALL
SELECT anna, match_2099 FROM test_ids UNION ALL
SELECT ben,  match_2098 FROM test_ids;

-- count_rows() counts the rows a role sees with a query
CREATE FUNCTION pg_temp.count_rows(p_role text, p_query text) RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
    found bigint;
BEGIN
    EXECUTE format('SET ROLE %I', p_role);
    EXECUTE 'SELECT count(*) FROM (' || p_query || ') AS q' INTO found;
    RESET ROLE;
    RETURN found;
END;
$$;

-- Anna is logged in: 2 rows, directly in the table and through the view. The real data has no followed
-- matches, so any other row would belong to somebody else
SELECT set_config('xedge.user_id', (SELECT anna::text FROM test_ids), true);
DO $$
BEGIN
    IF pg_temp.count_rows('xedge_webapp_app', 'SELECT * FROM followed_matches') <> 2
       OR pg_temp.count_rows('xedge_webapp_app', 'SELECT * FROM v_my_followed_matches') <> 2
       OR pg_temp.count_rows('xedge_webapp_app', 'SELECT * FROM followed_matches f JOIN test_ids t ON f.user_id = t.ben') <> 0 THEN
        RAISE EXCEPTION 'Anna must see her 2 rows and none of Ben';
    END IF;
END;
$$;

-- Anna cannot add a row for Ben, not even with his number written out
CALL pg_temp.must_break_policy('xedge_webapp_app', $$INSERT INTO followed_matches (user_id, match_id) SELECT ben, match_2099 FROM test_ids$$);

-- She deletes "everything": only her own rows go, Ben keeps his
CALL pg_temp.as_role('xedge_webapp_app', $$DELETE FROM followed_matches$$);
DO $$
BEGIN
    IF (SELECT count(*) FROM followed_matches f JOIN test_ids t ON f.user_id = t.anna) <> 0
       OR (SELECT count(*) FROM followed_matches f JOIN test_ids t ON f.user_id = t.ben) <> 1 THEN
        RAISE EXCEPTION 'DELETE without WHERE must remove only the rows of Anna';
    END IF;
END;
$$;

-- Through the view, without a user_id: the default fills in Anna
CALL pg_temp.as_role('xedge_webapp_app', $$INSERT INTO v_my_followed_matches (match_id) SELECT match_2099 FROM test_ids$$);
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM followed_matches f JOIN test_ids t ON f.user_id = t.anna AND f.match_id = t.match_2099) THEN
        RAISE EXCEPTION 'the insert through the view did not add the row for Anna';
    END IF;
END;
$$;

-- Nobody logged in: no rows, and nothing can be added
SELECT set_config('xedge.user_id', '', true);
DO $$
BEGIN
    IF pg_temp.count_rows('xedge_webapp_app', 'SELECT * FROM followed_matches') <> 0 THEN
        RAISE EXCEPTION 'without a user the web app must see no rows';
    END IF;
END;
$$;
CALL pg_temp.must_break_policy('xedge_webapp_app', $$INSERT INTO followed_matches (user_id, match_id) SELECT anna, match_2098 FROM test_ids$$);

-- The owner is not limited by the policy: it sees the rows of both users
DO $$
BEGIN
    IF pg_temp.count_rows('xedge_admin', 'SELECT * FROM followed_matches f JOIN test_ids t ON f.user_id IN (t.anna, t.ben)') <> 2 THEN
        RAISE EXCEPTION 'the owner must see the rows of every user';
    END IF;
END;
$$;

ROLLBACK;
