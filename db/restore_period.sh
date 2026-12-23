#!/usr/bin/env bash
# M2-08: a period from the portable archive, in the order of TECHNICAL_SPEC 3.6. The archive has to be the downloaded off-site copy.
#   restore_period.sh <archive set> <age identity> <name> <starts_at> <scan_end> <drain_end> <warmup_from> [--decision "text"]
# Connection: PG* of a superuser. Needs period.sh init. The result is a CLOSED period; period.sh archive makes it read-only.
# After an interruption the same command goes on. A copy is replaced only when it carries the marker of this script and the same archive and
# is not in the register. A registered database is never dropped: it is compared with the archive again and the missing last steps are done.
set -Eeuo pipefail
cd "$(dirname "$0")/.."; . backup/lib.sh; . db/period_lib.sh
[[ ( $# == 7 || ( $# == 9 && "$8" == --decision && ${#9} -ge 10 ) ) && -d "$1" && -s "$2" && -s "$1/SHA256SUMS" && "$3" =~ ^[a-z][a-z0-9_]{2,40}$ ]] \
  || die 'usage: restore_period.sh <set> <identity> <name> <starts_at> <scan_end> <drain_end> <warmup_from> [--decision "text of 10 or more"]' 2
set_dir=$1; identity=$2; name=$3; db="crypto_$name"; decision=${9:-}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
[[ "$(sq -d postgres -c "select count(*) from pg_roles where rolname='crypto_owner'")" == 1 ]] || die RUN_PERIOD_INIT_FIRST
lock_period "$name"; preflight restore "$name"; archived_dates "$name" "$4" "$5" "$6" "$7"
sha=$(archive_sha "$set_dir")
# An unreachable register is not an empty one: without its answer nothing may be replaced.
row=$(sq -d "$app" -v name="$name" -v o="$decision" <<<"select status||' '||origin||' '||coalesce(archive_sha,'-')||' '||(:'o'='' or owner_decision is not distinct from nullif(:'o','')) from crypto_app.periods where name=:'name'") || die REGISTER_UNREACHABLE
comment=$(db_comment "$db") || die TARGET_CONNECT
data='^crypto_(b2|b4|b5|b7|skip)$'

if [[ -n "$row" ]]; then
  [[ "$row" == "CLOSED restored $sha true" || "$row" == "ARCHIVED restored $sha true" ]] || die REGISTERED_PERIOD_DIFFERS
  [[ "$comment" == "verified restore_period.sh archive=$sha" || "$comment" == "finished restore_period.sh archive=$sha" ]] || die REGISTERED_DATABASE_DIFFERS
  export PGDATABASE=$db
  # The archive is read again: data, objects, migrations and dates have to be those of a finished restore.
  (cd "$set_dir" && sha256sum --quiet -c SHA256SUMS) >/dev/null 2>&1 || die CHECKSUM
  age -d -i "$identity" "$set_dir/manifest.txt.age" 2>/dev/null | grep -vE '^table crypto_(b7\.reader|b2\.access_guard) ' > "$tmp/want" || die DECRYPT
  manifest "$data" yes | grep -vE '^table crypto_(b7\.reader|b2\.access_guard) ' > "$tmp/have"
  [[ -s "$tmp/want" ]] && cmp -s "$tmp/want" "$tmp/have" || die REGISTERED_DATA_DIFFERS
  db/migrate.sh "$db" period --check >/dev/null || die MIGRATIONS
  db/tools/check_objects.sh "$db"
  dates="select concat_ws('|',name,origin,extract(epoch from warmup_from)::bigint,extract(epoch from starts_at)::bigint,extract(epoch from scan_end)::bigint,extract(epoch from drain_end)::bigint) from"
  [[ "$(sq -d "$db" -c "$dates ops.period")" == "$(sq -d "$app" -c "$dates crypto_app.periods where name='$name'")" ]] || die PERIOD_DIFFERS_FROM_REGISTER
  lock_held "$name"
  sq -d "$db" -c 'set default_transaction_read_only=off' -c 'revoke execute on function api.control(jsonb),api.skip_begin(timestamptz),api.skip_finish(jsonb) from crypto_api' || die FENCE
  set_comment "$db" finished "$sha"
  echo "OK already restored $name"; exit 0
fi

case "$comment" in
  '') ;;
  "unfinished restore_period.sh archive=$sha"|"verified restore_period.sh archive=$sha") lock_held "$name"; sq -d postgres -c "drop database \"$db\"" ;;
  'unfinished restore_period.sh archive='*|'verified restore_period.sh archive='*) die UNFINISHED_COPY_OF_ANOTHER_ARCHIVE ;;
  *) die DATABASE_EXISTS ;; esac
sq -d postgres -c "create database \"$db\" owner crypto_owner"; set_comment "$db" unfinished "$sha"
export PGDATABASE=$db
# Steps 1 to 4: schema, data, then keys and triggers; everything belongs to crypto_owner. The manifest is compared here.
# client_min_messages: ANALYZE as the owner warns about system tables that it skips.
PGOPTIONS='-c role=crypto_owner -c client_min_messages=error' backup/portable_restore.sh "$set_dir" "$identity"
manifest "$data" yes > "$tmp/before"
# Step 5: roles, slots and the API. 001_crypto.sql is recorded, not run.
db/migrate.sh "$db" period --restored
# Step 6: the objects are those of the running system, and adding the API changed no data.
db/tools/check_objects.sh "$db"
manifest "$data" yes > "$tmp/after"
[[ -s "$tmp/before" ]] && cmp -s "$tmp/before" "$tmp/after" || die DATA_CHANGED
[[ "$(archive_sha "$set_dir")" == "$sha" ]] || die ARCHIVE_CHANGED
set_comment "$db" verified "$sha"
shift 3; db/period.sh adopt "$name" "$@"
set_comment "$db" finished "$sha"
echo "OK restored $name"
