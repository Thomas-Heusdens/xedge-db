# xEdge database

PostgreSQL database with historical football results, statistics, odds, stadiums and Elo ratings for
8 European leagues (seasons 2019/20 to 2025/26), and the predictions of a simple baseline model.
Project for the Data Management course.

> Work in progress.

## Requirements

- Docker with Docker Compose
- A bash shell (on Windows: Git Bash)

## Getting started

```bash
cp .env.example .env        # then choose your own password in .env
docker compose up -d --wait
./scripts/reset_db.sh       # builds the database from zero (deletes all data)
```

Place the CSV files in `data/raw/football-data/` and `data/raw/wikidata/` as described in
[`docs/dataset.md`](docs/dataset.md). Then load them, calculate the Elo ratings and the
baseline predictions, and refresh the stored track record, in this order:

```bash
./scripts/load_football_data.sh
./scripts/load_wikidata.sh
docker compose exec -T db psql -X -U xedge_model_job -d xedge -c "CALL calculate_elo()"
docker compose exec -T db psql -X -U xedge_model_job -d xedge -c "CALL compute_baseline_v0()"
docker compose exec -T db psql -X -U xedge_model_job -d xedge -c "CALL refresh_track_record()"
```

Connect to the database:

```bash
docker compose exec db psql -U postgres -d xedge
```

## Testing

```bash
./scripts/run_tests.sh      # runs all files in tests/
```

Every test runs in a transaction that is rolled back, so no test data stays behind.

A step-by-step demo of the row-level security: two made-up users of the web app each see and change only
their own followed matches. It is rolled back too, and checks that nothing is left behind.

```bash
docker compose exec -T db psql -X -U postgres -d xedge < scripts/rls_demo.sql
```

## Performance

Measure one use case from `perf/` 7 times (or N times) and print the median and the plan. Needs the full data. The
results are in [`docs/performance.md`](docs/performance.md).

```bash
./scripts/measure_query.sh perf/02_matchday.sql [runs]
```

A demo with two sessions at the same time: during a plain refresh of the track record the web app has to wait, during
`refresh_track_record()` (which refreshes `CONCURRENTLY`) it reads at once. Everything is rolled back.

```bash
./scripts/refresh_lock_demo.sh
```

## Structure

| Folder | Content |
|---|---|
| `sql/` | Numbered SQL files, run in order |
| `scripts/` | Scripts to rebuild, load and test the database, and reports on the data |
| `tests/` | SQL tests that check whether the database refuses bad data, and imports and calculates correctly |
| `perf/` | The queries of the performance use cases, measured with `scripts/measure_query.sh` |
| `docs/` | Design of the database, roles and rights ([`security.md`](docs/security.md)), performance ([`performance.md`](docs/performance.md)), description of the dataset and the sources used |

## Data

The results, statistics and odds come from [football-data.co.uk](https://www.football-data.co.uk/). The stadiums come
from [Wikidata](https://www.wikidata.org/), available under CC0. The CSV files are not in this repository. All sources
are listed in [`docs/sources.md`](docs/sources.md).
