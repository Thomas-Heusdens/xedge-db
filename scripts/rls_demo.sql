-- Demo of the row-level security on followed_matches (sql/17_row_level_security.sql).
-- Two made-up users of the web app, Anna and Ben, follow a few real matches. Logged in as one of them,
-- the web app sees and changes only that user's rows, whatever query it sends.
-- Everything happens in one transaction that is rolled back, so no user or row is left behind.
--
-- Run it after loading the data, as the superuser (it acts as the owner and as the web app):
--     docker compose exec -T db psql -X -U postgres -d xedge < scripts/rls_demo.sql

\set ON_ERROR_STOP on
\set QUIET on
\pset footer off

\echo
\echo '=== 0. Before the demo: rows in the user tables'
SELECT (SELECT count(*) FROM app_users) AS app_users, (SELECT count(*) FROM followed_matches) AS followed_matches;
-- Remembered in settings, so the check at the end can compare
SELECT set_config('demo.users_before', (SELECT count(*) FROM app_users)::text, false),
       set_config('demo.follows_before', (SELECT count(*) FROM followed_matches)::text, false)
\gset

BEGIN;

-- try() runs a statement that may be refused, and shows the answer as a normal result instead of
-- stopping the demo. It exists only in this session and disappears at the ROLLBACK.
CREATE FUNCTION pg_temp.try(p_statement text) RETURNS text
LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE p_statement;
    RETURN 'allowed';
EXCEPTION WHEN insufficient_privilege THEN
    RETURN 'refused: ' || SQLERRM;
END;
$$;

\echo '=== 1. The owner adds Anna and Ben. Anna follows 2 matches, Ben 1 of them and 1 other'
INSERT INTO app_users (email, display_name)
VALUES ('anna@demo.invalid', 'Anna'), ('ben@demo.invalid', 'Ben');
SELECT (SELECT user_id FROM app_users WHERE email = 'anna@demo.invalid') AS anna,
       (SELECT user_id FROM app_users WHERE email = 'ben@demo.invalid') AS ben
\gset
-- The three most recent Belgian matches
SELECT m[1] AS m1, m[2] AS m2, m[3] AS m3
FROM (SELECT array_agg(match_id ORDER BY match_date DESC, match_id) AS m
      FROM (SELECT match_id, match_date FROM v_matches WHERE competition_code = 'B1'
            ORDER BY match_date DESC, match_id LIMIT 3) AS recent) AS t
\gset
INSERT INTO followed_matches (user_id, match_id)
VALUES (:anna, :m1), (:anna, :m2), (:ben, :m2), (:ben, :m3);

SELECT u.display_name AS user_name, f.user_id, v.home_team || ' - ' || v.away_team AS match
FROM followed_matches f
JOIN app_users u ON u.user_id = f.user_id
JOIN v_matches v ON v.match_id = f.match_id
ORDER BY u.display_name, v.match_date DESC;

\echo '=== 2. The web app logs Anna in and reads the whole table, without WHERE: only her 2 rows'
SET ROLE xedge_webapp_app;
SELECT set_config('xedge.user_id', :'anna', true) AS logged_in_user_id;
SELECT f.user_id, v.home_team || ' - ' || v.away_team AS match
FROM followed_matches f JOIN v_matches v ON v.match_id = f.match_id;

\echo '=== 3. Anna asks for the rows of Ben by his number: the policy hides them'
SELECT count(*) AS rows_of_ben_seen FROM followed_matches WHERE user_id = :ben;

\echo '=== 4. Anna tries to add a row for Ben'
SELECT pg_temp.try(format('INSERT INTO followed_matches (user_id, match_id) VALUES (%s, %s)', :ben, :m1)) AS answer;

\echo '=== 5. Why v_my_followed_matches uses security_invoker'
RESET ROLE;
-- A careless view without WHERE, made by the owner and given to the web app
CREATE VIEW v_demo_all_follows AS SELECT * FROM followed_matches;
ALTER VIEW v_demo_all_follows OWNER TO xedge_admin;
GRANT SELECT ON v_demo_all_follows TO xedge_webapp;
SET ROLE xedge_webapp_app;
-- A normal view reads with the rights of its owner, and the owner is not limited by the policy
SELECT 'owner (normal view)' AS careless_view_reads_as, count(*) AS rows_seen_by_anna FROM v_demo_all_follows;
RESET ROLE;
ALTER VIEW v_demo_all_follows SET (security_invoker = true);
SET ROLE xedge_webapp_app;
-- security_invoker: it reads with the rights of the web app, so the policy counts again
SELECT 'web app (security_invoker)' AS careless_view_reads_as, count(*) AS rows_seen_by_anna FROM v_demo_all_follows;

\echo '=== 6. Anna deletes "everything", without WHERE: only her own 2 rows go'
WITH deleted AS (DELETE FROM followed_matches RETURNING user_id)
SELECT user_id, count(*) AS rows_deleted FROM deleted GROUP BY user_id;

\echo '=== 7. The web app logs Ben in: his 2 rows are still there'
SELECT set_config('xedge.user_id', :'ben', true) AS logged_in_user_id;
SELECT f.user_id, v.home_team || ' - ' || v.away_team AS match
FROM v_my_followed_matches f JOIN v_matches v ON v.match_id = f.match_id;

\echo '=== 8. Nobody logged in: the web app sees nothing and can add nothing'
SELECT set_config('xedge.user_id', '', true) AS logged_in_user_id;
SELECT count(*) AS rows_seen FROM followed_matches;
SELECT pg_temp.try(format('INSERT INTO followed_matches (user_id, match_id) VALUES (%s, %s)', :anna, :m3)) AS answer;
RESET ROLE;

ROLLBACK;

\echo '=== 9. After the ROLLBACK: nothing is left behind'
SELECT (SELECT count(*) FROM app_users) AS app_users, (SELECT count(*) FROM followed_matches) AS followed_matches,
       to_regclass('v_demo_all_follows') IS NULL AS demo_view_gone;

DO $$
BEGIN
    IF (SELECT count(*) FROM app_users) <> current_setting('demo.users_before')::bigint
       OR (SELECT count(*) FROM followed_matches) <> current_setting('demo.follows_before')::bigint
       OR to_regclass('v_demo_all_follows') IS NOT NULL THEN
        RAISE EXCEPTION 'the demo left rows or objects behind';
    END IF;
END;
$$;
\echo 'Demo passed: every step ran and nothing is left behind.'
