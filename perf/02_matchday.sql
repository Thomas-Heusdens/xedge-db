-- Use case 2: the matchday page.
-- A visitor opens one league on one day. The web app shows every match of that day with the probabilities
-- of the model next to the closing odds of the market.
-- Example: the last day of the Premier League 2025/26 (10 matches, 50 rows).
SELECT match_date, home_team, away_team, home_goals, away_goals,
       market_code, outcome_code, model_probability, b365_probability, avg_probability
FROM v_match_probabilities
WHERE competition_code = 'E0'
  AND match_date = DATE '2026-05-24'
ORDER BY home_team, market_code, outcome_code;
