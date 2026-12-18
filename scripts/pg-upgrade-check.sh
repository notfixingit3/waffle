#!/usr/bin/env bash
set -euo pipefail

# Read-only verification queries for the PostgreSQL 16 -> 19 upgrade (see DEPLOY.md).
# Run against the OLD container before the upgrade and the NEW one after; diff the output.
# Usage:
#   ./scripts/pg-upgrade-check.sh > before.txt
#   DB_CONTAINER=pgscratch ./scripts/pg-upgrade-check.sh > after.txt && diff before.txt after.txt
# Only SELECTs are executed; nothing is modified.

DB_CONTAINER="${DB_CONTAINER:-postgres}"
DB_USER="${DB_USER:-syrup}"
DB_NAME="${DB_NAME:-syrup}"

if ! command -v docker &>/dev/null; then
    echo "ERROR: docker command not found." >&2
    exit 1
fi
if ! docker ps --format '{{.Names}}' | grep -qx "${DB_CONTAINER}"; then
    echo "ERROR: container '${DB_CONTAINER}' is not running." >&2
    exit 1
fi

psql_q() {
    docker exec -i "${DB_CONTAINER}" psql -U "${DB_USER}" -d "${DB_NAME}" -X -v ON_ERROR_STOP=1 -At "$@"
}

echo "== server version"
psql_q -c "SHOW server_version;"
echo "== database encoding / collation / ctype"
psql_q -c "SELECT datname, pg_encoding_to_char(encoding), datcollate, datctype FROM pg_database WHERE datname = current_database();"
echo "== index count (public schema; expected 31 on current schema)"
psql_q -c "SELECT count(*) FROM pg_indexes WHERE schemaname = 'public';"
echo "== schema_migrations (version | dirty)"
psql_q -c "SELECT version, dirty FROM schema_migrations;"
echo "== exact row counts per table"
for t in $(psql_q -c "SELECT tablename FROM pg_tables WHERE schemaname = 'public' ORDER BY tablename;"); do
    printf '%s|' "$t"
    psql_q -c "SELECT count(*) FROM public.\"$t\";"
done
