-- Row-level security on followed_matches: a user of the web app sees and changes only their own rows.
--
-- GRANT decides per table, RLS decides per row. With RLS on, PostgreSQL adds the policy below as a hidden
-- WHERE to every query on the table, so even a careless query or view cannot show another user's rows.
--
-- Who is the user? The web app logs its users in itself and connects with one role for all of them.
-- Per transaction it says which user it works for:
--     SELECT set_config('xedge.user_id', '42', true);
-- The database trusts the web app with this setting: a role that may set it could also set another
-- number. RLS protects against a mistake in a query or view, not against a web app that lies.
-- The owner xedge_admin is not limited by RLS, so it can still see and repair every row.

ALTER TABLE followed_matches ENABLE ROW LEVEL SECURITY;

-- USING: which existing rows the web app may see, change or delete.
-- WITH CHECK: which new rows it may write. The same rule, so it cannot add a row for somebody else.
-- NULLIF: after a RESET the setting is an empty string. NULL then matches no row at all.
CREATE POLICY pol_followed_matches_own_rows ON followed_matches
    FOR ALL
    TO xedge_webapp
    USING (user_id = NULLIF(current_setting('xedge.user_id', true), '')::integer)
    WITH CHECK (user_id = NULLIF(current_setting('xedge.user_id', true), '')::integer);

COMMENT ON POLICY pol_followed_matches_own_rows ON followed_matches IS
    'The web app sees, adds and deletes only the followed matches of the user in the setting xedge.user_id';

-- A view normally reads its tables with the rights of its owner. The owner is not limited by RLS, so the
-- policy would not count through the view. security_invoker: the view reads with the rights of the role
-- that uses it, so the policy applies through the view as well.
ALTER VIEW v_my_followed_matches SET (security_invoker = true);

-- With security_invoker the web app needs the rights on the table itself. That is safe now: the policy
-- limits every row it reads or writes, directly or through the view. No UPDATE: a follow is added or removed.
GRANT SELECT, INSERT, DELETE ON followed_matches TO xedge_webapp;
