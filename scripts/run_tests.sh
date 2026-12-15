#!/usr/bin/env bash
# Run every tests/*.sql file in name order and report which ones pass.
# A test file fails as soon as one statement raises an error. Every test file runs
# inside its own transaction and ends with ROLLBACK, so no test data stays behind.
#
# Usage (Git Bash, Linux or macOS):  ./scripts/run_tests.sh
set -euo pipefail
shopt -s nullglob

cd "$(dirname "${BASH_SOURCE[0]}")/.."

files=(tests/[0-9]*.sql)
if [ "${#files[@]}" -eq 0 ]; then
  echo "No test files found in tests/" >&2
  exit 1
fi

failed=0
for file in "${files[@]}"; do
  echo "== ${file}"
  if docker compose exec -T db sh -c \
    'exec psql -X -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f -' < "${file}"; then
    echo "PASS ${file}"
  else
    echo "FAIL ${file}"
    failed=$((failed + 1))
  fi
done

echo
echo "${#files[@]} test file(s) run, ${failed} failed."
[ "${failed}" -eq 0 ]
