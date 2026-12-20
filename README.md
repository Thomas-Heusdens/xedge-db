# xEdge database

PostgreSQL database with historical football results, statistics, odds, stadiums and Elo ratings for
8 European leagues (seasons 2019/20 to 2025/26), and the predictions of a simple baseline model.
Project for the Data Management course.

It is the base of xEdge, a web app that shows how likely each outcome of a match is, puts its model next to the
probability implied by the market's odds, and keeps a track record of how close each one came.

## Documentation

| Topic | Page |
|---|---|
| What the database is for, who connects, why relational | [`docs/use-case.md`](docs/use-case.md) |
| ERD, data-flow diagram, normalisation and every design choice | [`docs/design.md`](docs/design.md) |
| The course concepts used, and what each one protects | [`docs/concepts.md`](docs/concepts.md) |
| The dataset: sources, size, known gaps | [`docs/dataset.md`](docs/dataset.md) |
| Performance: five use cases measured before and after | [`docs/performance.md`](docs/performance.md) |
| Security: roles, least privilege, row-level security | [`docs/security.md`](docs/security.md) |
| Installation from zero, and the DDL export | [`docs/installation.md`](docs/installation.md) |
| Sources and licences | [`docs/sources.md`](docs/sources.md) |

## Quick start

Needs Docker and a bash shell (on Windows: Git Bash). The full guide, with the expected results, is in
[`docs/installation.md`](docs/installation.md).

```bash
cp .env.example .env        # then choose your own password in .env
docker compose up -d --wait
./scripts/reset_db.sh       # builds the structure from zero (deletes all data)
```

Place the CSV files in `data/raw/` as described in [`docs/dataset.md`](docs/dataset.md), then:

```bash
./scripts/load_football_data.sh
./scripts/load_wikidata.sh
docker compose exec -T db psql -X -U xedge_model_job -d xedge -c "CALL calculate_elo()"
docker compose exec -T db psql -X -U xedge_model_job -d xedge -c "CALL compute_baseline_v0()"
docker compose exec -T db psql -X -U xedge_model_job -d xedge -c "CALL refresh_track_record()"
./scripts/run_tests.sh      # runs all files in tests/, each rolled back
```

The structure alone, without data, is also in one file: [`sql/ddl_export.sql`](sql/ddl_export.sql).

## Structure

| Folder | Content |
|---|---|
| `sql/` | Numbered SQL files, run in order by `reset_db.sh`, and `ddl_export.sql`, the same structure in one file |
| `scripts/` | Scripts to rebuild, load, test, measure and export the database, reports on the data and two demos |
| `tests/` | SQL tests that check whether the database refuses bad data, imports and calculates correctly, and gives every role exactly its rights |
| `perf/` | The queries of the performance use cases, measured with `scripts/measure_query.sh` |
| `docs/` | The documentation listed above, and the diagrams |

## Data

The results, statistics and odds come from [football-data.co.uk](https://www.football-data.co.uk/). The stadiums come
from [Wikidata](https://www.wikidata.org/), available under CC0. The CSV files are not in this repository. All sources
are listed in [`docs/sources.md`](docs/sources.md).
