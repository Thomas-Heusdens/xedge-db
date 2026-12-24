# Checks the CSV files before a load script uses them. Not a script of its own: load_football_data.sh and
# load_wikidata.sh read it with "source".
#
# Both scripts put the file name and the first line (the column names) into the text of an SQL command. A name like
#     Div") ...; DROP TABLE odds; --
# would then not be a name any more, but a command. psql even runs programs, with \!. So a name may only have
# characters that real files use. The other lines need no check: they are the data of COPY, never part of a command.

# check_csv_files <pattern of the file name> <file>...
# Stops the script at the first wrong file, so before anything is sent to the database.
check_csv_files() {
  local LC_ALL=C      # A-Z means only these 26 letters, whatever the language of the computer
  local name_pattern="$1"
  local header_pattern='^[A-Za-z0-9<>.,]+$'
  local file name header
  shift

  for file in "$@"; do
    name="${file##*/}"
    if [[ ! "${name}" =~ ${name_pattern} ]]; then
      printf 'REFUSED %q: not a valid file name. Nothing is loaded\n' "${name}" >&2
      exit 1
    fi

    # The first line, without the invisible marks that Windows programs add (BOM, carriage return)
    header=""
    IFS= read -r header < "${file}" || true
    header="${header#$'\357\273\277'}"
    header="${header%$'\r'}"
    if [[ ! "${header}" =~ ${header_pattern} ]]; then
      printf 'REFUSED %s: a column name in line 1 has a character that is not allowed. Nothing is loaded\n' "${file}" >&2
      exit 1
    fi
  done
}
