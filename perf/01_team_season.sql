-- Use case 1: the team page.
-- A visitor opens one team and one season. The web app shows every match of that team, home and away,
-- with the probabilities of the model next to the closing odds of the market.
-- Example: Arsenal in 2024/25 (38 matches, 190 rows).
SELECT match_date, home_team, away_team, home_goals, away_goals,
       market_code, outcome_code, model_probability, b365_probability, avg_probability
FROM v_match_probabilities
WHERE (home_team = 'Arsenal' OR away_team = 'Arsenal')
  AND season = '2024/25'
ORDER BY match_date, market_code, outcome_code;
