-- Views for the web app: matches with their names, and the model next to the market.
-- A view stores only its query. Every time it is read, the query runs on the tables again,
-- so a view always shows the current data.

-- One match with the names the web app shows, instead of ids.
CREATE VIEW v_matches AS
SELECT m.match_id,
       c.code       AS competition_code,
       c.name       AS competition_name,
       s.start_year AS season_start_year,
       s.start_year || '/' || lpad(((s.start_year + 1) % 100)::text, 2, '0') AS season,
       m.match_date,
       m.kickoff_time,
       m.home_team_id,
       ht.name      AS home_team,
       m.away_team_id,
       at.name      AS away_team,
       st.name      AS stadium,
       m.home_goals,
       m.away_goals,
       m.ht_home_goals,
       m.ht_away_goals
FROM matches m
JOIN competitions c ON c.competition_id = m.competition_id
JOIN seasons s      ON s.season_id = m.season_id
JOIN teams ht       ON ht.team_id = m.home_team_id
JOIN teams at       ON at.team_id = m.away_team_id
-- LEFT JOIN: a team without a stadium (stadium_id is NULL) must not make its matches disappear
LEFT JOIN stadiums st ON st.stadium_id = ht.stadium_id;

COMMENT ON VIEW v_matches IS 'One row per match, with the names of the league, season, teams and home stadium instead of ids';
COMMENT ON COLUMN v_matches.season IS 'Season as people write it, e.g. 2019/20';
COMMENT ON COLUMN v_matches.stadium IS 'Stadium of the home team. Empty when the team has no known stadium';

-- Every odd with the probability according to its source, with and without the margin.
CREATE VIEW v_market_probabilities AS
SELECT o.match_id,
       o.market_id,
       o.outcome_code,
       o.odds_source_id,
       os.code AS source_code,
       o.is_closing,
       o.odd,
       implied_probability(o.odd) AS implied_probability,
       -- The window gives every odd the list of all odds of its own market: same match, market, source and moment
       remove_margin(o.odd, array_agg(o.odd) OVER market_odds, oc.outcome_count) AS margin_free_probability
FROM odds o
JOIN odds_sources os ON os.odds_source_id = o.odds_source_id
JOIN (SELECT market_id, count(*)::integer AS outcome_count
      FROM outcomes
      GROUP BY market_id) oc ON oc.market_id = o.market_id
WINDOW market_odds AS (PARTITION BY o.match_id, o.market_id, o.odds_source_id, o.is_closing);

COMMENT ON VIEW v_market_probabilities IS 'One row per odd, with its implied probability and its probability without the margin of the source. For the market maximum the total is often below 1: it mixes bookmakers, so it has no real margin';
COMMENT ON COLUMN v_market_probabilities.implied_probability IS '1 divided by the odd, margin still included';
COMMENT ON COLUMN v_market_probabilities.margin_free_probability IS 'The outcomes of one market add up to 1. Empty when the market misses an odd';

-- The model next to the market, for every match, outcome and model version.
CREATE VIEW v_match_probabilities AS
SELECT m.match_id,
       m.competition_code,
       m.season,
       m.match_date,
       m.home_team,
       m.away_team,
       m.home_goals,
       m.away_goals,
       mk.code AS market_code,
       o.outcome_code,
       o.name  AS outcome_name,
       did_outcome_occur(mk.code, o.outcome_code, m.home_goals, m.away_goals) AS outcome_occurred,
       mv.name AS model_version,
       p.probability AS model_probability,
       mp.b365_odd,
       round(mp.b365_probability, 5) AS b365_probability,
       mp.avg_odd,
       round(mp.avg_probability, 5)  AS avg_probability
FROM v_matches m
CROSS JOIN outcomes o
JOIN markets mk ON mk.market_id = o.market_id
CROSS JOIN model_versions mv
-- LEFT JOIN: matches without a prediction (2019/20 has no earlier season) stay, with an empty model probability
LEFT JOIN predictions p
       ON p.match_id = m.match_id AND p.market_id = o.market_id
      AND p.outcome_code = o.outcome_code AND p.model_version_id = mv.model_version_id
-- Closing odds only: the last odd before kick-off holds the most information. Not the market maximum (see v_market_probabilities)
-- LATERAL: the subquery runs once per row and sees its match and market. Those fixed values reach the primary key
-- of odds inside v_market_probabilities, so only the odds of this match are read. A filter on a league, a date or a
-- team then costs a few ms instead of reading every closing odd (docs/performance.md, use cases 1 and 2).
-- Without odds the aggregate still gives one row, with empty values, so the LEFT JOIN keeps every outcome.
LEFT JOIN LATERAL (
    SELECT max(vmp.odd)                     FILTER (WHERE vmp.source_code = 'B365') AS b365_odd,
           max(vmp.margin_free_probability) FILTER (WHERE vmp.source_code = 'B365') AS b365_probability,
           max(vmp.odd)                     FILTER (WHERE vmp.source_code = 'Avg')  AS avg_odd,
           max(vmp.margin_free_probability) FILTER (WHERE vmp.source_code = 'Avg')  AS avg_probability
    FROM v_market_probabilities vmp
    WHERE vmp.match_id = m.match_id
      AND vmp.market_id = o.market_id
      AND vmp.is_closing
      AND vmp.outcome_code = o.outcome_code
) mp ON true;

COMMENT ON VIEW v_match_probabilities IS 'One row per match, outcome and model version: the probability of the model next to the closing odds of Bet365 and the market average, without their margin. Historical comparison only';
COMMENT ON COLUMN v_match_probabilities.outcome_occurred IS 'Did this outcome happen? Empty when the match is not played yet';
COMMENT ON COLUMN v_match_probabilities.model_probability IS 'Empty when this model version has no prediction for the match, e.g. v0 in 2019/20';
COMMENT ON COLUMN v_match_probabilities.b365_probability IS 'Bet365 closing odd turned into a probability without the margin. Empty when Bet365 misses an odd of this market';
COMMENT ON COLUMN v_match_probabilities.avg_probability IS 'Market average closing odd turned into a probability without the margin';
