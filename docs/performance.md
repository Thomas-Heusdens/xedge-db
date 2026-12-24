# Performance

Five questions the web app really asks, measured before and after each index or change. An index is only kept
when it makes its use case faster; one that does not help is dropped, and the reason is written down here.

## Summary

Measured at the end, on a database rebuilt from zero with `reset_db.sh` and the load scripts, 7 runs each:

| Use case | Before | Now | What made the difference |
|---|---|---|---|
| 1 Team page | 1,427.2 ms | 10.7 ms | `LATERAL` in `v_match_probabilities`, then `ix_matches_season` |
| 2 Matchday page | 1,428.2 ms | 2.7 ms | `LATERAL` in `v_match_probabilities`, then `ix_matches_competition_date` |
| 3 Track record of one league | 177.5 ms live | 0.030 ms stored | The materialized view `mv_track_record`; no index helps the live query |
| 4 Head-to-head | 0.093 ms | 0.094 ms | Nothing needed: the unique key `uq_matches_home_away_date` |
| 5 Most goals | 16.0 ms | 0.109 ms | The expression index `ix_matches_total_goals` |

Kept: three indexes on `matches` and one unique index on `mv_track_record`. Dropped after measuring: a partial
index on the closing odds (two forms), an index on the away team, the date alone or first in the matchday index, and
an expression index on the team pair. The reasons are below.

| Index added in Phase 7 | Columns | File | Use case |
|---|---|---|---|
| `ix_matches_competition_date` | `matches (competition_id, match_date)` | `sql/18_indexes.sql` | 2 |
| `ix_matches_season` | `matches (season_id)` | `sql/18_indexes.sql` | 1 |
| `ix_matches_total_goals` | `matches ((home_goals + away_goals), match_date)` | `sql/18_indexes.sql` | 5 |
| `uq_mv_track_record_version_league_season_market` | `mv_track_record (model_version, competition_code, season_start_year, market_code)` | `sql/13_track_record.sql` | 3, refresh without blocking readers |

Many visitors at the same time: about 1,600 pages per second, on the laptop ([load test](#many-visitors-at-the-same-time)).

## How we measure

- The queries are in [`perf/`](../perf/), one use case per file, so "before" and "after" run exactly the same SQL.
  They read the views, like the web app, and use names instead of ids, because ids can change after a rebuild.
- [`scripts/measure_query.sh`](../scripts/measure_query.sh) runs `ANALYZE`, runs the query once to fill the cache, and
  then 7 times with `EXPLAIN (ANALYZE, BUFFERS)` in one session. It prints the median, the minimum and the maximum.
  The median is used because one slow run does not move it.
- **Buffers** are pages of 8 kB. `hit` means the page was already in memory, `read` means it came from disk, and
  `temp` means a sort or hash did not fit in memory (`work_mem`) and was written to a temporary file.
- Measured as `postgres`. The views read their tables with the rights of their owner, so the plans are the same as
  for the web app.
- Data: 18,754 matches, 613,996 odds, 81,295 predictions. PostgreSQL 16.16 in Docker on a laptop. The absolute times
  depend on the machine; the comparison before and after is what counts.

```bash
./scripts/measure_query.sh perf/02_matchday.sql      # 7 runs
./scripts/measure_query.sh perf/02_matchday.sql 15   # 15 runs
```

## Use cases

| # | File | Question of the web app | Rows |
|---|---|---|---|
| 1 | [`01_team_season.sql`](../perf/01_team_season.sql) | Every match of Arsenal in 2024/25, model next to the closing odds | 190 |
| 2 | [`02_matchday.sql`](../perf/02_matchday.sql) | Every match of the Premier League on 24 May 2026, model next to the closing odds | 50 |
| 3 | [`03_track_record_league.sql`](../perf/03_track_record_league.sql) | Track record of the Premier League per season and market, calculated live | 12 |
| 3 | [`03_track_record_stored.sql`](../perf/03_track_record_stored.sql) | The same 12 rows, read from `mv_track_record`, as the web app does | 12 |
| 4 | [`04_head_to_head.sql`](../perf/04_head_to_head.sql) | Every match between Arsenal and Chelsea, newest first | 14 |
| 5 | [`05_most_goals.sql`](../perf/05_most_goals.sql) | The 20 matches with the most goals, over all leagues and seasons (added in step 3) | 20 |

## Indexes that already exist

PostgreSQL creates an index for every `PRIMARY KEY` and `UNIQUE` constraint (like Oracle, course 6.4). Those that
matter for the use cases:

| Index | Columns | Used by |
|---|---|---|
| `pk_odds_match_market_outcome_source_closing` | `odds (match_id, market_id, outcome_code, odds_source_id, is_closing)` | Every odd of one match, or of one match and market. This is also the composite index on match and market from the proposal: it exists already, as the first two columns of the primary key |
| `pk_predictions_match_market_outcome_version` | `predictions (match_id, market_id, outcome_code, model_version_id)` | The prediction of one match and outcome |
| `uq_matches_home_away_date` | `matches (home_team_id, away_team_id, match_date)` | A fixture between two teams (use case 4). Not a search on the away team alone: that is not its first column |
| `pk_team_ratings_team_source_from` | `team_ratings (team_id, data_source_id, valid_from)` | `calculate_elo`: the last rating of a team |

## Results

| Use case | Label | Indexes and changes | Median | Min–max | Main access to the big tables | Buffers |
|---|---|---|---|---|---|---|
| 1 Team season | before | keys only | 1,427.2 ms | 1,418.4–1,449.7 ms | Index Scan on the primary key of `odds` for all 307,192 closing odds; sort on disk | hit 33,930; temp read 1,372, written 2,482 |
| 2 Matchday | before | keys only | 1,428.2 ms | 1,422.4–1,437.3 ms | The same: all 307,192 closing odds; sort on disk | hit 33,413; temp read 1,372, written 2,482 |
| 3 Track record of one league | before | keys only | 177.5 ms | 175.3–184.3 ms | Seq Scan on `predictions` (twice), sort on disk, 32,518 index lookups in `matches` | hit 168,335; temp read 943, written 944 |
| 4 Head-to-head | before | keys only | 0.093 ms | 0.088–0.140 ms | Index Scan on `uq_matches_home_away_date`, once per direction | hit 80 |
| 1 Team season | after `LATERAL` | keys only | 12.4 ms | 12.1–12.9 ms | Primary key of `odds` 190 times, about 10 odds each; Seq Scan on `matches` | hit 2,057 |
| 2 Matchday | after `LATERAL` | keys only | 3.6 ms | 3.5–3.9 ms | Primary key of `odds` 50 times, about 10 odds each; Seq Scan on `matches` | hit 673 |
| 2 Matchday | tried, dropped | `LATERAL` + partial index on closing odds | 3.6 ms | 3.5–4.6 ms | The partial index instead of the primary key | — |
| 2 Matchday | tried, dropped | `LATERAL` + partial index with `is_closing`, for an Index Only Scan | 3.4 ms | 3.2–3.8 ms | Index Only Scan on the partial index | — |
| 1 Team season | tried, dropped | `LATERAL` + partial index on closing odds | 13.0 ms | 12.6–14.5 ms | The partial index instead of the primary key | — |
| 1 Team season | tried, dropped | `LATERAL` + partial index with `is_closing`, for an Index Only Scan | 12.7 ms | 12.4–13.2 ms | Index Only Scan on the partial index | — |
| 2 Matchday | after indexes | `LATERAL` + `ix_matches_competition_date` | 2.6 ms | 2.5–3.2 ms | Index Scan on `ix_matches_competition_date`: exactly the 10 matches | hit 519 |
| 1 Team season | after indexes | `LATERAL` + `ix_matches_season` | 11.6 ms | 11.1–12.6 ms | Index Scan on `ix_matches_season`: 2,676 matches in 27 of the 157 pages | hit 3,883 |
| 3 Track record of one league | after indexes | the indexes on `matches` | 175.5 ms | 172.7–185.9 ms | Unchanged: the new indexes are not used | hit 168,335; temp read 943, written 944 |
| 4 Head-to-head | after indexes | the indexes on `matches` | 0.095 ms | 0.092–0.206 ms | Unchanged: `uq_matches_home_away_date` | hit 80 |
| 3 Track record, stored | `mv_track_record`, plain refresh | keys only | 0.029 ms | 0.026–0.055 ms | Seq Scan on `mv_track_record`: 96 rows in 1 page | hit 1 |
| 3 Track record, stored | `mv_track_record`, after 15 concurrent refreshes | + `uq_mv_track_record_...` | 0.031 ms | 0.022–0.037 ms | Seq Scan on `mv_track_record`: 96 rows in 17 pages | hit 17 |
| 5 Most goals | before | keys and the indexes above | 16.0 ms | 15.8–16.2 ms | Seq Scan on all 18,754 matches, joined, then a top-N sort | hit 165 |
| 5 Most goals | after | + `ix_matches_total_goals` | 0.114 ms | 0.101–0.157 ms | Index Scan Backward on `ix_matches_total_goals`, stops after 20 rows; no sort | hit 155 |
| 1 Team season | final, after a rebuild | everything above | 10.7 ms | 10.4–11.3 ms | `ix_matches_season`, primary key of `odds` 190 times | hit 1,943 |
| 2 Matchday | final, after a rebuild | everything above | 2.7 ms | 2.5–3.4 ms | `ix_matches_competition_date`, primary key of `odds` 50 times | hit 519 |
| 3 Track record, live | final, after a rebuild | everything above | 178.4 ms | 177.2–188.6 ms | Unchanged | hit 169,517; temp read 943, written 944 |
| 3 Track record, stored | final, after a rebuild | everything above | 0.030 ms | 0.025–0.075 ms | Seq Scan on `mv_track_record` | hit 3 |
| 4 Head-to-head | final, after a rebuild | everything above | 0.094 ms | 0.088–0.146 ms | `uq_matches_home_away_date` | hit 80 |
| 5 Most goals | final, after a rebuild | everything above | 0.109 ms | 0.102–0.165 ms | `ix_matches_total_goals` | hit 155 |

The partial indexes were tried in a transaction that was rolled back, so they never existed outside the test.
Without them, in that same test session, use case 2 took 3.4 ms and use case 1 12.8 ms.

The whole view, `SELECT * FROM v_match_probabilities` (93,770 rows), 5 runs with `\timing`:

| View | Median | Min–max |
|---|---|---|
| Before, one subquery for all closing odds | 1,670.5 ms | 1,665.8–1,707.2 ms |
| After `LATERAL` | 3,984.4 ms | 3,972.8–4,047.3 ms |

## Findings

### Before new indexes

- **Use cases 1 and 2 take 1.4 s for 190 and 50 rows.** The view `v_match_probabilities` gets the closing odds from
  a subquery with `GROUP BY` and a window function. PostgreSQL can only move a filter into such a subquery when it is
  a fixed value on a grouping column, such as `match_id = 5` (that is why one match takes 5 ms). A filter on a league,
  a date or a team is not a value of `match_id`, so the subquery is first calculated for all 307,192 closing odds, and
  only then joined with the 10 or 38 matches. An index cannot fix this: the database has to calculate everything
  before it knows which rows it needs.
- **Use case 3 takes 178 ms.** It aggregates all 81,295 predictions and only then keeps the Premier League. The
  planner expected 2 rows instead of 81,295 after the join on three columns, so it chose a nested loop and a sort that
  did not fit in memory. The league is one eighth of the data, which is not selective: an index on the league would
  still have to fetch about 10,000 predictions.
- **Use case 4 takes 0.1 ms.** The unique key `uq_matches_home_away_date` starts with the home team and then the away
  team, so each direction of the fixture is one short index search. No new index is needed.

### Step 1: the closing odds per match (`LATERAL`)

- **Change:** `v_match_probabilities` in [`sql/12_views.sql`](../sql/12_views.sql) now reads the closing odds with
  `LEFT JOIN LATERAL`. The subquery runs once for every match and outcome, and sees that row's `match_id` and
  `market_id`. Those are fixed values again, so they reach the primary key of `odds`, as with one match.
- **Result:** use case 2 from 1,428 ms to 3.6 ms (about 390 times faster), use case 1 from 1,427 ms to 12.4 ms (about
  115 times). The buffers go from 33,413 to 673 and from 33,930 to 2,057, and nothing is written to disk any more.
- **Same answer:** all 93,770 rows were compared with the old view in both directions (`EXCEPT ALL`): no difference.
  `tests/07_views.sql` passes. `CREATE OR REPLACE VIEW` kept the owner `xedge_admin` and the GRANT for the web app.
- **Price:** reading the whole view now takes 4.0 s instead of 1.7 s, because the subquery runs 93,770 times instead
  of once for everything. The web app shows a matchday or a team, never the whole view, so this is accepted
  (decision 2026-12-19).
- **No index was added.** The fix is the shape of the query: it gives the existing primary key a value to search for.

### Tried and dropped: a partial index on the closing odds

The proposal planned a partial index on the closing odds only. It was tried in two forms, after the `LATERAL` change:

```sql
CREATE INDEX ... ON odds (match_id, market_id) INCLUDE (outcome_code, odds_source_id, odd) WHERE is_closing;
CREATE INDEX ... ON odds (match_id, market_id) INCLUDE (outcome_code, odds_source_id, is_closing, odd) WHERE is_closing;
```

- A **partial index** only holds the rows that meet its `WHERE`: here the 307,192 closing odds, about half of `odds`.
  It took 12 MB, against 22 MB for the primary key.
- The planner used both, the second as an Index Only Scan: it found everything in the index and never visited the
  table. The first one could not do that, because the view also reads `is_closing`, and the `WHERE` of an index does
  not store the column.
- **Neither was faster** (3.6 and 3.4 ms against 3.4 ms; 13.0 and 12.7 ms against 12.8 ms). Finding the 10 odds of
  one match and market through the primary key takes about 0.003 ms of the 0.07 ms per row. The rest of the time goes to
  the window function, `remove_margin` and `did_outcome_occur`. A faster search saves almost nothing.
- **Dropped.** It would cost 12 MB and slow down every insert into `odds`, for no gain. The composite index on match
  and market that the proposal planned already exists: those are the first two columns of the primary key.

### Step 2: indexes on `matches`

After the `LATERAL` change, both pages still read all 18,754 matches with a Seq Scan to find 10 or 38 of them. The
variants were tried in transactions that were rolled back, 7 runs each, in one session:

| Use case | Index tried | Median | Used? | Kept? |
|---|---|---|---|---|
| 2 Matchday | none | 3.59 ms | — | — |
| 2 Matchday | `(match_date)` | 2.55 ms | yes | no, see below |
| 2 Matchday | `(competition_id, match_date)` | 2.63 ms | yes | **yes** |
| 2 Matchday | `(match_date, competition_id)` | 2.62 ms | yes | no, see below |
| 1 Team season | none | 11.93 ms | — | — |
| 1 Team season | `(away_team_id)` | 12.94 ms | no, Seq Scan | no |
| 1 Team season | `(season_id)` | 10.50 ms | yes | **yes** |
| 1 Team season | `(away_team_id)` and `(season_id)` | 10.80 ms | only `season_id` | no |

To be sure, each kept index was then dropped and put back in a rolled-back transaction, 15 runs each, twice:

| Use case | Without the index | With the index |
|---|---|---|
| 2 Matchday, `ix_matches_competition_date` | 3.39 and 3.51 ms | 2.65 and 2.66 ms |
| 1 Team season, `ix_matches_season` | 11.99 and 12.07 ms | 10.78 and 10.52 ms |

- **Matchday: `ix_matches_competition_date` (kept, about 0.8 ms or 23% faster).** Both columns are compared with one
  value (`=`), so the order of the columns does not matter for this query: all three variants are equally fast within
  the noise. The league comes first because the same index then also serves the foreign key on `competition_id`
  (course 6.4: an index on a foreign key) and a league page over a range of dates, such as one weekend: equality on the
  first column and a range on the second. With the date first, a range of dates would come first and the league
  could no longer narrow the search (course 7.2, the leading column). The date alone was not kept, because the
  composite index does the same and more.
- **Team page: `ix_matches_season` (kept, about 1.3 ms or 11% faster).** A season holds 2,676 of the 18,754 matches
  (14%), which is normally too many for an index. It still pays off because the matches were imported season by
  season: the correlation between `season_id` and the order in the table is 1.000, so one season sits in 27
  neighbouring pages instead of being spread over all 157. This is the clustering factor of course 7.7. The total
  buffers go up (2,057 to 3,883) because the planner then looks up the predictions one by one, and `hit` counts every
  visit to a page, also to the same page again. Those visits are in memory and cheap; the time is what counts.
- **Team page: an index on `away_team_id` was not used, and dropped.** The page filters on the team name, in two
  joined copies of `teams`: `home_team = 'Arsenal' OR away_team = 'Arsenal'`. That condition can only be checked after
  the join, so no index on `matches` can apply it. The planner kept the Seq Scan and the query was a little slower.
- **Use cases 3 and 4 do not change.** They do not filter on league and date or on season.
- `matches` now has four indexes: the primary key, the unique fixture, and these two. That is more than the rule of
  thumb of three (course 6.4), which is accepted because the table is written once per season and read all the time.
- `tests/09_indexes.sql` holds the list of all indexes that do not come from a key. An index that is not on the list,
  or a missing one, makes the test fail, so no index can be added without a reason here.

### Step 3: expression indexes

An expression index stores the result of a calculation, sorted, instead of the columns themselves. PostgreSQL only
uses it when the query contains exactly the same expression. This is Oracle's function-based index (course 7.10).

**Tried and dropped: the team pair for head-to-head.** The two directions of a fixture have the same pair
`(LEAST(home_team_id, away_team_id), GREATEST(home_team_id, away_team_id))`, so one search could replace two:

```sql
CREATE INDEX ... ON matches (least(home_team_id, away_team_id), greatest(home_team_id, away_team_id), match_date DESC);
-- used by:  WHERE least(home_team_id, away_team_id) = <low id> AND greatest(home_team_id, away_team_id) = <high id>
```

| Head-to-head, 15 runs | Median |
|---|---|
| `perf/04_head_to_head.sql` (`OR` on the names), existing unique key | 0.091 ms |
| The same matches with `LEAST/GREATEST` in the query, no index | 2.80 ms |
| `LEAST/GREATEST` in the query, with the expression index | 0.099 ms |

- Without the index, the `LEAST/GREATEST` query is 30 times slower than the `OR` query: a function on a column hides
  that column from its normal index (`uq_matches_home_away_date`), so every match is read (course 6.6, `UPPER(job)`).
- With the index it is fast again, but not faster than the `OR` query, which already finds each direction with one
  short search in the unique key. The index would only add space and work on every insert. **Dropped.**

**Kept: the total goals for the records page (use case 5).** The page sorts on `home_goals + away_goals`, a value
that is not stored:

```sql
CREATE INDEX ix_matches_total_goals ON matches ((home_goals + away_goals), match_date);
```

| Most goals, 15 runs, in a rolled-back transaction | Median | Used? |
|---|---|---|
| No index | 15.92 ms | — |
| `(home_goals, away_goals)`: the columns, not the total | 16.31 ms | no |
| `((home_goals + away_goals), match_date)` | 0.104 ms | yes, kept |

- **Without it**, all 18,754 matches are joined with their league, season and teams, the total is calculated for
  each, and only then sorted to find the top 20.
- **With it**, the index already holds the totals in order. PostgreSQL reads it backwards, from the highest total
  down (`Index Scan Backward`), joins those 20 matches and stops. About 140 times faster, and no sort. A B-tree can be
  read in both directions, so `DESC` in the index is not needed (course 7.8: only for a mix of directions).
- **An index on the two columns does not help**: it is sorted on the home goals first, not on the total. The test
  checks this as well: a sort on `home_goals` alone cannot use the expression index.
- `match_date` as the second column gives the order between two matches with the same total, so that is read from the
  index too.
- **NULLs:** a match that is not played yet has no goals, so its total is NULL. In Oracle such a row is not in a
  B-tree at all (course 6.6); PostgreSQL does store NULLs in a B-tree, and puts them first in a descending order. The
  query therefore says `WHERE home_goals IS NOT NULL`.
- `matches` now has five indexes (280 kB for this one). Every new or corrected score also updates this index; what
  all the indexes together cost the import is measured at the end of this file.

### Step 4: the track record, stored and refreshed without blocking

**Live or stored.** Calculated live, the track record of one league takes 175 ms (use case 3): all 81,295 predictions
are aggregated before the league is known, and a league is one eighth of the data, so no index makes that selective.
`ix_matches_competition_date` could find the league's matches, but the planner rightly does not use it. The
materialized view `mv_track_record` has done that work in advance: reading the same 12 rows takes **0.029 ms**, about
6,000 times faster. Both give exactly the same rows (checked with `EXCEPT`). An index on the view itself would not
help: 96 rows fit in 1 page, below the rule of thumb of about 200 rows (course 6.4).

**The cost moves to the refresh.** `CALL refresh_track_record()` recalculates everything. The question is not how fast
that is, but what the web app notices meanwhile.

| Refresh, 7 runs after 1 warm-up | Median | Min–max | Lock on `mv_track_record` | Can the web app read meanwhile? |
|---|---|---|---|---|
| `REFRESH MATERIALIZED VIEW` | 225.0 ms | 223.0–226.6 ms | `AccessExclusiveLock` | no, it waits until the refresh commits |
| `REFRESH MATERIALIZED VIEW CONCURRENTLY` | 218.3 ms | 217.3–222.6 ms | `ExclusiveLock` | yes, it sees the old result |
| `CALL refresh_track_record()` as `xedge_model_job` (now `CONCURRENTLY`) | 219.4 ms | 216.5–224.4 ms | `ExclusiveLock` | yes |

- A plain refresh empties the stored result and fills it again, and locks it for everyone, readers too. With
  `CONCURRENTLY`, PostgreSQL calculates the new result next to the old one, compares them and only changes the rows
  that differ. Readers keep seeing the old result until the refresh commits. `ExclusiveLock` only stops a second
  refresh at the same time.
- **The unique index is required for that comparison:** PostgreSQL must know which new row belongs to which old row.
  `uq_mv_track_record_version_league_season_market` is on the four columns of the `GROUP BY`. It also guarantees one
  row per version, league, season and market. It is in `sql/13_track_record.sql`, next to the view, because the
  procedure cannot work without it.
- **Here both are equally fast.** Almost all the time goes into calculating the 96 rows; changing them is little work.
  In fact every row changes on every refresh, because `refreshed_at` is the time of the refresh, so `CONCURRENTLY`
  replaces all 96 rows each time. With thousands of rows, `CONCURRENTLY` would be slower than a plain refresh, because
  it compares and then changes row by row. That is the price for not blocking readers. It is a choice for concurrency,
  not for speed (decision 2026-12-19).
- **Side effect: the view grows a little.** A plain refresh writes a new, compact file. `CONCURRENTLY` changes rows,
  and in PostgreSQL a changed row is a new version; the old one stays until `VACUUM` (or autovacuum) frees its space
  for reuse. After about 15 refreshes the view used 17 pages instead of 1 (136 kB), with no dead rows left. Reading it
  still takes 0.03 ms. On a big table this would need watching; here it does not matter.
- **A right was needed for it.** `CONCURRENTLY` puts the difference in a temporary table. The procedure runs as
  `xedge_admin` (SECURITY DEFINER), and Phase 6 had given nobody `TEMPORARY`, so the first call as the model gave
  "permission denied to create temporary tables". Only `xedge_admin` got `TEMPORARY`; see
  [`security.md`](security.md). `tests/08_security.sql` checks the exact rights on the database.
- **Shown live** with [`scripts/refresh_lock_demo.sh`](../scripts/refresh_lock_demo.sh): during a plain refresh the
  web app gives up after its 1-second `lock_timeout` ("canceling statement due to lock timeout"); during
  `refresh_track_record()` it reads the 96 rows in about 1 ms.

### What the indexes cost when writing

An index makes reading faster and writing slower: every new row must also be put in every index (course 6.3). The
database was rebuilt from zero twice, once without the three new indexes on `matches` and once with them, and each
step was timed (including about 0.5 s to start `psql` in the container):

| Step | Without the 3 new indexes | With them |
|---|---|---|
| `load_football_data.sh` (all 56 CSV files) | 64.81 s | 64.49 s |
| `load_wikidata.sh` | 1.61 s | 1.29 s |
| `CALL calculate_elo()` | 2.02 s | 2.01 s |
| `CALL compute_baseline_v0()` | 3.63 s | 3.31 s |
| `CALL refresh_track_record()` | 0.91 s | 0.89 s |
| Building the 3 indexes after the load | 0.74 s | — |

Both builds end with exactly the same data: 18,754 matches, 613,996 odds, 81,295 predictions with an average Brier
score of 0.22955, and 96 track-record rows. The differences are noise: the import is dominated by the 613,996 odds,
and the new indexes are all on `matches`, which gets 18,754 rows.

To see the cost itself, all 18,754 matches were inserted into an empty copy of `matches`, in a rolled-back
transaction, 7 runs each:

| Copy of `matches` with | Median | Min–max |
|---|---|---|
| Only the primary key and the unique fixture | 47.6 ms | 42.9–72.9 ms |
| All 5 indexes | 113.0 ms | 85.9–120.1 ms |
| Building the 3 new indexes once, on the full table | 31.4 ms (11.6 + 7.4 + 12.4) | — |

- With all five indexes, an insert is about 2.4 times slower: 6.0 µs per match instead of 2.5 µs. That is the price
  of course 6.3, made visible.
- Building the three indexes once after the load (31 ms) is cheaper than keeping them up to date row by row (65 ms):
  the advice of course 6.7 for bulk loads. Here it would save 34 ms in a 64-second import, so the load scripts were
  not changed: the indexes are made by `sql/18_indexes.sql` before the data, like every other object.
- `odds`, the biggest table and the one written most, got no new index. That was a result of measuring, not a rule,
  but it is the right place to be careful: every index there would be updated 613,996 times per load.

## Many visitors at the same time

The measurements above are one visitor at a time. [`scripts/load_test.sh`](../scripts/load_test.sh) opens many connections
as the web app, which all ask for one page after the other, without a pause. The pages are the queries of the five use
cases, with a random team, league and day, 10 seconds per step:

| Connections | Pages per second | Median | 95% faster than | Slowest | Failed |
|---|---|---|---|---|---|
| 1 | 235 | 3.8 ms | 12.6 ms | 18 ms | 0 |
| 10 | 1,541 | 4.7 ms | 21.6 ms | 29 ms | 0 |
| 25 | 1,678 | 9.5 ms | 51.3 ms | 96 ms | 0 |
| 50 | 1,618 | 22.5 ms | 95.5 ms | 256 ms | 0 |

The same with 10 times the data (187,540 matches and 6,139,960 odds, copies of our own seasons moved to later years, in a
separate copy of the database):

| Connections | Pages per second | Median | 95% faster than | Slowest | Failed |
|---|---|---|---|---|---|
| 1 | 205 | 3.9 ms | 13.6 ms | 36 ms | 0 |
| 25 | 1,654 | 9.8 ms | 50.9 ms | 88 ms | 0 |
| 50 | 1,589 | 22.4 ms | 96.7 ms | 207 ms | 0 |

- **More connections do not give more pages.** From about 10 to 25 connections the 16 processor threads of the laptop are
  busy. With 50, every page only waits longer. So the web app should share about 25 connections between all its
  visitors (a connection pool), and one database container is enough: at 1,600 pages per second, 16,000 visitors can
  each open a page every 10 seconds.
- **10 times the data costs almost nothing**, because every page finds its rows through an index: it reads the odds of
  10 or 38 matches, however many there are.
- **What is not measured:** the network, the web app itself, and following a match (the test only reads). The test
  program runs on the same processor as the database. On a smaller server the numbers will be lower, so run the test
  again there.

```bash
./scripts/load_test.sh               # 1, 10, 25 and 50 connections, 10 seconds each
./scripts/load_test.sh 20 "25 40"    # 20 seconds each, other numbers of connections
```

## Conclusions

1. **First look at the plan, then at indexes.** The two slowest pages (1.4 s each) did not miss an index. The view did
   not let the filter reach the index that already existed. Changing the shape of the query (`LATERAL`) made them 115
   to 390 times faster without one new index. An index only helps when the query gives it a value to search for.
2. **An index is kept only when its use case gets faster.** Six variants were dropped. Some were not used at all (the
   away team, the columns instead of the total), others were used but not faster (the partial index on the closing
   odds, the team pair). "Used" is not the same as "useful".
3. **Selectivity and physical order decide together.** A season is 14% of the matches, normally too many for an index,
   but the matches are stored season by season (correlation 1.000), so the index reads 27 of the 157 pages.
4. **Column order in a composite index matters for ranges, not for two `=` conditions.** `(competition_id,
   match_date)` and `(match_date, competition_id)` are equally fast for one day; the league comes first so that a
   range of dates still works and the foreign key is covered.
5. **An expression index needs exactly the same expression.** `home_goals + away_goals` makes the records page 140
   times faster; an index on the two columns does nothing.
6. **Some answers are better stored than searched.** No index can make an aggregate over all predictions selective;
   the materialized view answers in 0.03 ms. Its refresh was made `CONCURRENTLY`, for readers, not for speed.
7. **Indexes cost writes, but here little.** All new indexes are on `matches`, written once per season. The cost is
   measurable (2.4 times slower per insert) but invisible in the import.
8. **Fast for one is not the same as fast for many.** The processor is the limit, not the number of connections: from
   25 to 50 connections, the pages per second stay the same and the waiting time doubles.

## Plans

The full plans, as printed by `measure_query.sh` for the last of the 7 runs.

<details><summary>01_team_season, before</summary>

```text
Sort  (cost=144606.88..144607.18 rows=120 width=102) (actual time=1427.141..1427.163 rows=190 loops=1)
  Sort Key: m.match_date, mk.code, o.outcome_code
  Sort Method: quicksort  Memory: 39kB
  Buffers: shared hit=33930, temp read=1372 written=2482
  ->  Nested Loop Left Join  (cost=143540.63..144602.74 rows=120 width=102) (actual time=1387.496..1427.062 rows=190 loops=1)
        Join Filter: ((p.market_id = o.market_id) AND (p.outcome_code = o.outcome_code) AND (p.model_version_id = mv.model_version_id))
        Rows Removed by Join Filter: 380
        Buffers: shared hit=33930, temp read=1372 written=2482
        ->  Hash Right Join  (cost=143540.21..144500.53 rows=120 width=104) (actual time=1387.467..1426.577 rows=190 loops=1)
              Hash Cond: ((o_1.match_id = m.match_id) AND (o_1.market_id = o.market_id) AND (o_1.outcome_code = o.outcome_code))
              Buffers: shared hit=33160, temp read=1372 written=2482
              ->  HashAggregate  (cost=143076.63..143383.93 rows=30730 width=136) (actual time=1340.535..1392.660 rows=93770 loops=1)
                    Group Key: o_1.match_id, o_1.market_id, o_1.outcome_code
                    Batches: 5  Memory Usage: 5681kB  Disk Usage: 11768kB
                    Buffers: shared hit=32991, temp read=1372 written=2482
                    ->  WindowAgg  (cost=2.88..134625.74 rows=307305 width=93) (actual time=0.140..1224.372 rows=307192 loops=1)
                          Buffers: shared hit=32991
                          ->  Incremental Sort  (cost=2.88..50885.13 rows=307305 width=25) (actual time=0.092..256.350 rows=307192 loops=1)
                                Sort Key: o_1.match_id, o_1.market_id, o_1.odds_source_id, o_1.is_closing
                                Presorted Key: o_1.match_id, o_1.market_id
                                Full-sort Groups: 8022  Sort Method: quicksort  Average Memory: 27kB  Peak Memory: 27kB
                                Buffers: shared hit=32991
                                ->  Nested Loop  (cost=1.64..41627.15 rows=307305 width=25) (actual time=0.050..183.576 rows=307192 loops=1)
                                      Join Filter: (o_1.market_id = oc.market_id)
                                      Rows Removed by Join Filter: 122873
                                      Buffers: shared hit=32991
                                      ->  Nested Loop  (cost=0.56..33943.39 rows=307305 width=21) (actual time=0.029..128.848 rows=307192 loops=1)
                                            Buffers: shared hit=32990
                                            ->  Index Scan using pk_odds_match_market_outcome_source_closing on odds o_1  (cost=0.42..26951.48 rows=307305 width=17) (actual time=0.012..53.291 rows=307192 loops=1)
                                                  Index Cond: (is_closing = true)
                                                  Buffers: shared hit=32982
                                            ->  Memoize  (cost=0.14..0.16 rows=1 width=6) (actual time=0.000..0.000 rows=1 loops=307192)
                                                  Cache Key: o_1.odds_source_id
                                                  Cache Mode: logical
                                                  Hits: 307188  Misses: 4  Evictions: 0  Overflows: 0  Memory Usage: 1kB
                                                  Buffers: shared hit=8
                                                  ->  Index Scan using pk_odds_sources_odds_source_id on odds_sources os  (cost=0.13..0.15 rows=1 width=6) (actual time=0.003..0.003 rows=1 loops=4)
                                                        Index Cond: (odds_source_id = o_1.odds_source_id)
                                                        Buffers: shared hit=8
                                      ->  Materialize  (cost=1.07..1.13 rows=2 width=6) (actual time=0.000..0.000 rows=1 loops=307192)
                                            Buffers: shared hit=1
                                            ->  Subquery Scan on oc  (cost=1.07..1.12 rows=2 width=6) (actual time=0.016..0.017 rows=2 loops=1)
                                                  Buffers: shared hit=1
                                                  ->  HashAggregate  (cost=1.07..1.10 rows=2 width=6) (actual time=0.014..0.015 rows=2 loops=1)
                                                        Group Key: outcomes.market_id
                                                        Batches: 1  Memory Usage: 24kB
                                                        Buffers: shared hit=1
                                                        ->  Seq Scan on outcomes  (cost=0.00..1.05 rows=5 width=2) (actual time=0.002..0.002 rows=5 loops=1)
                                                              Buffers: shared hit=1
              ->  Hash  (cost=461.48..461.48 rows=120 width=40) (actual time=27.102..27.110 rows=190 loops=1)
                    Buckets: 1024  Batches: 1  Memory Usage: 22kB
                    Buffers: shared hit=169
                    ->  Nested Loop  (cost=18.34..461.48 rows=120 width=40) (actual time=25.968..27.065 rows=190 loops=1)
                          Buffers: shared hit=169
                          ->  Nested Loop  (cost=17.30..456.78 rows=24 width=30) (actual time=25.940..27.008 rows=38 loops=1)
                                Buffers: shared hit=166
                                ->  Hash Join  (cost=17.16..454.93 rows=24 width=32) (actual time=25.922..26.978 rows=38 loops=1)
                                      Hash Cond: (m.away_team_id = at.team_id)
                                      Join Filter: ((ht.name = 'Arsenal'::text) OR (at.name = 'Arsenal'::text))
                                      Rows Removed by Join Filter: 2638
                                      Buffers: shared hit=164
                                      ->  Hash Join  (cost=9.21..439.95 rows=2679 width=27) (actual time=1.432..2.447 rows=2676 loops=1)
                                            Hash Cond: (m.home_team_id = ht.team_id)
                                            Buffers: shared hit=161
                                            ->  Hash Join  (cost=1.26..424.83 rows=2679 width=22) (actual time=1.385..2.103 rows=2676 loops=1)
                                                  Hash Cond: (m.season_id = s.season_id)
                                                  Buffers: shared hit=158
                                                  ->  Seq Scan on matches m  (cost=0.00..344.54 rows=18754 width=24) (actual time=0.008..0.817 rows=18754 loops=1)
                                                        Buffers: shared hit=157
                                                  ->  Hash  (cost=1.24..1.24 rows=1 width=2) (actual time=0.013..0.014 rows=1 loops=1)
                                                        Buckets: 1024  Batches: 1  Memory Usage: 9kB
                                                        Buffers: shared hit=1
                                                        ->  Seq Scan on seasons s  (cost=0.00..1.24 rows=1 width=2) (actual time=0.011..0.012 rows=1 loops=1)
                                                              Filter: ((((start_year)::text || '/'::text) || lpad((((start_year + 1) % 100))::text, 2, '0'::text)) = '2024/25'::text)
                                                              Rows Removed by Filter: 6
                                                              Buffers: shared hit=1
                                            ->  Hash  (cost=5.20..5.20 rows=220 width=13) (actual time=0.037..0.038 rows=220 loops=1)
                                                  Buckets: 1024  Batches: 1  Memory Usage: 19kB
                                                  Buffers: shared hit=3
                                                  ->  Seq Scan on teams ht  (cost=0.00..5.20 rows=220 width=13) (actual time=0.004..0.016 rows=220 loops=1)
                                                        Buffers: shared hit=3
                                      ->  Hash  (cost=5.20..5.20 rows=220 width=13) (actual time=24.250..24.250 rows=220 loops=1)
                                            Buckets: 1024  Batches: 1  Memory Usage: 19kB
                                            Buffers: shared hit=3
                                            ->  Seq Scan on teams at  (cost=0.00..5.20 rows=220 width=13) (actual time=24.189..24.210 rows=220 loops=1)
                                                  Buffers: shared hit=3
                                ->  Memoize  (cost=0.14..0.16 rows=1 width=2) (actual time=0.001..0.001 rows=1 loops=38)
                                      Cache Key: m.competition_id
                                      Cache Mode: logical
                                      Hits: 37  Misses: 1  Evictions: 0  Overflows: 0  Memory Usage: 1kB
                                      Buffers: shared hit=2
                                      ->  Index Only Scan using pk_competitions_competition_id on competitions c  (cost=0.13..0.15 rows=1 width=2) (actual time=0.010..0.010 rows=1 loops=1)
                                            Index Cond: (competition_id = m.competition_id)
                                            Heap Fetches: 1
                                            Buffers: shared hit=2
                          ->  Materialize  (cost=1.04..3.22 rows=5 width=10) (actual time=0.001..0.001 rows=5 loops=38)
                                Buffers: shared hit=3
                                ->  Nested Loop  (cost=1.04..3.19 rows=5 width=10) (actual time=0.023..0.027 rows=5 loops=1)
                                      Buffers: shared hit=3
                                      ->  Seq Scan on model_versions mv  (cost=0.00..1.01 rows=1 width=2) (actual time=0.004..0.005 rows=1 loops=1)
                                            Buffers: shared hit=1
                                      ->  Hash Join  (cost=1.04..2.13 rows=5 width=8) (actual time=0.016..0.019 rows=5 loops=1)
                                            Hash Cond: (o.market_id = mk.market_id)
                                            Buffers: shared hit=2
                                            ->  Seq Scan on outcomes o  (cost=0.00..1.05 rows=5 width=4) (actual time=0.002..0.003 rows=5 loops=1)
                                                  Buffers: shared hit=1
                                            ->  Hash  (cost=1.02..1.02 rows=2 width=6) (actual time=0.006..0.007 rows=2 loops=1)
                                                  Buckets: 1024  Batches: 1  Memory Usage: 9kB
                                                  Buffers: shared hit=1
                                                  ->  Seq Scan on markets mk  (cost=0.00..1.02 rows=2 width=6) (actual time=0.004..0.004 rows=2 loops=1)
                                                        Buffers: shared hit=1
        ->  Index Scan using pk_predictions_match_market_outcome_version on predictions p  (cost=0.42..0.76 rows=5 width=16) (actual time=0.002..0.002 rows=3 loops=190)
              Index Cond: (match_id = m.match_id)
              Buffers: shared hit=770
Planning:
  Buffers: shared hit=52
Planning Time: 2.885 ms
JIT:
  Functions: 103
  Options: Inlining false, Optimization false, Expressions true, Deforming true
  Timing: Generation 2.623 ms, Inlining 0.000 ms, Optimization 1.198 ms, Emission 26.940 ms, Total 30.761 ms
Execution Time: 1431.057 ms
```

</details>

<details><summary>02_matchday, before</summary>

```text
Sort  (cost=144525.89..144525.92 rows=10 width=102) (actual time=1420.432..1420.447 rows=50 loops=1)
  Sort Key: ht.name, mk.code, o.outcome_code
  Sort Method: quicksort  Memory: 28kB
  Buffers: shared hit=33413, temp read=1372 written=2482
  ->  Nested Loop Left Join  (cost=143481.31..144525.73 rows=10 width=102) (actual time=1381.438..1420.395 rows=50 loops=1)
        Join Filter: (p.model_version_id = mv.model_version_id)
        Buffers: shared hit=33413, temp read=1372 written=2482
        ->  Hash Right Join  (cost=143480.89..144441.15 rows=10 width=104) (actual time=1381.406..1420.202 rows=50 loops=1)
              Hash Cond: ((o_1.match_id = m.match_id) AND (o_1.market_id = o.market_id) AND (o_1.outcome_code = o.outcome_code))
              Buffers: shared hit=33213, temp read=1372 written=2482
              ->  HashAggregate  (cost=143072.85..143380.13 rows=30728 width=136) (actual time=1337.796..1389.620 rows=93770 loops=1)
                    Group Key: o_1.match_id, o_1.market_id, o_1.outcome_code
                    Batches: 5  Memory Usage: 5681kB  Disk Usage: 11768kB
                    Buffers: shared hit=32991, temp read=1372 written=2482
                    ->  WindowAgg  (cost=2.88..134622.51 rows=307285 width=93) (actual time=0.131..1223.281 rows=307192 loops=1)
                          Buffers: shared hit=32991
                          ->  Incremental Sort  (cost=2.88..50887.35 rows=307285 width=25) (actual time=0.086..255.408 rows=307192 loops=1)
                                Sort Key: o_1.match_id, o_1.market_id, o_1.odds_source_id, o_1.is_closing
                                Presorted Key: o_1.match_id, o_1.market_id
                                Full-sort Groups: 8022  Sort Method: quicksort  Average Memory: 27kB  Peak Memory: 27kB
                                Buffers: shared hit=32991
                                ->  Nested Loop  (cost=1.64..41625.90 rows=307285 width=25) (actual time=0.039..184.673 rows=307192 loops=1)
                                      Join Filter: (o_1.market_id = oc.market_id)
                                      Rows Removed by Join Filter: 122873
                                      Buffers: shared hit=32991
                                      ->  Nested Loop  (cost=0.56..33942.64 rows=307285 width=21) (actual time=0.022..129.967 rows=307192 loops=1)
                                            Buffers: shared hit=32990
                                            ->  Index Scan using pk_odds_match_market_outcome_source_closing on odds o_1  (cost=0.42..26951.18 rows=307285 width=17) (actual time=0.010..52.865 rows=307192 loops=1)
                                                  Index Cond: (is_closing = true)
                                                  Buffers: shared hit=32982
                                            ->  Memoize  (cost=0.14..0.16 rows=1 width=6) (actual time=0.000..0.000 rows=1 loops=307192)
                                                  Cache Key: o_1.odds_source_id
                                                  Cache Mode: logical
                                                  Hits: 307188  Misses: 4  Evictions: 0  Overflows: 0  Memory Usage: 1kB
                                                  Buffers: shared hit=8
                                                  ->  Index Scan using pk_odds_sources_odds_source_id on odds_sources os  (cost=0.13..0.15 rows=1 width=6) (actual time=0.003..0.003 rows=1 loops=4)
                                                        Index Cond: (odds_source_id = o_1.odds_source_id)
                                                        Buffers: shared hit=8
                                      ->  Materialize  (cost=1.07..1.13 rows=2 width=6) (actual time=0.000..0.000 rows=1 loops=307192)
                                            Buffers: shared hit=1
                                            ->  Subquery Scan on oc  (cost=1.07..1.12 rows=2 width=6) (actual time=0.013..0.014 rows=2 loops=1)
                                                  Buffers: shared hit=1
                                                  ->  HashAggregate  (cost=1.07..1.10 rows=2 width=6) (actual time=0.011..0.012 rows=2 loops=1)
                                                        Group Key: outcomes.market_id
                                                        Batches: 1  Memory Usage: 24kB
                                                        Buffers: shared hit=1
                                                        ->  Seq Scan on outcomes  (cost=0.00..1.05 rows=5 width=2) (actual time=0.002..0.003 rows=5 loops=1)
                                                              Buffers: shared hit=1
              ->  Hash  (cost=407.87..407.87 rows=10 width=40) (actual time=23.390..23.396 rows=50 loops=1)
                    Buckets: 1024  Batches: 1  Memory Usage: 12kB
                    Buffers: shared hit=222
                    ->  Nested Loop  (cost=2.68..407.87 rows=10 width=40) (actual time=23.341..23.377 rows=50 loops=1)
                          Buffers: shared hit=222
                          ->  Merge Join  (cost=2.14..2.22 rows=5 width=8) (actual time=22.516..22.520 rows=5 loops=1)
                                Merge Cond: (o.market_id = mk.market_id)
                                Buffers: shared hit=2
                                ->  Sort  (cost=1.11..1.12 rows=5 width=4) (actual time=22.485..22.486 rows=5 loops=1)
                                      Sort Key: o.market_id
                                      Sort Method: quicksort  Memory: 25kB
                                      Buffers: shared hit=1
                                      ->  Seq Scan on outcomes o  (cost=0.00..1.05 rows=5 width=4) (actual time=22.475..22.479 rows=5 loops=1)
                                            Buffers: shared hit=1
                                ->  Sort  (cost=1.03..1.03 rows=2 width=6) (actual time=0.018..0.019 rows=2 loops=1)
                                      Sort Key: mk.market_id
                                      Sort Method: quicksort  Memory: 25kB
                                      Buffers: shared hit=1
                                      ->  Seq Scan on markets mk  (cost=0.00..1.02 rows=2 width=6) (actual time=0.010..0.010 rows=2 loops=1)
                                            Buffers: shared hit=1
                          ->  Materialize  (cost=0.54..405.53 rows=2 width=32) (actual time=0.164..0.170 rows=10 loops=5)
                                Buffers: shared hit=220
                                ->  Nested Loop  (cost=0.54..405.52 rows=2 width=32) (actual time=0.820..0.843 rows=10 loops=1)
                                      Buffers: shared hit=220
                                      ->  Seq Scan on model_versions mv  (cost=0.00..1.01 rows=1 width=2) (actual time=0.004..0.004 rows=1 loops=1)
                                            Buffers: shared hit=1
                                      ->  Nested Loop  (cost=0.54..404.49 rows=2 width=30) (actual time=0.814..0.836 rows=10 loops=1)
                                            Buffers: shared hit=219
                                            ->  Nested Loop  (cost=0.27..399.22 rows=2 width=25) (actual time=0.807..0.821 rows=10 loops=1)
                                                  Buffers: shared hit=189
                                                  ->  Nested Loop  (cost=0.00..393.96 rows=2 width=20) (actual time=0.778..0.782 rows=10 loops=1)
                                                        Join Filter: (s.season_id = m.season_id)
                                                        Rows Removed by Join Filter: 60
                                                        Buffers: shared hit=159
                                                        ->  Seq Scan on seasons s  (cost=0.00..1.07 rows=7 width=2) (actual time=0.003..0.004 rows=7 loops=1)
                                                              Buffers: shared hit=1
                                                        ->  Materialize  (cost=0.00..392.69 rows=2 width=22) (actual time=0.100..0.110 rows=10 loops=7)
                                                              Buffers: shared hit=158
                                                              ->  Nested Loop  (cost=0.00..392.68 rows=2 width=22) (actual time=0.695..0.763 rows=10 loops=1)
                                                                    Join Filter: (c.competition_id = m.competition_id)
                                                                    Rows Removed by Join Filter: 11
                                                                    Buffers: shared hit=158
                                                                    ->  Seq Scan on competitions c  (cost=0.00..1.10 rows=1 width=2) (actual time=0.006..0.007 rows=1 loops=1)
                                                                          Filter: (code = 'E0'::text)
                                                                          Rows Removed by Filter: 7
                                                                          Buffers: shared hit=1
                                                                    ->  Seq Scan on matches m  (cost=0.00..391.43 rows=12 width=24) (actual time=0.654..0.747 rows=21 loops=1)
                                                                          Filter: (match_date = '2026-05-24'::date)
                                                                          Rows Removed by Filter: 18733
                                                                          Buffers: shared hit=157
                                                  ->  Index Scan using pk_teams_team_id on teams ht  (cost=0.27..2.62 rows=1 width=13) (actual time=0.003..0.003 rows=1 loops=10)
                                                        Index Cond: (team_id = m.home_team_id)
                                                        Buffers: shared hit=30
                                            ->  Index Scan using pk_teams_team_id on teams at  (cost=0.27..2.62 rows=1 width=13) (actual time=0.001..0.001 rows=1 loops=10)
                                                  Index Cond: (team_id = m.away_team_id)
                                                  Buffers: shared hit=30
        ->  Index Scan using pk_predictions_match_market_outcome_version on predictions p  (cost=0.42..8.44 rows=1 width=16) (actual time=0.002..0.002 rows=1 loops=50)
              Index Cond: ((match_id = m.match_id) AND (market_id = o.market_id) AND (outcome_code = o.outcome_code))
              Buffers: shared hit=200
Planning:
  Buffers: shared hit=52
Planning Time: 2.809 ms
JIT:
  Functions: 93
  Options: Inlining false, Optimization false, Expressions true, Deforming true
  Timing: Generation 2.297 ms, Inlining 0.000 ms, Optimization 1.067 ms, Emission 25.334 ms, Total 28.698 ms
Execution Time: 1423.876 ms
```

</details>

<details><summary>03_track_record_league, before</summary>

```text
GroupAggregate  (cost=4883.34..4894.72 rows=1 width=84) (actual time=170.205..176.430 rows=12 loops=1)
  Group Key: s.start_year, mk.code, mv.name
  Buffers: shared hit=168335, temp read=943 written=944
  ->  Incremental Sort  (cost=4883.34..4894.65 rows=2 width=61) (actual time=170.119..175.612 rows=4560 loops=1)
        Sort Key: s.start_year, mk.code, mv.name
        Presorted Key: s.start_year
        Full-sort Groups: 6  Sort Method: quicksort  Average Memory: 29kB  Peak Memory: 29kB
        Pre-sorted Groups: 6  Sort Method: quicksort  Average Memory: 78kB  Peak Memory: 78kB
        Buffers: shared hit=168335, temp read=943 written=944
        ->  Nested Loop  (cost=4872.11..4894.56 rows=1 width=61) (actual time=168.964..174.549 rows=4560 loops=1)
              Join Filter: (mk.market_id = p.market_id)
              Rows Removed by Join Filter: 2280
              Buffers: shared hit=168335, temp read=943 written=944
              ->  Nested Loop  (cost=4872.11..4893.51 rows=1 width=59) (actual time=168.957..171.482 rows=4560 loops=1)
                    Join Filter: (s.season_id = m.season_id)
                    Rows Removed by Join Filter: 27360
                    Buffers: shared hit=163775, temp read=943 written=944
                    ->  Index Scan using uq_seasons_start_year on seasons s  (cost=0.13..12.24 rows=7 width=4) (actual time=0.004..0.008 rows=7 loops=1)
                          Buffers: shared hit=2
                    ->  Materialize  (cost=4871.98..4881.17 rows=1 width=59) (actual time=12.748..24.197 rows=4560 loops=7)
                          Buffers: shared hit=163773, temp read=943 written=944
                          ->  Nested Loop  (cost=4871.98..4881.17 rows=1 width=59) (actual time=89.235..167.573 rows=4560 loops=1)
                                Buffers: shared hit=163773, temp read=943 written=944
                                ->  Nested Loop  (cost=4871.85..4880.99 rows=1 width=58) (actual time=86.189..149.024 rows=32518 loops=1)
                                      Buffers: shared hit=98737, temp read=943 written=944
                                      ->  Nested Loop  (cost=4871.56..4872.69 rows=1 width=58) (actual time=86.170..123.563 rows=32518 loops=1)
                                            Join Filter: (mv.model_version_id = p.model_version_id)
                                            Buffers: shared hit=1183, temp read=943 written=944
                                            ->  Seq Scan on model_versions mv  (cost=0.00..1.01 rows=1 width=5) (actual time=0.004..0.005 rows=1 loops=1)
                                                  Buffers: shared hit=1
                                            ->  GroupAggregate  (cost=4871.56..4871.63 rows=2 width=57) (actual time=86.164..120.441 rows=32518 loops=1)
                                                  Group Key: p.model_version_id, p.match_id, p.market_id
                                                  Buffers: shared hit=1182, temp read=943 written=944
                                                  ->  Sort  (cost=4871.56..4871.56 rows=2 width=55) (actual time=86.150..91.456 rows=81295 loops=1)
                                                        Sort Key: p.model_version_id, p.match_id, p.market_id
                                                        Sort Method: external sort  Disk: 3776kB
                                                        Buffers: shared hit=1182, temp read=943 written=944
                                                        ->  Hash Join  (cost=2827.40..4871.55 rows=2 width=55) (actual time=30.675..52.729 rows=81295 loops=1)
                                                              Hash Cond: ((p.model_version_id = t.model_version_id) AND (p.match_id = t.match_id) AND (p.market_id = t.market_id))
                                                              Buffers: shared hit=1182
                                                              ->  Seq Scan on predictions p  (cost=0.00..1403.95 rows=81295 width=23) (actual time=0.004..5.544 rows=81295 loops=1)
                                                                    Filter: (outcome_occurred IS NOT NULL)
                                                                    Buffers: shared hit=591
                                                              ->  Hash  (cost=2542.50..2542.50 rows=16280 width=40) (actual time=30.661..30.662 rows=32518 loops=1)
                                                                    Buckets: 32768 (originally 16384)  Batches: 1 (originally 1)  Memory Usage: 1833kB
                                                                    Buffers: shared hit=591
                                                                    ->  Subquery Scan on t  (cost=2216.90..2542.50 rows=16280 width=40) (actual time=19.618..26.548 rows=32518 loops=1)
                                                                          Buffers: shared hit=591
                                                                          ->  HashAggregate  (cost=2216.90..2379.70 rows=16280 width=40) (actual time=19.617..24.309 rows=32518 loops=1)
                                                                                Group Key: predictions.model_version_id, predictions.match_id, predictions.market_id
                                                                                Batches: 1  Memory Usage: 4369kB
                                                                                Buffers: shared hit=591
                                                                                ->  Seq Scan on predictions  (cost=0.00..1403.95 rows=81295 width=14) (actual time=0.001..3.352 rows=81295 loops=1)
                                                                                      Buffers: shared hit=591
                                      ->  Index Scan using pk_matches_match_id on matches m  (cost=0.29..8.30 rows=1 width=8) (actual time=0.001..0.001 rows=1 loops=32518)
                                            Index Cond: (match_id = p.match_id)
                                            Buffers: shared hit=97554
                                ->  Index Scan using pk_competitions_competition_id on competitions c  (cost=0.13..0.15 rows=1 width=5) (actual time=0.000..0.000 rows=0 loops=32518)
                                      Index Cond: (competition_id = m.competition_id)
                                      Filter: (code = 'E0'::text)
                                      Rows Removed by Filter: 1
                                      Buffers: shared hit=65036
              ->  Seq Scan on markets mk  (cost=0.00..1.02 rows=2 width=6) (actual time=0.000..0.000 rows=2 loops=4560)
                    Buffers: shared hit=4560
Planning:
  Buffers: shared hit=14
Planning Time: 0.661 ms
Execution Time: 177.118 ms
```

</details>

<details><summary>04_head_to_head, before</summary>

```text
Sort  (cost=29.67..29.68 rows=1 width=58) (actual time=0.073..0.074 rows=14 loops=1)
  Sort Key: m.match_date DESC
  Sort Method: quicksort  Memory: 25kB
  Buffers: shared hit=80
  ->  Nested Loop  (cost=0.55..29.66 rows=1 width=58) (actual time=0.024..0.068 rows=14 loops=1)
        Buffers: shared hit=80
        ->  Nested Loop  (cost=0.42..29.48 rows=1 width=28) (actual time=0.021..0.056 rows=14 loops=1)
              Buffers: shared hit=52
              ->  Nested Loop  (cost=0.29..29.33 rows=1 width=30) (actual time=0.020..0.046 rows=14 loops=1)
                    Buffers: shared hit=24
                    ->  Nested Loop  (cost=0.00..12.70 rows=2 width=26) (actual time=0.017..0.036 rows=2 loops=1)
                          Join Filter: (((ht.name = 'Arsenal'::text) AND (at.name = 'Chelsea'::text)) OR ((ht.name = 'Chelsea'::text) AND (at.name = 'Arsenal'::text)))
                          Rows Removed by Join Filter: 2
                          Buffers: shared hit=6
                          ->  Seq Scan on teams ht  (cost=0.00..6.30 rows=2 width=13) (actual time=0.010..0.019 rows=2 loops=1)
                                Filter: ((name = 'Arsenal'::text) OR (name = 'Chelsea'::text))
                                Rows Removed by Filter: 218
                                Buffers: shared hit=3
                          ->  Materialize  (cost=0.00..6.31 rows=2 width=13) (actual time=0.003..0.007 rows=2 loops=2)
                                Buffers: shared hit=3
                                ->  Seq Scan on teams at  (cost=0.00..6.30 rows=2 width=13) (actual time=0.004..0.013 rows=2 loops=1)
                                      Filter: ((name = 'Chelsea'::text) OR (name = 'Arsenal'::text))
                                      Rows Removed by Filter: 218
                                      Buffers: shared hit=3
                    ->  Index Scan using uq_matches_home_away_date on matches m  (cost=0.29..8.31 rows=1 width=20) (actual time=0.002..0.004 rows=7 loops=2)
                          Index Cond: ((home_team_id = ht.team_id) AND (away_team_id = at.team_id))
                          Buffers: shared hit=18
              ->  Index Only Scan using pk_competitions_competition_id on competitions c  (cost=0.13..0.15 rows=1 width=2) (actual time=0.000..0.000 rows=1 loops=14)
                    Index Cond: (competition_id = m.competition_id)
                    Heap Fetches: 14
                    Buffers: shared hit=28
        ->  Index Scan using pk_seasons_season_id on seasons s  (cost=0.13..0.15 rows=1 width=4) (actual time=0.000..0.000 rows=1 loops=14)
              Index Cond: (season_id = m.season_id)
              Buffers: shared hit=28
Planning:
  Buffers: shared hit=28
Planning Time: 0.323 ms
Execution Time: 0.091 ms
```

</details>

<details><summary>01_team_season, after LATERAL</summary>

```text
Sort  (cost=3701.18..3701.48 rows=120 width=102) (actual time=12.041..12.050 rows=190 loops=1)
  Sort Key: m.match_date, mk.code, o.outcome_code
  Sort Method: quicksort  Memory: 39kB
  Buffers: shared hit=2057
  ->  Nested Loop Left Join  (cost=44.47..3697.03 rows=120 width=102) (actual time=1.801..11.960 rows=190 loops=1)
        Buffers: shared hit=2057
        ->  Nested Loop Left Join  (cost=18.76..608.39 rows=120 width=44) (actual time=1.710..3.286 rows=190 loops=1)
              Join Filter: ((p.market_id = o.market_id) AND (p.outcome_code = o.outcome_code) AND (p.model_version_id = mv.model_version_id))
              Rows Removed by Join Filter: 380
              Buffers: shared hit=939
              ->  Nested Loop  (cost=18.34..461.48 rows=120 width=40) (actual time=1.705..2.941 rows=190 loops=1)
                    Buffers: shared hit=169
                    ->  Nested Loop  (cost=17.30..456.78 rows=24 width=30) (actual time=1.695..2.889 rows=38 loops=1)
                          Buffers: shared hit=166
                          ->  Hash Join  (cost=17.16..454.93 rows=24 width=32) (actual time=1.690..2.866 rows=38 loops=1)
                                Hash Cond: (m.away_team_id = at.team_id)
                                Join Filter: ((ht.name = 'Arsenal'::text) OR (at.name = 'Arsenal'::text))
                                Rows Removed by Join Filter: 2638
                                Buffers: shared hit=164
                                ->  Hash Join  (cost=9.21..439.95 rows=2679 width=27) (actual time=1.376..2.512 rows=2676 loops=1)
                                      Hash Cond: (m.home_team_id = ht.team_id)
                                      Buffers: shared hit=161
                                      ->  Hash Join  (cost=1.26..424.83 rows=2679 width=22) (actual time=1.341..2.157 rows=2676 loops=1)
                                            Hash Cond: (m.season_id = s.season_id)
                                            Buffers: shared hit=158
                                            ->  Seq Scan on matches m  (cost=0.00..344.54 rows=18754 width=24) (actual time=0.002..0.830 rows=18754 loops=1)
                                                  Buffers: shared hit=157
                                            ->  Hash  (cost=1.24..1.24 rows=1 width=2) (actual time=0.006..0.007 rows=1 loops=1)
                                                  Buckets: 1024  Batches: 1  Memory Usage: 9kB
                                                  Buffers: shared hit=1
                                                  ->  Seq Scan on seasons s  (cost=0.00..1.24 rows=1 width=2) (actual time=0.005..0.006 rows=1 loops=1)
                                                        Filter: ((((start_year)::text || '/'::text) || lpad((((start_year + 1) % 100))::text, 2, '0'::text)) = '2024/25'::text)
                                                        Rows Removed by Filter: 6
                                                        Buffers: shared hit=1
                                      ->  Hash  (cost=5.20..5.20 rows=220 width=13) (actual time=0.033..0.033 rows=220 loops=1)
                                            Buckets: 1024  Batches: 1  Memory Usage: 19kB
                                            Buffers: shared hit=3
                                            ->  Seq Scan on teams ht  (cost=0.00..5.20 rows=220 width=13) (actual time=0.002..0.015 rows=220 loops=1)
                                                  Buffers: shared hit=3
                                ->  Hash  (cost=5.20..5.20 rows=220 width=13) (actual time=0.039..0.039 rows=220 loops=1)
                                      Buckets: 1024  Batches: 1  Memory Usage: 19kB
                                      Buffers: shared hit=3
                                      ->  Seq Scan on teams at  (cost=0.00..5.20 rows=220 width=13) (actual time=0.006..0.020 rows=220 loops=1)
                                            Buffers: shared hit=3
                          ->  Memoize  (cost=0.14..0.16 rows=1 width=2) (actual time=0.000..0.000 rows=1 loops=38)
                                Cache Key: m.competition_id
                                Cache Mode: logical
                                Hits: 37  Misses: 1  Evictions: 0  Overflows: 0  Memory Usage: 1kB
                                Buffers: shared hit=2
                                ->  Index Only Scan using pk_competitions_competition_id on competitions c  (cost=0.13..0.15 rows=1 width=2) (actual time=0.003..0.003 rows=1 loops=1)
                                      Index Cond: (competition_id = m.competition_id)
                                      Heap Fetches: 1
                                      Buffers: shared hit=2
                    ->  Materialize  (cost=1.04..3.22 rows=5 width=10) (actual time=0.000..0.001 rows=5 loops=38)
                          Buffers: shared hit=3
                          ->  Nested Loop  (cost=1.04..3.19 rows=5 width=10) (actual time=0.009..0.012 rows=5 loops=1)
                                Buffers: shared hit=3
                                ->  Seq Scan on model_versions mv  (cost=0.00..1.01 rows=1 width=2) (actual time=0.002..0.002 rows=1 loops=1)
                                      Buffers: shared hit=1
                                ->  Hash Join  (cost=1.04..2.13 rows=5 width=8) (actual time=0.006..0.008 rows=5 loops=1)
                                      Hash Cond: (o.market_id = mk.market_id)
                                      Buffers: shared hit=2
                                      ->  Seq Scan on outcomes o  (cost=0.00..1.05 rows=5 width=4) (actual time=0.001..0.001 rows=5 loops=1)
                                            Buffers: shared hit=1
                                      ->  Hash  (cost=1.02..1.02 rows=2 width=6) (actual time=0.002..0.002 rows=2 loops=1)
                                            Buckets: 1024  Batches: 1  Memory Usage: 9kB
                                            Buffers: shared hit=1
                                            ->  Seq Scan on markets mk  (cost=0.00..1.02 rows=2 width=6) (actual time=0.001..0.002 rows=2 loops=1)
                                                  Buffers: shared hit=1
              ->  Index Scan using pk_predictions_match_market_outcome_version on predictions p  (cost=0.42..1.14 rows=5 width=16) (actual time=0.001..0.001 rows=3 loops=190)
                    Index Cond: (match_id = m.match_id)
                    Buffers: shared hit=770
        ->  Aggregate  (cost=25.70..25.71 rows=1 width=128) (actual time=0.045..0.045 rows=1 loops=190)
              Buffers: shared hit=1118
              ->  Subquery Scan on vmp  (cost=23.38..25.68 rows=2 width=36) (actual time=0.016..0.044 rows=4 loops=190)
                    Filter: (vmp.outcome_code = o.outcome_code)
                    Rows Removed by Filter: 6
                    Buffers: shared hit=1118
                    ->  WindowAgg  (cost=23.38..25.58 rows=8 width=93) (actual time=0.014..0.043 rows=10 loops=190)
                          Buffers: shared hit=1118
                          ->  Sort  (cost=23.38..23.40 rows=8 width=25) (actual time=0.009..0.010 rows=10 loops=190)
                                Sort Key: o_1.odds_source_id, o_1.is_closing
                                Sort Method: quicksort  Memory: 25kB
                                Buffers: shared hit=1118
                                ->  Nested Loop  (cost=1.52..23.26 rows=8 width=25) (actual time=0.004..0.007 rows=10 loops=190)
                                      Buffers: shared hit=1118
                                      ->  GroupAggregate  (cost=0.00..1.08 rows=1 width=6) (actual time=0.001..0.001 rows=1 loops=190)
                                            Buffers: shared hit=190
                                            ->  Seq Scan on outcomes  (cost=0.00..1.06 rows=2 width=2) (actual time=0.000..0.001 rows=3 loops=190)
                                                  Filter: (market_id = o.market_id)
                                                  Rows Removed by Filter: 2
                                                  Buffers: shared hit=190
                                      ->  Hash Join  (cost=1.52..22.09 rows=8 width=21) (actual time=0.002..0.005 rows=10 loops=190)
                                            Hash Cond: (o_1.odds_source_id = os.odds_source_id)
                                            Buffers: shared hit=928
                                            ->  Index Scan using pk_odds_match_market_outcome_source_closing on odds o_1  (cost=0.42..20.96 rows=8 width=17) (actual time=0.002..0.003 rows=10 loops=190)
                                                  Index Cond: ((match_id = m.match_id) AND (market_id = o.market_id) AND (is_closing = true))
                                                  Buffers: shared hit=927
                                            ->  Hash  (cost=1.04..1.04 rows=4 width=6) (actual time=0.003..0.003 rows=4 loops=1)
                                                  Buckets: 1024  Batches: 1  Memory Usage: 9kB
                                                  Buffers: shared hit=1
                                                  ->  Seq Scan on odds_sources os  (cost=0.00..1.04 rows=4 width=6) (actual time=0.002..0.002 rows=4 loops=1)
                                                        Buffers: shared hit=1
Planning:
  Buffers: shared hit=56
Planning Time: 2.595 ms
Execution Time: 12.121 ms
```

</details>

<details><summary>02_matchday, after LATERAL</summary>

```text
Sort  (cost=750.05..750.07 rows=10 width=102) (actual time=3.393..3.398 rows=50 loops=1)
  Sort Key: ht.name, mk.code, o.outcome_code
  Sort Method: quicksort  Memory: 28kB
  Buffers: shared hit=673
  ->  Nested Loop Left Join  (cost=26.66..749.88 rows=10 width=102) (actual time=0.954..3.362 rows=50 loops=1)
        Buffers: shared hit=673
        ->  Nested Loop Left Join  (cost=0.96..492.50 rows=10 width=44) (actual time=0.857..1.000 rows=50 loops=1)
              Join Filter: (p.model_version_id = mv.model_version_id)
              Buffers: shared hit=422
              ->  Nested Loop  (cost=0.54..407.97 rows=10 width=40) (actual time=0.852..0.904 rows=50 loops=1)
                    Join Filter: (o.market_id = mk.market_id)
                    Rows Removed by Join Filter: 20
                    Buffers: shared hit=222
                    ->  Nested Loop  (cost=0.54..406.70 rows=10 width=36) (actual time=0.848..0.886 rows=50 loops=1)
                          Buffers: shared hit=221
                          ->  Seq Scan on outcomes o  (cost=0.00..1.05 rows=5 width=4) (actual time=0.004..0.005 rows=5 loops=1)
                                Buffers: shared hit=1
                          ->  Materialize  (cost=0.54..405.53 rows=2 width=32) (actual time=0.169..0.175 rows=10 loops=5)
                                Buffers: shared hit=220
                                ->  Nested Loop  (cost=0.54..405.52 rows=2 width=32) (actual time=0.843..0.867 rows=10 loops=1)
                                      Buffers: shared hit=220
                                      ->  Seq Scan on model_versions mv  (cost=0.00..1.01 rows=1 width=2) (actual time=0.001..0.001 rows=1 loops=1)
                                            Buffers: shared hit=1
                                      ->  Nested Loop  (cost=0.54..404.49 rows=2 width=30) (actual time=0.841..0.864 rows=10 loops=1)
                                            Buffers: shared hit=219
                                            ->  Nested Loop  (cost=0.27..399.22 rows=2 width=25) (actual time=0.839..0.854 rows=10 loops=1)
                                                  Buffers: shared hit=189
                                                  ->  Nested Loop  (cost=0.00..393.96 rows=2 width=20) (actual time=0.834..0.837 rows=10 loops=1)
                                                        Join Filter: (s.season_id = m.season_id)
                                                        Rows Removed by Join Filter: 60
                                                        Buffers: shared hit=159
                                                        ->  Seq Scan on seasons s  (cost=0.00..1.07 rows=7 width=2) (actual time=0.001..0.002 rows=7 loops=1)
                                                              Buffers: shared hit=1
                                                        ->  Materialize  (cost=0.00..392.69 rows=2 width=22) (actual time=0.108..0.118 rows=10 loops=7)
                                                              Buffers: shared hit=158
                                                              ->  Nested Loop  (cost=0.00..392.68 rows=2 width=22) (actual time=0.751..0.823 rows=10 loops=1)
                                                                    Join Filter: (c.competition_id = m.competition_id)
                                                                    Rows Removed by Join Filter: 11
                                                                    Buffers: shared hit=158
                                                                    ->  Seq Scan on competitions c  (cost=0.00..1.10 rows=1 width=2) (actual time=0.003..0.004 rows=1 loops=1)
                                                                          Filter: (code = 'E0'::text)
                                                                          Rows Removed by Filter: 7
                                                                          Buffers: shared hit=1
                                                                    ->  Seq Scan on matches m  (cost=0.00..391.43 rows=12 width=24) (actual time=0.719..0.816 rows=21 loops=1)
                                                                          Filter: (match_date = '2026-05-24'::date)
                                                                          Rows Removed by Filter: 18733
                                                                          Buffers: shared hit=157
                                                  ->  Index Scan using pk_teams_team_id on teams ht  (cost=0.27..2.62 rows=1 width=13) (actual time=0.001..0.001 rows=1 loops=10)
                                                        Index Cond: (team_id = m.home_team_id)
                                                        Buffers: shared hit=30
                                            ->  Index Scan using pk_teams_team_id on teams at  (cost=0.27..2.62 rows=1 width=13) (actual time=0.001..0.001 rows=1 loops=10)
                                                  Index Cond: (team_id = m.away_team_id)
                                                  Buffers: shared hit=30
                    ->  Materialize  (cost=0.00..1.03 rows=2 width=6) (actual time=0.000..0.000 rows=1 loops=50)
                          Buffers: shared hit=1
                          ->  Seq Scan on markets mk  (cost=0.00..1.02 rows=2 width=6) (actual time=0.003..0.003 rows=2 loops=1)
                                Buffers: shared hit=1
              ->  Index Scan using pk_predictions_match_market_outcome_version on predictions p  (cost=0.42..8.44 rows=1 width=16) (actual time=0.001..0.001 rows=1 loops=50)
                    Index Cond: ((match_id = m.match_id) AND (market_id = o.market_id) AND (outcome_code = o.outcome_code))
                    Buffers: shared hit=200
        ->  Aggregate  (cost=25.70..25.71 rows=1 width=128) (actual time=0.047..0.047 rows=1 loops=50)
              Buffers: shared hit=251
              ->  Subquery Scan on vmp  (cost=23.38..25.68 rows=2 width=36) (actual time=0.018..0.046 rows=4 loops=50)
                    Filter: (vmp.outcome_code = o.outcome_code)
                    Rows Removed by Filter: 6
                    Buffers: shared hit=251
                    ->  WindowAgg  (cost=23.38..25.58 rows=8 width=93) (actual time=0.014..0.045 rows=10 loops=50)
                          Buffers: shared hit=251
                          ->  Sort  (cost=23.38..23.40 rows=8 width=25) (actual time=0.009..0.009 rows=10 loops=50)
                                Sort Key: o_1.odds_source_id, o_1.is_closing
                                Sort Method: quicksort  Memory: 25kB
                                Buffers: shared hit=251
                                ->  Nested Loop  (cost=1.52..23.26 rows=8 width=25) (actual time=0.004..0.007 rows=10 loops=50)
                                      Buffers: shared hit=251
                                      ->  GroupAggregate  (cost=0.00..1.08 rows=1 width=6) (actual time=0.001..0.001 rows=1 loops=50)
                                            Buffers: shared hit=50
                                            ->  Seq Scan on outcomes  (cost=0.00..1.06 rows=2 width=2) (actual time=0.000..0.001 rows=3 loops=50)
                                                  Filter: (market_id = o.market_id)
                                                  Rows Removed by Filter: 2
                                                  Buffers: shared hit=50
                                      ->  Hash Join  (cost=1.52..22.09 rows=8 width=21) (actual time=0.002..0.005 rows=10 loops=50)
                                            Hash Cond: (o_1.odds_source_id = os.odds_source_id)
                                            Buffers: shared hit=201
                                            ->  Index Scan using pk_odds_match_market_outcome_source_closing on odds o_1  (cost=0.42..20.96 rows=8 width=17) (actual time=0.002..0.003 rows=10 loops=50)
                                                  Index Cond: ((match_id = m.match_id) AND (market_id = o.market_id) AND (is_closing = true))
                                                  Buffers: shared hit=200
                                            ->  Hash  (cost=1.04..1.04 rows=4 width=6) (actual time=0.004..0.004 rows=4 loops=1)
                                                  Buckets: 1024  Batches: 1  Memory Usage: 9kB
                                                  Buffers: shared hit=1
                                                  ->  Seq Scan on odds_sources os  (cost=0.00..1.04 rows=4 width=6) (actual time=0.002..0.002 rows=4 loops=1)
                                                        Buffers: shared hit=1
Planning:
  Buffers: shared hit=56
Planning Time: 2.388 ms
Execution Time: 3.458 ms
```

</details>

<details><summary>01_team_season, after the indexes on matches</summary>

```text
Sort  (cost=3416.68..3416.98 rows=120 width=102) (actual time=12.421..12.433 rows=190 loops=1)
  Sort Key: m.match_date, mk.code, o.outcome_code
  Sort Method: quicksort  Memory: 39kB
  Buffers: shared hit=3883
  ->  Nested Loop Left Join  (cost=43.50..3412.54 rows=120 width=102) (actual time=0.469..12.327 rows=190 loops=1)
        Buffers: shared hit=3883
        ->  Nested Loop Left Join  (cost=17.79..323.92 rows=120 width=44) (actual time=0.335..2.345 rows=190 loops=1)
              Join Filter: ((p.market_id = o.market_id) AND (p.outcome_code = o.outcome_code) AND (p.model_version_id = mv.model_version_id))
              Rows Removed by Join Filter: 380
              Buffers: shared hit=2765
              ->  Nested Loop  (cost=17.38..149.86 rows=120 width=40) (actual time=0.330..1.296 rows=190 loops=1)
                    Buffers: shared hit=39
                    ->  Nested Loop  (cost=16.33..145.15 rows=24 width=30) (actual time=0.321..1.229 rows=38 loops=1)
                          Buffers: shared hit=36
                          ->  Hash Join  (cost=16.19..143.30 rows=24 width=32) (actual time=0.318..1.200 rows=38 loops=1)
                                Hash Cond: (m.away_team_id = at.team_id)
                                Join Filter: ((ht.name = 'Arsenal'::text) OR (at.name = 'Arsenal'::text))
                                Rows Removed by Join Filter: 2638
                                Buffers: shared hit=34
                                ->  Hash Join  (cost=8.24..128.32 rows=2679 width=27) (actual time=0.048..0.840 rows=2676 loops=1)
                                      Hash Cond: (m.home_team_id = ht.team_id)
                                      Buffers: shared hit=31
                                      ->  Nested Loop  (cost=0.29..113.20 rows=2679 width=22) (actual time=0.013..0.481 rows=2676 loops=1)
                                            Buffers: shared hit=28
                                            ->  Seq Scan on seasons s  (cost=0.00..1.24 rows=1 width=2) (actual time=0.004..0.009 rows=1 loops=1)
                                                  Filter: ((((start_year)::text || '/'::text) || lpad((((start_year + 1) % 100))::text, 2, '0'::text)) = '2024/25'::text)
                                                  Rows Removed by Filter: 6
                                                  Buffers: shared hit=1
                                            ->  Index Scan using ix_matches_season on matches m  (cost=0.29..85.17 rows=2679 width=24) (actual time=0.008..0.228 rows=2676 loops=1)
                                                  Index Cond: (season_id = s.season_id)
                                                  Buffers: shared hit=27
                                      ->  Hash  (cost=5.20..5.20 rows=220 width=13) (actual time=0.032..0.033 rows=220 loops=1)
                                            Buckets: 1024  Batches: 1  Memory Usage: 19kB
                                            Buffers: shared hit=3
                                            ->  Seq Scan on teams ht  (cost=0.00..5.20 rows=220 width=13) (actual time=0.001..0.015 rows=220 loops=1)
                                                  Buffers: shared hit=3
                                ->  Hash  (cost=5.20..5.20 rows=220 width=13) (actual time=0.040..0.040 rows=220 loops=1)
                                      Buckets: 1024  Batches: 1  Memory Usage: 19kB
                                      Buffers: shared hit=3
                                      ->  Seq Scan on teams at  (cost=0.00..5.20 rows=220 width=13) (actual time=0.006..0.021 rows=220 loops=1)
                                            Buffers: shared hit=3
                          ->  Memoize  (cost=0.14..0.16 rows=1 width=2) (actual time=0.000..0.000 rows=1 loops=38)
                                Cache Key: m.competition_id
                                Cache Mode: logical
                                Hits: 37  Misses: 1  Evictions: 0  Overflows: 0  Memory Usage: 1kB
                                Buffers: shared hit=2
                                ->  Index Only Scan using pk_competitions_competition_id on competitions c  (cost=0.13..0.15 rows=1 width=2) (actual time=0.002..0.002 rows=1 loops=1)
                                      Index Cond: (competition_id = m.competition_id)
                                      Heap Fetches: 1
                                      Buffers: shared hit=2
                    ->  Materialize  (cost=1.04..3.22 rows=5 width=10) (actual time=0.000..0.001 rows=5 loops=38)
                          Buffers: shared hit=3
                          ->  Nested Loop  (cost=1.04..3.19 rows=5 width=10) (actual time=0.007..0.013 rows=5 loops=1)
                                Buffers: shared hit=3
                                ->  Seq Scan on model_versions mv  (cost=0.00..1.01 rows=1 width=2) (actual time=0.002..0.002 rows=1 loops=1)
                                      Buffers: shared hit=1
                                ->  Hash Join  (cost=1.04..2.13 rows=5 width=8) (actual time=0.005..0.009 rows=5 loops=1)
                                      Hash Cond: (o.market_id = mk.market_id)
                                      Buffers: shared hit=2
                                      ->  Seq Scan on outcomes o  (cost=0.00..1.05 rows=5 width=4) (actual time=0.001..0.002 rows=5 loops=1)
                                            Buffers: shared hit=1
                                      ->  Hash  (cost=1.02..1.02 rows=2 width=6) (actual time=0.002..0.002 rows=2 loops=1)
                                            Buckets: 1024  Batches: 1  Memory Usage: 9kB
                                            Buffers: shared hit=1
                                            ->  Seq Scan on markets mk  (cost=0.00..1.02 rows=2 width=6) (actual time=0.001..0.001 rows=2 loops=1)
                                                  Buffers: shared hit=1
              ->  Index Scan using pk_predictions_match_market_outcome_version on predictions p  (cost=0.42..1.36 rows=5 width=16) (actual time=0.001..0.003 rows=3 loops=190)
                    Index Cond: (match_id = m.match_id)
                    Buffers: shared hit=2575
        ->  Aggregate  (cost=25.70..25.71 rows=1 width=128) (actual time=0.052..0.052 rows=1 loops=190)
              Buffers: shared hit=1118
              ->  Subquery Scan on vmp  (cost=23.38..25.68 rows=2 width=36) (actual time=0.019..0.051 rows=4 loops=190)
                    Filter: (vmp.outcome_code = o.outcome_code)
                    Rows Removed by Filter: 6
                    Buffers: shared hit=1118
                    ->  WindowAgg  (cost=23.38..25.58 rows=8 width=93) (actual time=0.016..0.049 rows=10 loops=190)
                          Buffers: shared hit=1118
                          ->  Sort  (cost=23.38..23.40 rows=8 width=25) (actual time=0.011..0.011 rows=10 loops=190)
                                Sort Key: o_1.odds_source_id, o_1.is_closing
                                Sort Method: quicksort  Memory: 25kB
                                Buffers: shared hit=1118
                                ->  Nested Loop  (cost=1.52..23.26 rows=8 width=25) (actual time=0.005..0.008 rows=10 loops=190)
                                      Buffers: shared hit=1118
                                      ->  GroupAggregate  (cost=0.00..1.08 rows=1 width=6) (actual time=0.002..0.002 rows=1 loops=190)
                                            Buffers: shared hit=190
                                            ->  Seq Scan on outcomes  (cost=0.00..1.06 rows=2 width=2) (actual time=0.000..0.001 rows=3 loops=190)
                                                  Filter: (market_id = o.market_id)
                                                  Rows Removed by Filter: 2
                                                  Buffers: shared hit=190
                                      ->  Hash Join  (cost=1.52..22.09 rows=8 width=21) (actual time=0.003..0.006 rows=10 loops=190)
                                            Hash Cond: (o_1.odds_source_id = os.odds_source_id)
                                            Buffers: shared hit=928
                                            ->  Index Scan using pk_odds_match_market_outcome_source_closing on odds o_1  (cost=0.42..20.96 rows=8 width=17) (actual time=0.002..0.004 rows=10 loops=190)
                                                  Index Cond: ((match_id = m.match_id) AND (market_id = o.market_id) AND (is_closing = true))
                                                  Buffers: shared hit=927
                                            ->  Hash  (cost=1.04..1.04 rows=4 width=6) (actual time=0.003..0.003 rows=4 loops=1)
                                                  Buckets: 1024  Batches: 1  Memory Usage: 9kB
                                                  Buffers: shared hit=1
                                                  ->  Seq Scan on odds_sources os  (cost=0.00..1.04 rows=4 width=6) (actual time=0.002..0.002 rows=4 loops=1)
                                                        Buffers: shared hit=1
Planning:
  Buffers: shared hit=56
Planning Time: 2.801 ms
Execution Time: 12.513 ms
```

</details>

<details><summary>02_matchday, after the indexes on matches</summary>

```text
Sort  (cost=366.79..366.82 rows=10 width=102) (actual time=2.554..2.559 rows=50 loops=1)
  Sort Key: ht.name, mk.code, o.outcome_code
  Sort Method: quicksort  Memory: 28kB
  Buffers: shared hit=519
  ->  Nested Loop Left Join  (cost=26.95..366.62 rows=10 width=102) (actual time=0.123..2.525 rows=50 loops=1)
        Buffers: shared hit=519
        ->  Nested Loop Left Join  (cost=1.25..109.24 rows=10 width=44) (actual time=0.043..0.180 rows=50 loops=1)
              Join Filter: (p.model_version_id = mv.model_version_id)
              Buffers: shared hit=268
              ->  Nested Loop  (cost=0.83..24.71 rows=10 width=40) (actual time=0.040..0.083 rows=50 loops=1)
                    Join Filter: (o.market_id = mk.market_id)
                    Rows Removed by Join Filter: 20
                    Buffers: shared hit=68
                    ->  Nested Loop  (cost=0.83..23.44 rows=10 width=36) (actual time=0.038..0.066 rows=50 loops=1)
                          Buffers: shared hit=67
                          ->  Seq Scan on outcomes o  (cost=0.00..1.05 rows=5 width=4) (actual time=0.004..0.005 rows=5 loops=1)
                                Buffers: shared hit=1
                          ->  Materialize  (cost=0.83..22.27 rows=2 width=32) (actual time=0.007..0.010 rows=10 loops=5)
                                Buffers: shared hit=66
                                ->  Nested Loop  (cost=0.83..22.26 rows=2 width=32) (actual time=0.032..0.046 rows=10 loops=1)
                                      Buffers: shared hit=66
                                      ->  Seq Scan on model_versions mv  (cost=0.00..1.01 rows=1 width=2) (actual time=0.001..0.001 rows=1 loops=1)
                                            Buffers: shared hit=1
                                      ->  Nested Loop  (cost=0.83..21.23 rows=2 width=30) (actual time=0.031..0.044 rows=10 loops=1)
                                            Buffers: shared hit=65
                                            ->  Nested Loop  (cost=0.56..15.97 rows=2 width=25) (actual time=0.029..0.032 rows=10 loops=1)
                                                  Join Filter: (m.season_id = s.season_id)
                                                  Rows Removed by Join Filter: 60
                                                  Buffers: shared hit=35
                                                  ->  Seq Scan on seasons s  (cost=0.00..1.07 rows=7 width=2) (actual time=0.001..0.002 rows=7 loops=1)
                                                        Buffers: shared hit=1
                                                  ->  Materialize  (cost=0.56..14.69 rows=2 width=27) (actual time=0.001..0.003 rows=10 loops=7)
                                                        Buffers: shared hit=34
                                                        ->  Nested Loop  (cost=0.56..14.68 rows=2 width=27) (actual time=0.009..0.019 rows=10 loops=1)
                                                              Buffers: shared hit=34
                                                              ->  Nested Loop  (cost=0.29..9.42 rows=2 width=22) (actual time=0.007..0.010 rows=10 loops=1)
                                                                    Buffers: shared hit=4
                                                                    ->  Seq Scan on competitions c  (cost=0.00..1.10 rows=1 width=2) (actual time=0.002..0.003 rows=1 loops=1)
                                                                          Filter: (code = 'E0'::text)
                                                                          Rows Removed by Filter: 7
                                                                          Buffers: shared hit=1
                                                                    ->  Index Scan using ix_matches_competition_date on matches m  (cost=0.29..8.31 rows=1 width=24) (actual time=0.004..0.005 rows=10 loops=1)
                                                                          Index Cond: ((competition_id = c.competition_id) AND (match_date = '2026-05-24'::date))
                                                                          Buffers: shared hit=3
                                                              ->  Index Scan using pk_teams_team_id on teams ht  (cost=0.27..2.62 rows=1 width=13) (actual time=0.001..0.001 rows=1 loops=10)
                                                                    Index Cond: (team_id = m.home_team_id)
                                                                    Buffers: shared hit=30
                                            ->  Index Scan using pk_teams_team_id on teams at  (cost=0.27..2.62 rows=1 width=13) (actual time=0.001..0.001 rows=1 loops=10)
                                                  Index Cond: (team_id = m.away_team_id)
                                                  Buffers: shared hit=30
                    ->  Materialize  (cost=0.00..1.03 rows=2 width=6) (actual time=0.000..0.000 rows=1 loops=50)
                          Buffers: shared hit=1
                          ->  Seq Scan on markets mk  (cost=0.00..1.02 rows=2 width=6) (actual time=0.001..0.001 rows=2 loops=1)
                                Buffers: shared hit=1
              ->  Index Scan using pk_predictions_match_market_outcome_version on predictions p  (cost=0.42..8.44 rows=1 width=16) (actual time=0.001..0.001 rows=1 loops=50)
                    Index Cond: ((match_id = m.match_id) AND (market_id = o.market_id) AND (outcome_code = o.outcome_code))
                    Buffers: shared hit=200
        ->  Aggregate  (cost=25.70..25.71 rows=1 width=128) (actual time=0.046..0.046 rows=1 loops=50)
              Buffers: shared hit=251
              ->  Subquery Scan on vmp  (cost=23.38..25.68 rows=2 width=36) (actual time=0.017..0.045 rows=4 loops=50)
                    Filter: (vmp.outcome_code = o.outcome_code)
                    Rows Removed by Filter: 6
                    Buffers: shared hit=251
                    ->  WindowAgg  (cost=23.38..25.58 rows=8 width=93) (actual time=0.014..0.044 rows=10 loops=50)
                          Buffers: shared hit=251
                          ->  Sort  (cost=23.38..23.40 rows=8 width=25) (actual time=0.009..0.010 rows=10 loops=50)
                                Sort Key: o_1.odds_source_id, o_1.is_closing
                                Sort Method: quicksort  Memory: 25kB
                                Buffers: shared hit=251
                                ->  Nested Loop  (cost=1.52..23.26 rows=8 width=25) (actual time=0.004..0.007 rows=10 loops=50)
                                      Buffers: shared hit=251
                                      ->  GroupAggregate  (cost=0.00..1.08 rows=1 width=6) (actual time=0.001..0.001 rows=1 loops=50)
                                            Buffers: shared hit=50
                                            ->  Seq Scan on outcomes  (cost=0.00..1.06 rows=2 width=2) (actual time=0.000..0.001 rows=3 loops=50)
                                                  Filter: (market_id = o.market_id)
                                                  Rows Removed by Filter: 2
                                                  Buffers: shared hit=50
                                      ->  Hash Join  (cost=1.52..22.09 rows=8 width=21) (actual time=0.002..0.005 rows=10 loops=50)
                                            Hash Cond: (o_1.odds_source_id = os.odds_source_id)
                                            Buffers: shared hit=201
                                            ->  Index Scan using pk_odds_match_market_outcome_source_closing on odds o_1  (cost=0.42..20.96 rows=8 width=17) (actual time=0.002..0.003 rows=10 loops=50)
                                                  Index Cond: ((match_id = m.match_id) AND (market_id = o.market_id) AND (is_closing = true))
                                                  Buffers: shared hit=200
                                            ->  Hash  (cost=1.04..1.04 rows=4 width=6) (actual time=0.003..0.003 rows=4 loops=1)
                                                  Buckets: 1024  Batches: 1  Memory Usage: 9kB
                                                  Buffers: shared hit=1
                                                  ->  Seq Scan on odds_sources os  (cost=0.00..1.04 rows=4 width=6) (actual time=0.001..0.001 rows=4 loops=1)
                                                        Buffers: shared hit=1
Planning:
  Buffers: shared hit=56
Planning Time: 2.790 ms
Execution Time: 2.606 ms
```

</details>

<details><summary>05_most_goals, before</summary>

```text
Limit  (cost=1585.35..1585.40 rows=20 width=63) (actual time=16.137..16.142 rows=20 loops=1)
  Buffers: shared hit=165
  ->  Sort  (cost=1585.35..1632.24 rows=18754 width=63) (actual time=16.136..16.139 rows=20 loops=1)
        Sort Key: ((m.home_goals + m.away_goals)) DESC, m.match_date DESC
        Sort Method: top-N heapsort  Memory: 27kB
        Buffers: shared hit=165
        ->  Hash Join  (cost=18.24..1086.32 rows=18754 width=63) (actual time=0.090..13.760 rows=18754 loops=1)
              Hash Cond: (m.away_team_id = at.team_id)
              Buffers: shared hit=165
              ->  Hash Join  (cost=10.29..559.34 rows=18754 width=26) (actual time=0.046..8.593 rows=18754 loops=1)
                    Hash Cond: (m.home_team_id = ht.team_id)
                    Buffers: shared hit=162
                    ->  Hash Join  (cost=2.34..501.22 rows=18754 width=21) (actual time=0.013..6.282 rows=18754 loops=1)
                          Hash Cond: (m.season_id = s.season_id)
                          Buffers: shared hit=159
                          ->  Hash Join  (cost=1.18..421.03 rows=18754 width=21) (actual time=0.007..3.946 rows=18754 loops=1)
                                Hash Cond: (m.competition_id = c.competition_id)
                                Buffers: shared hit=158
                                ->  Seq Scan on matches m  (cost=0.00..344.54 rows=18754 width=20) (actual time=0.002..1.542 rows=18754 loops=1)
                                      Filter: (home_goals IS NOT NULL)
                                      Buffers: shared hit=157
                                ->  Hash  (cost=1.08..1.08 rows=8 width=5) (actual time=0.003..0.004 rows=8 loops=1)
                                      Buckets: 1024  Batches: 1  Memory Usage: 9kB
                                      Buffers: shared hit=1
                                      ->  Seq Scan on competitions c  (cost=0.00..1.08 rows=8 width=5) (actual time=0.002..0.002 rows=8 loops=1)
                                            Buffers: shared hit=1
                          ->  Hash  (cost=1.07..1.07 rows=7 width=4) (actual time=0.003..0.003 rows=7 loops=1)
                                Buckets: 1024  Batches: 1  Memory Usage: 9kB
                                Buffers: shared hit=1
                                ->  Seq Scan on seasons s  (cost=0.00..1.07 rows=7 width=4) (actual time=0.001..0.002 rows=7 loops=1)
                                      Buffers: shared hit=1
                    ->  Hash  (cost=5.20..5.20 rows=220 width=13) (actual time=0.032..0.032 rows=220 loops=1)
                          Buckets: 1024  Batches: 1  Memory Usage: 19kB
                          Buffers: shared hit=3
                          ->  Seq Scan on teams ht  (cost=0.00..5.20 rows=220 width=13) (actual time=0.001..0.014 rows=220 loops=1)
                                Buffers: shared hit=3
              ->  Hash  (cost=5.20..5.20 rows=220 width=13) (actual time=0.039..0.039 rows=220 loops=1)
                    Buckets: 1024  Batches: 1  Memory Usage: 19kB
                    Buffers: shared hit=3
                    ->  Seq Scan on teams at  (cost=0.00..5.20 rows=220 width=13) (actual time=0.005..0.019 rows=220 loops=1)
                          Buffers: shared hit=3
Planning:
  Buffers: shared hit=30
Planning Time: 1.023 ms
Execution Time: 16.178 ms
```

</details>

<details><summary>05_most_goals, after</summary>

```text
Limit  (cost=1.13..4.82 rows=20 width=63) (actual time=0.013..0.118 rows=20 loops=1)
  Buffers: shared hit=155
  ->  Nested Loop  (cost=1.13..3456.70 rows=18754 width=63) (actual time=0.012..0.116 rows=20 loops=1)
        Buffers: shared hit=155
        ->  Nested Loop  (cost=0.85..2456.42 rows=18754 width=26) (actual time=0.010..0.090 rows=20 loops=1)
              Buffers: shared hit=98
              ->  Nested Loop  (cost=0.57..1925.00 rows=18754 width=21) (actual time=0.008..0.065 rows=20 loops=1)
                    Buffers: shared hit=44
                    ->  Nested Loop  (cost=0.43..1485.10 rows=18754 width=21) (actual time=0.006..0.024 rows=20 loops=1)
                          Buffers: shared hit=34
                          ->  Index Scan Backward using ix_matches_total_goals on matches m  (cost=0.29..1042.26 rows=18754 width=20) (actual time=0.003..0.011 rows=20 loops=1)
                                Filter: (home_goals IS NOT NULL)
                                Buffers: shared hit=22
                          ->  Memoize  (cost=0.14..0.16 rows=1 width=5) (actual time=0.000..0.000 rows=1 loops=20)
                                Cache Key: m.competition_id
                                Cache Mode: logical
                                Hits: 14  Misses: 6  Evictions: 0  Overflows: 0  Memory Usage: 1kB
                                Buffers: shared hit=12
                                ->  Index Scan using pk_competitions_competition_id on competitions c  (cost=0.13..0.15 rows=1 width=5) (actual time=0.001..0.001 rows=1 loops=6)
                                      Index Cond: (competition_id = m.competition_id)
                                      Buffers: shared hit=12
                    ->  Memoize  (cost=0.14..0.16 rows=1 width=4) (actual time=0.002..0.002 rows=1 loops=20)
                          Cache Key: m.season_id
                          Cache Mode: logical
                          Hits: 15  Misses: 5  Evictions: 0  Overflows: 0  Memory Usage: 1kB
                          Buffers: shared hit=10
                          ->  Index Scan using pk_seasons_season_id on seasons s  (cost=0.13..0.15 rows=1 width=4) (actual time=0.001..0.001 rows=1 loops=5)
                                Index Cond: (season_id = m.season_id)
                                Buffers: shared hit=10
              ->  Memoize  (cost=0.28..0.30 rows=1 width=13) (actual time=0.001..0.001 rows=1 loops=20)
                    Cache Key: m.home_team_id
                    Cache Mode: logical
                    Hits: 2  Misses: 18  Evictions: 0  Overflows: 0  Memory Usage: 3kB
                    Buffers: shared hit=54
                    ->  Index Scan using pk_teams_team_id on teams ht  (cost=0.27..0.29 rows=1 width=13) (actual time=0.001..0.001 rows=1 loops=18)
                          Index Cond: (team_id = m.home_team_id)
                          Buffers: shared hit=54
        ->  Memoize  (cost=0.28..0.30 rows=1 width=13) (actual time=0.001..0.001 rows=1 loops=20)
              Cache Key: m.away_team_id
              Cache Mode: logical
              Hits: 1  Misses: 19  Evictions: 0  Overflows: 0  Memory Usage: 3kB
              Buffers: shared hit=57
              ->  Index Scan using pk_teams_team_id on teams at  (cost=0.27..0.29 rows=1 width=13) (actual time=0.001..0.001 rows=1 loops=19)
                    Index Cond: (team_id = m.away_team_id)
                    Buffers: shared hit=57
Planning:
  Buffers: shared hit=30
Planning Time: 0.857 ms
Execution Time: 0.138 ms
```

</details>

<details><summary>03_track_record_stored, before the concurrent refreshes</summary>

```text
Sort  (cost=2.42..2.45 rows=12 width=32) (actual time=0.021..0.022 rows=12 loops=1)
  Sort Key: season_start_year, market_code
  Sort Method: quicksort  Memory: 25kB
  Buffers: shared hit=1
  ->  Seq Scan on mv_track_record  (cost=0.00..2.20 rows=12 width=32) (actual time=0.008..0.015 rows=12 loops=1)
        Filter: (competition_code = 'E0'::text)
        Rows Removed by Filter: 84
        Buffers: shared hit=1
Planning Time: 0.018 ms
Execution Time: 0.047 ms
```

</details>

<details><summary>03_track_record_stored, after 15 concurrent refreshes</summary>

```text
Sort  (cost=18.42..18.45 rows=12 width=32) (actual time=0.022..0.023 rows=12 loops=1)
  Sort Key: season_start_year, market_code
  Sort Method: quicksort  Memory: 25kB
  Buffers: shared hit=17
  ->  Seq Scan on mv_track_record  (cost=0.00..18.20 rows=12 width=32) (actual time=0.008..0.016 rows=12 loops=1)
        Filter: (competition_code = 'E0'::text)
        Rows Removed by Filter: 84
        Buffers: shared hit=17
Planning Time: 0.024 ms
Execution Time: 0.029 ms
```

</details>
