-- Report on the stadiums from Wikidata and our own Elo ratings. Only reads, changes nothing.
--
-- Usage:  docker compose exec -T db psql -X -U postgres -d xedge < scripts/extra_sources_report.sql

\pset footer off

\echo '1. Rows per table'
SELECT (SELECT count(*) FROM staging.wikidata_stadiums) AS wikidata_lines,
       (SELECT count(*) FROM team_aliases a JOIN data_sources d ON d.data_source_id = a.data_source_id
        WHERE d.code = 'wikidata')                      AS wikidata_aliases,
       (SELECT count(*) FROM stadiums)                  AS stadiums,
       (SELECT count(stadium_id) FROM teams)            AS teams_with_stadium,
       (SELECT count(*) FROM teams)                     AS teams,
       (SELECT count(*) FROM team_ratings)              AS team_ratings;

\echo '2. Matches whose home team has a stadium, per league'
-- ROLLUP adds the last row, with the total of all leagues
SELECT coalesce(c.code, 'Total') AS code,
       count(*) AS matches,
       count(t.stadium_id) AS with_stadium,
       round(100.0 * count(t.stadium_id) / count(*), 1) AS percentage
FROM matches m
JOIN competitions c ON c.competition_id = m.competition_id
JOIN teams t ON t.team_id = m.home_team_id
GROUP BY ROLLUP (c.code)
ORDER BY c.code NULLS LAST;

\echo '3. Teams without a stadium'
SELECT t.name,
       (SELECT count(*) FROM matches m WHERE m.home_team_id = t.team_id) AS home_matches,
       CASE WHEN c.team_name IS NULL THEN 'club is not in the files'
            WHEN NOT EXISTS (SELECT 1 FROM staging.wikidata_stadiums s
                             WHERE substring(s.club FROM 'Q[0-9]+$') = c.wikidata_id) THEN 'no stadium in the files'
            ELSE 'stadium has no coordinates, or the club has left it' END AS reason
FROM teams t
LEFT JOIN staging.wikidata_clubs c ON c.team_name = t.name
WHERE t.stadium_id IS NULL
ORDER BY t.name;

\echo '4. Stadiums without a capacity, with what Wikidata gives'
SELECT st.name AS stadium, string_agg(DISTINCT s.capacity, ', ') AS capacities_in_wikidata
FROM stadiums st
LEFT JOIN staging.wikidata_stadiums s ON substring(s.venue FROM 'Q[0-9]+$') = st.wikidata_id
WHERE st.capacity IS NULL
GROUP BY st.name
ORDER BY st.name;

\echo '5. Teams with several stadiums in use, where the largest one was chosen'
SELECT t.name AS team, st.name AS chosen, string_agg(DISTINCT v.name || ' (' || v.largest_capacity || ')', ', ') AS in_use
FROM teams t
JOIN stadiums st ON st.stadium_id = t.stadium_id
JOIN staging.wikidata_clubs c ON c.team_name = t.name
JOIN staging.wikidata_stadiums s ON substring(s.club FROM 'Q[0-9]+$') = c.wikidata_id
JOIN staging.v_wikidata_stadiums v ON v.venue = s.venue
WHERE s.until IS NULL AND v.latitude IS NOT NULL
GROUP BY t.name, st.name
HAVING count(DISTINCT v.venue) > 1
ORDER BY t.name;

\echo '6. Stadiums shared by several teams'
SELECT st.name AS stadium, string_agg(t.name, ', ' ORDER BY t.name) AS teams
FROM stadiums st
JOIN teams t ON t.stadium_id = st.stadium_id
GROUP BY st.stadium_id, st.name
HAVING count(*) > 1
ORDER BY st.name;

\echo '7. Elo: matches where both teams have a rating from before the match'
SELECT count(*) AS matches,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM team_ratings r JOIN data_sources d ON d.data_source_id = r.data_source_id
                                      WHERE d.code = 'elo' AND r.team_id = m.home_team_id AND r.valid_from <= m.match_date)
                          AND EXISTS (SELECT 1 FROM team_ratings r JOIN data_sources d ON d.data_source_id = r.data_source_id
                                      WHERE d.code = 'elo' AND r.team_id = m.away_team_id AND r.valid_from <= m.match_date)) AS with_ratings
FROM matches m;

\echo '8. Elo: the three highest ratings per league at the end of 2025/26'
SELECT code, string_agg(name || ' ' || round(rating), ', ' ORDER BY place) AS top_3
FROM (SELECT l.code, l.name, r.rating, row_number() OVER (PARTITION BY l.code ORDER BY r.rating DESC) AS place
      FROM (SELECT DISTINCT c.code, t.team_id, t.name
            FROM matches m
            JOIN competitions c ON c.competition_id = m.competition_id
            JOIN seasons s ON s.season_id = m.season_id
            JOIN teams t ON t.team_id = m.home_team_id
            WHERE s.start_year = 2025) l
      JOIN LATERAL (SELECT tr.rating
                    FROM team_ratings tr
                    JOIN data_sources d ON d.data_source_id = tr.data_source_id
                    WHERE d.code = 'elo' AND tr.team_id = l.team_id
                    ORDER BY tr.valid_from DESC
                    LIMIT 1) r ON true) ranked
WHERE place <= 3
GROUP BY code
ORDER BY code;
