#!/bin/sh
# Runs supabase/tests/*.sql against a throwaway local Postgres 17 (no Docker, no Supabase CLI).
#   supabase/tests/local/run.sh <test.sql>[:<migration.sql>] ...
# A test given with ":<migration>" gets that migration inserted at its "-- >>> MIGRATION <<<" line
# (for migrations the schema.sql snapshot doesn't include yet); without it the test runs on the
# snapshot as is. Needs initdb/pg_ctl/psql (e.g. Homebrew postgresql@17) on PATH or in PGBIN.
# Creates a cluster in a temp dir, listens on a unix socket only, and stops/removes it at the end.
set -u
cd "$(dirname "$0")/../../.." || exit 2
HERE=supabase/tests/local
PGBIN=${PGBIN:-$(dirname "$(command -v psql || echo /opt/homebrew/bin/psql)")}
export LC_ALL=C LANG=C
DIR=$(mktemp -d "${TMPDIR:-/tmp}/xpz-pg.XXXXXX")
PORT=${PGPORT_LOCAL:-55439}
"$PGBIN/initdb" -D "$DIR/data" -U postgres --auth=trust -E UTF8 --locale=C >"$DIR/initdb.log" 2>&1 || { cat "$DIR/initdb.log"; exit 2; }
"$PGBIN/pg_ctl" -D "$DIR/data" -o "-p $PORT -k $DIR -c listen_addresses=''" -l "$DIR/pg.log" -w start >/dev/null || { cat "$DIR/pg.log"; exit 2; }
trap '"$PGBIN/pg_ctl" -D "$DIR/data" -m fast -w stop >/dev/null 2>&1; rm -rf "$DIR"' EXIT INT TERM
PSQL="$PGBIN/psql -h $DIR -p $PORT -U postgres -X -q -v ON_ERROR_STOP=1"

# Migrations whose tests insert them are not in the snapshot: don't replay their grants.
EXCLUDE=""
for arg in "$@"; do case "$arg" in *:*) EXCLUDE="$EXCLUDE ${arg#*:}";; esac; done
MIGS=""
for m in supabase/migrations/*.sql; do
  case " $EXCLUDE " in *" $m "*) ;; *) MIGS="$MIGS $m";; esac
done

$PSQL -d postgres -c "create database xpz" || exit 2
$PSQL -d xpz -f $HERE/bootstrap.sql 2>&1 | grep -v -e wal_level -e 'HINT:  Set "wal_level"'
# shellcheck disable=SC2086
python3 $HERE/load_schema.py supabase/schema.sql $MIGS --data > "$DIR/schema_run.sql" || exit 2
$PSQL -d xpz -f "$DIR/schema_run.sql" || { echo "schema.sql did not load"; exit 2; }

fail=0
for arg in "$@"; do
  t=${arg%%:*}
  case "$arg" in
    *:*) m=${arg#*:}; sed "/^-- >>> MIGRATION <<<\$/r $m" "$t" | $PSQL -d xpz >"$DIR/out.txt" 2>&1 ;;
    *) $PSQL -d xpz -f "$t" >"$DIR/out.txt" 2>&1 ;;
  esac
  rc=$?
  if [ $rc -eq 0 ] && grep -qi 'passed' "$DIR/out.txt"; then
    echo "PASS $arg: $(grep -oi '[a-z_ ]*passed[^|]*' "$DIR/out.txt" | tail -1)"
  else
    fail=1; echo "FAIL $arg"; grep -E 'ERROR|FAILED|WARNING' "$DIR/out.txt" | head -5
  fi
done
exit $fail
