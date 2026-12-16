-- Report on the imported football-data.co.uk files. Only reads, changes nothing.
--
-- Usage:  docker compose exec -T db psql -X -U postgres -d xedge < scripts/import_report.sql

\pset footer off

\echo '1. Rows per table'
SELECT (SELECT count(*) FROM teams)                   AS teams,
       (SELECT count(*) FROM matches)                 AS matches,
       (SELECT count(*) FROM match_team_stats)        AS match_team_stats,
       (SELECT count(*) FROM odds)                    AS odds,
       (SELECT count(*) FROM staging.rejected_values) AS rejected_values;

\echo '2. Matches per league and season'
SELECT c.code, c.name,
       count(*) FILTER (WHERE s.start_year = 2019) AS "2019/20",
       count(*) FILTER (WHERE s.start_year = 2020) AS "2020/21",
       count(*) FILTER (WHERE s.start_year = 2021) AS "2021/22",
       count(*) FILTER (WHERE s.start_year = 2022) AS "2022/23",
       count(*) FILTER (WHERE s.start_year = 2023) AS "2023/24",
       count(*) FILTER (WHERE s.start_year = 2024) AS "2024/25",
       count(*) FILTER (WHERE s.start_year = 2025) AS "2025/26",
       count(*) AS total
FROM matches m
JOIN competitions c ON c.competition_id = m.competition_id
JOIN seasons s ON s.season_id = m.season_id
GROUP BY c.code, c.name
ORDER BY c.code;

\echo '3. Odds per league and season'
SELECT c.code, c.name,
       count(*) FILTER (WHERE s.start_year = 2019) AS "2019/20",
       count(*) FILTER (WHERE s.start_year = 2020) AS "2020/21",
       count(*) FILTER (WHERE s.start_year = 2021) AS "2021/22",
       count(*) FILTER (WHERE s.start_year = 2022) AS "2022/23",
       count(*) FILTER (WHERE s.start_year = 2023) AS "2023/24",
       count(*) FILTER (WHERE s.start_year = 2024) AS "2024/25",
       count(*) FILTER (WHERE s.start_year = 2025) AS "2025/26",
       count(*) AS total
FROM odds o
JOIN matches m ON m.match_id = o.match_id
JOIN competitions c ON c.competition_id = m.competition_id
JOIN seasons s ON s.season_id = m.season_id
GROUP BY c.code, c.name
ORDER BY c.code;

\echo '4. Odds per source'
SELECT os.name AS source,
       count(*) FILTER (WHERE NOT o.is_closing) AS pre_match,
       count(*) FILTER (WHERE o.is_closing)     AS closing,
       count(*)                                 AS total,
       min(s.start_year)                        AS first_season
FROM odds o
JOIN odds_sources os ON os.odds_source_id = o.odds_source_id
JOIN matches m ON m.match_id = o.match_id
JOIN seasons s ON s.season_id = m.season_id
GROUP BY os.name
ORDER BY os.name;

\echo '5. Files where the number of matches differs from the number of lines (must be empty)'
SELECT f.start_year, f.league_code, f.lines, coalesce(m.matches, 0) AS matches
FROM (SELECT start_year, league_code, count(*) AS lines
      FROM staging.football_data
      GROUP BY start_year, league_code) f
LEFT JOIN (SELECT s.start_year, c.code, count(*) AS matches
           FROM matches m
           JOIN competitions c ON c.competition_id = m.competition_id
           JOIN seasons s ON s.season_id = m.season_id
           GROUP BY s.start_year, c.code) m
       ON m.start_year = f.start_year AND m.code = f.league_code
WHERE f.lines IS DISTINCT FROM m.matches;

\echo '6. Values that were skipped, with their place in the CSV file'
SELECT r.start_year, r.league_code, r.line_number, f."HomeTeam" AS home, f."AwayTeam" AS away, r.column_name, r.value
FROM staging.rejected_values r
JOIN staging.football_data f ON f.start_year = r.start_year
                            AND f.league_code = r.league_code
                            AND f.line_number = r.line_number
ORDER BY r.start_year, r.league_code, r.line_number, r.column_name;

\echo '7. Matches without statistics or without a half-time score'
SELECT m.match_date, c.code, h.name AS home, a.name AS away, m.home_goals, m.away_goals,
       m.ht_home_goals IS NULL AS no_half_time, st.shots IS NULL AS no_shots, st.yellow_cards IS NULL AS no_cards
FROM matches m
JOIN competitions c ON c.competition_id = m.competition_id
JOIN teams h ON h.team_id = m.home_team_id
JOIN teams a ON a.team_id = m.away_team_id
JOIN match_team_stats st ON st.match_id = m.match_id AND st.is_home
WHERE m.ht_home_goals IS NULL OR st.shots IS NULL OR st.yellow_cards IS NULL
ORDER BY m.match_date;
