#!/usr/bin/env bash
# Demo: does the web app have to wait while the track record is refreshed?
#
# Two sessions at the same time, twice:
#   1. Session A refreshes mv_track_record the plain way and keeps its transaction open for 3 seconds.
#      Session B, the web app, tries to read the track record and gives up after 1 second.
#   2. Session A runs refresh_track_record() as the model, which refreshes CONCURRENTLY, again 3 seconds.
#      Session B reads at once.
# In between, a third session shows which lock session A holds on mv_track_record.
# Session A always ends with ROLLBACK, so the demo changes nothing.
#
# Needs the full data (the track record must be filled).
# Usage (Git Bash, Linux or macOS):  ./scripts/refresh_lock_demo.sh
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# $1 = role, the SQL comes from stdin
psql_as() {
  docker compose exec -T db sh -c 'exec psql -X -q -A -t -U "$0" -d "$POSTGRES_DB"' "$1"
}

web_app_reads() {
  psql_as xedge_webapp_app <<'SQL' 2>&1 || true
SET lock_timeout = '1s';                 -- give up after 1 second instead of waiting
\timing on
SELECT 'web app read ' || count(*) || ' rows, refreshed at ' || max(refreshed_at)::text FROM mv_track_record;
SQL
}

lock_held() {
  psql_as postgres <<'SQL'
SELECT 'session A holds: ' || string_agg(DISTINCT mode, ', ')
FROM pg_locks WHERE relation = 'mv_track_record'::regclass AND granted;
SQL
}

rows="$(echo "SELECT count(*) FROM mv_track_record;" | psql_as postgres)"
if [ "${rows}" -eq 0 ]; then
  echo "mv_track_record is empty: load the data and run the model first (see README.md)." >&2
  exit 1
fi

echo "== 1. Plain REFRESH (as the owner), while the web app reads"
psql_as postgres <<'SQL' &
BEGIN;
REFRESH MATERIALIZED VIEW mv_track_record;
SELECT pg_sleep(3);
ROLLBACK;
SQL
sleep 1
lock_held
web_app_reads
wait

echo
echo "== 2. CALL refresh_track_record() (as the model, CONCURRENTLY), while the web app reads"
psql_as xedge_model_job <<'SQL' &
BEGIN;
CALL refresh_track_record();
SELECT pg_sleep(3);
ROLLBACK;
SQL
sleep 1
lock_held
web_app_reads
wait

echo
echo "Done. Both refreshes were rolled back, so nothing changed."
