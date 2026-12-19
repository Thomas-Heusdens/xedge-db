#!/usr/bin/env bash
# Measure one query from perf/ several times and print the median execution time.
#
# 1. Stops when the tables are empty: timings on an empty database mean nothing.
# 2. Runs ANALYZE, so the planner has current statistics.
# 3. Runs the query once without measuring it, so the data is in memory (a warm cache).
# 4. Runs it N times with EXPLAIN (ANALYZE, BUFFERS), all in one session, and prints every
#    execution time, the median, the minimum, the maximum and the plan of the last run.
# The median is used instead of the average: one slow run does not move it.
#
# Usage (Git Bash, Linux or macOS):  ./scripts/measure_query.sh perf/02_matchday.sql [runs, default 7]
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

file="${1:?usage: $0 perf/<file>.sql [runs]}"
runs="${2:-7}"

if [ ! -f "${file}" ]; then
  echo "File not found: ${file}" >&2
  exit 1
fi
if ! [[ "${runs}" =~ ^[1-9][0-9]*$ ]]; then
  echo "The number of runs must be a positive whole number, not '${runs}'" >&2
  exit 1
fi

psql_db() {
  docker compose exec -T db sh -c \
    'exec psql -X -q -A -t -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f -'
}

counts="$(echo "SELECT (SELECT count(*) FROM matches) || ' matches, ' || (SELECT count(*) FROM odds) || ' odds, '
                       || (SELECT count(*) FROM predictions) || ' predictions';" | psql_db)"
echo "Data: ${counts}"
if [[ "${counts}" == *" 0 predictions"* || "${counts}" == "0 matches"* ]]; then
  echo "The tables are not fully loaded. Load the data and run the model first (see README.md)." >&2
  exit 1
fi

query="$(cat "${file}")"
output="$(
  {
    echo "ANALYZE;"
    echo "\\o /dev/null"
    echo "${query}"
    echo "\\o"
    for i in $(seq "${runs}"); do
      echo "\\echo '--- run ${i}'"
      echo "EXPLAIN (ANALYZE, BUFFERS)"
      echo "${query}"
    done
  } | psql_db
)"

times="$(echo "${output}" | sed -n 's/^Execution Time: \([0-9.]*\) ms$/\1/p')"
echo "File: ${file}"
echo "Runs: ${runs}"
echo "Execution times (ms): $(echo "${times}" | tr '\n' ' ')"
echo "${times}" | sort -n | awk '
  { t[NR] = $1 }
  END {
    if (NR % 2) median = t[(NR + 1) / 2]; else median = (t[NR / 2] + t[NR / 2 + 1]) / 2
    printf "Median: %.3f ms   Min: %.3f ms   Max: %.3f ms\n", median, t[1], t[NR]
  }'
echo
echo "Plan of the last run:"
echo "${output}" | awk -v last="--- run ${runs}" 'found { print } $0 == last { found = 1 }'
