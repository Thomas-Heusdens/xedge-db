-- Tests for the roles in sql/15_roles.sql.
-- Everything runs in one transaction that is rolled back at the end.

BEGIN;

-- --- Roles -----------------------------------------------------------------------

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

ROLLBACK;
