#!/usr/bin/env bash
# Rebuild the xEdge database from zero: drop it, create it again, then run every
# sql/*.sql file in name order (01_, 02_, ...). ALL DATA IN THE DATABASE IS LOST.
#
# Usage (Git Bash, Linux or macOS):  ./scripts/reset_db.sh
set -euo pipefail
shopt -s nullglob

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Run psql inside the container, so nothing has to be installed on this computer.
# $1 = database, the other arguments go to psql.
#   -X                 ignore personal psql settings
#   ON_ERROR_STOP=1    stop at the first error instead of continuing
run_psql() {
  local database="$1"
  shift
  docker compose exec -T db sh -c \
    'database="$1"; shift; exec psql -X -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$database" "$@"' \
    sh "$database" "$@"
}

echo "Starting PostgreSQL..."
docker compose up -d --wait

db_name="$(docker compose exec -T db printenv POSTGRES_DB | tr -d '\r')"

# A database cannot be dropped while connected to it, so connect to "postgres".
# FORCE closes sessions that are still open.
echo "Recreating database ${db_name}..."
run_psql postgres -c "DROP DATABASE IF EXISTS \"${db_name}\" WITH (FORCE)"
run_psql postgres -c "CREATE DATABASE \"${db_name}\""

# --single-transaction: a file is applied completely or not at all.
count=0
for file in sql/[0-9]*.sql; do
  echo "Running ${file}"
  run_psql "${db_name}" --single-transaction -f - < "${file}"
  count=$((count + 1))
done

echo "Done: ${db_name} rebuilt, ${count} SQL file(s) executed."
