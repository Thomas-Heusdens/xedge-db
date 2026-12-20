#!/usr/bin/env bash
# Build the zip for the submission: dist/xedge-db.zip, with every file needed to rebuild the database, the
# documentation and the sources.
#
# The zip is made with git archive from the branch main, so it holds exactly the files that Git tracks, as they are
# in the last commit of main: no .env, no files that were never committed, and no changes that are not committed yet.
# The CSV files are not tracked (see docs/sources.md), so they are only added with --with-data.
# After building, the script compares the zip with the list of tracked files and stops with an error when they differ.
#
# Usage (Git Bash, Linux or macOS):  ./scripts/build_submission.sh [--with-data]
#   --with-data   also add the CSV files from data/raw/football-data and data/raw/wikidata
set -euo pipefail
shopt -s nullglob

cd "$(dirname "${BASH_SOURCE[0]}")/.."

with_data=false
case "${1:-}" in
  "") ;;
  --with-data) with_data=true ;;
  *) echo "Usage: $0 [--with-data]" >&2; exit 1 ;;
esac

out="dist/xedge-db.zip"
top="xedge-db"
mkdir -p dist
rm -f "${out}"

# git archive puts every file under the last --prefix given before the branch name. A file added with --add-file
# goes under the --prefix given before it, so each CSV gets its own folder.
args=()
if [ "${with_data}" = true ]; then
  csv_files=(data/raw/football-data/[0-9][0-9][0-9][0-9]-[0-9][0-9]/*.csv data/raw/wikidata/stadiums_*.csv)
  if [ "${#csv_files[@]}" -ne 65 ]; then
    echo "Expected 65 CSV files (56 + 9) in data/raw, found ${#csv_files[@]}" >&2
    exit 1
  fi
  for file in "${csv_files[@]}"; do
    args+=("--prefix=${top}/$(dirname "${file}")/" "--add-file=${file}")
  done
fi

git archive --format=zip -o "${out}" "${args[@]}" "--prefix=${top}/" main

# Check the contents: the files in the zip must be exactly the files Git tracks in main, plus the CSV files when
# --with-data was given. A file that is not on that list, or a file of the list that is missing, stops the script.
names="$(unzip -Z1 "${out}" | grep -v '/$' | sort)"
expected="$( { git ls-tree -r --name-only main; printf '%s\n' "${csv_files[@]+"${csv_files[@]}"}"; } \
  | grep -v '^$' | sed "s|^|${top}/|" | sort)"
extra="$(comm -23 <(echo "${names}") <(echo "${expected}"))"
missing="$(comm -13 <(echo "${names}") <(echo "${expected}"))"
if [ -n "${extra}" ] || [ -n "${missing}" ]; then
  [ -n "${extra}" ] && printf 'Not expected in the zip:\n%s\n' "${extra}" >&2
  [ -n "${missing}" ] && printf 'Missing from the zip:\n%s\n' "${missing}" >&2
  rm -f "${out}"
  exit 1
fi
csv_count="$(grep -c '\.csv$' <<< "${names}" || true)"

echo "Built ${out} from main at commit $(git rev-parse --short main)"
echo "$(grep -vc '/$' <<< "${names}") files, ${csv_count} of them CSV, $(du -h "${out}" | cut -f1)"
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "Note: there are uncommitted changes; they are not in the zip." >&2
fi
