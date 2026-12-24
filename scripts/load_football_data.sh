#!/usr/bin/env bash
# Load the CSV files of football-data.co.uk: first into staging.football_data, then with the
# procedure import_season into the real tables.
# Every file is one transaction: it is loaded completely or not at all. The script stops at
# the first file that fails; the files before it stay loaded. Running it again is safe: the
# lines in staging are replaced, and the procedure leaves existing rows alone.
# It connects as xedge_import_job, the login role of the importer, not as the superuser: the load
# can only do what sql/16_privileges.sql gives to xedge_importer.
# The file names and column names of all files are checked first (check_csv.sh): they become part of the SQL.
#
# Usage (Git Bash, Linux or macOS):  ./scripts/load_football_data.sh [folder]
#   folder   holds <season>/<league>.csv, e.g. 2019-20/E0.csv (default: data/raw/football-data)
set -euo pipefail
shopt -s nullglob

folder="${1:-$(dirname "${BASH_SOURCE[0]}")/../data/raw/football-data}"
folder="$(cd "${folder}" && pwd)"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source scripts/check_csv.sh

files=("${folder}"/[0-9][0-9][0-9][0-9]-[0-9][0-9]/*.csv)
if [ "${#files[@]}" -eq 0 ]; then
  echo "No CSV files found in ${folder}/<season>/" >&2
  exit 1
fi

# The file name is the league code, e.g. E0.csv. The season folder is already limited by the pattern above
check_csv_files '^[A-Z0-9]+\.csv$' "${files[@]}"

# Print the SQL that loads one file: delete the old lines, copy the new ones, import them, count them.
# $1 = file, $2 = start year, $3 = league code
file_to_sql() {
  echo "DELETE FROM staging.football_data WHERE start_year = $2 AND league_code = '$3';"
  # The lines of the CSV follow directly after the COPY command. awk
  #   - removes the invisible marks that Windows programs add (BOM, carriage returns)
  #   - turns the header into the column list, because the columns differ per file
  #   - puts the season, the league and the line number in front of every other line
  LC_ALL=C awk -F, -v year="$2" -v league="$3" '
    { sub(/\r$/, "") }
    NR == 1 {
      sub(/^\357\273\277/, "")
      printf "COPY staging.football_data (start_year, league_code, line_number"
      for (i = 1; i <= NF; i++) printf ", \"%s\"", ($i == "" ? "unnamed_" ++unnamed : $i)
      print ") FROM STDIN WITH (FORMAT csv);"
      next
    }
    { print year "," league "," NR "," $0 }
  ' "$1"
  echo '\.'   # end of the data
  echo "CALL import_season($2, '$3');"
  echo "SELECT count(*) FROM staging.football_data WHERE start_year = $2 AND league_code = '$3';"
}

total=0
for file in "${files[@]}"; do
  season="$(basename "$(dirname "${file}")")"
  league="$(basename "${file}" .csv)"

  # --single-transaction: BEGIN before the first command, COMMIT only if everything worked
  if ! loaded="$(file_to_sql "${file}" "${season%%-*}" "${league}" | docker compose exec -T db sh -c \
    'exec psql -X -q -At -v ON_ERROR_STOP=1 -U xedge_import_job -d "$POSTGRES_DB" --single-transaction -f -')"; then
    echo "FAILED ${season}/${league}.csv: nothing of this file is loaded" >&2
    exit 1
  fi

  loaded="${loaded//$'\r'/}"
  echo "${season}/${league}.csv: ${loaded} matches"
  total=$((total + loaded))
done

echo "Done: ${#files[@]} files, ${total} matches imported."
