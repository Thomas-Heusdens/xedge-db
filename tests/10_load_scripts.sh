#!/usr/bin/env bash
# Tests for the check in scripts/check_csv.sh: a load script must refuse a CSV file with SQL or a command in its
# file name or in its column names, before anything is sent to the database.
# The database is not used. A fake "docker" comes first in the PATH: it only notes that it was called, so the
# test sees whether a load script tried to reach the database.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

mkdir "${work}/bin"
printf '#!/bin/sh\ncat > /dev/null\ntouch "%s/called"\necho 0\n' "${work}" > "${work}/bin/docker"
chmod +x "${work}/bin/docker"
export PATH="${work}/bin:${PATH}"

number=0

# run_case <refused|accepted> <load script> <file name> <first line> <what is tested>
run_case() {
  local expected="$1" script="$2" name="$3" header="$4" what="$5" folder result
  number=$((number + 1))
  folder="${work}/${number}"
  # load_football_data.sh expects a folder per season, load_wikidata.sh does not
  if [ "${script}" = load_football_data.sh ]; then
    mkdir -p "${folder}/2098-99"
    printf '%s\nvalue\n' "${header}" > "${folder}/2098-99/${name}"
  else
    mkdir -p "${folder}"
    printf '%s\nvalue\n' "${header}" > "${folder}/${name}"
  fi

  rm -f "${work}/called"
  result=accepted
  "./scripts/${script}" "${folder}" > "${work}/output" 2>&1 || result=refused

  if [ "${result}" != "${expected}" ]; then
    echo "${script}, ${what}: expected ${expected}, got ${result}" >&2
    cat "${work}/output" >&2
    exit 1
  fi
  if [ "${expected}" = refused ]; then
    if [ -e "${work}/called" ] || ! grep -q '^REFUSED ' "${work}/output"; then
      echo "${script}, ${what}: not refused by the check itself" >&2
      exit 1
    fi
  elif [ ! -e "${work}/called" ]; then
    echo "${script}, ${what}: accepted, but never sent to the database" >&2
    exit 1
  fi
}

bom=$'\357\273\277'

# Good files, so the test also fails when the check refuses everything
run_case accepted load_football_data.sh 'E0.csv' 'Div,Date,B365>2.5,B365C<2.5' 'normal file'
run_case accepted load_football_data.sh 'SP1.csv' "${bom}Div,Date,,"$'\r' 'Windows marks and columns without a name'
run_case accepted load_wikidata.sh 'stadiums_extra.csv' 'club,clubLabel,from,until' 'normal file'

# Bad column names and file names
for script in load_football_data.sh load_wikidata.sh; do
  good=E0.csv
  if [ "${script}" = load_wikidata.sh ]; then good=stadiums_E0.csv; fi

  run_case refused "${script}" "${good}" 'Div" \! id #' 'a program in a column name'
  run_case refused "${script}" "${good}" 'Div") FROM STDIN; DROP TABLE odds; --' 'SQL in a column name'
  run_case refused "${script}" "${good}" 'Div,Da te' 'a space in a column name'
  run_case refused "${script}" "${good}" 'Div,Dat'$'\303\251' 'a letter with an accent in a column name'
  run_case refused "${script}" "${good}" '' 'an empty first line'
  run_case refused "${script}" "${good%.csv}'; SELECT 1;--.csv" 'Div,Date' 'SQL in the file name'
done
