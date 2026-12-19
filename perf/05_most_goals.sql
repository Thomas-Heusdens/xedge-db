-- Use case 5: the records page.
-- A visitor asks for the matches with the most goals, over all leagues and seasons. The web app shows the top 20,
-- newest first when two matches have the same number of goals. The total is calculated, not stored.
-- Example: the 20 matches with the most goals (13, then 10 and 9 goals).
SELECT home_goals + away_goals AS total_goals, match_date, competition_code, season, home_team, away_team,
       home_goals, away_goals
FROM v_matches
WHERE home_goals IS NOT NULL                   -- a match that is not played yet has no total
ORDER BY home_goals + away_goals DESC, match_date DESC
LIMIT 20;
