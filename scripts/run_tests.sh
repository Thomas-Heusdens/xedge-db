#!/usr/bin/env bash
# Run every test file in tests/ in name order and report which ones pass.
# A .sql file fails as soon as one statement raises an error. Every .sql file runs
# inside its own transaction and ends with ROLLBACK, so no test data stays behind.
# A .sh file tests what SQL in one session cannot: a script, or several connections at the same time. It fails when
# it ends with an error, and changes nothing in the database.
#
# Usage (Git Bash, Linux or macOS):  ./scripts/run_tests.sh
set -euo pipefail
shopt -s nullglob

cd "$(dirname "${BASH_SOURCE[0]}")/.."

files=(tests/[0-9]*.sql tests/[0-9]*.sh)
if [ "${#files[@]}" -eq 0 ]; then
  echo "No test files found in tests/" >&2
  exit 1
fi

run_test() {
  case "$1" in
    *.sh) bash "$1" ;;
    *) docker compose exec -T db sh -c \
      'exec psql -X -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f -' < "$1" ;;
  esac
}

failed=0
for file in "${files[@]}"; do
  echo "== ${file}"
  if run_test "${file}"; then
    echo "PASS ${file}"
  else
    echo "FAIL ${file}"
    failed=$((failed + 1))
  fi
done

echo
echo "${#files[@]} test file(s) run, ${failed} failed."
[ "${failed}" -eq 0 ]
