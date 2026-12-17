-- Baseline model v0: the probability of an outcome is how often it happened before in that league.

-- Calculates all v0 predictions again. Deleting the old ones first is needed, because one corrected
-- score changes the predictions of all later seasons. It does not COMMIT: the caller decides.
CREATE PROCEDURE compute_baseline_v0()
LANGUAGE plpgsql AS $$
DECLARE
    v_model_version_id model_versions.model_version_id%TYPE;
BEGIN
    SELECT model_version_id INTO STRICT v_model_version_id FROM model_versions WHERE name = 'v0';

    DELETE FROM predictions WHERE model_version_id = v_model_version_id;

    -- 1. Count per league and season how many matches were played, and how often each outcome happened
    WITH season_counts AS (
        SELECT m.competition_id, s.start_year, o.market_id, o.outcome_code,
               count(*) AS played,
               count(*) FILTER (WHERE did_outcome_occur(mk.code, o.outcome_code, m.home_goals, m.away_goals)) AS occurred
        FROM matches m
        JOIN seasons s ON s.season_id = m.season_id
        CROSS JOIN outcomes o
        JOIN markets mk ON mk.market_id = o.market_id
        WHERE m.home_goals IS NOT NULL
        GROUP BY m.competition_id, s.start_year, o.market_id, o.outcome_code
    ),
    -- 2. Add up the earlier seasons for every season. The first season has none, so it gets no row
    frequencies AS (
        SELECT s.season_id, c.competition_id, c.market_id, c.outcome_code,
               sum(c.occurred) / sum(c.played) AS probability
        FROM seasons s
        JOIN season_counts c ON c.start_year < s.start_year     -- never the season itself: no look-ahead
        GROUP BY s.season_id, c.competition_id, c.market_id, c.outcome_code
    )
    -- 3. Every match gets the frequencies of its league and season. The trigger settles the rows
    INSERT INTO predictions (match_id, market_id, outcome_code, model_version_id, probability)
    SELECT m.match_id, f.market_id, f.outcome_code, v_model_version_id, f.probability
    FROM matches m
    JOIN frequencies f ON f.season_id = m.season_id AND f.competition_id = m.competition_id;
END;
$$;

COMMENT ON PROCEDURE compute_baseline_v0() IS 'Calculates the predictions of model v0 again from the results of earlier seasons. Call it after loading matches';
