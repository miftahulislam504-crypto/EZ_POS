#!/usr/bin/env bash
# Applies supabase/migrations/*.sql in order to a Postgres database (your Supabase project).
# Every file runs once, in its own transaction, and is recorded in ezpos_meta.migrations, so running this
# again only applies files that are new. If a file fails, nothing from that file is kept and the script stops.
#
#   DATABASE_URL='postgresql://postgres.<ref>:<password>@<pooler-host>:5432/postgres' bash tool/migrate.sh
#
# Use the Session pooler connection string from Supabase (Project Settings, Database, Connection string).
# The first time it runs against a database where the Phase 1 files (0001 to 0005) were already pasted in by hand,
# those files are recorded as applied instead of being run a second time.
# SKIP_PREFIXES="0005_ 0013_" skips files (only for scratch databases that have no Supabase storage schema).
set -euo pipefail
cd "$(dirname "$0")/.."

: "${DATABASE_URL:?Set DATABASE_URL to the Postgres connection string}"
command -v psql >/dev/null || { echo "psql is not installed."; exit 1; }

q() { psql "$DATABASE_URL" -X -q -t -A -v ON_ERROR_STOP=1 -c "$1"; }

q "create schema if not exists ezpos_meta"
q "create table if not exists ezpos_meta.migrations (file text primary key, applied_at timestamptz not null default now())"

if [ "$(q "select count(*) from ezpos_meta.migrations")" = "0" ] && [ "$(q "select to_regclass('public.businesses') is not null")" = "t" ]; then
  echo "Existing EZ POS tables found. Recording the Phase 1 files that are already in place."
  q "insert into ezpos_meta.migrations(file) values ('0001_core.sql') on conflict do nothing"
  if [ "$(q "select to_regclass('public.sales') is not null")" = "t" ]; then
    q "insert into ezpos_meta.migrations(file) values ('0002_transactions.sql') on conflict do nothing"
  fi
  if [ "$(q "select exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'create_sale')")" = "t" ]; then
    q "insert into ezpos_meta.migrations(file) values ('0003_functions.sql'), ('0004_reports.sql') on conflict do nothing"
  fi
  if [ "$(q "select to_regclass('storage.objects') is not null")" = "t" ] && [ "$(q "select exists (select 1 from pg_policies where schemaname = 'storage' and policyname = 'ez_assets_read')")" = "t" ]; then
    q "insert into ezpos_meta.migrations(file) values ('0005_storage.sql') on conflict do nothing"
  fi
fi

applied=0
for f in supabase/migrations/*.sql; do
  name="$(basename "$f")"
  skip=0
  for p in ${SKIP_PREFIXES:-}; do case "$name" in "$p"*) skip=1 ;; esac; done
  [ "$skip" = 1 ] && { echo "skip   $name"; continue; }
  if [ "$(q "select exists (select 1 from ezpos_meta.migrations where file = '$name')")" = "t" ]; then
    echo "done   $name"
    continue
  fi
  echo "apply  $name"
  { echo "set client_min_messages = warning;"; cat "$f"; printf "\n;\ninsert into ezpos_meta.migrations(file) values ('%s');\n" "$name"; } \
    | psql "$DATABASE_URL" -X -q -v ON_ERROR_STOP=1 --single-transaction -f -
  applied=$((applied + 1))
done

q "notify pgrst, 'reload schema'"
echo "Finished. $applied new file(s) applied. The API schema cache was told to reload."
