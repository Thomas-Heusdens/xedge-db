-- Use case 3, as the web app runs it: the track record of one league, read from the materialized view.
-- The same 12 rows as perf/03_track_record_league.sql, which calculates them live, but stored by
-- refresh_track_record(), so nothing is calculated when the page is opened.
SELECT model_version, competition_code, season_start_year, market_code, matches, accuracy, brier_score
FROM mv_track_record
WHERE competition_code = 'E0'
ORDER BY season_start_year, market_code;
