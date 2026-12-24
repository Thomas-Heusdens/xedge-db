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
