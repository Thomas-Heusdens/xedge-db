-- Proves that sql/02_lookup_data.sql filled the lookup tables with exactly the rows the import needs.
-- Every check compares a list from the database with the list we expect. A missing, extra or
-- misspelled code gives an error, and the test fails.

BEGIN;

DO $$
DECLARE
    list record;
BEGIN
    FOR list IN
        SELECT 'competitions' AS what,
               (SELECT string_agg(code, ' ' ORDER BY code COLLATE "C") FROM competitions) AS actual,
               'B1 D1 E0 F1 I1 N1 P1 SP1' AS expected
        UNION ALL
        SELECT 'seasons',
               (SELECT string_agg(start_year::text, ' ' ORDER BY start_year) FROM seasons),
               '2019 2020 2021 2022 2023 2024 2025'
        UNION ALL
        SELECT 'markets',
               (SELECT string_agg(code, ' ' ORDER BY code COLLATE "C") FROM markets),
               '1X2 OU25'
        UNION ALL
        -- With the market in front, so an outcome in the wrong market is also found
        SELECT 'outcomes',
               (SELECT string_agg(m.code || ':' || o.outcome_code, ' '
                                  ORDER BY m.code COLLATE "C", o.outcome_code COLLATE "C")
                FROM outcomes o JOIN markets m ON m.market_id = o.market_id),
               '1X2:A 1X2:D 1X2:H OU25:O OU25:U'
        UNION ALL
        SELECT 'odds_sources',
               (SELECT string_agg(code, ' ' ORDER BY code COLLATE "C") FROM odds_sources),
               'Avg B365 BFE Max'
        UNION ALL
        SELECT 'data_sources',
               (SELECT string_agg(code, ' ' ORDER BY code COLLATE "C") FROM data_sources),
               'elo football-data wikidata'
        UNION ALL
        SELECT 'model_versions',
               (SELECT string_agg(name, ' ' ORDER BY name COLLATE "C") FROM model_versions),
               'v0'
    LOOP
        -- IS DISTINCT FROM also sees a difference when the actual list is NULL (empty table)
        IF list.actual IS DISTINCT FROM list.expected THEN
            RAISE EXCEPTION '%: expected [%] but found [%]', list.what, list.expected, list.actual;
        END IF;
    END LOOP;
END;
$$;

ROLLBACK;
