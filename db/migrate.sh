#!/usr/bin/env bash
# M2-03: brings one database to the version in Git. Safe to repeat, to interrupt and to start twice at the same time.
#   migrate.sh <database> <period|app> [--restored|--check]
# Connection: PG* of a superuser or of crypto_owner. The database must belong to crypto_owner.
# Each file is one transaction together with its row in ops.migrations. A file that was applied may never change.
# --check: writes nothing and fails when a file still has to be applied.
# --restored: the portable archive already holds what 001_crypto.sql creates (TECHNICAL_SPEC 3.6), so that file is recorded and not run.
set -Eeuo pipefail
die() { echo "ERROR $1" >&2; exit 1; }
cd "$(dirname "$0")/.."; export PGDATABASE=${1:-} LC_ALL=C; kind=${2:-}; restored=false; check=false
[[ "$PGDATABASE" =~ ^[a-z][a-z0-9_]+$ && ( "$kind" == period || "$kind" == app ) ]] || die 'usage: migrate.sh <database> <period|app> [--restored]'
case "${3:-}" in '') ;; --check) check=true ;; --restored) [[ "$kind" == period ]] || die USAGE; restored=true ;; *) die USAGE ;; esac
if [[ $kind == period ]]; then dirs='db/baseline db/migrations'; else dirs=db/app; fi
dirs=${MIGRATION_DIRS:-$dirs}
files=$(for d in $dirs; do for f in "$d"/*.sql; do [[ ! -f "$f" ]] || echo "$(basename "$f") $f"; done; done | sort)
[[ -n "$files" ]] || die NO_MIGRATIONS
[[ -z "$(cut -c1-3 <<<"$files" | uniq -d)" && -z "$(grep -vE '^[0-9]{3}_[a-z0-9_]+\.sql [A-Za-z0-9_./-]+$' <<<"$files" || true)" ]] || die BAD_MIGRATION_NAME
want=''
while read -r name path; do
  # Transaction control or a client command inside a file would break "one file, one transaction".
  ! grep -qiE '^[[:space:]]*(\\|(begin|commit|rollback|end|start[[:space:]]+transaction|abort|savepoint)[[:space:]]*(transaction|work)?[[:space:]]*;)' <(awk '/\$[a-zA-Z_]*\$/{n=gsub(/\$[a-zA-Z_]*\$/,"");if(n%2)b=!b;next} !b' "$path") || die "TRANSACTION_CONTROL_IN_$name"
  want+="${want:+,}[\"$name\",\"$(sha256sum < "$path" | cut -d' ' -f1)\"]"
done <<<"$files"
session="reset all; set role crypto_owner; set lock_timeout='30s'; set client_min_messages=warning;"
{
  cat <<S
\\set ON_ERROR_STOP on
$session
do \$\$begin
 if current_setting('server_version_num')::int/10000<>17 then raise exception 'SERVER_NOT_17';end if;
 if (select pg_get_userbyid(datdba) from pg_database where datname=current_database())<>'crypto_owner' then raise exception 'DATABASE_NOT_OWNED_BY_CRYPTO_OWNER';end if;
 -- The order of text decides ties in the engine, so every database has the same collation.
 if (select concat(pg_encoding_to_char(encoding),datlocprovider,datlocale) from pg_database where datname=current_database()) is distinct from 'UTF8ien-US' then raise exception 'DATABASE_LOCALE';end if;
 if $check and to_regclass('ops.migrations') is null then raise exception 'NOT_MIGRATED';end if;
end\$\$;
select pg_advisory_lock(72151,1) \\g /dev/null
begin;
select to_regclass('ops.migrations') is null as fresh \\gset
\\if :fresh
$(sed 's/^\(.*\) as target from found;$/\1 as target from found \\gset/' backup/target_empty.sql)
select set_config('m.target',:'target',true) \\g /dev/null
do \$\$begin
 if $restored then
  if (select array_agg(nspname::text order by nspname) from pg_namespace where oid>=16384 and nspname !~ '^pg_') is distinct from array['crypto_b2','crypto_b4','crypto_b5','crypto_b7','crypto_skip'] then raise exception 'NOT_A_RESTORED_ARCHIVE';end if;
  if exists(select from pg_class c join pg_namespace n on n.oid=relnamespace where nspname like 'crypto\_%' and relowner<>'crypto_owner'::regrole) then raise exception 'RESTORED_WITH_ANOTHER_OWNER';end if;
 elsif current_setting('m.target')<>'empty' then raise exception 'TARGET_NOT_EMPTY: %',current_setting('m.target');end if;
end\$\$;
create schema ops;
create table ops.migrations(name text primary key,sha256 text not null,source text not null check(source in ('applied','restored')),git_sha text,applied_by text not null default session_user,applied_at timestamptz not null default clock_timestamp());
revoke all on schema ops from public; revoke all on ops.migrations from public;
insert into ops.migrations(name,sha256,source) select j->>0,j->>1,'restored' from jsonb_array_elements('[$want]'::jsonb) with ordinality x(j,i) where $restored and i=1;
\\endif
commit;
do \$\$declare n text; w jsonb:='[$want]'; begin
 select m.name into n from ops.migrations m join jsonb_array_elements(w) j on j->>0=m.name where m.sha256<>j->>1 order by 1 limit 1;
 if found then raise exception 'MIGRATION_CHANGED %',n;end if;
 select name into n from ops.migrations where not exists(select from jsonb_array_elements(w) j where j->>0=name) order by 1 limit 1;
 if found then raise exception 'MIGRATION_UNKNOWN %',n;end if;
 select j->>0 into n from jsonb_array_elements(w) j where not exists(select from ops.migrations where name=j->>0) and j->>0<(select max(name) from ops.migrations) order by 1 limit 1;
 if found then raise exception 'MIGRATION_OUT_OF_ORDER %',n;end if;
 select j->>0 into n from jsonb_array_elements(w) j where $check and not exists(select from ops.migrations where name=j->>0) order by 1 limit 1;
 if found then raise exception 'MIGRATION_MISSING %',n;end if;
end\$\$;
select count(*) as before from ops.migrations \\gset
S
  while read -r name path; do cat <<S
begin;
select not exists(select from ops.migrations where name='$name') as todo, pg_current_xact_id()::text as x0 \\gset
\\if :todo
\\i $path
reset role; set role crypto_owner;
select set_config('m.x0',:'x0',true) \\g /dev/null
do \$\$begin if pg_catalog.pg_current_xact_id()::text<>pg_catalog.current_setting('m.x0') then raise exception 'TRANSACTION_WAS_SPLIT';end if;end\$\$;
insert into ops.migrations(name,sha256,source,git_sha) select j->>0,j->>1,'applied',nullif('${GIT_SHA:-}','') from pg_catalog.jsonb_array_elements('[$want]'::pg_catalog.jsonb) j where j->>0='$name';
\\endif
commit;
$session
S
  done <<<"$files"
  echo "select 'OK applied='||(count(*)-:before)||' total='||count(*) from ops.migrations;"
} | psql -XqAt -v ON_ERROR_STOP=1 -f -
