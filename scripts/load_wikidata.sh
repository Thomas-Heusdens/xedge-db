#!/usr/bin/env bash
# Load the CSV files with stadiums from Wikidata: first into staging.wikidata_stadiums, then with
# the procedure import_stadiums into the real tables.
# All files together are one transaction: everything is loaded, or nothing. Running it again is
# safe: the lines in staging are replaced, and the procedure leaves existing rows alone.
# Run load_football_data.sh first, because the teams come from there.
# It connects as xedge_import_job, the login role of the importer, not as the superuser: the load
# can only do what sql/16_privileges.sql gives to xedge_importer.
# The file names and column names of all files are checked first (check_csv.sh): they become part of the SQL.
#
# Usage (Git Bash, Linux or macOS):  ./scripts/load_wikidata.sh [folder]
#   folder   holds stadiums_<league>.csv, e.g. stadiums_E0.csv (default: data/raw/wikidata)
set -euo pipefail
shopt -s nullglob

folder="${1:-$(dirname "${BASH_SOURCE[0]}")/../data/raw/wikidata}"
folder="$(cd "${folder}" && pwd)"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source scripts/check_csv.sh

files=("${folder}"/stadiums_*.csv)
if [ "${#files[@]}" -eq 0 ]; then
  echo "No files stadiums_<league>.csv found in ${folder}" >&2
  exit 1
fi

check_csv_files '^stadiums_[A-Za-z0-9]+\.csv$' "${files[@]}"

# Print the SQL that loads all files: empty staging, copy every file, import, count.
files_to_sql() {
  echo "DELETE FROM staging.wikidata_stadiums;"
  for file in "${files[@]}"; do
    # The same steps as in load_football_data.sh: remove the invisible marks, turn the header
    # into the column list, and put the file name and line number in front of every other line
    LC_ALL=C awk -F, -v file="$(basename "${file}")" '
      { sub(/\r$/, "") }
      NR == 1 {
        sub(/^\357\273\277/, "")
        printf "COPY staging.wikidata_stadiums (file_name, line_number"
        for (i = 1; i <= NF; i++) printf ", \"%s\"", $i
        print ") FROM STDIN WITH (FORMAT csv);"
        next
      }
      { print file "," NR "," $0 }
    ' "${file}"
    echo '\.'   # end of the data
  done
  echo "CALL import_stadiums();"
  echo "SELECT file_name || ': ' || count(*) || ' lines' FROM staging.wikidata_stadiums GROUP BY file_name ORDER BY file_name;"
  echo "SELECT 'Done: ' || count(stadium_id) || ' of ' || count(*) || ' teams have a stadium.' FROM teams;"
}

# --single-transaction: BEGIN before the first command, COMMIT only if everything worked
if ! files_to_sql | docker compose exec -T db sh -c \
  'exec psql -X -q -At -v ON_ERROR_STOP=1 -U xedge_import_job -d "$POSTGRES_DB" --single-transaction -f -'; then
  echo "FAILED: nothing is loaded" >&2
  exit 1
fi
