-- The followed matches of the user who is logged in to the web app.
-- The web app says who that is, once per transaction or session:
--     SELECT set_config('xedge.user_id', '42', true);
-- This view is a convenience and an integrity rule, not the security itself: whoever may use the view can
-- also change the setting. Who may read and change which rows is decided in Phase 6 (roles and RLS).

CREATE VIEW v_my_followed_matches AS
SELECT user_id, match_id, followed_at
FROM followed_matches
-- NULLIF: after a RESET the setting is an empty string, which is not a number. NULL then shows no rows
WHERE user_id = NULLIF(current_setting('xedge.user_id', true), '')::integer
-- Every row written through the view must still be visible in it: nobody adds or moves a row to another user
WITH CHECK OPTION;

-- One table and no joins, so PostgreSQL passes INSERT, UPDATE and DELETE on to followed_matches.
-- The default lets the web app insert only the match_id.
ALTER VIEW v_my_followed_matches
    ALTER COLUMN user_id SET DEFAULT NULLIF(current_setting('xedge.user_id', true), '')::integer;

COMMENT ON VIEW v_my_followed_matches IS 'Followed matches of the user in the setting xedge.user_id. Rows can be added and deleted through it, but only for that user (WITH CHECK OPTION)';
COMMENT ON COLUMN v_my_followed_matches.user_id IS 'Filled in from xedge.user_id when it is left out';
