-- Import: moves the Wikidata stadiums of our own clubs from staging to the real tables.

-- One row per stadium. Wikidata can give several lines for the same stadium:
--   - several capacities: we cannot know which one is right, so the capacity stays NULL
--   - several coordinates: they are less than 30 metres apart, so min() just picks one of them.
--     COLLATE "C" is a fixed sort order, so it is the same one on every computer
CREATE VIEW staging.v_wikidata_stadiums AS
SELECT venue,
       substring(venue FROM 'Q[0-9]+$') AS wikidata_id,
       min("venueLabel") AS name,
       -- The text is Point(longitude latitude). Any other text gives NULL
       substring(min(coord COLLATE "C") FROM '^Point\((-?[0-9.]+) -?[0-9.]+\)$')::numeric AS longitude,
       substring(min(coord COLLATE "C") FROM '^Point\(-?[0-9.]+ (-?[0-9.]+)\)$')::numeric AS latitude,
       CASE WHEN count(DISTINCT capacity) = 1 AND min(capacity) ~ '^[1-9][0-9]*$'
            THEN min(capacity)::integer END AS capacity,
       max(CASE WHEN capacity ~ '^[1-9][0-9]*$' THEN capacity::integer END) AS largest_capacity
FROM staging.wikidata_stadiums
GROUP BY venue;

COMMENT ON VIEW staging.v_wikidata_stadiums IS 'The stadiums in wikidata_stadiums as one row per stadium, with the text turned into numbers';
COMMENT ON COLUMN staging.v_wikidata_stadiums.capacity IS 'NULL when Wikidata gives no capacity, several different ones, or one that is not a whole number';
COMMENT ON COLUMN staging.v_wikidata_stadiums.largest_capacity IS 'Highest capacity that Wikidata gives. Only used to choose between two stadiums';

-- One stadium per club of ours. First the stadiums that the club has left and the ones without
-- coordinates are dropped. If there are still several, the largest one is chosen.
-- DISTINCT ON (team_name) keeps the first row of every team, in the order of the ORDER BY.
CREATE VIEW staging.v_club_stadiums AS
SELECT DISTINCT ON (c.team_name)
       c.team_name, v.wikidata_id, v.name, v.latitude, v.longitude, v.capacity
FROM staging.wikidata_clubs c
JOIN staging.wikidata_stadiums s ON substring(s.club FROM 'Q[0-9]+$') = c.wikidata_id
JOIN staging.v_wikidata_stadiums v ON v.venue = s.venue
WHERE s.until IS NULL
  AND v.latitude IS NOT NULL
ORDER BY c.team_name, v.largest_capacity DESC NULLS LAST, v.wikidata_id;

COMMENT ON VIEW staging.v_club_stadiums IS 'The stadium chosen for each of our clubs. A club without a usable stadium is not in it';

-- It does not COMMIT: the caller decides, as with import_season.
-- Existing rows are left alone, so calling it again changes nothing.
CREATE PROCEDURE import_stadiums()
LANGUAGE plpgsql AS $$
DECLARE
    v_data_source_id data_sources.data_source_id%TYPE;
    v_unknown_teams  integer;
BEGIN
    SELECT data_source_id INTO STRICT v_data_source_id FROM data_sources WHERE code = 'wikidata';

    IF NOT EXISTS (SELECT 1 FROM staging.wikidata_stadiums) THEN
        RAISE EXCEPTION 'no lines in staging.wikidata_stadiums';
    END IF;

    -- The teams come from football-data, so that import has to be done first
    SELECT count(*) INTO v_unknown_teams
    FROM staging.wikidata_clubs c
    WHERE NOT EXISTS (SELECT 1 FROM teams t WHERE t.name = c.team_name);

    IF v_unknown_teams > 0 THEN
        RAISE EXCEPTION '% club(s) in staging.wikidata_clubs are not in table teams', v_unknown_teams;
    END IF;

    -- 1. The Q-ID of every club, also when Wikidata has no stadium for it

    INSERT INTO team_aliases (data_source_id, alias, team_id)
    SELECT v_data_source_id, c.wikidata_id, t.team_id
    FROM staging.wikidata_clubs c
    JOIN teams t ON t.name = c.team_name
    ON CONFLICT (data_source_id, alias) DO NOTHING;

    -- 2. The stadiums. DISTINCT, because two clubs can share one

    INSERT INTO stadiums (wikidata_id, name, latitude, longitude, capacity)
    SELECT DISTINCT wikidata_id, name, latitude, longitude, capacity
    FROM staging.v_club_stadiums
    ON CONFLICT (wikidata_id) DO NOTHING;

    -- 3. Link the teams. The stadiums must exist first, because of the foreign key

    UPDATE teams t
    SET stadium_id = s.stadium_id
    FROM staging.v_club_stadiums c
    JOIN stadiums s ON s.wikidata_id = c.wikidata_id
    WHERE t.name = c.team_name
      AND t.stadium_id IS NULL;
END;
$$;

COMMENT ON PROCEDURE import_stadiums() IS 'Moves the stadiums of our clubs from staging to stadiums, and links teams and team_aliases to Wikidata. Safe to call twice';
