# Installation

From an empty computer to the full xEdge database, in about two minutes of waiting. Every command runs from the
main folder of the project. Nothing has to be installed besides Docker and a bash shell: PostgreSQL and `psql` run
inside the container.

## 1. Requirements

- **Docker** with Docker Compose v2 (Docker Desktop on Windows and macOS). Docker must be running.
- **A bash shell.** On Windows: Git Bash, which comes with Git for Windows. Do not
  type `bash` in PowerShell: on Windows that starts WSL, not Git Bash.
- **Port 5432 free** on this computer. If another PostgreSQL uses it, choose another port in `.env` (step 2).
- About 100 MB of disk space for the database, plus the Docker image of PostgreSQL 16.

## 2. Settings

```bash
cp .env.example .env
```

Open `.env` and replace `change_me` with a password of your own. `.env` is never committed. The password only counts
the first time the container creates its data volume.

## 3. Start PostgreSQL

```bash
docker compose up -d --wait
```

The first time, Docker downloads the image `postgres:16`. The command returns when the database accepts connections.
The port is only open to this computer (`127.0.0.1`), not to the network.

## 4. Build the structure

```bash
./scripts/reset_db.sh
```

This drops the database `xedge` if it exists, creates it again and runs every numbered file in `sql/` in name order,
each in one transaction. It ends with `Done: xedge rebuilt, 18 SQL file(s) executed.` The tables are now empty, except
the lookup lists (leagues, seasons, markets, sources).

Only the structure, without the scripts: see [Structure only](#structure-only-the-ddl-export).

## 5. Place the CSV files

The data files are not in the repository. If your copy already has a folder `data/raw/` with both subfolders below,
skip this step. Otherwise download them as described in [`dataset.md`](dataset.md) and place them like this:

```
data/raw/
├── football-data/
│   ├── 2019-20/
│   │   ├── B1.csv  D1.csv  E0.csv  F1.csv  I1.csv  N1.csv  P1.csv  SP1.csv
│   ├── ...
│   └── 2025-26/
└── wikidata/
    ├── stadiums_B1.csv  ...  stadiums_SP1.csv
    └── stadiums_extra.csv
```

That is 56 files from football-data.co.uk (8 leagues x 7 seasons) and 9 files from Wikidata.

## 6. Load the data

```bash
./scripts/load_football_data.sh
./scripts/load_wikidata.sh
```

The first script takes about a minute. It prints one line per file and ends with
`Done: 56 files, 18754 matches imported.` Every file is one transaction, and running it again changes nothing. The
second one loads the stadiums, in one transaction, after the teams exist. Both connect as the login role of the
importer, `xedge_import_job`, not as the superuser, so the load can only do what that role is allowed to do.

## 7. Calculate the model

These run as the login role of the model, `xedge_model_job`, not as the superuser:

```bash
docker compose exec -T db psql -X -U xedge_model_job -d xedge -c "CALL calculate_elo()"
docker compose exec -T db psql -X -U xedge_model_job -d xedge -c "CALL compute_baseline_v0()"
docker compose exec -T db psql -X -U xedge_model_job -d xedge -c "CALL refresh_track_record()"
```

In order: the Elo ratings (about 1 second), the predictions of the baseline model (about 3 seconds, the triggers
settle each one), and the stored track record (under a second).

## 8. Check the result

```bash
docker compose exec -T db psql -X -U postgres -d xedge -c "SELECT (SELECT count(*) FROM matches) AS matches, (SELECT count(*) FROM odds) AS odds, (SELECT count(*) FROM stadiums) AS stadiums, (SELECT count(*) FROM team_ratings) AS elo_ratings, (SELECT count(*) FROM predictions) AS predictions, (SELECT round(avg(brier_score), 5) FROM predictions) AS brier, (SELECT count(*) FROM mv_track_record) AS track_record"
```

Expected:

| matches | odds | stadiums | elo_ratings | predictions | brier | track_record |
|---|---|---|---|---|---|---|
| 18754 | 613996 | 208 | 37780 | 81295 | 0.22955 | 96 |

Then run the tests. They end with `11 test file(s) run, 0 failed.` Every SQL test runs in a transaction that is
rolled back, so no test data stays behind. The last two test the load scripts and the limits of the web app.

```bash
./scripts/run_tests.sh
```

More numbers per league and season, and the refused values:

```bash
docker compose exec -T db psql -X -U postgres -d xedge < scripts/import_report.sql
docker compose exec -T db psql -X -U postgres -d xedge < scripts/extra_sources_report.sql
```

## 9. Demos

All of them are rolled back or only read, so they leave the data as it is.

| What | Command | Explained in |
|---|---|---|
| Row-level security: two users each see only their own followed matches | `docker compose exec -T db psql -X -U postgres -d xedge < scripts/rls_demo.sql` | [`security.md`](security.md#demo) |
| One performance use case, 7 runs, median and plan | `./scripts/measure_query.sh perf/02_matchday.sql` | [`performance.md`](performance.md) |
| Many visitors at the same time, about 45 seconds | `./scripts/load_test.sh` | [`performance.md`](performance.md#many-visitors-at-the-same-time) |
| A refresh of the track record does not block the web app (about 9 seconds) | `./scripts/refresh_lock_demo.sh` | [`performance.md`](performance.md#step-4-the-track-record-stored-and-refreshed-without-blocking) |

Open a `psql` session of your own:

```bash
docker compose exec db psql -U postgres -d xedge
```

## Structure only: the DDL export

[`sql/ddl_export.sql`](../sql/ddl_export.sql) builds the whole structure in one file, without data: roles, tables,
constraints, indexes, views, functions, procedures, triggers, rights and comments. Run it in an empty database, with
the `psql` in the container:

```bash
docker compose exec -T db psql -X -U postgres -d postgres -c "CREATE DATABASE xedge_structure"
docker compose exec -T db psql -X -v ON_ERROR_STOP=1 -U postgres -d xedge_structure < sql/ddl_export.sql
```

It does not contain the lookup lists, so it cannot load data. To load data, use steps 4 to 7. After a change in
`sql/`, make the export again with `./scripts/export_ddl.sh`.

## Stopping and starting again

```bash
docker compose down            # stops PostgreSQL, the data stays in the volume
docker compose up -d --wait    # starts it again, with the same data
docker compose down -v         # stops it and deletes the volume: all data is gone
```

`./scripts/reset_db.sh` empties the database `xedge` but keeps the roles, which belong to the whole server. After it,
run steps 6 and 7 again.

## Problems

| Problem | Solution |
|---|---|
| `copy .env.example to .env first` | Step 2 was skipped |
| `bash: ./scripts/...: No such file` or WSL starts | Use Git Bash, not PowerShell or `cmd` |
| `Cannot connect to the Docker daemon` | Start Docker Desktop and wait until it runs |
| `port is already allocated` | Another program uses 5432: set `POSTGRES_PORT` in `.env` to another port |
| `No CSV files found` | The files are not in the folders of step 5 |
| `REFUSED ...` | A CSV file has a name or a column name that is not allowed ([`security.md`](security.md#sql-injection-through-a-csv-file)). Download it again |
| `$'\r': command not found` | The scripts got Windows line endings. Get the files again from Git or the zip; `.gitattributes` keeps them LF |
| The track record is empty | `CALL refresh_track_record()` of step 7 was not run |
