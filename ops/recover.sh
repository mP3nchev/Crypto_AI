#!/usr/bin/env bash
# M6-08, TECHNICAL_SPEC 9.3: all databases of one downloaded backup set on a NEW, empty server, without the old server and without Supabase.
#   recover.sh <downloaded set directory> <age identity> [--execute]
# Connection: PG* of a superuser of a new PostgreSQL 17. The register comes last: until then the API knows no period and writes nothing.
# The register inside the set names the databases that have to be there, also the archived and the aborted ones. A set that misses one is refused
# before the server is touched. This needs no decision and no backup of the new server: recovery itself is never blocked by what it makes possible.
# Periods that were live stay closed for writing, also DRAINING. The owner decides, after a proven backup of this server, with "db/period.sh resume".
# After an interruption the same command goes on. A database that this script did not begin itself is never replaced.
set -Eeuo pipefail
cd "$(dirname "$0")/.."; . backup/lib.sh; . db/period_lib.sh
dir=${1:-}; identity=${2:-}; go=${3:-}; [[ -d "$dir" && -s "$identity" && ( -z "$go" || "$go" == --execute ) ]] || die 'usage: recover.sh <set> <identity> [--execute]' 2
dir=$(cd "$dir" && pwd -P); set_name=$(basename "$dir"); need psql pg_restore age sha256sum; [[ "$set_name" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || die SET_NAME
[[ -s "$dir/SHA256SUMS" ]] && (cd "$dir" && sha256sum --quiet -c SHA256SUMS) >/dev/null 2>&1 || die CHECKSUM
sha=$(archive_sha "$dir"); list=$(cd "$dir" && ls -1 -- *.dump.age | sed 's/\.dump\.age$//'); grep -qx "$app" <<<"$list" || die REGISTER_NOT_IN_SET
[[ -z "$(grep -vE '^crypto_[a-z][a-z0-9_]+$' <<<"$list" || true)" ]] || die NAME_IN_SET
[[ "$(sq -d postgres -c "select current_setting('server_version_num')::int/10000")" == 17 ]] || die SERVER_NOT_17
# The files are those that were signed: none added, none left out. Each database has its rows and its manifest.
[[ "$(cd "$dir" && ls -1 -- *.age | sort)" == "$(sed 's/^[0-9a-f]* [ *]//' "$dir/SHA256SUMS" | sort)" ]] || die FILES_DIFFER_FROM_CHECKSUMS
while read -r d; do [[ -s "$dir/$d.manifest.age" ]] || die "NO_MANIFEST_$d"; done <<<"$list"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
age -d -i "$identity" "$dir/$app.dump.age" > "$tmp/register" 2>/dev/null && pg_restore --data-only -n crypto_app -t periods -f "$tmp/periods" "$tmp/register" 2>/dev/null || die REGISTER_NOT_READABLE
# name, database, status and archive (sha256, for a restored period) of each period that has a database, from the COPY of the dump
known=$(awk -F '\t' '/^COPY crypto_app\.periods /{h=$0;sub(/^[^(]*\(/,"",h);sub(/\).*/,"",h);n=split(h,c,", ");for(i=1;i<=n;i++)x[c[i]]=i;on=1;next} on&&$0=="\\."{on=0;seen=1} on&&$x["status"]!="DISCARDED"&&$x["prepared_at"]!="\\N"{print $x["name"],$x["database"],$x["status"],("archive_sha" in x)?$x["archive_sha"]:"-"} END{if(!seen)exit 1}' "$tmp/periods") || die REGISTER_NOT_READABLE
archived=$(awk '$3=="ARCHIVED"&&$4~/^[0-9a-f]+$/{print $2":"$4}' <<<"$known" | LC_ALL=C sort | paste -sd,); known=$(cut -d' ' -f1-3 <<<"$known")
rm -f "$tmp/register" "$tmp/periods"; missing=$(while read -r _ d _; do [[ -z "$d" ]] || grep -qx "$d" <<<"$list" || echo "$d"; done <<<"$known"); [[ -z "$missing" ]] || die "SET_INCOMPLETE $(xargs <<<"$missing")"
has() { sq -d postgres -c "select count(*) from pg_database where datname='$1'"; }
if [[ "$(has "$app")" == 1 && "$(db_comment "$app")" != *" recover.sh set=$sha" ]]; then die SERVER_HAS_A_REGISTER; fi
[[ -n "$go" ]] || { echo "WOULD restore $(xargs <<<"$list") from $set_name, periods=$(grep -c . <<<"$known" || true)"; exit; }
mkdir "$tmp/sets"; ln -s "$dir" "$tmp/sets/$set_name"
sq -d postgres -f db/roles.sql
mark() { sq -d postgres -c "comment on database \"$1\" is '$2 recover.sh set=$sha'"; }
for d in $(grep -vx "$app" <<<"$list" || true) "$app"; do
  if [[ "$(has "$d")" == 1 ]]; then case "$(db_comment "$d")" in
    "finished recover.sh set=$sha"|"resumed recover.sh set=$sha") echo "OK already $d"; continue ;;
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
    [[ "$(sort <<<"$known")" == "$(sq -d "$app" -F ' ' -c "select name,database,status from crypto_app.periods where status<>'DISCARDED' and prepared_at is not null" | sort)" ]] || die REGISTER_DIFFERS_FROM_SET
    closed=$(sq -d "$app" -c "select database from crypto_app.periods where status='ARCHIVED'") || die REGISTER_NOT_READ
    while read -r x; do [[ -z "$x" ]] || sq -d postgres -c "revoke connect on database \"$x\" from crypto_api" -c "alter database \"$x\" set default_transaction_read_only=on"; done <<<"$closed"; fi
  mark "$d" finished; echo "OK restored $d"
done
# Every registered period once more, as it is on this server now: the dates of the register, and the rights that belong to its status.
dates="concat_ws(' ',name,extract(epoch from warmup_from)::bigint,extract(epoch from starts_at)::bigint,extract(epoch from scan_end)::bigint,extract(epoch from drain_end)::bigint)"
while read -r x d _; do [[ -n "$x" ]] || continue
  note=$(db_comment "$d"); [[ "$note" =~ ^(finished|resumed)\ recover.sh\ set=$sha$ ]] || die "NOT_RESTORED_$d"
  [[ "$(sq -d "$d" -c "select $dates from ops.period")" == "$(sq -d "$app" -c "select $dates from crypto_app.periods where name='$x'")" ]] || die "PERIOD_DIFFERS_FROM_REGISTER_$d"
  now=$(sq -d "$app" -c "select status from crypto_app.periods where name='$x'")
  rights="$(sq -d "$d" -c "select has_database_privilege('crypto_api',current_database(),'connect'),current_setting('default_transaction_read_only'),(select bool_or(has_function_privilege('crypto_api',f,'execute')) from unnest(array['api.control(jsonb)','api.skip_begin(timestamptz)','api.skip_finish(jsonb)']) f),has_database_privilege('crypto_report',current_database(),'connect')")"
  want='t|off|f|t'; [[ "$now" != ARCHIVED ]] || want='f|on|f|t'; [[ "$note" == resumed* || "$rights" == "$want" ]] || die "RIGHTS_DIFFER_$d"
  what='nothing to do'; [[ ! "$now" =~ ^(PLANNED|WARMUP|ACTIVE|DRAINING)$ ]] || what="closed for writing; to go on: db/period.sh resume $x --decision \"text\""; [[ "$note" != resumed* ]] || what='already resumed by the owner'
  echo "PERIOD $x $now $what"
done <<<"$known"
# F67R-05: what the register of the set asked for, and what really is on this server from it. The whole line belongs to recovery.json; ops/gate.mjs compares.
names() { grep . | LC_ALL=C sort | paste -sd,; }
restored=$(sq -d postgres -c "select datname from pg_database where shobj_description(oid,'pg_database') in ('finished recover.sh set=$sha','resumed recover.sh set=$sha')" | names) || die SERVER_NOT_READ
[[ "$restored" == "$(names <<<"$list")" ]] || die DATABASES_DIFFER_FROM_SET
echo "OK recovered set=$set_name databases=$(tr , '\n' <<<"$restored" | wc -l) archive=$sha required=$({ echo "$app"; cut -s -d' ' -f2 <<<"$known"; } | names) restored=$restored archived=${archived:-none}"
