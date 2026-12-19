-- Extra indexes, each for one use case of the web app in perf/.
-- The primary keys and unique constraints already have an index of their own (sql/01_schema.sql). An index here is
-- only kept when it made its use case faster; the measurements, and the indexes that were tried and dropped, are in
-- docs/performance.md. tests/09_indexes.sql fails when an index exists that is not on its list.
--
-- An index belongs to the owner of its table (xedge_admin), so it needs no ALTER ... OWNER and no GRANT.
-- These indexes are created before the data is loaded, so the import keeps them up to date row by row. The cost
-- of that is measured in docs/performance.md.

-- Use case 2, the matchday page: one league on one day (perf/02_matchday.sql).
-- Equality on both columns, so the order does not matter for this query. The league comes first because it also
-- serves the foreign key fk_matches_competition_id and a league page over a range of dates.
CREATE INDEX ix_matches_competition_date ON matches (competition_id, match_date);

COMMENT ON INDEX ix_matches_competition_date IS 'Use case 2 (perf/02_matchday.sql): the matches of one league on one day. Measured in docs/performance.md';

-- Use case 1, the team page: one team in one season (perf/01_team_season.sql).
-- The team is filtered on its name in the joined teams table, so no index on matches can use it. The season can:
-- a season is one seventh of the matches, but they were loaded season by season and sit in neighbouring pages.
CREATE INDEX ix_matches_season ON matches (season_id);

COMMENT ON INDEX ix_matches_season IS 'Use case 1 (perf/01_team_season.sql): the matches of one season, stored next to each other. Measured in docs/performance.md';

-- Use case 5, the records page: the matches with the most goals (perf/05_most_goals.sql).
-- An expression index: it stores the result of home_goals + away_goals, sorted, instead of the columns themselves.
-- The planner reads it from the highest total down and stops after 20 rows, so nothing has to be added up or sorted.
-- It is only used when the query has exactly the same expression. An index on (home_goals, away_goals) is sorted on
-- the home goals, not on the total, so it does not help (tried, docs/performance.md).
CREATE INDEX ix_matches_total_goals ON matches ((home_goals + away_goals), match_date);

COMMENT ON INDEX ix_matches_total_goals IS 'Use case 5 (perf/05_most_goals.sql): the matches with the most goals, newest first. Measured in docs/performance.md';
