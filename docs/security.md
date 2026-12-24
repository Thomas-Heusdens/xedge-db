# Security

Who may do what in the xEdge database, and why. The roles are made in
[`sql/15_roles.sql`](../sql/15_roles.sql), the rights are given in [`sql/16_privileges.sql`](../sql/16_privileges.sql)
and the row-level security is in [`sql/17_row_level_security.sql`](../sql/17_row_level_security.sql).
[`tests/08_security.sql`](../tests/08_security.sql) checks every right in this document.

The rule is **least privilege**: every program gets the rights its job needs, and nothing more. A mistake or an
attack in one program can then only reach what that program was allowed to touch.

## Roles

A **group role** is a set of rights and cannot log in. A **login role** is one program that connects, and gets the
rights of its group by being a member of it. Rights are only given to groups: a second web server would get its own
login role and one `GRANT xedge_webapp TO ...`.

| Group role | Login role | Job |
|---|---|---|
| `xedge_admin` | none | Owns every table, view, function and procedure |
| `xedge_importer` | `xedge_import_job` | Loads the CSV files into staging and moves them to the real tables |
| `xedge_model` | `xedge_model_job` | Calculates the Elo ratings, the predictions and the track record |
| `xedge_webapp` | `xedge_webapp_app` | Shows the views, and the followed matches of the user who is logged in |

- **Every program logs in as its own login role.** `load_football_data.sh` and `load_wikidata.sh` connect as
  `xedge_import_job`, the three model steps as `xedge_model_job`. Only the scripts that build, export, measure or check
  the database run as `postgres`: `reset_db.sh`, `export_ddl.sh`, `measure_query.sh`, `run_tests.sh`, the two reports
  and the demos. The tests and the demos switch to the other roles where they check their rights.
- **The owner cannot log in.** The owner of an object may do everything with it, so nobody works as the owner day to
  day. The superuser `postgres` builds the database with `reset_db.sh` and can act as `xedge_admin` when needed.
- **The owner is not the superuser.** The files in `sql/` run as `postgres`, and `16_privileges.sql` then gives every
  object to `xedge_admin`. A superuser skips every check, row-level security included, and so does a view it owns.
- **No passwords in Git.** The login roles have no password. Inside the Docker container a connection is trusted
  without one. A program that connects from outside needs a password, set by hand:
  `ALTER ROLE xedge_webapp_app PASSWORD '...'`.
- **Roles belong to the server.** `reset_db.sh` drops the database, not the roles, so `15_roles.sql` only creates a
  role that does not exist yet.

## Nothing for everybody

`PUBLIC` means every role, also one made later. PostgreSQL gives it some rights by default; `16_privileges.sql`
takes them all away.

| Default right of PUBLIC | Now |
|---|---|
| Connect to the database | Only the three groups (`CONNECT`) |
| Make temporary tables | Only the owner `xedge_admin`, for `refresh_track_record` (see below) |
| Look inside the schema `public` | Only the four groups (`USAGE`) |
| Run every function and procedure | Only the role that needs it (`EXECUTE`) |

The test makes a new role and checks that it can do none of these.

## Role matrix

S = SELECT, I = INSERT, U = UPDATE, D = DELETE. `xedge_admin` owns everything and is left out. An empty cell
means no right at all: the statement gives "permission denied".

### Tables

| Table | Importer | Model | Web app |
|---|---|---|---|
| `staging.football_data`, `staging.wikidata_stadiums` | S I D | | |
| `staging.rejected_values` | S I | | |
| `staging.wikidata_clubs` and the 3 staging views | S | | |
| `competitions`, `odds_sources` | S | | |
| `seasons`, `data_sources`, `markets` | S | S | |
| `outcomes`, `model_versions` | | S | |
| `teams` | S I, U on `stadium_id` | | |
| `team_aliases`, `stadiums`, `match_team_stats`, `odds` | S I | | |
| `matches` | S I, U on the 4 score columns | S | |
| `team_ratings`, `predictions` | | S I D | |
| `app_users` | | | |
| `followed_matches` | | | S I D, own rows only (RLS) |

### Views

| View | Importer | Model | Web app |
|---|---|---|---|
| `v_matches`, `v_market_probabilities`, `v_match_probabilities` | | | S |
| `mv_track_record` | | S | S |
| `v_my_followed_matches` | | | S I D |

### Functions and procedures

| Function or procedure | Importer | Model | Web app | Runs with the rights of |
|---|---|---|---|---|
| `import_season`, `import_stadiums` | yes | | | the caller |
| `parse_odd` | yes | | | the caller |
| `calculate_elo`, `compute_baseline_v0` | | yes | | the caller |
| `elo_expected_score` | | yes | | the caller |
| `refresh_track_record` | | yes | | **the owner** |
| `did_outcome_occur` | | yes | yes | the caller |
| `implied_probability`, `remove_margin` | | | yes | the caller |
| `settle_prediction`, `settle_match_predictions` (trigger functions) | | | | caller / **the owner** |

## Why these rights

### Importer

- The procedures run with the rights of the role that calls them, so the importer needs every table that
  `import_season` and `import_stadiums` read or write.
- The lookup tables (leagues, seasons, markets, sources) are only read. A new league or season is a decision for the
  owner, not something a CSV file can add.
- **Rights on single columns.** The importer may correct a score and link a team to its stadium, but not change a
  team name or the date of a match: `GRANT UPDATE (home_goals, away_goals, ht_home_goals, ht_away_goals) ON matches`.
- No `TRUNCATE` and no `DELETE` on the real tables: an import adds rows, it never removes them. A corrected source file
  means rebuilding the database.

### Model

- It reads results and never changes them: only `SELECT` on `matches`.
- It writes `predictions` and `team_ratings`. Both are calculated from zero, so it needs `DELETE` too.
- The trigger on `predictions` reads `matches`, `outcomes` and `markets` and calls `did_outcome_occur`, with the
  rights of the role that writes the prediction. That is why the model needs those rights, although its own
  procedure does not name them all.

### Web app

- **Views only, never the tables behind them** (course 4.3). A view reads its tables with the rights of its owner, so
  `SELECT` on the view is enough. The web app cannot read `matches`, `odds` or `app_users` directly.
- A function inside a view is different: it runs with the rights of the role that reads the view. So the web app needs
  `EXECUTE` on `implied_probability`, `remove_margin` and `did_outcome_occur`, the three calculations in the views.
- The three join views are read-only by themselves. `v_my_followed_matches` accepts `INSERT` and `DELETE`, no
  `UPDATE`: a follow is added or removed, never moved.

### Two functions that run as the owner (SECURITY DEFINER)

A function normally runs with the rights of its caller. `SECURITY DEFINER` makes it run with the rights of its owner,
whoever calls it. The caller then gets this one action, not the rights behind it.

- **`settle_match_predictions`**, the trigger that settles the predictions again when a score changes. Without it, the
  importer would need `UPDATE` on `predictions` to correct a score, and could then also change the model's
  probabilities.
- **`refresh_track_record`**. `REFRESH MATERIALIZED VIEW` is only allowed for the owner, and PostgreSQL 16 has no
  separate right for it. The model may run this one refresh, and nothing else as the owner.
  Since Phase 7 it refreshes `CONCURRENTLY`, so the web app is not blocked (see [`performance.md`](performance.md)).
  That puts the difference between the old and the new result in a temporary table, so `xedge_admin` has
  `TEMPORARY` on the database. Nobody can log in as `xedge_admin` and it has no members, so the right is only used
  inside its two SECURITY DEFINER routines; the three programs still cannot make temporary tables.

Both have a fixed `search_path = public, pg_temp`. Otherwise a caller could put their own table or function with the
same name in front of ours, and it would run with the owner's rights.

## Row-level security on `followed_matches`

`GRANT` decides per table. Row-level security (RLS) decides per row: PostgreSQL adds the policy as a hidden `WHERE`
to every query on the table.

```sql
CREATE POLICY pol_followed_matches_own_rows ON followed_matches
    FOR ALL TO xedge_webapp
    USING      (user_id = NULLIF(current_setting('xedge.user_id', true), '')::integer)
    WITH CHECK (user_id = NULLIF(current_setting('xedge.user_id', true), '')::integer);
```

- **`USING`**: which rows the web app sees, changes and deletes.
- **`WITH CHECK`**: which new rows it may write.
- **Who is logged in.** The web app logs its users in itself and connects with one role for all of them. Per
  transaction it tells the database which user it works for: `SELECT set_config('xedge.user_id', '42', true)`.
  Without a user the setting is empty, and the web app sees no rows and can add none.

| What the web app does, with Anna logged in | Result |
|---|---|
| `SELECT * FROM followed_matches` | Only Anna's rows |
| `SELECT ... WHERE user_id = <Ben>` | No rows |
| `INSERT` a row for Ben | Refused: "new row violates row-level security policy" |
| `DELETE FROM followed_matches`, without WHERE | Only Anna's rows are deleted |

### Why the view uses `security_invoker`

The owner of a table is not limited by its policy. A normal view reads with the rights of its owner, so the policy
would not count through it. `v_my_followed_matches` is created normally and then set to
`WITH (security_invoker = true)`: it reads with the rights of the web app, and the policy applies through the view as
well. The web app therefore has `SELECT`, `INSERT` and `DELETE` on `followed_matches` itself, limited by the policy.

The demo shows the difference with a careless view without `WHERE`: Anna sees 4 rows through it as a normal view, and
only her own 2 with `security_invoker`.

### Demo

[`scripts/rls_demo.sql`](../scripts/rls_demo.sql) makes two users, Anna and Ben, inside one transaction, and shows each
step above. It ends with `ROLLBACK` and checks that no user, row or view is left behind.

```bash
docker compose exec -T db psql -X -U postgres -d xedge < scripts/rls_demo.sql
```

## SQL injection through a CSV file

The load scripts turn the first line of a CSV file into the column list of a `COPY` command, and the file name into the
league code. That text becomes part of the SQL. A file with a prepared first line could therefore run its own SQL, and
even programs in the container, because `psql` runs a program after `\!`. The rights of `xedge_import_job` do not stop
that: such a program runs outside the role.

So [`check_csv.sh`](../scripts/check_csv.sh) checks all files before anything is sent to the database. A column name may
only have letters, digits, `<`, `>` and `.`, and a file name must look like `E0.csv` or `stadiums_E0.csv`. One wrong
file stops the whole load. The list says what is allowed, not what is forbidden: a list of forbidden characters
always misses one.

The other lines need no check: they are the data of `COPY`, never part of a command. The functions and procedures do
not build SQL from text either.

## How much the web app may use

Rights decide *what* a program may do, not *how much*. The web app is the only program that strangers can reach, so
[`15_roles.sql`](../sql/15_roles.sql) also limits `xedge_webapp_app`. The values:

| Limit | Value | Why this value |
|---|---|---|
| Connections | 50 | Half of the 100 of the server, so the importer and the model can always connect. More than about 25 at once gives no more pages ([load test](performance.md#many-visitors-at-the-same-time)) |
| Disk space for one sort or hash (`temp_file_limit`) | 50 MB | No page of the web app uses any |
| Time of one statement | 5 s | The slowest page in the load test took 0.26 s |
| Waiting for a lock | 1 s | An error is better than a page that never answers |
| An open transaction that does nothing | 5 s | It may hold a lock that others wait for |

What the web app could do before, and what happens now:

| The web app... | Without limits | With limits |
|---|---|---|
| opens as many connections as it can | It took all 97 free ones, and the model job was refused | It stops at 50, and the other programs connect |
| locks `followed_matches` and never closes the transaction | Every other visitor waits, without end | Waiting stops after 1 s, and after 5 s the lock is gone |
| sorts 2 million rows | Written to disk, without a limit | Stopped at 50 MB |
| stores files in the database (large objects) | Allowed: PostgreSQL gives this right to `PUBLIC` | Permission denied, for every program ([`16_privileges.sql`](../sql/16_privileges.sql)) |

- **Two of the limits also stop an attacker.** Only a superuser can change the connections and the disk space. A
  role may change its own time limits, so those only protect against mistakes.
- **They stand on the login role**, because a role does not inherit settings from its group. A second web server with
  its own login role needs them too.
- **They do not stop many heavy queries.** With 16 of them running all the time, the database gave about half as many
  normal pages, with and without the limits. Limiting how often a visitor may ask is the job of the web app.

## Limits

- **The database trusts the web app with `xedge.user_id`.** A role that may set it can also set another number. RLS
  protects against a mistake in a query or a view, not against a web app that lies about who is logged in. The
  alternative, one database role per user of the web app, does not fit a web app that serves all its users through
  one pool of connections.
- **`app_users` is not open to the web app.** Registering and logging in users is the web app's job, which is not
  built yet. Until then the owner adds users.
- **No passwords are stored**, so the login roles can only connect from inside the container until a password is set.
- **A new object in a later `sql/` file starts with the superuser as owner and with the default rights of PUBLIC.** It
  must be given to `xedge_admin` and get its own grants. `tests/08_security.sql` fails until that is done, because
  it checks the owner of every object and compares every right with the expected list.

## Tests

`tests/08_security.sql`, rolled back at the end, checks:

1. The roles: which exist, which can log in, who is a member of what, which limits they have, and that none can skip
   the checks.
2. The owner of every object, and that a new role gets nothing through PUBLIC.
3. The full matrix: every right of the three groups on every table, column, view and function must be on the
   expected list, and every right on the list must exist. A forgotten `GRANT` and one too many are both found.
4. Real statements as the three login roles: an import, Elo, the baseline, the refresh and a corrected score work,
   and 24 statements outside each role's job give "permission denied".
5. Row-level security with two made-up users, directly on the table and through the view.

[`tests/10_load_scripts.sh`](../tests/10_load_scripts.sh) gives both load scripts files with SQL or a program in a column
name or file name, and checks that they are refused before the database is called.

[`tests/11_webapp_limits.sh`](../tests/11_webapp_limits.sh) logs in as the web app and tries to go over each limit, with
55 connections at the same time. The settings of a role only count after a real login, so an SQL test cannot do this.

## Oracle equivalent

| PostgreSQL | Oracle | Course |
|---|---|---|
| A role with `LOGIN` | `CREATE USER` + `GRANT CREATE SESSION` | 3.1 |
| `CONNECT` on the database, `USAGE` on a schema | `CREATE SESSION`; other users' objects need the schema name | 3.1, 3.3 |
| `GRANT` / `REVOKE` on objects, also on columns | The same | 3.3, 3.4 |
| `REVOKE ... FROM PUBLIC` | The same | 3.3 |
| Group role, `GRANT role TO role` | `CREATE ROLE`, `GRANT role TO user` | 3.6 |
| `SELECT` on a view, not on its tables | The same | 4.3 |
| `CONNECTION LIMIT` and settings on a role | A `PROFILE` with `SESSIONS_PER_USER` and `IDLE_TIME` | not in the course |
| `SECURITY DEFINER` / `SECURITY INVOKER` | `AUTHID DEFINER` / `AUTHID CURRENT_USER` (Oracle's default is definer) | not in the course |
| Row-level security, `CREATE POLICY` | Virtual Private Database, `DBMS_RLS.ADD_POLICY` | not in the course |
| `current_setting('xedge.user_id')` | Application context, `SYS_CONTEXT` | not in the course |
