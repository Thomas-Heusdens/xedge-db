#!/usr/bin/env bash
# Tests for the limits of the web app in sql/15_roles.sql. The settings of a role only count after a real login, and
# most limits need several connections at the same time, so this cannot be a .sql file.
# Everything runs in one shell inside the container. Nothing is written: the only lock is released at the end.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

docker compose exec -T db bash -s <<'EOF'
set -uo pipefail
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

as() { local role="$1"; shift; psql -X -q -A -t -U "${role}" -d "${POSTGRES_DB}" "$@" 2>&1; }
web() { as xedge_webapp_app "$@"; }
fail() { echo "$1" >&2; exit 1; }
# expect <what> <text that must be in the output> <output>
expect() { [[ "$3" == *"$2"* ]] || fail "$1: expected '$2', got '$3'"; }

# 1. Connections: of 55 logins at the same time at least 5 are refused, and the other programs can still connect
for i in $(seq 55); do web -c 'SELECT pg_sleep(3)' > "${work}/login_${i}" & done
sleep 1.5
model="$(as xedge_model_job -c "SELECT 'connected'")"
import="$(as xedge_import_job -c "SELECT 'connected'")"
wait
refused="$(cat "${work}"/login_* | grep -c 'too many connections for role')"
[ "${refused}" -ge 5 ] || fail "connection limit: only ${refused} of 55 logins refused"
expect 'model job next to a full web app' 'connected' "${model}"
expect 'import job next to a full web app' 'connected' "${import}"

# 2. A query that never ends, and 3. a sort that fills the disk. At the same time as 4
web -c 'SELECT pg_sleep(20)' > "${work}/statement" &
web -c 'SELECT count(*) FROM (SELECT md5(g::text) FROM generate_series(1, 2000000) g ORDER BY 1 OFFSET 0) s' > "${work}/temp" &

# 4. A transaction that takes a lock and is never closed. psql stays connected for 8 seconds without doing anything
{ echo 'BEGIN; LOCK TABLE followed_matches IN ACCESS EXCLUSIVE MODE;'; sleep 8; } | web > /dev/null &
sleep 1
during="$(web -c 'SELECT count(*) FROM followed_matches')"
sleep 5
after="$(web -c "SELECT 'rows: ' || count(*) FROM followed_matches")"
wait

expect 'waiting for a lock'    'canceling statement due to lock timeout'     "${during}"
expect 'after a forgotten lock' 'rows: '                                      "${after}"
expect 'a query that never ends' 'canceling statement due to statement timeout' "$(cat "${work}/statement")"
expect 'a sort on disk'        'temporary file size exceeds temp_file_limit' "$(cat "${work}/temp")"
EOF
