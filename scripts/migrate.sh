#!/usr/bin/env bash
# Applies new SQL files from schema/migrations to the database in SUPABASE_DB_URL, oldest first.
# Each file runs once, inside one transaction together with its bookkeeping row, so a failing file
# changes nothing and stops the deploy. Applied files are recorded in ops.schema_migrations
# (a schema the Supabase API doesn't expose). A file edited after it was applied stops the deploy.
set -euo pipefail
: "${SUPABASE_DB_URL:?SUPABASE_DB_URL is not set}"
export PGOPTIONS="-c client_min_messages=warning"
DIR="${1:-schema/migrations}"

run_sql() { psql "$SUPABASE_DB_URL" -X -q -v ON_ERROR_STOP=1 "$@"; }

run_sql -c "create schema if not exists ops;
            revoke all on schema ops from public;
            create table if not exists ops.schema_migrations (
              filename   text primary key,
              checksum   text not null,
              applied_at timestamptz not null default now());"

shopt -s nullglob
files=("$DIR"/*.sql)
if [ ${#files[@]} -eq 0 ]; then echo "No migration files in $DIR"; exit 0; fi

applied_count=0
while IFS= read -r f; do
  name=$(basename "$f")
  if ! [[ "$name" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9]{4}_[a-z0-9_-]+\.sql$ ]]; then
    echo "::error::Bad migration file name: $name (expected YYYY-MM-DD-HHMM_short-name.sql)"; exit 1
  fi
  sum=$(sha256sum "$f" | cut -d' ' -f1)
  done_sum=$(run_sql -At -c "select checksum from ops.schema_migrations where filename = '$name'")
  if [ -n "$done_sum" ]; then
    if [ "$done_sum" != "$sum" ]; then
      echo "::error::$name was changed after it was applied. Add a new migration file instead."; exit 1
    fi
    continue
  fi
  echo "Applying $name"
  run_sql -1 -f "$f" -c "insert into ops.schema_migrations (filename, checksum) values ('$name', '$sum')"
  applied_count=$((applied_count + 1))
done < <(printf '%s\n' "${files[@]}" | sort)

echo "Migrations applied: $applied_count"
