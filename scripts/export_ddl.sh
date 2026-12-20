#!/usr/bin/env bash
# Export the structure of the xEdge database, without data, to sql/ddl_export.sql: one file that builds every
# role, schema, table, constraint, index, view, function, procedure, trigger, right and comment.
#
# The file has three parts:
#   1. The roles, copied from sql/15_roles.sql. pg_dump never exports roles: they belong to the whole server,
#      not to one database. Without them every GRANT and OWNER TO in part 2 would fail.
#   2. The structure, made by pg_dump --schema-only from the running database.
#   3. The rights on the database itself (CONNECT, TEMPORARY). pg_dump only writes them together with a
#      CREATE DATABASE; here they use current_database(), so the file works in a database with any name.
#
# The file is not one of the numbered files, so reset_db.sh does not run it. The numbered files stay the way to
# build the database; this file is the same structure in one place. Run this script again after every change
# in sql/. --restrict-key is fixed, so the file only changes when the structure changes.
#
# Usage (Git Bash, Linux or macOS):  ./scripts/export_ddl.sh
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

out="sql/ddl_export.sql"

docker compose up -d --wait >/dev/null 2>&1

if [ "$(docker compose exec -T db sh -c 'psql -X -A -t -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "SELECT count(*) FROM pg_tables WHERE schemaname = '"'"'public'"'"'"' | tr -d '\r')" = "0" ]; then
  echo "The database has no tables. Run ./scripts/reset_db.sh first." >&2
  exit 1
fi

{
  cat <<'EOF'
-- xEdge database: export of the structure (DDL), without data.
-- Made by scripts/export_ddl.sh. Do not edit by hand: change the numbered files in sql/ and run the script again.
--
-- Run it as a superuser in an empty database, with the psql in the container: pg_dump writes a \restrict line
-- that an older psql does not know.
--   docker compose exec -T db psql -X -v ON_ERROR_STOP=1 -U postgres -d <empty database> < sql/ddl_export.sql
--
-- Not in this file: the rows of the lookup tables (sql/02_lookup_data.sql) and the list of clubs
-- (sql/06_wikidata_clubs.sql). To load data, build the database with scripts/reset_db.sh instead.

-- ============================================================================================================
-- Part 1: roles (copied from sql/15_roles.sql)
-- ============================================================================================================

EOF
  cat sql/15_roles.sql
  cat <<'EOF'

-- ============================================================================================================
-- Part 2: structure (pg_dump --schema-only)
-- ============================================================================================================

EOF
  docker compose exec -T db sh -c \
    'exec pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --schema-only --restrict-key=xedgeddlexport' \
    | tr -d '\r'
  cat <<'EOF'

-- ============================================================================================================
-- Part 3: rights on the database itself (the same as in sql/16_privileges.sql)
-- ============================================================================================================

DO $$
BEGIN
    EXECUTE format('REVOKE ALL ON DATABASE %I FROM PUBLIC', current_database());
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO xedge_importer, xedge_model, xedge_webapp', current_database());
    EXECUTE format('GRANT TEMPORARY ON DATABASE %I TO xedge_admin', current_database());
END;
$$;
EOF
} > "${out}.tmp"

mv "${out}.tmp" "${out}"
echo "Written: ${out} ($(wc -l < "${out}") lines)"
