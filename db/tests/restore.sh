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

# The same archive as another set (other random bytes of age), and a set of a period that began a day later.
mkdir "$tmp/arch2"; chmod 0777 "$tmp/arch2"; token=$(backup/host_check.sh "$tmp/arch2" | sed 's/.*=//'); arch2() { PGPORT=5432 PGDATABASE=b8_test_2 ANY_MINUTE=1 AGE_RECIPIENTS="$tmp/key.pub" ARCHIVE_DIR_TOKEN="$token" backup/source_archive.sh crypto_ai "$tmp/arch2" | sed 's/.*set=//'; }
other="$tmp/arch2/$(arch2)"; sleep 1; PGPORT=5432 q -d b8_test_2 -c "update crypto_b7.schedule_origin set since_at=since_at+interval '1 day'"; foreign="$tmp/arch2/$(arch2)"; PGPORT=5432 q -d b8_test_2 -c "update crypto_b7.schedule_origin set since_at=since_at-interval '1 day'"

echo '== Restore'
D='Rehearsal with open positions.'; N=tech3_2026_12; d=crypto_$N
dates=(2026-12-17T16:00Z 2027-01-16T16:00Z 2027-01-20T16:00Z 2026-12-17T14:00Z); R=(db/restore_period.sh "$set" "$tmp/key" $N "${dates[@]}")
none() { eq "$1: nothing in the register" "$(q -d crypto_app -c 'select count(*) from crypto_app.periods')" 0; }
expect RUN_PERIOD_INIT_FIRST 'before the roles exist' "${R[@]}"
db/period.sh init isolated >/dev/null
echo '== F2-03: the dates come from the archive and from db/archived_periods.txt'
try() { expect "$1" "$2" db/restore_period.sh "$set" "$tmp/key" "$3" "$4" "$5" "$6" "$7" --decision "$D"; }
try DATES_DIFFER_FROM_ARCHIVED_PERIODS 'another start' $N 2026-12-18T16:00Z 2027-01-16T16:00Z 2027-01-20T16:00Z 2026-12-17T14:00Z
try DATES_DIFFER_FROM_ARCHIVED_PERIODS 'another end of the scans' $N 2026-12-17T16:00Z 2027-01-14T16:00Z 2027-01-20T16:00Z 2026-12-17T14:00Z
try DATES_DIFFER_FROM_ARCHIVED_PERIODS 'another end of the drain' $N 2026-12-17T16:00Z 2027-01-16T16:00Z 2027-01-21T16:00Z 2026-12-17T14:00Z
try DATES_DIFFER_FROM_ARCHIVED_PERIODS 'another warmup' $N 2026-12-17T16:00Z 2027-01-16T16:00Z 2027-01-20T16:00Z 2026-12-17T13:00Z
try PERIOD_NOT_IN_ARCHIVED_PERIODS 'another name' tech3_other "${dates[@]}"
eq 'no database was created' "$(q -d postgres -c "select count(*) from pg_database where datname like 'crypto\_tech3%'")" 0
expect 'DATES_DIFFER_FROM_ARCHIVE$' 'the set of another period' db/restore_period.sh "$foreign" "$tmp/key" $N "${dates[@]}" --decision "$D"; none 'foreign set'
expect UNFINISHED_COPY_OF_ANOTHER_ARCHIVE 'a copy of another archive is not replaced' "${R[@]}" --decision "$D"; q -d postgres -c "drop database $d"
# A wrong line in the file is found by the plan inside the archive.
mkdir "$tmp/repo"; cp -r backup db "$tmp/repo/"; sed -i 's/2027-01-16T16:00:00Z/2027-01-14T16:00:00Z/' "$tmp/repo/db/archived_periods.txt"
expect 'DATES_DIFFER_FROM_ARCHIVE$' 'the file and the archive disagree' "$tmp/repo/db/restore_period.sh" "$set" "$tmp/key" $N 2026-12-17T16:00Z 2027-01-14T16:00Z 2027-01-20T16:00Z 2026-12-17T14:00Z --decision "$D"; none 'wrong file'
eq 'and nothing in the database' "$(q -d $d -c 'select count(*) from ops.period')" 0

echo '== Interruptions before the register'
expect PERIOD_NOT_FINISHED 'open positions need a decision of the owner' "${R[@]}"; none 'no decision'
expect TRIGGER_STOP 'an interruption between data and triggers' env bash -c 'pg_restore(){ if [[ "$*" == *section=post-data* ]]; then echo TRIGGER_STOP >&2; return 1; fi; command pg_restore "$@"; }; export -f pg_restore; "$@"' _ "${R[@]}"
expect NOT_A_VERIFIED_RESTORE 'adopt of the half finished copy' db/period.sh adopt $N "${dates[@]}" --decision "$D"; none 'half a copy'

echo '== F2-01: interruptions after the register'
# kill -9 of both scripts directly after the commit of adopt.
hit() { env bash -c 'psql(){ command psql "$@" || return; if [[ "$*" == *" x="* ]]; then kill -9 $$ $PPID; fi; }; export -f psql; "$@"' _ "$@" > "$tmp/out" 2>&1 || true; }
hit "${R[@]}" --decision "$D"; grep -q 'match=yes' "$tmp/out"; pass 'every table, sequence, balance and report equals the manifest'
eq 'killed after the commit: registered, marker left' "$(q -d crypto_app -c "select status from crypto_app.periods") $(q -d postgres -c "select left(shobj_description(oid,'pg_database'),8) from pg_database where datname='$d'")" 'CLOSED verified'
id() { q -d postgres -c "select oid from pg_database where datname='$d'"; q -d crypto_app -c "select status,owner_decision,created_at,close_facts,archive_sha,(select count(*) from crypto_app.period_log) from crypto_app.periods"; q -d $d -c "$count" -c "select md5((api.report()-'health'-'jobs')::text)"; }
i0=$(id); same() { eq "$1: database, data, report, decision and log are the same" "$(id)" "$i0"; }
expect REGISTER_UNREACHABLE 'the register does not answer' env bash -c 'psql(){ if [[ "$*" == *" o="* ]]; then return 2; fi; command psql "$@"; }; export -f psql; "$@"' _ "${R[@]}"; same 'unreachable register'
expect TARGET_UNKNOWN 'the register does not exist' env APP_DATABASE=crypto_none "${R[@]}"; same 'no register'
expect REGISTERED_PERIOD_DIFFERS 'another archive' db/restore_period.sh "$other" "$tmp/key" $N "${dates[@]}"; same 'another archive'
expect REGISTERED_PERIOD_DIFFERS 'another decision' "${R[@]}" --decision 'Something else was decided.'; same 'another decision'
q -d $d -c 'grant execute on function api.control(jsonb) to crypto_api'
expect FENCE 'the rights cannot be taken away' env bash -c 'psql(){ if [[ "$*" == *"revoke execute"* ]]; then return 2; fi; command psql "$@"; }; export -f psql; "$@"' _ "${R[@]}"; same 'failed rights'
"${R[@]}" --decision "$D" | tail -1 | grep -qx "OK already restored $N"; pass 'the same command finishes the restore'; same 'finished'
eq 'the API may not write' "$(q -d $d -c "select has_function_privilege('crypto_api','api.control(jsonb)','execute')")" f
"${R[@]}" | tail -1 | grep -qx "OK already restored $N"; pass 'and once more, without repeating the decision'; same 'repeated'
q -d $d -c "update crypto_b5.paper_config set balance=balance+1"; expect REGISTERED_DATA_DIFFERS 'changed data are reported and not replaced' "${R[@]}"; q -d $d -c "update crypto_b5.paper_config set balance=balance-1"; same 'after the check'
q -d postgres -c "comment on database $d is 'x'"; expect REGISTERED_DATABASE_DIFFERS 'a database with another marker' "${R[@]}"; same 'marker'; q -d postgres -c "comment on database $d is 'finished restore_period.sh archive=$(sha256sum < "$set/SHA256SUMS" | cut -d' ' -f1)'"

echo '== The restored data'
eq 'no position, event or amount was added' "$(q -d $d -c "$count")" "$src"
eq 'three triggers, all enabled' "$(q -d $d -c "select count(*)||' '||string_agg(distinct tgenabled::text,'') from pg_trigger t join pg_class c on c.oid=tgrelid join pg_namespace n on n.oid=relnamespace where not tgisinternal and nspname like 'crypto\_%'")" '3 O'
eq 'everything belongs to crypto_owner' "$(q -d $d -c "select count(*) from (select relowner o from pg_class c join pg_namespace n on n.oid=relnamespace where nspname ~ '^(crypto_|api|ops)' union all select proowner from pg_proc p join pg_namespace n on n.oid=pronamespace where nspname ~ '^(crypto_|api|ops)') x where o<>'crypto_owner'::regrole")" 0
eq 'nothing of Supabase is left' "$(q -d $d -c "select (select count(*) from pg_proc p join pg_namespace n on n.oid=pronamespace where nspname !~ '^(pg_|information_schema)' and prosrc ~ '\m(auth|net|cron|storage|vault|extensions)\.')+(select count(*) from pg_namespace where nspname in ('auth','net','cron','storage','vault','extensions','supabase_migrations'))+(select count(*) from pg_policies)+(select count(*) from pg_roles where rolname in ('anon','authenticated','service_role'))+(select count(*) from crypto_b2.access_guard)")" 0
eq 'migrations' "$(q -d $d -c "select string_agg(left(name,3)||' '||source,', ' order by name) from ops.migrations")" '001 restored, 002 applied, 003 applied'
eq 'slots of the period' "$(q -d $d -c "select count(*) filter(where kind='scan')||' '||count(*) filter(where kind='monitor') from ops.slots")" '240 720'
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
db/period.sh archive $N | grep -qx ARCHIVED; pass 'the restored period can be archived'
i0=$(id); "${R[@]}" | tail -1 | grep -qx "OK already restored $N"; pass 'the same command on the archived period'; same 'archived'
eq 'it is still read-only' "$(q -d $d -c 'show default_transaction_read_only')" on
q -d crypto_app -c 'delete from crypto_app.period_log; delete from crypto_app.periods'; expect DATABASE_EXISTS 'a finished database without a row is not replaced' "${R[@]}" --decision "$D"
q -d postgres -c "drop database $d"
("${R[@]}" --decision "$D" > "$tmp/p1" 2>&1 || true)& x=$!; ("${R[@]}" --decision "$D" > "$tmp/p2" 2>&1 || true)& y=$!; (db/period.sh adopt $N "${dates[@]}" --decision "$D" > "$tmp/p3" 2>&1 || true)& z=$!; wait $x; wait $y; wait $z
eq 'F2-04: two restores and an adopt at the same moment' "$(tail -qn1 "$tmp/p1" "$tmp/p2" | sort | xargs) $(q -d crypto_app -c "select count(*)||' '||(select count(*) from crypto_app.period_log) from crypto_app.periods") $(q -d $d -c "$count")" "OK already restored $N OK restored $N 1 1 $src"
$bin/pg_ctl -D "$tmp/pg" -m immediate stop >/dev/null
finish
