# Database design

The full structure is in [`sql/01_schema.sql`](../sql/01_schema.sql). The diagram is made from
[`erd.mmd`](erd.mmd).

![ERD of the xEdge database](erd.png)

`PK` = primary key, `FK` = foreign key, `UK` = unique, `NULL` = the column may be empty.

## The tables

| Group | Tables | Content |
|---|---|---|
| Competitions and teams | `competitions`, `seasons`, `teams`, `stadiums` | 8 competitions, 7 seasons, the teams and their stadiums |
| Matches | `matches`, `match_team_stats` | Date, teams and score, plus statistics per team |
| Odds | `odds_sources`, `markets`, `outcomes`, `odds` | One row per odd |
| Sources | `data_sources`, `team_aliases`, `team_ratings` | Team names per source and the strength of a team (Elo) |
| Predictions | `model_versions`, `predictions` | Probability per match, outcome and model version |
| Users | `app_users`, `followed_matches` | Designed, but empty until the web app exists |

## Data flow

How the data goes from the CSV files to the web app, and which login role does each step. The diagram is made from
[`data-flow.mmd`](data-flow.mmd).

![Data flow of the xEdge database](data-flow.png)

- **Importer:** copies each file as text into staging, then a procedure checks it and writes the checked tables. An
  odd that is not valid goes to `staging.rejected_values`. See [Import](#import-from-csv-to-tables).
- **Model:** reads the matches and writes the Elo ratings and the predictions. The triggers settle a prediction as soon
  as the score is known, and `refresh_track_record()` stores the track record. See [Elo ratings](#elo-ratings) and
  [Baseline model v0](#baseline-model-v0).
- **Web app:** reads only the views and the stored track record, never the tables behind them. It changes only the
  followed matches of the logged-in user. See [Views](#views) and [`security.md`](security.md).

## Normalisation

The schema is in third normal form (3NF): every column depends on the key, the whole key and nothing but the key.
There is one deliberate exception, in `predictions`.

### Odds: long, not wide

In the CSV every odd has its own column (`B365H`, `B365D`, `AvgCH`, ...), up to 40 per match. In `odds` every odd is
a row.

- A new bookmaker or market adds new rows, not new columns.
- One rule, `CHECK (odd > 1)`, checks all odds. A wide table would need the same rule 40 times.
- An odd that does not exist is simply not a row. In a wide table it would be an empty column.

The downside is many more rows, about 614,000. That is why the indexes are measured later.

### An outcome belongs to a market

The code `H` means nothing without the market `1X2`. That is why the key of `outcomes` is the combination
(`market_id`, `outcome_code`). `odds` and `predictions` point to that key with two columns. The database then
refuses an outcome that does not belong to the market, for example "over" in the market 1X2.

### The result is not stored

A win, draw or loss follows from the goals. If the result were a column too, the two could contradict each other. In
the source data the result matches the goals for all 18,754 matches, so nothing is lost.

### Stadiums separate from teams

Two teams can play in the same stadium, like Inter and Milan. The capacity belongs to the stadium, not to the team.
In `teams` it would be stored twice.

### Statistics per side, not per team

The key of `match_team_stats` is (`match_id`, `is_home`). With a `team_id`, a row could point to a team that did not
play in that match. Now that is impossible, and there are never more than two rows per match.

### Team names per source

Every source spells names differently. `team_aliases` links each spelling to one team. The primary key
(`data_source_id`, `alias`) makes sure that a name within one source never points to two teams.

### Two kinds of sources

`odds_sources` holds bookmakers and market figures, `data_sources` holds sources of names and ratings. In a single
table, the foreign key would accept an odd "from Wikidata".

### Ratings without an end date

A rating in `team_ratings` counts from `valid_from` until the next one starts. An end date would repeat what the next
row already says, and then two periods could overlap.

### Deliberate exception: `predictions`

`outcome_occurred` and `brier_score` can be derived from the goals and the probability. They are stored anyway, so the
track record does not have to calculate them again for all predictions every time. The risk is that they become wrong
when a score changes. That is why triggers fill them in, not the user. See [Settling predictions](#settling-predictions).

## Import: from CSV to tables

```
CSV file  ->  staging.football_data  ->  teams, team_aliases, matches, match_team_stats, odds
              (text, as delivered)   ->  staging.rejected_values (odds that are not valid)
```

[`load_football_data.sh`](../scripts/load_football_data.sh) does this for every file. The procedure `import_season` in
[`04_import.sql`](../sql/04_import.sql) does the second step.

### Staging: first load, then check

The columns differ per file and a few values are wrong. `staging.football_data` has a text column for every column name
that occurs in at least one file, so a line always fits. Checking and converting happens afterwards, inside the
database. This table is a copy of the source and is not normalised on purpose.

Staging has its own schema, so raw data and checked data stay apart and can get different privileges.

### One file is one transaction

Copying the lines and filling the tables happens in one transaction per file. When something fails, nothing of that file
stays behind. The files before it stay loaded. That is why `import_season` has no `COMMIT`: the caller decides.

### From columns to rows

The view `staging.v_football_data_odds` turns the 40 odds columns into rows and writes out what each column name means:
source, market, outcome and whether it is a closing odd. The list of columns exists only once, and the procedure uses it
for the valid and for the invalid odds.

### Invalid values

- **An odd that is not valid is skipped** and stored in `staging.rejected_values`. The rest of the match is still
  correct without it.
- **A score, date or statistic that is not valid stops the file.** A match with a wrong score would be wrong itself.

Without `rejected_values` nobody could tell whether a missing odd was refused or never delivered.

### Loading again

The import uses `ON CONFLICT DO NOTHING`: a row that already exists is left alone, so a second run changes nothing. The
downside is that a correction in the source is not picked up. In that case the database is rebuilt and loaded again.

## Stadiums: linking a second source

```
CSV files  ->  staging.wikidata_stadiums  ->  stadiums  ->  teams.stadium_id
               staging.wikidata_clubs     ->  team_aliases
```

[`load_wikidata.sh`](../scripts/load_wikidata.sh) loads the files, and the procedure `import_stadiums` in
[`07_import_stadiums.sql`](../sql/07_import_stadiums.sql) fills the real tables. All files are one transaction, because
the procedure handles all clubs at once.

### Linking clubs by Q-ID

`Ath Bilbao` is called `Athletic Club` in Wikidata, so names cannot be compared. `staging.wikidata_clubs` is a list,
written by hand, with the Wikidata Q-ID of each team. A name would not be safe: there are two clubs called
`FC Augsburg` in the files.

This list does have rules, unlike the tables with delivered lines. A delivered file can contain anything, but a mistake in
our own list must give an error immediately.

A Q-ID is only used for exactly the same club, not for an older club that played in the same stadium. Otherwise
`team_aliases` would say something that is not true.

### One stadium per team

Wikidata gives several stadiums for 26 of our teams. The view `staging.v_club_stadiums` chooses one:

1. Drop the stadiums that the team has left, and the ones without coordinates.
2. If there are still several, take the one with the highest capacity. Only Freiburg and Athletic Bilbao need this.

### Several capacities

When Wikidata gives several capacities for one stadium, the capacity stays `NULL`. Taking the highest or the lowest one
would be a guess that looks like a fact. The original values stay in staging and are listed by
[`extra_sources_report.sql`](../scripts/extra_sources_report.sql).

## Elo ratings

The function `elo_expected_score` and the procedure `calculate_elo` are in [`08_elo.sql`](../sql/08_elo.sql). There is no
staging, because the input is `matches`, which is already checked.

```
expected score of the home team = 1 / (1 + 10 ^ ((away rating - home rating - 40) / 400))
change                          = 20 x (real score - expected score)
```

A win is 1, a draw 0.5 and a loss 0. What the home team wins, the away team loses.

### Settings

Each setting was compared on our own matches from 2020/21 on. 2019/20 is left out, because all teams start equal there.
The error is the average of (real score - expected score) squared, so lower is better. Always predicting the average
gives 0.1841.

| Setting | Value | Why |
|---|---|---|
| Start rating | 1500 | A common choice. Only the difference between two teams counts |
| Speed of change (K) | 20 | Error 0.1533. With 5 it is 0.1586, with 60 it is 0.1584 |
| Home advantage | 40 | Home teams score 0.557 on average, which equals 40 points. Without it the error is 0.1565 |
| Start rating of a team that joins later | 1400 | Error 0.1533. With 1500 it is 0.1539, with 1300 it is 0.1549 |

A team joins later when it did not play in our leagues in the season before. That is also true for a team that comes
back. Nothing is known about the time it was away, so it starts again at 1400.

### Only ratings from before the match

The new ratings count from the day after the match. The rating for a match is the last one with
`valid_from <= match_date`, so a match never uses its own result. Otherwise the prediction would already know the
answer: the error over all matches would go from 0.1555 to 0.1396. That looks better, but it is impossible before
kick-off.

### Always from zero

`calculate_elo` deletes the old Elo ratings and calculates all of them again. One corrected match changes every rating
after it, so adding new ratings to the old ones could be wrong.

## From odds to probabilities

The functions are in [`09_probability.sql`](../sql/09_probability.sql).

`implied_probability` calculates `1 / odd`. Together, the outcomes of a market are then usually more than 1, because the
source includes a margin. `remove_margin` divides each one by that total. Example: Anderlecht - Club Brugge, 3 May 2026,
closing odds of Bet365.

| Outcome | Odd | 1 / odd | Without margin |
|---|---|---|---|
| Home win | 4.75 | 0.2105 | 0.1968 |
| Draw | 4.50 | 0.2222 | 0.2077 |
| Away win | 1.57 | 0.6369 | 0.5954 |
| Total | | 1.0697 | 1 |

- **A market that is not complete gives `NULL`.** Two markets miss an odd. Dividing by the total of the other odds would
  look right, but every probability would be too high.
- **An odd of 1 or lower gives an error here, but `NULL` in `parse_odd`.** `parse_odd` reads a delivered file, where one
  bad value may not stop the import. The odds in this function come from our own table, which already refuses such a value.
- **The market maximum is not suited for a comparison.** It takes the highest odd of different bookmakers, so its total is
  often below 1 and is not a margin.

## Settling predictions

Settling means: filling in whether the outcome happened, and the Brier score. That is the squared difference between the
probability and what happened (1 or 0), so lower is better. The code is in
[`10_settlement.sql`](../sql/10_settlement.sql).

| Trigger | Fires | Does |
|---|---|---|
| `trg_predictions_settle` | Before a prediction is added or changed | Looks up the score and fills in both columns |
| `trg_matches_settle_predictions` | After the final score of a match changed | Updates the predictions of that match, which makes the first trigger run |

- **Two triggers are needed.** The baseline adds predictions for matches that already have a score. A trigger on `matches`
  alone would never fire for them.
- **The first one is a `BEFORE` trigger**, because only then can it still change the row. A value that a user fills in is
  replaced.
- **The second one is an `AFTER` trigger**, because the first one reads the score from `matches`, where it must already be
  the new one.
- **The rule exists once**, in the function `did_outcome_occur`. An outcome without a rule gives an error. With `NULL` its
  predictions would look as if the match was never played.

## Baseline model v0

The procedure `compute_baseline_v0` in [`11_baseline.sql`](../sql/11_baseline.sql) fills `predictions`. The probability of
an outcome is how often it happened in the **earlier** seasons of the same league. All matches of a league in one season
get the same probabilities. It is simple on purpose: a real model has to do better than this.

- **No look-ahead.** The season itself is never used, because its results are not known yet before the match.
- **No predictions for 2019/20.** It is the first season, so there is nothing to look back on. That leaves 16,259 matches
  x 5 outcomes = 81,295 predictions.
- **All earlier seasons, not only the previous one.** The average Brier score is 0.22955 against 0.22968. The difference is
  very small, but the probabilities are based on more matches.
- **Always calculated from zero**, like Elo: one corrected score changes the predictions of all later seasons.
- **No loop.** Elo needs the ratings after one match before it can do the next one. Here every season only needs counts, so
  one query handles all matches at once.

For comparison: giving every outcome of a market the same probability has an average Brier score of 0.23333.

## Views

A view is a stored query with a name. It holds no data: every time it is read, its query runs on the tables again, so it
always shows the current data. The web app reads the views instead of the tables. It does not need to know the joins,
and the tables can change later without changing the app.

| View | File | One row per | What it adds |
|---|---|---|---|
| `v_matches` | [`12_views.sql`](../sql/12_views.sql) | Match | Names of the league, season, teams and home stadium instead of ids |
| `v_market_probabilities` | [`12_views.sql`](../sql/12_views.sql) | Odd | The probability according to the source, with and without its margin |
| `v_match_probabilities` | [`12_views.sql`](../sql/12_views.sql) | Match, outcome and model version | The model next to the closing odds of Bet365 and the market average |
| `mv_track_record` | [`13_track_record.sql`](../sql/13_track_record.sql) | Model version, league, season and market | Matches, accuracy and Brier score (materialized) |
| `v_my_followed_matches` | [`14_webapp_views.sql`](../sql/14_webapp_views.sql) | Followed match of the logged-in user | Only that user's rows, and changes only for that user |

- **A view on a view.** `v_match_probabilities` is built on `v_matches` and `v_market_probabilities`, so the joins and the
  margin calculation are written once.
- **The closing odds per match (`LATERAL`).** `v_match_probabilities` reads the closing odds of each match and market
  separately. So a filter on a league, a date or a team only reads the odds of those matches, through the primary key
  of `odds`. Reading every row of the view is slower because of this; see [`performance.md`](performance.md).
- **The margin per market with a window.** `remove_margin` needs all odds of the same match, market, source and moment.
  `array_agg(odd) OVER (PARTITION BY ...)` gives every odd that list without grouping the rows away.
- **A missing stadium or prediction keeps the match.** A team without a stadium (8 teams, 306 home matches) and a match
  without a prediction (all 2,495 matches of 2019/20) are joined with `LEFT JOIN`, so they stay with an empty value.
- **Closing odds only.** The last odd before kick-off holds the most information. The earlier odds stay available in
  `v_market_probabilities`. The market maximum is left out, because its total is not a margin.
- **A historical comparison.** The odds are only used to see how close the model came to the market. Nothing in the views
  says what to do with a match.

### Read-only and updatable

A view with a join or an aggregate cannot pass a change on to one table, so PostgreSQL makes it read-only by itself.
Unlike Oracle, PostgreSQL has no `WITH READ ONLY`: which role may read or write is decided with privileges.

`v_my_followed_matches` reads one table without joins, so rows can be added, changed and deleted through it. The web app
says who is logged in with `SELECT set_config('xedge.user_id', '42', true)`. The view shows only that user's rows, and
`WITH CHECK OPTION` refuses every row that would not be visible in the view afterwards: nobody can add or move a row to
another user. A default fills in `user_id`, so the app only sends the match. Any session can change the setting, so this
is a rule for correct data, not the protection itself. That comes with the roles and row-level security, described
in [`security.md`](security.md).

### Materialized view: the track record

A materialized view runs its query once and stores the result, like a printed league table. Reading it is fast, but it
only changes when it is refreshed.

- **Accuracy:** per match and market, did the outcome with the highest probability happen? A tie for the highest
  probability counts as wrong, because the model made no clear choice. v0 has no ties. Because v0 gives all matches of a
  league and season the same probabilities, its pick is almost always a home win, and its accuracy is the share of home
  wins: Belgium 2020/21 has 0.40196, which is 123 of 306.
- **Brier score:** the average per outcome row, the same as the 0.22955 of the baseline.
- **Only played matches** count. `refreshed_at` shows when the stored result was calculated.
- **When to refresh:** after `compute_baseline_v0` and after a score changes. The triggers settle `predictions` at once,
  but the track record keeps the old numbers until `CALL refresh_track_record()`.

### Measurements

The first measurements, made while the views were built, on the full data (18,754 matches, 613,996 odds, 81,295
predictions):

| Query | Time |
|---|---|
| `v_match_probabilities` for one match | about 5 ms |
| `v_match_probabilities`, all 93,770 rows | about 2 s (about 4 s since the `LATERAL` change) |
| `CALL refresh_track_record()` | about 0.2 s |
| Reading `mv_track_record` | under 1 ms |

One match is fast because the filter on `match_id` reaches the primary key of `odds` inside the view, so only the
15 odds of that match are read. The full measurements, with the use cases of the web app, the indexes and the plans,
are in [`performance.md`](performance.md).

### Checks

Three matches were checked against a calculation by hand: Anderlecht - Club Brugge (2025/26, the example above),
FC Koln - RB Leipzig (2019/20: no model probability, and the market average misses an odd for over/under) and
Utrecht - Feyenoord (2022/23: Bet365 misses the home win, so its whole market is empty). On top of that, all 93,770
rows were compared with a calculation that does not use the functions or the views: no differences.

## Keys

- **Tables that other tables point to** mostly have their own number (`GENERATED ALWAYS AS IDENTITY`). PostgreSQL
  creates a sequence for this behind the scenes. Gaps in the numbers are normal.
- **`odds`, `predictions` and `match_team_stats`** have a composite primary key. It blocks duplicate rows, and an extra
  number with a separate `UNIQUE` would cost a second index.
- **`matches`** has a `UNIQUE` on home team, away team and date. The date is needed: because of the Belgian play-offs,
  the same fixture occurs twice in one season 215 times.

## Integrity rules

Every rule has a name, so an error message immediately says what is wrong.

| Rule | Example |
|---|---|
| Valid values | `odd > 1`, probability between 0 and 1, goals not negative |
| Consistency within a row | A team does not play against itself; half-time goals are not higher than the final score |
| All or nothing | Both final scores are filled in or neither; the same for coordinates |
| References | An odd can only belong to a match, source and outcome that exist |
| Deleting | Deleting a user also deletes the matches that user follows (`ON DELETE CASCADE`) |

A `CHECK` only refuses a row when the condition is false. With an empty value the answer is "unknown" and the row is
accepted. Where a value is required, the column is therefore also `NOT NULL`.

### What is not enforced

- **Shots on target may be higher than shots.** This occurs once in the source data (Newcastle - West Ham, 2021/22:
  9 against 8). The value is stored as delivered.
- **Whether the date fits the season.** A `CHECK` only sees its own row, not another table. The import does check that
  the year of the date belongs to the season.

## Tests

[`tests/01_constraints.sql`](../tests/01_constraints.sql) tries a bad row for every rule and checks that exactly that
rule refuses it: 72 constraints and 50 required columns. The test also fails when a constraint is added without a test.
Everything runs in one transaction that is rolled back.

[`tests/02_lookup_data.sql`](../tests/02_lookup_data.sql) checks the fixed lists, such as the leagues and the markets.

[`tests/03_import.sql`](../tests/03_import.sql) imports made-up matches. It checks all 40 odds columns, a second run that
changes nothing, and files that must be refused without leaving anything behind.

[`tests/04_stadiums.sql`](../tests/04_stadiums.sql) imports made-up clubs: one that moved, one that came back, two that
share a stadium and some without a usable stadium.

[`tests/05_elo.sql`](../tests/05_elo.sql) compares the expected scores and the ratings of a few made-up matches with
values that were calculated outside the database.

[`tests/06_logic.sql`](../tests/06_logic.sql) checks the probabilities, both triggers and the baseline with cases that were
calculated by hand: incomplete markets, a corrected score, and a season without an earlier one.

[`tests/07_views.sql`](../tests/07_views.sql) checks the views with made-up matches: an incomplete market, a team without a
stadium, a match without a score, a track record that stays old until it is refreshed, and a user who tries to add or move
a followed match to another user. It also fails when a view other than `v_my_followed_matches` accepts changes.

[`tests/08_security.sql`](../tests/08_security.sql) checks the roles, the owner of every object, every right of every role,
and the row-level security, with real statements as each login role. Details in [`security.md`](security.md#tests).

[`tests/10_load_scripts.sh`](../tests/10_load_scripts.sh) checks that the load scripts refuse a CSV file with SQL in its name or
its column names. [`tests/11_webapp_limits.sh`](../tests/11_webapp_limits.sh) checks the limits of the web app with real logins.

```bash
./scripts/run_tests.sh
```
