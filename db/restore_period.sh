#!/usr/bin/env bash
# M2-08: a period from the portable archive, in the order of TECHNICAL_SPEC 3.6. The archive has to be the downloaded off-site copy.
#   restore_period.sh <archive set> <age identity> <name> <starts_at> <scan_end> <drain_end> <warmup_from> [--decision "text"]
# Connection: PG* of a superuser. Needs period.sh init. The result is a CLOSED period; period.sh archive makes it read-only.
# After an interruption the same command starts again: only an unfinished copy that carries its own marker is replaced.
set -Eeuo pipefail
cd "$(dirname "$0")/.."; . backup/lib.sh
[[ $# -ge 7 && -d "$1" && -s "$2" && "$3" =~ ^[a-z][a-z0-9_]{2,40}$ ]] || die 'usage: restore_period.sh <set> <identity> <name> <starts_at> <scan_end> <drain_end> <warmup_from> [--decision "text"]' 2
set_dir=$1; identity=$2; name=$3; db="crypto_$name"; mark='unfinished copy of restore_period.sh'
root() { psql -XqAt -v ON_ERROR_STOP=1 -d postgres "$@"; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
[[ "$(root -c "select count(*) from pg_roles where rolname='crypto_owner'")" == 1 ]] || die 'RUN_PERIOD_INIT_FIRST'
case "$(root -c "select coalesce(shobj_description(oid,'pg_database'),'-') from pg_database where datname='$db'")" in
  '') ;; "$mark") root -c "drop database \"$db\"" ;; *) die DATABASE_EXISTS ;; esac
root -c "create database \"$db\" owner crypto_owner"; root -c "comment on database \"$db\" is '$mark'"
export PGDATABASE=$db
# Steps 1 to 4: schema, data, then keys and triggers; everything belongs to crypto_owner. The manifest is compared here.
# client_min_messages: ANALYZE as the owner warns about system tables that it skips.
PGOPTIONS='-c role=crypto_owner -c client_min_messages=error' backup/portable_restore.sh "$set_dir" "$identity"
manifest '^crypto_(b2|b4|b5|b7|skip)$' yes > "$tmp/before"
# Step 5: roles, slots and the API. 001_crypto.sql is recorded, not run.
db/migrate.sh "$db" period --restored
# Step 6: the objects are those of the running system, and adding the API changed no data.
db/tools/check_objects.sh "$db"
manifest '^crypto_(b2|b4|b5|b7|skip)$' yes > "$tmp/after"
[[ -s "$tmp/before" ]] && cmp -s "$tmp/before" "$tmp/after" || die DATA_CHANGED
shift 3; db/period.sh adopt "$name" "$@"
root -c "comment on database \"$db\" is null"
echo "OK restored $name"
