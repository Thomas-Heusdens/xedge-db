# Course concepts

The assignment asks for at least three concepts from the course, each applied in depth and linked to performance,
integrity or security. xEdge uses nine. This page says per concept where it is, what it protects and how it is
tested, and points to the page with the details. The Oracle course chapter is given for each one.

## Overview

| # | Concept | Course | Where | Protects |
|---|---|---|---|---|
| 1 | Constraints | 2.2 | [`01_schema.sql`](../sql/01_schema.sql) | Integrity |
| 2 | Sequences (identity columns) | 5 | [`01_schema.sql`](../sql/01_schema.sql) | Integrity |
| 3 | Users, privileges and roles, row-level security | 3 | [`15_roles.sql`](../sql/15_roles.sql) to [`17_row_level_security.sql`](../sql/17_row_level_security.sql) | Security |
| 4 | Views and a materialized view | 4 | [`12_views.sql`](../sql/12_views.sql) to [`14_webapp_views.sql`](../sql/14_webapp_views.sql) | Security, integrity, performance |
| 5 | Indexes | 6, 7 | [`18_indexes.sql`](../sql/18_indexes.sql) | Performance |
| 6 | Functions and procedures (PL/pgSQL) | 8, 9 | [`04_import.sql`](../sql/04_import.sql) to [`13_track_record.sql`](../sql/13_track_record.sql) | Integrity |
| 7 | Triggers | 10 | [`10_settlement.sql`](../sql/10_settlement.sql) | Integrity |
| 8 | Transactions and locking | 1.2, 6.4 | Load scripts, `refresh_track_record` | Integrity, performance |
| 9 | Normalisation, and embedding vs referencing | 12 | The whole schema | Integrity |

Every object has a `COMMENT ON` that says what it is for. Every rule, right and index is checked by a test in
[`tests/`](../tests), and all tests run with `./scripts/run_tests.sh`.

## 1. Constraints: integrity

The database itself refuses data that cannot be right, so no program can forget a check.

- **Primary keys** on every table, composite where the combination is the identity: an odd is one per match,
  market, outcome, source and moment, so the same odd can never be stored twice.
- **Foreign keys** for every link, also over two columns: an odd and a prediction point to (`market_id`,
  `outcome_code`), so "over 2.5" can never be an outcome of the market 1X2.
- **`CHECK`** for valid values and consistency within a row: `odd > 1`, a probability between 0 and 1, a team does not
  play against itself, half-time goals are not higher than the final score, both scores or neither.
- **`UNIQUE`** on home team, away team and date: one match cannot be imported twice.
- **`NOT NULL`** wherever a value is required, because a `CHECK` accepts an empty value.

Tested: [`tests/01_constraints.sql`](../tests/01_constraints.sql) tries a bad row for each of the 72 constraints and
checks that exactly that constraint refuses it. Details: [Integrity rules](design.md#integrity-rules).

## 2. Sequences: integrity

The ten tables that other tables point to get their number from `GENERATED ALWAYS AS IDENTITY`. PostgreSQL makes a
sequence for each one. `ALWAYS` means a program cannot type a number itself, so two rows can never get the same one.
Gaps after a failed import are normal and harmless (course 5.3). Details: [Keys](design.md#keys).

Oracle: `CREATE SEQUENCE` with `NEXTVAL`, or an identity column since 12c.

## 3. Security: roles, least privilege and row-level security

Three programs connect, each with its own login role, which gets its rights from a group role. Every group gets only
what its job needs:

- **Importer:** writes staging, matches and odds; may correct a score, but cannot change a team name or a date (rights
  on single columns) and cannot delete anything from the real tables.
- **Model:** reads the matches, writes only the ratings and the predictions.
- **Web app:** reads only the views, never the tables behind them.

The owner of all objects, `xedge_admin`, cannot log in and is not the superuser. All default rights of `PUBLIC` are
taken away. Two routines run as the owner (`SECURITY DEFINER`), each for exactly one action, with a fixed
`search_path`. **Row-level security** on `followed_matches` makes sure the web app only sees and changes the rows of
the user who is logged in, even with a query without `WHERE`.

The web app also has **limits**: at most 50 connections, 50 MB of disk space for a sort, and a maximum time for a
statement, a lock and an open transaction. A mistake or an attack there cannot stop the other programs.

Tested: [`tests/08_security.sql`](../tests/08_security.sql) compares every right of every role with the expected list,
in both directions, and runs 24 forbidden statements as the login roles. Demo:
[`scripts/rls_demo.sql`](../scripts/rls_demo.sql). Details: [`security.md`](security.md).

Oracle: `CREATE USER`, `GRANT`, `REVOKE`, `CREATE ROLE` (course 3); row-level security is Virtual Private Database.

## 4. Views: security, integrity and performance

| View | Why |
|---|---|
| `v_matches`, `v_market_probabilities`, `v_match_probabilities` | **Security:** the web app reads these, not the tables. The joins and the margin calculation are written once |
| `v_my_followed_matches` | **Integrity:** `WITH CHECK OPTION` refuses a row for another user. With `security_invoker` the row-level security also applies through the view |
| `mv_track_record` (materialized) | **Performance:** the track record is calculated once and stored: 177 ms live, 0.03 ms stored. It is refreshed `CONCURRENTLY`, so the web app keeps reading during a refresh |

Tested: [`tests/07_views.sql`](../tests/07_views.sql), with incomplete markets, a team without a stadium and a user
who tries to write a row for someone else. Details: [Views](design.md#views).

Oracle: `CREATE VIEW` with `WITH CHECK OPTION` and `WITH READ ONLY` (course 4.4); materialized views exist in Oracle too.

## 5. Indexes: performance

Five pages of the web app were measured before and after, 7 runs each, with `EXPLAIN (ANALYZE, BUFFERS)`. An index is
only kept when its page gets faster.

| Index | Kind | Page | Before | After |
|---|---|---|---|---|
| `ix_matches_competition_date` | Composite, leading column the league | Matchday | 3.6 ms | 2.7 ms |
| `ix_matches_season` | B-tree on a foreign key | Team page | 12.4 ms | 10.7 ms |
| `ix_matches_total_goals` | Expression index on `home_goals + away_goals` | Records page | 16.0 ms | 0.11 ms |
| `uq_mv_track_record_...` | Unique, on the materialized view | Track record | needed for `CONCURRENTLY` | |

The biggest gain had nothing to do with an index: rewriting `v_match_probabilities` with `LATERAL` took the matchday
page from 1,428 ms to 3.6 ms, because the filter could then reach the primary key of `odds`. A partial index on the
closing odds was tried and dropped: the planner used it, but it was not faster. Every index also costs time on every
insert; that cost was measured too.

Tested: [`tests/09_indexes.sql`](../tests/09_indexes.sql) holds the full list of indexes; an index without a reason, or
a lost one, makes it fail. Details: [`performance.md`](performance.md).

Oracle: B-tree, concatenated and function-based indexes, clustering factor (course 6 and 7).

## 6. Functions and procedures: integrity

| Routine | Kind | What |
|---|---|---|
| `parse_odd` | Function | Reads one delivered odd; an invalid value gives `NULL` instead of stopping the import |
| `import_season` | Procedure | Moves one file from staging to the real tables: 40 odds columns become rows |
| `import_stadiums` | Procedure | Links the Wikidata stadiums to our teams |
| `elo_expected_score`, `calculate_elo` | Function, procedure | The Elo ratings, always calculated from zero |
| `implied_probability`, `remove_margin` | Functions | From odds to probabilities without the margin |
| `did_outcome_occur` | Function | The one place where "did this outcome happen?" is decided |
| `compute_baseline_v0` | Procedure | The predictions of the baseline model, without look-ahead |
| `refresh_track_record` | Procedure | Refreshes the track record, as the owner |

The rules live in the database, once, so the importer, the model and the web app all use the same ones.

Tested: [`tests/03_import.sql`](../tests/03_import.sql) to [`tests/06_logic.sql`](../tests/06_logic.sql), against values
calculated by hand. Details: [`design.md`](design.md#import-from-csv-to-tables).

Oracle: PL/SQL blocks, procedures and functions (course 8 and 9).

## 7. Triggers: integrity

`predictions` stores whether the outcome happened and the Brier score. Two triggers keep these values right:

- `trg_predictions_settle`, `BEFORE INSERT OR UPDATE` on `predictions`: fills in both values from the score. A value a
  program fills in itself is replaced.
- `trg_matches_settle_predictions`, `AFTER UPDATE` of the score on `matches`: settles that match's predictions again.

Tested: [`tests/06_logic.sql`](../tests/06_logic.sql), with a corrected score. Details:
[Settling predictions](design.md#settling-predictions).

Oracle: row triggers with `:OLD` and `:NEW`, `BEFORE` and `AFTER` (course 10.4).

## 8. Transactions and locking: integrity and performance

- **One file is one transaction.** A CSV file is loaded completely or not at all, so a failed file leaves nothing
  half-loaded. The Wikidata files are one transaction together. Details:
  [One file is one transaction](design.md#one-file-is-one-transaction).
- **Every test and demo is rolled back**, and checks that nothing is left behind.
- **A refresh does not block readers.** A plain refresh of a materialized view takes a lock that also stops the web
  app from reading it. `REFRESH ... CONCURRENTLY` takes a weaker lock, so the web app keeps reading the old result until
  the new one is committed. Demo: [`scripts/refresh_lock_demo.sh`](../scripts/refresh_lock_demo.sh). Details:
  [`performance.md`](performance.md#step-4-the-track-record-stored-and-refreshed-without-blocking).
- **The foreign keys of `matches` have an index**, where a page needs it: the course (6.4) explains that without one,
  changing the parent key locks the whole child table in Oracle.

Oracle: `COMMIT` and `ROLLBACK` (course 1.2).

## 9. Normalisation, and embedding vs referencing: integrity

The schema is in third normal form: every fact is stored once, and the tables point to each other with foreign keys
(referencing). Two deliberate exceptions, each with a reason:

- **Staging** is a copy of the files as delivered, not normalised, so every line fits before it is checked.
- **`predictions`** stores two values that could be calculated, so the track record does not calculate them for all
  predictions every time. Triggers keep them right (concept 7).

Why referencing and not embedding, as a document database would: [Why a relational database](use-case.md#why-a-relational-database).
Details of every choice: [Normalisation](design.md#normalisation).

Oracle course: denormalisation and embedding vs referencing (course 12).

## What the proposal promised

| Promised | Where |
|---|---|
| 8 leagues, 7 seasons, about 700,000 rows | 790,322 rows, see [`use-case.md`](use-case.md#size) and [`dataset.md`](dataset.md) |
| Odds of Bet365, Betfair Exchange and the market average, before the match and closing | `odds`, plus the market maximum |
| Statistics, and xG where available | `match_team_stats`; no file has xG, so `expected_goals` is empty |
| Users and followed matches, designed but empty | `app_users`, `followed_matches` |
| Constraints: PK/FK, `CHECK` (odd > 1, probability between 0 and 1), no duplicate odds | Concept 1; the primary key of `odds` blocks duplicates |
| Composite indexes (odds: match and market; matches: league and date) | The primary key of `odds` starts with match and market; `ix_matches_competition_date` |
| Partial index, e.g. closing odds only | Tried, measured and not kept: [`performance.md`](performance.md#tried-and-dropped-a-partial-index-on-the-closing-odds) |
| Expression index | `ix_matches_total_goals` |
| Effect measured with `EXPLAIN ANALYZE` before and after | [`performance.md`](performance.md) |
| View with the model next to the market without its margin | `v_match_probabilities` |
| Track record as a materialized view | `mv_track_record` |
| Roles with least privilege: import, model, web app through views | Concept 3 |
| Function that removes the margin | `remove_margin` |
| Procedure from staging to normalised tables, one season in one transaction | `import_season` |
| Procedure for the baseline model v0 | `compute_baseline_v0` |
| Trigger that settles predictions when the result comes in | Concept 7 |

Added beyond the proposal: stadiums from Wikidata, Elo ratings, row-level security with a demo, the refresh that does
not block readers, and a test for every rule, right and index.
