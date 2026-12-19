-- Tests for the indexes in sql/18_indexes.sql and the unique index of mv_track_record in sql/13_track_record.sql.
-- Everything runs in one transaction that is rolled back at the end.
--
-- Two kinds of checks:
--   1. The full list: every index that does not come from a primary key or unique constraint must be on the
--      expected list with exactly this definition, and every index on the list must exist. So an index cannot be
--      added without a reason, and a dropped one is noticed.
--   2. Each index fits the filter of its use case: the planner can use it for that filter. Whether it pays off is
--      measured on the full data in docs/performance.md; this test also passes on an empty database.

BEGIN;

-- --- 1. The full list ----------------------------------------------------------------------

DO $$
DECLARE
    missing text;
    extra   text;
BEGIN
    CREATE TEMP TABLE expected_indexes (name text, definition text) ON COMMIT DROP;
    INSERT INTO expected_indexes VALUES
        ('ix_matches_competition_date',
         'CREATE INDEX ix_matches_competition_date ON public.matches USING btree (competition_id, match_date)'),
        ('ix_matches_season',
         'CREATE INDEX ix_matches_season ON public.matches USING btree (season_id)'),
        ('ix_matches_total_goals',
         'CREATE INDEX ix_matches_total_goals ON public.matches USING btree (((home_goals + away_goals)), match_date)'),
        -- In sql/13_track_record.sql: REFRESH ... CONCURRENTLY cannot work without it
        ('uq_mv_track_record_version_league_season_market',
         'CREATE UNIQUE INDEX uq_mv_track_record_version_league_season_market ON public.mv_track_record '
         'USING btree (model_version, competition_code, season_start_year, market_code)');

    CREATE TEMP TABLE actual_indexes ON COMMIT DROP AS
    SELECT c.relname::text AS name, pg_get_indexdef(i.indexrelid) AS definition
    FROM pg_index i
    JOIN pg_class c     ON c.oid = i.indexrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname IN ('public', 'staging')
      AND NOT EXISTS (SELECT 1 FROM pg_constraint k WHERE k.conindid = i.indexrelid);

    SELECT string_agg(name || ': ' || definition, '; ') INTO missing
    FROM (SELECT * FROM expected_indexes EXCEPT SELECT * FROM actual_indexes) AS m;
    SELECT string_agg(name || ': ' || definition, '; ') INTO extra
    FROM (SELECT * FROM actual_indexes EXCEPT SELECT * FROM expected_indexes) AS e;

    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'index missing or different: %', missing;
    END IF;
    IF extra IS NOT NULL THEN
        RAISE EXCEPTION 'index without a use case (add it to this list and to docs/performance.md): %', extra;
    END IF;
END;
$$;

-- Every index has a comment that names its use case
DO $$
DECLARE
    wrong text;
BEGIN
    SELECT string_agg(c.relname, ', ') INTO wrong
    FROM pg_index i
    JOIN pg_class c     ON c.oid = i.indexrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname IN ('public', 'staging')
      AND NOT EXISTS (SELECT 1 FROM pg_constraint k WHERE k.conindid = i.indexrelid)
      AND coalesce(obj_description(c.oid, 'pg_class'), '') NOT LIKE 'Use case %';
    IF wrong IS NOT NULL THEN
        RAISE EXCEPTION 'index without a comment naming its use case: %', wrong;
    END IF;
END;
$$;

-- --- 2. Each index fits its use case --------------------------------------------------------

-- On a small table a full scan is cheaper than any index, so the planner would not show the index. Making the full
-- scan very expensive shows whether the index can be used at all. The values come from a subquery: no ids in code.
SET LOCAL enable_seqscan = off;
SET LOCAL enable_bitmapscan = off;

CREATE FUNCTION pg_temp.plan_uses(query text, index_name text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    plan text;
BEGIN
    EXECUTE 'EXPLAIN (FORMAT JSON) ' || query INTO plan;
    IF plan NOT LIKE '%"Index Name": "' || index_name || '"%' THEN
        RAISE EXCEPTION 'the planner cannot use % for: %. Plan: %', index_name, query, plan;
    END IF;
END;
$$;

-- Use case 2: one league on one day
SELECT pg_temp.plan_uses(
    $$SELECT match_id FROM matches
      WHERE competition_id = (SELECT min(competition_id) FROM competitions)
        AND match_date = DATE '2026-05-24'$$,
    'ix_matches_competition_date');

-- Use case 1: one season
SELECT pg_temp.plan_uses(
    $$SELECT match_id FROM matches
      WHERE season_id = (SELECT min(season_id) FROM seasons)$$,
    'ix_matches_season');

-- Use case 5: sorted on the total goals, highest first. The index gives the order, so no sort is needed
SELECT pg_temp.plan_uses(
    $$SELECT match_id FROM matches
      WHERE home_goals IS NOT NULL
      ORDER BY home_goals + away_goals DESC, match_date DESC
      LIMIT 20$$,
    'ix_matches_total_goals');

-- An expression index is only used for exactly its expression: the same sort on the home goals alone cannot use it
DO $$
DECLARE
    plan text;
BEGIN
    EXPLAIN (FORMAT JSON) SELECT match_id FROM matches ORDER BY home_goals DESC LIMIT 20 INTO plan;
    IF plan LIKE '%ix_matches_total_goals%' THEN
        RAISE EXCEPTION 'ix_matches_total_goals should not serve a sort on home_goals alone: %', plan;
    END IF;
END;
$$;

ROLLBACK;
