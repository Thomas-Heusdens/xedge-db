# xEdge database

PostgreSQL database with historical football results, statistics and odds for 8 European
leagues (seasons 2019/20 to 2025/26). Project for the Data Management course.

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

Connect to the database:

```bash
docker compose exec db psql -U postgres -d xedge
```

## Testing

```bash
./scripts/run_tests.sh      # runs all files in tests/
```

Every test runs in a transaction that is rolled back, so no test data stays behind.

## Structure

| Folder | Content |
|---|---|
| `sql/` | Numbered SQL files, run in order |
| `scripts/` | Scripts to manage the database |
| `tests/` | SQL tests that check whether the database refuses bad data |
| `docs/` | Design of the database and the sources used |

## Data

The source data comes from [football-data.co.uk](https://www.football-data.co.uk/) and is not in this
repository: it is not redistributed.
