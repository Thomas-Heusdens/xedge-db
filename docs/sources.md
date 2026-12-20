# Sources

## Data

| Data | Source | Licence | Accessed |
|---|---|---|---|
| Results, statistics and odds | [football-data.co.uk](https://www.football-data.co.uk/) | Free for private use; see [Licences](#licences) | 15 December 2026 (files), 20 December 2026 (terms) |
| Stadiums, coordinates and capacities | [Wikidata](https://www.wikidata.org) | [CC0 1.0](https://www.wikidata.org/wiki/Wikidata:Licensing) | 16 December 2026 |
| Why Belenenses in our matches is not the club in Wikidata | [Wikipedia: B-SAD](https://en.wikipedia.org/wiki/B-SAD) | Only read, nothing copied | 17 December 2026 |

## Licences

**football-data.co.uk.** The [terms on the data page](https://www.football-data.co.uk/data.php) say that the files are
free, meant for private individuals and for predicting league matches. Commercial use, and data-training products
that collect the files with bots or scrapers, are not allowed. Nothing is said about sharing the files, and the site
is "All Rights Reserved". This project uses the files privately, for a course, and downloads them by hand. That is why
the CSV files are not in this repository: anyone who rebuilds the database downloads them from the source.

**Wikidata.** All structured data of Wikidata is under [CC0 1.0](https://www.wikidata.org/wiki/Wikidata:Licensing): it
may be used, changed and shared without conditions, also without naming the source. It is named here anyway.

**Elo ratings and predictions** are calculated from these data by this project, so they have no source of their own.

**The code** in this repository (`sql/`, `scripts/`, `tests/`, `perf/`) and the documentation are written for this
project.

## Code

These are the pages used for difficult pieces of code that are not in the course. Ordinary SQL and the course material
are not listed.

| Where in the code | What for | Source | Accessed |
|---|---|---|---|
| `tests/01_constraints.sql`, procedure `must_fail` | Catching an error and asking with `GET STACKED DIAGNOSTICS` which constraint raised it | [PostgreSQL 16: Trapping Errors](https://www.postgresql.org/docs/16/plpgsql-control-structures.html#PLPGSQL-ERROR-TRAPPING) | 15 December 2026 |
| `scripts/reset_db.sh`, option `--single-transaction` | Running an SQL file completely or, when there is an error, not at all | [PostgreSQL 16: psql](https://www.postgresql.org/docs/16/app-psql.html#APP-PSQL-OPTION-SINGLE-TRANSACTION) | 15 December 2026 |
| `scripts/load_football_data.sh`, function `file_to_sql` | Sending CSV lines directly after a `COPY` command, with a column list per file and `\.` as the end of the data | [PostgreSQL 16: COPY](https://www.postgresql.org/docs/16/sql-copy.html) | 16 December 2026 |
| `sql/08_elo.sql`, function `elo_expected_score` | The formula for the expected score | [Wikipedia: Elo rating system](https://en.wikipedia.org/wiki/Elo_rating_system) | 17 December 2026 |
