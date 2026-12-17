# Sources

## Data

| Data | Source | Licence | Accessed |
|---|---|---|---|
| Results, statistics and odds | [football-data.co.uk](https://www.football-data.co.uk/) | Not redistributed in this repository | December 2026 |
| Stadiums, coordinates and capacities | [Wikidata](https://www.wikidata.org) | [CC0 1.0](https://www.wikidata.org/wiki/Wikidata:Licensing) | 16 December 2026 |
| Why Belenenses in our matches is not the club in Wikidata | [Wikipedia: B-SAD](https://en.wikipedia.org/wiki/B-SAD) | Only read, nothing copied | 17 December 2026 |

## Code

These are the pages used for difficult pieces of code that are not in the course. Ordinary SQL and the course material
are not listed.

| Where in the code | What for | Source | Accessed |
|---|---|---|---|
| `tests/01_constraints.sql`, procedure `must_fail` | Catching an error and asking with `GET STACKED DIAGNOSTICS` which constraint raised it | [PostgreSQL 16: Trapping Errors](https://www.postgresql.org/docs/16/plpgsql-control-structures.html#PLPGSQL-ERROR-TRAPPING) | 15 December 2026 |
| `scripts/reset_db.sh`, option `--single-transaction` | Running an SQL file completely or, when there is an error, not at all | [PostgreSQL 16: psql](https://www.postgresql.org/docs/16/app-psql.html#APP-PSQL-OPTION-SINGLE-TRANSACTION) | 15 December 2026 |
| `scripts/load_football_data.sh`, function `file_to_sql` | Sending CSV lines directly after a `COPY` command, with a column list per file and `\.` as the end of the data | [PostgreSQL 16: COPY](https://www.postgresql.org/docs/16/sql-copy.html) | 16 December 2026 |
| `sql/08_elo.sql`, function `elo_expected_score` | The formula for the expected score | [Wikipedia: Elo rating system](https://en.wikipedia.org/wiki/Elo_rating_system) | 17 December 2026 |
