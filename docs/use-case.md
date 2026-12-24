# Use case

## What the database is for

xEdge is a web app about football probabilities. For every match it shows how likely a home win, a draw and an away
win are, and whether more or fewer than 2.5 goals will be scored. It puts the probability of its own model next to the
probability that the market's odds implied, and shows afterwards how close each one came to what really happened.

This database is the base of that app. It holds, for 8 European leagues and 7 seasons (2019/20 to 2025/26):

- the matches with their results and statistics, such as shots, corners and cards;
- the odds of the market, as historical data: they are turned into probabilities to compare the model with;
- the stadiums of the teams and an Elo rating per team, from extra sources;
- the predictions of a simple baseline model (v0), settled automatically once the result is known;
- the track record of the model: per league, season and market, how often it was right and its Brier score.

The real model, upcoming matches and live odds come later, in the web app itself (see [Later](#later)). The tables for
the users of the web app are designed, but stay empty until then.

## Who connects, and what for

Every program connects with its own login role, and gets only the rights its job needs. Nobody works as the owner of
the objects. The full list of rights is in [`security.md`](security.md).

| Who or what | Login role | When | What it does | What it may not do |
|---|---|---|---|---|
| Data pipeline (importer) | `xedge_import_job` | After every download of the CSV files | Loads the files into staging and moves them to the real tables | Delete rows from the real tables, change a team name or a date, touch predictions |
| Prediction model | `xedge_model_job` | After every load of matches | Calculates the Elo ratings and the predictions, refreshes the track record | Change a result or an odd |
| Web app | `xedge_webapp_app` | Every time a visitor opens a page | Reads the views; adds and removes the followed matches of the logged-in user | Read the tables directly, or see another user's followed matches |
| Administrator | `postgres`, acting as the owner `xedge_admin` | When the structure changes | Builds the database with `reset_db.sh` and manages roles | (owner of everything) |

## The questions the web app asks

These five pages are the use cases that were measured in [`performance.md`](performance.md), each with a query in
[`perf/`](../perf).

| Page | Question | Read from |
|---|---|---|
| Team page | Every match of one team in one season, with the model next to the market | `v_match_probabilities` |
| Matchday page | Every match of one league on one day, with the model next to the market | `v_match_probabilities` |
| Track record | How good was the model in one league, per season and market? | `mv_track_record` |
| Head-to-head | All matches between two teams, in all seasons | `v_matches` |
| Records page | The 20 matches with the most goals | `v_matches` |

Besides these, the web app has a page with the user's own followed matches (`v_my_followed_matches`).

## Why a relational database

The data has a fixed shape, and almost all of it points to something else: a match has two teams, a league and a
season; an odd belongs to one match, one source and one outcome; an outcome belongs to one market. A relational
database enforces those links itself.

- **Integrity across tables.** A foreign key refuses an odd for a match that does not exist, and a `CHECK` refuses an
  odd of 1 or lower. In a database without such rules, every program would have to check this itself, and one
  forgotten check would let wrong data in for all of them.
- **Referencing, not embedding.** A document database could store each match as one document with its odds embedded.
  But the same team, league and outcome are used by thousands of matches, the track record counts over all matches at
  once, and the importer, the model and the web app each need a different part of the data. With separate tables
  every fact is stored once and each program gets rights on exactly its part. A reference between documents comes
  with no guarantee that the other document exists; a foreign key gives that guarantee.
- **Joins and aggregates.** The probability page joins matches, odds and predictions; the track record groups 81,295
  predictions. SQL does this in the database, close to the data.
- **PostgreSQL** is open source, free to host later for the web app, and has every concept of the course: constraints,
  indexes, views and materialized views, roles, and PL/pgSQL as the counterpart of Oracle's PL/SQL. It adds row-level
  security, which is used for the followed matches.

## Why this structure

In short; every choice is explained in [`design.md`](design.md).

- **Third normal form**, with one deliberate exception: `predictions` stores whether the outcome happened and the
  Brier score, filled in by triggers, so the track record does not recalculate them every time.
- **One row per odd** instead of one column per odd: a new source or market adds rows, and one rule checks all odds.
- **Staging in its own schema.** The CSV files are loaded as delivered, then checked and moved by a procedure. Raw
  data and checked data stay apart and get different rights.
- **Views for the web app.** The app never needs to know the joins, and it cannot read the tables behind them.
- **A materialized view for the track record**, because it is read often and only changes after the model runs.

The tables and their relations are in the [ERD](design.md), and the way the data goes from the CSV files to the web
app is in the [data-flow diagram](design.md#data-flow).

## Size

| Table | Rows |
|---|---|
| `odds` | 613,996 |
| `predictions` | 81,295 |
| `team_ratings` | 37,780 |
| `match_team_stats` | 37,508 |
| `matches` | 18,754 |
| The other 12 tables and `mv_track_record` | 989 |
| **Total** | **790,322** |

That is large enough to measure performance: before the changes of [`performance.md`](performance.md), the two
probability pages took 1.4 seconds. The data itself is described in [`dataset.md`](dataset.md).

## Later

Not part of this course, but planned for the web app (the Final Work):

- upcoming matches and current odds from an odds API. **To do first:** `import_season` leaves a match that already exists
  alone (`ON CONFLICT DO NOTHING`), so a score that arrives later or is corrected is not stored. It has to update the four
  score columns; the triggers then settle the predictions. A postponed match needs a decision too: a new date now
  counts as a new match, and the import stops;
- a real model that replaces the baseline v0, as a new row in `model_versions`;
- users who register and follow matches, with row-level security in production;
- hosting the database online, with a password for every login role, encrypted connections (TLS), a daily backup, and a
  limit in the web app on how often a visitor may ask for a page.
