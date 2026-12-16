# Dataset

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
