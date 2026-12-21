# Dataset

The database has three kinds of data:

| Data | Where it comes from | Tables |
|---|---|---|
| Results, statistics and odds | football-data.co.uk | `teams`, `matches`, `match_team_stats`, `odds` |
| Stadiums | Wikidata | `stadiums`, and the link in `teams` |
| Elo ratings | Calculated from our own matches | `team_ratings` |

The first part of this page is about football-data.co.uk. [Stadiums](#stadiums-from-wikidata) and
[Elo ratings](#elo-ratings) follow after it.

## Source

The data comes from [football-data.co.uk](https://www.football-data.co.uk/): one CSV file per league per season, with
results, statistics and odds. There are 8 leagues and 7 seasons, so 56 files. The files are downloaded by hand and are
not in this repository.

Place every file in `data/raw/football-data/<season>/<league>.csv`:

```
data/raw/football-data/
├── 2019-20/
│   ├── B1.csv
│   ├── D1.csv
│   └── ...
└── 2025-26/
```

The league codes are `B1`, `D1`, `E0`, `F1`, `I1`, `N1`, `P1` and `SP1`.

## Loading

```bash
./scripts/load_football_data.sh
```

Print the numbers on this page again:

```bash
docker compose exec -T db psql -X -U postgres -d xedge < scripts/import_report.sql
```

How the import works is explained in [`design.md`](design.md#import-from-csv-to-tables).

## Size

| Table | Rows |
|---|---|
| `teams` | 220 |
| `matches` | 18,754 |
| `match_team_stats` | 37,508 (2 per match) |
| `odds` | 613,996 |
| `staging.rejected_values` | 4 |

The first match was played on 26 July 2019, the last one on 24 May 2026.

## Matches per league and season

| League | 2019/20 | 2020/21 | 2021/22 | 2022/23 | 2023/24 | 2024/25 | 2025/26 | Total |
|---|---|---|---|---|---|---|---|---|
| B1 Belgian Pro League | 232 | 306 | 306 | 306 | 312 | 312 | 311 | 2,085 |
| D1 Bundesliga | 306 | 306 | 306 | 306 | 306 | 306 | 306 | 2,142 |
| E0 Premier League | 380 | 380 | 380 | 380 | 380 | 380 | 380 | 2,660 |
| F1 Ligue 1 | 279 | 380 | 380 | 380 | 306 | 306 | 306 | 2,337 |
| I1 Serie A | 380 | 380 | 380 | 380 | 380 | 380 | 380 | 2,660 |
| N1 Eredivisie | 232 | 306 | 306 | 306 | 306 | 306 | 306 | 2,068 |
| P1 Primeira Liga | 306 | 306 | 306 | 306 | 306 | 306 | 306 | 2,142 |
| SP1 La Liga | 380 | 380 | 380 | 380 | 380 | 380 | 380 | 2,660 |

In all 56 files the number of imported matches equals the number of lines. `F1`, `N1` and `B1` have fewer matches in
2019/20 than in 2020/21. The files for that season contain no more.

## Odds per league and season

| League | 2019/20 | 2020/21 | 2021/22 | 2022/23 | 2023/24 | 2024/25 | 2025/26 | Total |
|---|---|---|---|---|---|---|---|---|
| B1 Belgian Pro League | 6,960 | 9,180 | 9,175 | 9,180 | 9,360 | 12,417 | 12,156 | 68,428 |
| D1 Bundesliga | 9,179 | 9,180 | 9,180 | 9,180 | 9,180 | 12,230 | 12,060 | 70,189 |
| E0 Premier League | 11,400 | 11,400 | 11,396 | 11,400 | 11,400 | 15,194 | 14,990 | 87,180 |
| F1 Ligue 1 | 8,370 | 11,383 | 11,400 | 11,400 | 9,180 | 12,230 | 12,050 | 76,013 |
| I1 Serie A | 11,400 | 11,382 | 11,385 | 11,400 | 11,400 | 15,190 | 14,993 | 87,150 |
| N1 Eredivisie | 6,960 | 9,171 | 9,180 | 9,179 | 9,180 | 12,216 | 12,051 | 67,937 |
| P1 Primeira Liga | 9,180 | 9,180 | 9,175 | 9,177 | 9,180 | 12,170 | 11,956 | 70,018 |
| SP1 La Liga | 11,400 | 11,400 | 11,400 | 11,400 | 11,400 | 15,186 | 14,895 | 87,081 |

| Source | Pre-match | Closing | Total | Seasons |
|---|---|---|---|---|
| Bet365 | 93,692 | 93,760 | 187,452 | All |
| Betfair Exchange | 25,586 | 25,893 | 51,479 | From 2024/25 |
| Market average | 93,763 | 93,769 | 187,532 | All |
| Market maximum | 93,763 | 93,770 | 187,533 | All |

A complete match has 10 odds per source: home, draw and away plus over and under 2.5 goals, both before the match and at
closing time. That makes 30 odds per match up to 2023/24, and 40 from 2024/25.

The files also contain other bookmakers and the Asian handicap. Those columns stay in `staging.football_data`.

## Known gaps

The values are stored as delivered. Nothing is corrected or made up.

**Refused odds.** Four odds are not valid, because an odd must be a number higher than 1. They are skipped and stored in
`staging.rejected_values`:

| Season | League | Line | Match | Column | Value |
|---|---|---|---|---|---|
| 2019/20 | D1 | 261 | FC Koln - RB Leipzig | `AvgC>2.5` | 0.42 |
| 2021/22 | E0 | 168 | Newcastle - Man City | `B365C<2.5` | 0 |
| 2021/22 | E0 | 168 | Newcastle - Man City | `B365C>2.5` | 0 |
| 2022/23 | N1 | 133 | Utrecht - Feyenoord | `B365CH` | # |

**Missing odds.** Any other odd that is missing was empty in the file, or its column was not there.

**Missing statistics.** Seven matches have no shots, corners and fouls. Six of them also have no cards and no half-time
score. These values are `NULL`.

**Kick-off times** are in UK time for every league, as delivered.

**Expected goals** are not in these files, so `expected_goals` is empty.

## Stadiums from Wikidata

[Wikidata](https://www.wikidata.org/) gives the stadiums of the clubs, with coordinates and capacity. It is available
under CC0, so it may be used freely.

### Downloading

There are 9 files, downloaded by hand on 16 December 2026 from the [query page](https://query.wikidata.org/): one per
league, and one with 5 clubs that the other files miss. Place them in `data/raw/wikidata/`:

```
data/raw/wikidata/
├── stadiums_B1.csv
├── ...
├── stadiums_SP1.csv
└── stadiums_extra.csv
```

Query for one league. Replace `Q9448` in both places:

```sparql
SELECT DISTINCT ?club ?clubLabel ?venue ?venueLabel ?coord ?capacity ?from ?until WHERE {
  { SELECT DISTINCT ?club WHERE {
      { ?club wdt:P118 wd:Q9448 } UNION { ?season wdt:P3450 wd:Q9448 ; wdt:P1923 ?club }
      ?club wdt:P115 [] } }
  ?club p:P115 ?st . ?st ps:P115 ?venue .
  OPTIONAL { ?st pq:P580 ?from } OPTIONAL { ?st pq:P582 ?until }
  OPTIONAL { ?venue wdt:P625 ?coord } OPTIONAL { ?venue wdt:P1083 ?capacity }
  SERVICE wikibase:label { bd:serviceParam wikibase:language "en,mul,nl,fr,de,es,it,pt". }
}
```

| B1 | D1 | E0 | F1 | I1 | N1 | P1 | SP1 |
|---|---|---|---|---|---|---|---|
| `Q216022` | `Q82595` | `Q9448` | `Q13394` | `Q15804` | `Q167541` | `Q182994` | `Q324867` |

For `stadiums_extra.csv`, replace the three lines from `{ SELECT` to `} }` with
`VALUES ?club { wd:Q162251 wd:Q157828 wd:Q653119 wd:Q1387855 wd:Q744353 }`.

Wikidata changes all the time, so a later download can give other rows.

### Loading

First load the files of football-data.co.uk, because the teams come from there. Then:

```bash
./scripts/load_wikidata.sh
```

Print the numbers below again:

```bash
docker compose exec -T db psql -X -U postgres -d xedge < scripts/extra_sources_report.sql
```

### Result

The files have 483 lines. They also contain clubs that are not in our leagues, and stadiums that a club has left. 212 of
the 220 teams get a stadium. `stadiums` has 208 rows, because 4 stadiums are shared by two teams.

| League | Matches | Home team has a stadium | Percentage |
|---|---|---|---|
| B1 Belgian Pro League | 2,085 | 1,949 | 93.5% |
| P1 Primeira Liga | 2,142 | 1,972 | 92.1% |
| The other 6 leagues | 14,527 | 14,527 | 100% |
| **Total** | **18,754** | **18,448** | **98.4%** |

### Known gaps in the stadiums

**Eight teams have no stadium.** Their `stadium_id` is `NULL`.

| Team | Home matches | Reason |
|---|---|---|
| Alverca, AVS, Casa Pia, RAAL La Louviere | 137 | Not in the files |
| Belenenses | 51 | Our matches are from the company that split off from the club in 2018. The files only have the original club |
| RWD Molenbeek, Seraing | 52 | The files only have an older club with almost the same name, which no longer exists |
| Oostende | 66 | The stadium has no coordinates |

**Seven stadiums have no capacity.** Wikidata gives several values and does not say which one is right:

| Stadium | Capacities in Wikidata |
|---|---|
| GelreDome | 21000, 41000 |
| Merkur Spiel-Arena | 9917, 51500, 54600, 66500 |
| Stade du Moustoir | 18500, 18970, 19010 |
| Stade Gabriel Montpied | 9190, 11980 |
| Stade Océane | 25178, 33000 |
| Stadio Ezio Scida | 16108, 16640 |
| Volksparkstadion | 51500, 57000 |

**A team has one stadium: the one it uses now.** Matches from before a move show the new stadium. Barcelona, for example,
has Camp Nou, although it played somewhere else from 2023 to 2025. Everton only has its new stadium in Wikidata.

## Elo ratings

Elo is a number for the strength of a team. After every match, the winner takes points from the loser. A surprising
result moves more points than an expected one. The ratings are calculated from `matches`, so there is nothing to
download. Calculate them again after every load of matches, which takes about 1 second:

```bash
docker compose exec -T db psql -X -U xedge_model_job -d xedge -c "CALL calculate_elo()"
```

There are 37,780 ratings: 2 new ones after each of the 18,754 matches, plus 272 start ratings. Every match has a rating
from before the match for both teams.

Two limits:

- **Ratings of different leagues cannot be compared**, because the data has no matches between leagues.
- **The first season is less reliable**, because all teams start equal.

The rules and the settings are explained in [`design.md`](design.md#elo-ratings).
