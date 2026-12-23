#!/usr/bin/env bash
# M2-08, rehearsal with synthetic data. It proves the procedure. It does not prove the real archive, which stays BLOCKED.
. "$(dirname "$0")/common.sh"
# The source: the old system after four days, with its real object texts. The clock exists only in the copy that produced the data.
from=2026-12-17T14:00Z; to=2026-12-20T16:00Z
build_source b8_test_1; q -d b8_test_1 -c "alter database b8_test_1 set timezone='UTC'"; q -d b8_test_1 -f db/tests/clock.sql
q -d b8_test_1 -c "update crypto_b5.paper_config set since_at='$from'" -f db/tests/world.sql -f db/tests/rpc_old.sql -f db/tests/hour.sql
hours() { q -d "$1" -c "select format('select t.hour(%L);',h) from generate_series('$2'::timestamptz,'$3'::timestamptz,interval '1 hour') h" > "$tmp/h.$1"; q -d "$1" -f "$tmp/h.$1" >/dev/null; }
hours b8_test_1 $from $to
q -d b8_test_1 -c "select tclock.set('2026-12-20T17:05:08Z'),t.monitor()" >/dev/null
build_source b8_test_2; pg_dump -a --disable-triggers -n 'crypto_*' -T crypto_b7.reader -d b8_test_1 > "$tmp/data" 2>/dev/null
{ echo 'begin; set session_replication_role=replica;'; q -d b8_test_2 -c "select 'truncate '||string_agg(c.oid::regclass::text,',')||';' from pg_class c join pg_namespace n on n.oid=relnamespace where relkind='r' and nspname like 'crypto\_%'"; cat "$tmp/data"; echo 'commit;'; } | grep -vE '^\\(un)?restrict ' | q -d b8_test_2 -f - >/dev/null
q -d b8_test_2 -c "insert into crypto_b2.access_guard values ('not a real token',now())" -c "create schema supabase_migrations; create table supabase_migrations.schema_migrations(version text primary key); insert into supabase_migrations.schema_migrations values ('1'); create schema cron; create table cron.job(jobid int,command text); insert into cron.job values (1,'x'); create schema net; create table net._http_response(id int,content text); insert into net._http_response values (1,'x')"
live_fingerprint b8_test_2; pass 'the source has the objects of the running system'
count="select (select count(*) from crypto_b5.paper_positions)||' '||(select count(*) from crypto_b5.paper_position_events)||' '||(select count(*) from crypto_skip.paper_positions)||' '||(select balance from crypto_b5.paper_config)||' '||(select sum(pnl) from crypto_b5.paper_positions)"
src=$(q -d b8_test_2 -c "$count"); [[ "$(cut -d' ' -f1 <<<"$src")" -gt 40 && "$(cut -d' ' -f3 <<<"$src")" -gt 5 ]]; pass "source: positions, events, SKIPPED, balance, P&L = $src"

echo '== Archive'
age-keygen -o "$tmp/key" 2>/dev/null; age-keygen -y "$tmp/key" > "$tmp/key.pub"; mkdir "$tmp/arch"; chmod 0777 "$tmp/arch"
token=$(backup/host_check.sh "$tmp/arch" | sed 's/.*=//')
PGDATABASE=b8_test_2 ANY_MINUTE=1 AGE_RECIPIENTS="$tmp/key.pub" ARCHIVE_DIR_TOKEN="$token" backup/source_archive.sh crypto_ai "$tmp/arch" | grep -q '^OK crypto_ai'; set=$(ls -d "$tmp"/arch/crypto_ai-*); pass 'portable archive created'
# A second server without the roles of Supabase, like the target.
bin=/usr/lib/postgresql/17/bin; mkdir "$tmp/pg"
$bin/initdb -D "$tmp/pg" -A trust -U postgres --locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8 >/dev/null 2>&1
$bin/pg_ctl -D "$tmp/pg" -o '-p 5433 -c fsync=off -c timezone=UTC -k /tmp' -l /tmp/second.log -w start >/dev/null
old() { PGPORT=5432 "$@"; }; export PGPORT=5433

echo '== Restore'
dates=(2026-12-17T16:00Z 2027-01-16T16:00Z 2027-01-20T16:00Z 2026-12-17T14:00Z); R=(db/restore_period.sh "$set" "$tmp/key" tech3_test "${dates[@]}")
expect RUN_PERIOD_INIT_FIRST 'before the roles exist' "${R[@]}"
db/period.sh init >/dev/null
expect PERIOD_NOT_FINISHED 'open positions need a decision of the owner' "${R[@]}"
eq 'the unfinished copy is not registered' "$(q -d crypto_app -c 'select count(*) from crypto_app.periods')" 0
expect TRIGGER_STOP 'an interruption between data and triggers' env bash -c 'pg_restore(){ if [[ "$*" == *section=post-data* ]]; then echo TRIGGER_STOP >&2; return 1; fi; command pg_restore "$@"; }; export -f pg_restore; "$@"' _ "${R[@]}"
expect DATES_DIFFER 'wrong dates' db/restore_period.sh "$set" "$tmp/key" tech3_test 2026-12-18T16:00Z 2027-01-16T16:00Z 2027-01-20T16:00Z 2026-12-17T14:00Z --decision 'Rehearsal with open positions.'
"${R[@]}" --decision 'Rehearsal with open positions.' > "$tmp/out"; tail -1 "$tmp/out" | grep -qx 'OK restored tech3_test'; pass 'the same command finishes the restore after three failures'
grep -q 'match=yes' "$tmp/out"; pass 'every table, sequence, balance and report equals the manifest'
d=crypto_tech3_test; eq 'no position, event or amount was added' "$(q -d $d -c "$count")" "$src"
eq 'three triggers, all enabled' "$(q -d $d -c "select count(*)||' '||string_agg(distinct tgenabled::text,'') from pg_trigger t join pg_class c on c.oid=tgrelid join pg_namespace n on n.oid=relnamespace where not tgisinternal and nspname like 'crypto\_%'")" '3 O'
eq 'everything belongs to crypto_owner' "$(q -d $d -c "select count(*) from (select relowner o from pg_class c join pg_namespace n on n.oid=relnamespace where nspname ~ '^(crypto_|api|ops)' union all select proowner from pg_proc p join pg_namespace n on n.oid=pronamespace where nspname ~ '^(crypto_|api|ops)') x where o<>'crypto_owner'::regrole")" 0
eq 'nothing of Supabase is left' "$(q -d $d -c "select (select count(*) from pg_proc p join pg_namespace n on n.oid=pronamespace where nspname !~ '^(pg_|information_schema)' and prosrc ~ '\m(auth|net|cron|storage|vault|extensions)\.')+(select count(*) from pg_namespace where nspname in ('auth','net','cron','storage','vault','extensions','supabase_migrations'))+(select count(*) from pg_policies)+(select count(*) from pg_roles where rolname in ('anon','authenticated','service_role'))+(select count(*) from crypto_b2.access_guard)")" 0
eq 'migrations' "$(q -d $d -c "select string_agg(left(name,3)||' '||source,', ' order by name) from ops.migrations")" '001 restored, 002 applied, 003 applied'
eq 'slots of the period' "$(q -d $d -c "select count(*) filter(where kind='scan')||' '||count(*) filter(where kind='monitor') from ops.slots")" '240 720'
expect DATABASE_EXISTS 'a second restore over a finished one' "${R[@]}" --decision 'Rehearsal with open positions.'
eq 'the period is closed and its facts are recorded' "$(q -d crypto_app -c "select status||' '||origin||' '||((close_facts->>'live')::int>0) from crypto_app.periods")" 'CLOSED restored true'
expect 'permission denied' 'the API cannot write in it' psql -XqAt -v ON_ERROR_STOP=1 -U crypto_api -d $d -c 'select api.control(null)'
PGPORT=5432 q -d b8_test_2 -c "insert into auth.users values ('00000000-0000-0000-0000-000000000001',now()); insert into crypto_b7.reader(user_id) values ('00000000-0000-0000-0000-000000000001')"
eq 'the reports of the old RPC and of the new wrappers' "$(psql -XqAt -U crypto_report -d $d -c "select md5((api.report()-'health'-'jobs')::text)||' '||md5(api.skip_report()::text)")" "$(PGPORT=5432 PGOPTIONS='-c request.jwt.claim.sub=00000000-0000-0000-0000-000000000001' q -d b8_test_2 -c "select md5((public.crypto_b7_report()-'health'-'jobs')::text)||' '||md5(public.crypto_skip_report()::text)")"

echo '== The restored engine goes on exactly like the original'
q -d postgres -c "create database b8_test_9 template $d owner crypto_owner"; q -d b8_test_9 -c "alter database b8_test_9 set timezone='UTC'"
q -d b8_test_9 -f db/tests/clock.sql; q -d b8_test_9 -f db/tests/world.sql -f db/tests/rpc_new.sql -f db/tests/hour.sql -c "select setval('tclock.ids',$(PGPORT=5432 q -d b8_test_1 -c 'select last_value from tclock.ids'))" >/dev/null
PGPORT=5432 q -d b8_test_1 -c 'truncate t.log restart identity'
(PGPORT=5432 hours b8_test_1 2026-12-20T18:00Z 2026-12-21T18:00Z)& a=$!; hours b8_test_9 2026-12-20T18:00Z 2026-12-21T18:00Z; wait $a
PGPORT=5432 q -d b8_test_1 -c "select replace(r,'\"2100-01-01T00:00:00+00:00\"','null') from t.log order by n" > "$tmp/l1"; q -d b8_test_9 -c 'select r from t.log order by n' > "$tmp/l2"
[[ $(wc -l < "$tmp/l1") -gt 200 ]]; cmp "$tmp/l1" "$tmp/l2"; pass "$(wc -l < "$tmp/l1") answers of the next 25 hours are the same"
PGPORT=5432 q -d b8_test_1 -c 'select t.state()' > "$tmp/s1"; q -d b8_test_9 -c 'select t.state()' | diff "$tmp/s1" -; pass 'and so are all tables'
db/period.sh archive tech3_test | grep -qx ARCHIVED; pass 'the restored period can be archived'
$bin/pg_ctl -D "$tmp/pg" -m immediate stop >/dev/null
finish
