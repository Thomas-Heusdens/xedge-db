-- Use case 3: the track record of one league.
-- A visitor asks how good the model was in one league, per season and market. This is the query of
-- mv_track_record, calculated live over all predictions and limited to one league, so it shows what the
-- materialized view saves. The web app itself reads mv_track_record.
-- Example: the Premier League (6 seasons with predictions, 2 markets: 12 rows).
WITH top_probabilities AS (
    SELECT model_version_id, match_id, market_id, max(probability) AS top_probability
    FROM predictions
    GROUP BY model_version_id, match_id, market_id
),
per_match AS (
    SELECT p.model_version_id, p.match_id, p.market_id,
           count(*) FILTER (WHERE p.probability = t.top_probability) AS top_count,
           bool_or(p.outcome_occurred AND p.probability = t.top_probability) AS top_occurred,
           sum(p.brier_score) AS brier_sum,
           count(*) AS outcome_rows
    FROM predictions p
    JOIN top_probabilities t
      ON t.model_version_id = p.model_version_id AND t.match_id = p.match_id AND t.market_id = p.market_id
    WHERE p.outcome_occurred IS NOT NULL
    GROUP BY p.model_version_id, p.match_id, p.market_id
)
SELECT mv.name AS model_version, c.code AS competition_code, s.start_year AS season_start_year, mk.code AS market_code,
       count(*) AS matches,
       round(avg((pm.top_count = 1 AND pm.top_occurred)::integer), 5) AS accuracy,
       round(sum(pm.brier_sum) / sum(pm.outcome_rows), 5) AS brier_score
FROM per_match pm
JOIN model_versions mv ON mv.model_version_id = pm.model_version_id
JOIN matches m         ON m.match_id = pm.match_id
JOIN competitions c    ON c.competition_id = m.competition_id
JOIN seasons s         ON s.season_id = m.season_id
JOIN markets mk        ON mk.market_id = pm.market_id
WHERE c.code = 'E0'
GROUP BY mv.name, c.code, s.start_year, mk.code
ORDER BY s.start_year, mk.code;
