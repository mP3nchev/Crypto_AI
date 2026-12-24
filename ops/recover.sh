#!/usr/bin/env bash
# M6-08, TECHNICAL_SPEC 9.3: all databases of one downloaded backup set on a NEW, empty server, without the old server and without Supabase.
#   recover.sh <downloaded set directory> <age identity> [--execute]
# Connection: PG* of a superuser of a new PostgreSQL 17. The register comes last: until then the API knows no period and writes nothing.
# Periods that were live stay closed for writing. The owner decides, after guard.sh ready, with the command that is printed at the end.
# After an interruption the same command goes on. A database that this script did not begin itself is never replaced.
set -Eeuo pipefail
cd "$(dirname "$0")/.."; . backup/lib.sh; . db/period_lib.sh
dir=${1:-}; identity=${2:-}; go=${3:-}; [[ -d "$dir" && -s "$identity" && ( -z "$go" || "$go" == --execute ) ]] || die 'usage: recover.sh <set> <identity> [--execute]' 2
dir=$(cd "$dir" && pwd -P); set_name=$(basename "$dir"); need psql pg_restore age sha256sum; [[ "$set_name" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || die SET_NAME
[[ -s "$dir/SHA256SUMS" ]] && (cd "$dir" && sha256sum --quiet -c SHA256SUMS) >/dev/null 2>&1 || die CHECKSUM
sha=$(archive_sha "$dir"); list=$(cd "$dir" && ls -1 -- *.dump.age | sed 's/\.dump\.age$//'); grep -qx "$app" <<<"$list" || die REGISTER_NOT_IN_SET
[[ -z "$(grep -vE '^crypto_[a-z][a-z0-9_]+$' <<<"$list" || true)" ]] || die NAME_IN_SET
[[ "$(sq -d postgres -c "select current_setting('server_version_num')::int/10000")" == 17 ]] || die SERVER_NOT_17
has() { sq -d postgres -c "select count(*) from pg_database where datname='$1'"; }
if [[ "$(has "$app")" == 1 && "$(db_comment "$app")" != *" recover.sh set=$sha" ]]; then die SERVER_HAS_A_REGISTER; fi
[[ -n "$go" ]] || { echo "WOULD restore $(xargs <<<"$list") from $set_name"; exit; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT; mkdir "$tmp/sets"; ln -s "$dir" "$tmp/sets/$set_name"
sq -d postgres -f db/roles.sql
mark() { sq -d postgres -c "comment on database \"$1\" is '$2 recover.sh set=$sha'"; }
for d in $(grep -vx "$app" <<<"$list" || true) "$app"; do
  if [[ "$(has "$d")" == 1 ]]; then case "$(db_comment "$d")" in
    "finished recover.sh set=$sha") echo "OK already $d"; continue ;;
    # An empty database that the start of the new server made (backup/init.sh roles) may be used; anything else is not ours.
    "unfinished recover.sh set=$sha") sq -d postgres -c "drop database \"$d\"" ;;
    -) if [[ "$(sq -d "$d" -c "select count(*) from pg_class where oid>=16384")$(sq -d "$d" -c "select count(*) from pg_namespace where oid>=16384 and nspname !~ '^pg_'")" == 00 ]]; then sq -d postgres -c "drop database \"$d\""; else die "DATABASE_EXISTS_$d"; fi ;;
    *) die "DATABASE_EXISTS_$d" ;; esac; fi
  sq -d postgres -c "create database \"$d\" owner crypto_owner"; mark "$d" unfinished
  REMOTE='' STATE_DIR="$tmp" PGDATABASE="$d" backup/restore.sh "$set_name" "$identity" "$d" > "$tmp/out" || die "RESTORE_$d"; grep -q 'match=yes' "$tmp/out" || die "RESTORE_$d"
  # Rights on the database itself are not part of a dump.
  sq -d postgres -c "revoke all on database \"$d\" from public" -c "grant connect on database \"$d\" to crypto_api,crypto_report,crypto_backup"
  if [[ "$d" != "$app" && "$(sq -d "$d" -c "select to_regprocedure('api.control(jsonb)') is not null")" == t ]]; then sq -d "$d" -c 'set role crypto_owner' -c 'revoke execute on function api.control(jsonb),api.skip_begin(timestamptz),api.skip_finish(jsonb) from crypto_api'; fi
  if [[ "$d" == "$app" ]]; then
    missing=$(sq -d "$app" -c "select database from crypto_app.periods where status<>'DISCARDED' order by 1" | while read -r x; do [[ "$(has "$x")" == 1 ]] || echo "$x"; done); [[ -z "$missing" ]] || die "PERIODS_WITHOUT_A_DATABASE $(xargs <<<"$missing")"
    while read -r x; do sq -d postgres -c "revoke connect on database \"$x\" from crypto_api" -c "alter database \"$x\" set default_transaction_read_only=on"; done < <(sq -d "$app" -c "select database from crypto_app.periods where status='ARCHIVED'"); fi
  mark "$d" finished; echo "OK restored $d"
done
sq -d "$app" -F ' ' <<<"select 'PERIOD',name,status,case status when 'WARMUP' then 'closed for writing; to go on: db/period.sh warmup '||name when 'ACTIVE' then 'closed for writing; to go on: db/period.sh activate '||name when 'DRAINING' then 'closed for writing; to go on: db/period.sh drain '||name else 'nothing to do' end from crypto_app.periods order by starts_at"
echo "OK recovered set=$set_name databases=$(wc -l <<<"$list")"
