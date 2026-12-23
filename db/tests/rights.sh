#!/usr/bin/env bash
# M2-03, first half: roles and rights, with real connections of each role. Migrations: db/tests/migrations.sh.
. "$(dirname "$0")/common.sh"
as() { local r=$1 d=$2; shift 2; psql -XqAt -v ON_ERROR_STOP=1 -U "$r" -d "$d" "$@"; }
new_db crypto_one
q -d crypto_one -v name=one1 -v warmup_from=2030-01-01T14:00Z -v starts_at=2030-01-01T16:00Z -v scan_end=2030-01-31T16:00Z -v drain_end=2030-02-04T16:00Z -f db/period.sql >/dev/null
q -d postgres -f db/roles.sql; pass 'roles.sql can be repeated'
eq 'no role is privileged' "$(q -d postgres -c "select count(*) from pg_roles where rolname in ('crypto_owner','crypto_api','crypto_report','crypto_backup') and (rolsuper or rolcreatedb or rolcreaterole or rolreplication or rolbypassrls)")" 0
eq 'no role is a member of another' "$(q -d postgres -c "select count(*) from pg_auth_members m join pg_roles r on r.oid=m.member where rolname in ('crypto_owner','crypto_api','crypto_report','crypto_backup')")" 0
q -d postgres -c 'grant crypto_owner to crypto_api' -f db/roles.sql
eq 'roles.sql takes back a membership that somebody added' "$(q -d postgres -c "select count(*) from pg_auth_members m join pg_roles r on r.oid=m.member where rolname='crypto_api'")" 0
eq 'the owner cannot log in' "$(q -d postgres -c "select rolcanlogin from pg_roles where rolname='crypto_owner'")" f

echo '== What each role can do'
mine="select coalesce(string_agg(nspname||'.'||proname,' ' order by proname collate \"C\"),'none') from pg_proc p join pg_namespace n on n.oid=pronamespace where nspname !~ '^(pg_|information_schema)' and has_schema_privilege(n.oid,'usage') and has_function_privilege(p.oid,'execute')"
eq 'crypto_api calls exactly these functions' "$(as crypto_api crypto_one -c "$mine")" 'api.control api.period api.receipts api.skip_begin api.skip_finish'
eq 'crypto_report calls exactly these functions' "$(as crypto_report crypto_one -c "$mine")" 'api.period api.report api.skip_report'
eq 'crypto_backup calls nothing' "$(as crypto_backup crypto_one -c "$mine" 2>/dev/null || echo none)" none
eq 'PUBLIC has no right on any object or on the database' "$(q -d crypto_one -c "with n as (select * from pg_namespace where nspname ~ '^(crypto_|api|ops|public)'), o as (
 select nspname::text nm,coalesce(nspacl,acldefault('n',nspowner)) a from n
 union all select proname,coalesce(proacl,acldefault('f',proowner)) from pg_proc p join n on n.oid=pronamespace
 union all select relname,coalesce(relacl,acldefault(case relkind when 'S' then 's' else 'r' end::\"char\",relowner)) from pg_class c join n on n.oid=relnamespace where relkind in ('r','v','S')
 union all select datname,coalesce(datacl,acldefault('d',datdba)) from pg_database where datname=current_database())
 select count(*) filter(where grantee=0)||' of '||(count(*)>100) from o cross join lateral aclexplode(a)")" '0 of true'
for r in crypto_api crypto_report; do
  eq "$r has no right on any table, view or sequence" "$(as $r crypto_one -c "select count(*) from pg_class c join pg_namespace n on n.oid=relnamespace where nspname ~ '^(crypto_|api|ops|public)' and case when relkind in ('r','v') then has_table_privilege(c.oid,'select,insert,update,delete,truncate,references,trigger') when relkind='S' then has_sequence_privilege(c.oid,'usage,select,update') end")" 0
  for s in 'select * from crypto_b5.paper_positions' 'update crypto_b5.paper_config set balance=9' 'select * from ops.period' 'select * from ops.slots' 'select crypto_b2.dispatch(null)' "select crypto_b5.paper_recompute_position('a','b',0,0)" 'delete from ops.migrations' \
    'create temp table x(i int)' 'create table public.x(i int)' 'create schema x' 'create table api.x(i int)' 'set role crypto_owner'; do expect 'permission denied' "$r: $s" as $r crypto_one -c "$s"; done
  eq "$r has a time limit" "$(as $r crypto_one -c 'show statement_timeout')" 55s
done
for f in 'api.control(null)' 'api.skip_begin(now())' 'api.skip_finish(null)' "api.receipts('x')"; do expect 'permission denied' "crypto_report: $f" as crypto_report crypto_one -c "select $f"; done
for f in 'api.report()' 'api.skip_report()'; do expect 'permission denied' "crypto_api: $f" as crypto_api crypto_one -c "select $f"; done
eq 'crypto_report reads the reports' "$(as crypto_report crypto_one -c "select api.report()->>'run',api.skip_report()->>'rows',api.period()->>'name'")" 'b4|[]|one1'
eq 'crypto_api calls the engine through the wrapper' "$(as crypto_api crypto_one -c "select api.control('{\"p\":{\"op\":\"paper_get_monitor_targets\",\"probe\":true}}') ? 'job'")" t
eq 'every function with the rights of the owner has an empty search_path' "$(q -d crypto_one -c "select count(*) filter(where not coalesce(proconfig,'{}') @> array['search_path=\"\"'])||' of '||count(*) from pg_proc p join pg_namespace n on n.oid=pronamespace where prosecdef and nspname !~ '^(pg_|information_schema)'")" '0 of 7'
q -d crypto_one -c 'set role crypto_owner; create function api.later() returns int language sql as $$select 1$$; create table ops.later(i int)'
expect 'permission denied' 'a function that is added later is closed' as crypto_api crypto_one -c 'select api.later()'
q -d postgres -c 'create database crypto_closed owner crypto_owner'; db/migrate.sh crypto_closed period >/dev/null; q -d crypto_closed -c 'revoke connect on database crypto_closed from crypto_api'
expect 'permission denied for database' 'without CONNECT the role does not enter another period' as crypto_api crypto_closed -c 'select 1'

echo '== Backup'
q -d postgres -c 'alter role crypto_backup login bypassrls; grant pg_read_all_data to crypto_backup' # what backup/init.sh does
pg_dump -U crypto_backup -d crypto_one | grep -c '^COPY ' > "$tmp/tables"; eq 'crypto_backup reads every table' "$(cat "$tmp/tables")" "$(q -d crypto_one -c "select count(*) from pg_class c join pg_namespace n on n.oid=relnamespace where relkind='r' and nspname ~ '^(crypto_|ops)'")"
for x in 'update crypto_b5.paper_config set balance=1' 'select api.control(null)' 'select crypto_b2.dispatch(null)'; do expect 'permission denied' "crypto_backup: $x" as crypto_backup crypto_one -c "$x"; done
finish
