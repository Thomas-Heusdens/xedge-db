#!/usr/bin/env bash
# Load test: many visitors open pages of the web app at the same time. Prints per number of connections how many pages
# per second the database gives, and how long a page takes.
#
# The pages are the queries in perf/, the use cases of docs/performance.md. The example team, league and day are
# replaced with random ones out of 100, so not every visitor asks for the same rows. Of every 10 pages, 4 are the
# matchday, 2 the team page, 2 the track record, 1 head-to-head and 1 the most goals.
# pgbench, a program that comes with PostgreSQL, opens the connections, as the role of the web app and with its
# limits. It runs inside the container, so the network and the web app itself are not measured. It only reads.
#
# Usage (Git Bash, Linux or macOS):  ./scripts/load_test.sh [seconds per step, default 10] [connections, default "1 10 25 50"]
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

seconds="${1:-10}"
steps="${2:-1 10 25 50}"
if ! [[ "${seconds}" =~ ^[1-9][0-9]*$ && "${steps}" =~ ^[1-9][0-9]*(\ [1-9][0-9]*)*$ ]]; then
  echo "Usage: $0 [seconds per step] [\"connections connections ...\"]" >&2
  exit 1
fi

query() {
  docker compose exec -T db sh -c \
    'exec psql -X -q -A -t -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f -' | tr -d '\r'
}

# 100 teams of the season in perf/01_team_season.sql, and 100 days on which a league played at least 5 matches.
# quote_literal writes a value as SQL text, also when it has a quote in it, like Nott'm Forest
teams="$(query <<'EOF'
SELECT string_agg(quote_literal(home_team), ',')
FROM (SELECT DISTINCT home_team FROM v_matches WHERE season = '2024/25' ORDER BY home_team LIMIT 100) AS t;
EOF
)"
days="$(query <<'EOF'
SELECT string_agg(quote_literal(competition_code), ',') || '|' || string_agg(quote_literal(match_date), ',')
FROM (SELECT competition_code, match_date FROM v_matches WHERE season <> '2019/20'
      GROUP BY competition_code, match_date HAVING count(*) >= 5
      ORDER BY md5(competition_code || match_date) LIMIT 100) AS d;
EOF
)"
if [ -z "${teams}" ] || [ -z "${days}" ]; then
  echo "The tables are not fully loaded. Load the data and run the model first (see README.md)." >&2
  exit 1
fi

# Write one page to the container: the query of perf/ with the example values replaced.
# pgbench fills in :team, :other and :day with a new random number for every page
page() {      # <name> <file in perf/>
  local sql
  sql="$(grep -v '^--' "perf/$2")"
  sql="${sql//"'Arsenal'"/"(ARRAY[${teams}])[:team]"}"
  sql="${sql//"'Chelsea'"/"(ARRAY[${teams}])[:other]"}"
  if [ "$1" = matchday ]; then
    sql="${sql//"'E0'"/"(ARRAY[${days%%|*}])[:day]"}"
    sql="${sql//"DATE '2026-05-24'"/"(ARRAY[${days##*|}]::date[])[:day]"}"
  fi
  printf '%s\n' '\set team random(1, 100)' '\set other random(1, 100)' '\set day random(1, 100)' "${sql}" |
    docker compose exec -T db sh -c "mkdir -p /tmp/load_test && cat > /tmp/load_test/$1.sql"
}
page matchday 02_matchday.sql
page team     01_team_season.sql
page track    03_track_record_stored.sql
page h2h      04_head_to_head.sql
page goals    05_most_goals.sql

docker compose exec -T db bash -s -- "${seconds}" ${steps} <<'EOF'
set -euo pipefail
cd /tmp/load_test
trap 'rm -rf /tmp/load_test' EXIT
seconds="$1"
shift
printf '%11s %12s %10s %10s %10s %8s\n' connections pages/second median 95% slowest failed
for connections in "$@"; do
  rm -f page_log*
  # -l writes the time of every page to a file, in microseconds
  if ! pgbench -n -U xedge_webapp_app -d "${POSTGRES_DB}" -c "${connections}" -j "$((connections < 4 ? connections : 4))" \
       -T "${seconds}" -l --log-prefix=page_log \
       -f matchday.sql@4 -f team.sql@2 -f track.sql@2 -f h2h.sql@1 -f goals.sql@1 > result 2>&1; then
    grep -m1 -E 'FATAL|ERROR|error' result >&2
    exit 1
  fi
  failed="$(sed -n 's/^number of failed transactions: \([0-9]*\).*/\1/p' result | head -1)"
  awk '{ print $3 / 1000 }' page_log* | sort -n | awk -v c="${connections}" -v s="${seconds}" -v f="${failed}" '
    { t[NR] = $1 }
    END { printf "%11d %12.0f %7.1f ms %7.1f ms %7.0f ms %8s\n", c, NR / s, t[int(NR * 0.5) + 1], t[int(NR * 0.95) + 1], t[NR], f }'
done
EOF
