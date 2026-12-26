#!/bin/bash
# Local test backend: a throwaway Supabase on this machine with made-up accounts. See README.md.
#   backend.sh start                start it. Creates it from the working tree the first time; later adds
#                                   the working tree's migrations it doesn't have yet, keeping the data
#   backend.sh reset [ref...]       wipe and rebuild. No ref: the working tree. With refs: the schema of
#                                   the first, plus the migrations the others add (git refs, not checked out)
#   backend.sh check                sign in as the test accounts and exercise the API
#   backend.sh status | stop
set -euo pipefail
export LC_ALL=C DO_NOT_TRACK=1 PGOPTIONS='-c client_min_messages=warning'
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
HOME_DIR=${XPENZES_LOCAL_DIR:-$HOME/.xpenzes-local}
export API=http://127.0.0.1:54321
DB=postgresql://postgres:postgres@127.0.0.1:54322/postgres
MARKER=$HOME_DIR/.loaded          # names of the migrations the database has
PASSWORD=local-test-pass

die() { echo "backend.sh: $*" >&2; exit 1; }
command -v supabase >/dev/null || die "the Supabase CLI is missing (brew install supabase/tap/supabase)"
PSQL=$(command -v psql || ls /opt/homebrew/opt/postgresql@*/bin/psql 2>/dev/null | tail -1) || true
[ -n "$PSQL" ] || die "psql is missing (brew install postgresql@17)"

cli() { supabase --workdir "$HOME_DIR" "$@"; }
sql() { "$PSQL" "$DB" -X -q -v ON_ERROR_STOP=1 "$@"; }
key() { cli status --env --output-format text 2>/dev/null | sed -n "s/^$1='\(.*\)'\$/\1/p"; }

start() {
  mkdir -p "$HOME_DIR/supabase"
  cp "$HERE/config.toml" "$HOME_DIR/supabase/config.toml"
  cli start --runtime native >"$HOME_DIR/start.log" 2>&1 || { cat "$HOME_DIR/start.log" >&2; die "did not start"; }
}

add_user() { # id email
  curl -sS --fail-with-body --retry 10 --retry-all-errors --retry-delay 1 -o /dev/null \
    "$API/auth/v1/admin/users" -H "apikey: $SECRET" -H 'Content-Type: application/json' \
    -d "{\"id\":\"$1\",\"email\":\"$2\",\"password\":\"$PASSWORD\",\"email_confirm\":true}"
}

apply() { # migration.sql
  echo "  + $(basename "$1")"
  # Same address replacement as in load().
  sed 's#https://[a-z]*\.supabase\.co#http://127.0.0.1:9#g' "$1" | sql -1 -f - >/dev/null &&
    basename "$1" >>"$MARKER"
}

catch_up() {
  for m in "$REPO"/supabase/migrations/*.sql; do
    grep -qxF "$(basename "$m")" "$MARKER" || apply "$m" || die "$(basename "$m") did not apply; run: backend.sh reset"
  done
  sql -c "notify pgrst, 'reload schema'"
}

load() { # [ref...]
  WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
  if [ $# -eq 0 ]; then
    mkdir "$WORK/base"; cp -R "$REPO/supabase" "$WORK/base/"
  else
    for ref in "$@"; do git -C "$REPO" rev-parse -q --verify "$ref^{commit}" >/dev/null || die "unknown git ref $ref"; done
    mkdir "$WORK/base"; git -C "$REPO" archive "$1" supabase | tar -x -C "$WORK/base"; shift
  fi
  # Migrations the other refs add, in version order.
  mkdir "$WORK/extra"
  for ref in "$@"; do
    for m in $(git -C "$REPO" ls-tree --name-only "$ref" supabase/migrations/); do
      [ -e "$WORK/base/$m" ] || git -C "$REPO" show "$ref:$m" >"$WORK/extra/$(basename "$m")"
    done
  done

  sql -f "$HERE/prelude.sql"
  # The snapshot names production's push endpoint. Nothing calls it without the vault secret, which
  # doesn't exist here, but don't leave the address in either.
  python3 "$REPO/supabase/tests/local/load_schema.py" --data "$WORK/base/supabase/schema.sql" \
    "$WORK"/base/supabase/migrations/*.sql | sed 's#https://[a-z]*\.supabase\.co#http://127.0.0.1:9#g' >"$WORK/schema.sql"
  sql -f "$WORK/schema.sql" >/dev/null
  : >"$MARKER.new"
  for m in "$WORK"/base/supabase/migrations/*.sql; do basename "$m" >>"$MARKER.new"; done
  for m in "$WORK"/extra/*.sql; do
    [ -e "$m" ] || continue
    MARKER=$MARKER.new apply "$m"
  done

  SECRET=$(key SECRET_KEY)
  add_user aaaaaaaa-0000-4000-8000-000000000001 alex@local.test
  add_user bbbbbbbb-0000-4000-8000-000000000002 blair@local.test
  add_user cccccccc-0000-4000-8000-000000000003 casey@local.test
  sql -f "$HERE/seed.sql"
  sql -c "notify pgrst, 'reload schema'"
  mv "$MARKER.new" "$MARKER"
}

summary() {
  echo "Local backend is running at $API (Android emulator: http://10.0.2.2:54321)"
  echo "Accounts: alex@local.test, blair@local.test, casey@local.test. Password: $PASSWORD"
}

case "${1:-}" in
  start)
    start
    if [ -s "$MARKER" ]; then catch_up
    elif [ -e "$MARKER" ]; then die "this database is from an older version of the script; run: backend.sh reset"
    else load; fi
    summary ;;
  reset)
    shift
    for ref in "$@"; do git -C "$REPO" rev-parse -q --verify "$ref^{commit}" >/dev/null || die "unknown git ref $ref"; done
    rm -f "$MARKER"
    if [ -d "$HOME_DIR/supabase" ]; then cli stack destroy --yes >/dev/null 2>&1 || true; fi
    start
    load "$@"
    summary ;;
  check)
    PUBLISHABLE_KEY=$(key PUBLISHABLE_KEY) PASSWORD=$PASSWORD python3 "$HERE/check.py" ;;
  status) cli status ;;
  stop) cli stop ;;
  *) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
