-- Use case 4: head-to-head.
-- A visitor picks two teams. The web app shows all their matches against each other, in all seasons and
-- with both teams at home, newest first.
-- Example: Arsenal against Chelsea (14 matches in 7 seasons).
SELECT match_date, season, home_team, away_team, home_goals, away_goals
FROM v_matches
WHERE (home_team = 'Arsenal' AND away_team = 'Chelsea')
   OR (home_team = 'Chelsea' AND away_team = 'Arsenal')
ORDER BY match_date DESC;
