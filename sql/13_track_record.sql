-- Track record: how good was each model version, per league, season and market?
-- A materialized view runs its query once and stores the result. Reading it is fast, but it only
-- changes when it is refreshed, so after new predictions or scores it must be refreshed.

CREATE MATERIALIZED VIEW mv_track_record AS
WITH top_probabilities AS (
    -- The highest probability the model gave in each market of each match
    SELECT model_version_id, match_id, market_id, max(probability) AS top_probability
    FROM predictions
    GROUP BY model_version_id, match_id, market_id
),
per_match AS (
    -- One row per settled match, market and model version
    SELECT p.model_version_id, p.match_id, p.market_id,
           count(*) FILTER (WHERE p.probability = t.top_probability) AS top_count,
           bool_or(p.outcome_occurred AND p.probability = t.top_probability) AS top_occurred,
           sum(p.brier_score) AS brier_sum,
           count(*) AS outcome_rows
    FROM predictions p
    JOIN top_probabilities t
      ON t.model_version_id = p.model_version_id AND t.match_id = p.match_id AND t.market_id = p.market_id
    WHERE p.outcome_occurred IS NOT NULL        -- a match that is not played yet cannot be judged
    GROUP BY p.model_version_id, p.match_id, p.market_id
)
SELECT mv.name      AS model_version,
       c.code       AS competition_code,
       s.start_year AS season_start_year,
       s.start_year || '/' || lpad(((s.start_year + 1) % 100)::text, 2, '0') AS season,
       mk.code      AS market_code,
       count(*)     AS matches,
       -- Right when the outcome with the highest probability happened. A tie for the highest
       -- probability counts as wrong: the model did not make one clear pick
       round(avg((pm.top_count = 1 AND pm.top_occurred)::integer), 5) AS accuracy,
       -- Average per outcome row, the same as the 0.22955 of Phase 4
       round(sum(pm.brier_sum) / sum(pm.outcome_rows), 5) AS brier_score,
       now()        AS refreshed_at
FROM per_match pm
JOIN model_versions mv ON mv.model_version_id = pm.model_version_id
JOIN matches m         ON m.match_id = pm.match_id
JOIN competitions c    ON c.competition_id = m.competition_id
JOIN seasons s         ON s.season_id = m.season_id
JOIN markets mk        ON mk.market_id = pm.market_id
GROUP BY mv.name, c.code, s.start_year, mk.code;

COMMENT ON MATERIALIZED VIEW mv_track_record IS 'Stored track record per model version, league, season and market. Only changes when refresh_track_record() runs';
COMMENT ON COLUMN mv_track_record.matches IS 'Number of played matches with a prediction of this model in this market';
COMMENT ON COLUMN mv_track_record.accuracy IS 'Share of matches in which the outcome with the highest probability happened. A tie for the highest probability counts as wrong';
COMMENT ON COLUMN mv_track_record.brier_score IS 'Average Brier score per outcome row. 0 is perfect, lower is better';
COMMENT ON COLUMN mv_track_record.refreshed_at IS 'When the stored result was calculated: everything that changed later is not in it yet';

-- One row per model version, league, season and market. REFRESH ... CONCURRENTLY needs a unique index without a
-- WHERE on plain columns: it compares the new result with the stored one row by row, and must know which row is which.
-- It lives here and not in 18_indexes.sql, because refresh_track_record() cannot work without it.
CREATE UNIQUE INDEX uq_mv_track_record_version_league_season_market
    ON mv_track_record (model_version, competition_code, season_start_year, market_code);

COMMENT ON INDEX uq_mv_track_record_version_league_season_market IS 'Use case 3 (perf/03_track_record_stored.sql): lets refresh_track_record() refresh without blocking readers. Also guarantees one row per version, league, season and market';

-- Calculates the stored track record again. Call it after compute_baseline_v0 and after scores change.
-- CONCURRENTLY: the new result is calculated next to the old one and only the rows that differ are changed, so the
-- web app can keep reading the old result during the refresh. Without it, REFRESH locks the view for readers too.
-- It does not COMMIT: the caller decides.
CREATE PROCEDURE refresh_track_record()
LANGUAGE plpgsql AS $$
BEGIN
    REFRESH MATERIALIZED VIEW CONCURRENTLY mv_track_record;
END;
$$;

COMMENT ON PROCEDURE refresh_track_record() IS 'Refreshes mv_track_record without blocking its readers. Run it after new predictions or corrected scores';
