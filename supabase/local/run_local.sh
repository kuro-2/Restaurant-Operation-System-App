#!/usr/bin/env bash
# Rebuild the whole PCD database on a plain local PostgreSQL 16 + PostGIS (no Supabase CLI, no Docker)
# and run every SQL test. Supabase-only pieces (auth, vault, pg_net, pg_cron, storage) come from shim.sql;
# pg_net/pg_cron are stand-ins that record calls and never touch the network.
#
#   PSQL=/path/to/psql PGPORT=5433 DB=pcd supabase/local/run_local.sh            # rebuild + all tests
#   ... run_local.sh --no-tests                                                  # rebuild only
#
# Env: PSQL (default: psql on PATH), PGHOST (localhost), PGPORT (5432), PGUSER (postgres), DB (pcd_local).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SB="$(cd "$HERE/.." && pwd)"
PSQL="${PSQL:-psql}"
export PGHOST="${PGHOST:-localhost}" PGPORT="${PGPORT:-5432}" PGUSER="${PGUSER:-postgres}"
DB="${DB:-pcd_local}"
RUN_TESTS=1; [[ "${1:-}" == "--no-tests" ]] && RUN_TESTS=0

q() { "$PSQL" -X -q -v ON_ERROR_STOP=1 "$@"; }

echo "== recreate database $DB on $PGHOST:$PGPORT"
q -d postgres -c "drop database if exists \"$DB\" with (force)" -c "create database \"$DB\""
q -d "$DB" -c "alter database \"$DB\" set search_path = \"\$user\", public, extensions"
q -d "$DB" -f "$HERE/shim.sql" >/dev/null

echo "== migrations"
for f in "$SB"/migrations/*.sql; do
  # pg_net is a real extension on Supabase; locally the shim provides net.* instead.
  sed '/^create extension if not exists pg_net;/d' "$f" | q -d "$DB" -f - >/dev/null 2>"$HERE/.last_err" \
    || { echo "FAILED: $(basename "$f")"; cat "$HERE/.last_err"; exit 1; }
  echo "   ok $(basename "$f")"
done

echo "== seed"
q -d "$DB" -f "$SB/seed.sql" >/dev/null

if [[ $RUN_TESTS == 1 ]]; then
  for t in "$SB"/tests/*.sql; do
    echo "== test $(basename "$t")"
    out="$(q -d "$DB" -f "$t" 2>&1)" || { echo "$out" | tail -30; echo "TEST FAILED: $(basename "$t")"; exit 1; }
    echo "$out" | grep -E "PASSED|CHECK|NOTICE" | tail -5
  done
fi
echo "== done"
