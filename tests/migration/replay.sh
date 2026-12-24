#!/usr/bin/env bash
# Runs inside the container of tests/migration/run.sh. /w/set and /w/key are the portable archive and its key; /w/out gets the canonical texts.
#   replay.sh load | engine | scenarios | reports | states
. "$(dirname "$0")/../../db/tests/common.sh"
export PGOPTIONS="-c client_min_messages=warning"
H=mig_history; out=/w/out; mkdir -p "$out"; D=${DECISION:-'Equivalence run on a copy, no decision about the real period.'}
line() { awk '!/^#/ && NF==5' db/archived_periods.txt | head -1; }
read -r name warm from scan drain <<<"$(line)"
copy() { q -d postgres -c "drop database if exists $2" -c "create database $2 template $1 owner crypto_owner"; q -d "$2" -c "alter database $2 set timezone='UTC'" -c "alter database $2 set default_transaction_read_only=off"; }
# Rows of the history in a database with the objects of the old system, or of a new period.
fill() { { echo 'begin; set session_replication_role=replica;'; q -d "$1" -c "select 'truncate '||string_agg(c.oid::regclass::text,',')||';' from pg_class c join pg_namespace n on n.oid=relnamespace where relkind='r' and nspname ~ '^crypto_(b2|b4|b5|b7|skip)$'"; cat /w/data.sql; echo 'commit;'; } | grep -vE '^\\(un)?restrict ' | q -d "$1" -f - >/dev/null; }
case "$1" in
load) # T1 and the way of the real archive: checksums, manifest, objects, register
  db/period.sh init isolated >/dev/null; db/restore_period.sh /w/set /w/key "$name" "$from" "$scan" "$drain" "$warm" --decision "$D"
  copy "crypto_$name" $H; pg_dump -a --disable-triggers -n 'crypto_*' -T crypto_b2.access_guard -d $H > /w/data.sql 2>/dev/null
  build_source b8_test_1; live_fingerprint b8_test_1; new_db b8_test_2; for d in b8_test_1 b8_test_2; do q -d $d -c "alter database $d set timezone='UTC'"; done
  # Empty copies for the scenarios and for the empty period, before the history comes in.
  copy b8_test_1 b8_test_3; copy b8_test_2 b8_test_4; copy b8_test_3 b8_test_5; copy b8_test_4 b8_test_6
  fill b8_test_1; fill b8_test_2
  for d in $H b8_test_1 b8_test_2; do q -d $d -c "select n.nspname||'.'||relname||' '||(xpath('/row/n/text()',query_to_xml(format('select count(*) n from %s',c.oid::regclass),false,true,'')))[1] from pg_class c join pg_namespace n on n.oid=relnamespace where relkind='r' and nspname ~ '^crypto_(b2|b4|b5|b7|skip)$' and relname not in ('access_guard','reader','requests') order by 1" > "$tmp/$d"; done
  cmp "$tmp/$H" "$tmp/b8_test_1"; cmp "$tmp/$H" "$tmp/b8_test_2"; pass 'the history is in both databases'
  # What the Scanner read for each scan, from the function of the old and of the new database.
  for d in b8_test_1 b8_test_2; do q -d $d -c "select jsonb_build_object('body',crypto_b4.base_run(jsonb_build_object('op','done','T',t,'scan_cycle_id',scan_cycle_id)),'decisions',(select jsonb_agg(decision_snapshot order by input_snapshot->'row'->'rank_position') from crypto_b4.scan_results r where r.scan_cycle_id=c.scan_cycle_id))::text from crypto_b4.scan_cycles c where finished_at is not null and exists(select from crypto_b4.scan_results r where r.scan_cycle_id=c.scan_cycle_id) order by t" > "$out/cycles.$d"; done ;;
engine) # T3, T4, T5: history, old engine, new engine, the new one again, and the new one with another slippage
  q -d $H -f tests/migration/dump.sql > "$out/history"
  for x in 1:old 2:new 2:again 2:changed; do d=${x%:*}; to=${x#*:}; copy b8_test_$d mig_$to; [[ $to != changed ]] || q -d mig_changed -c 'alter table crypto_b5.paper_config disable trigger user' -c 'update crypto_b5.paper_config set slip=slip+0.00001' -c 'update crypto_skip.paper_config set slip=slip+0.00001'
    (q -d mig_$to -f tests/migration/engine.sql; q -d mig_$to -f tests/migration/dump.sql > "$out/$to") > "$tmp/$to" 2>&1 & done; wait
  for to in old new again changed; do [[ -s "$out/$to" ]] || { cat "$tmp/$to"; exit 1; }; done ;;
scenarios) # T3 and T4, controlled
  for x in 3:old 4:new; do d=${x%:*}; to=${x#*:}; (q -d b8_test_$d -f tests/migration/scenarios.sql >/dev/null; q -d b8_test_$d -f tests/migration/dump.sql | grep -v '^skip' > "$out/scenario.$to"
    q -d b8_test_$d -c "select jsonb_build_object('run',rid,'want',want,'pnl',pnl::text,'got',coalesce((select string_agg(coalesce(p.reason,p.status)||case when p.data_status<>'OK' then '+'||p.data_status else '' end,',' order by priority) from crypto_b5.paper_positions p where run_id=rid),''),'sum',(select sum(p.pnl)::text from crypto_b5.paper_positions p where run_id=rid),'n',(select count(*) from crypto_b5.paper_positions p where run_id=rid))::text from c.want order by rid collate \"C\"" > "$out/scenario.$to.want") > "$tmp/$to" 2>&1 & done; wait
  [[ -s "$out/scenario.old.want" && -s "$out/scenario.new.want" ]] || { cat "$tmp/old" "$tmp/new"; exit 1; } ;;
reports) # T6: the same rows, the same moment, the old RPC with a login and the new wrapper with its role
  at=$(q -d $H -c "select max(coalesce(finished_at,since_at))+interval '7 minutes' from (select finished_at,null::timestamptz since_at from crypto_b5.paper_monitor_runs union all select null,since_at from crypto_b5.paper_config) x")
  prepare() { q -d "$1" -f db/tests/clock.sql >/dev/null; q -d "$1" -c "select tclock.set('$at')" >/dev/null; }
  old_login() { q -d "$1" -c "delete from auth.users" -c "insert into auth.users values ('00000000-0000-0000-0000-000000000001',now())" -c "insert into crypto_b7.reader(user_id) values ('00000000-0000-0000-0000-000000000001')"; }
  copy b8_test_1 mig_r_old; prepare mig_r_old; old_login mig_r_old; copy "crypto_$name" mig_r_new 2>/dev/null; prepare mig_r_new
  # A period of the same dates in which nothing has happened yet. The old system had its slots from the start.
  q -d b8_test_6 -v name="$name" -v warmup_from="$warm" -v starts_at="$from" -v scan_end="$scan" -v drain_end="$drain" -f db/period.sql >/dev/null
  prepare b8_test_5; old_login b8_test_5; prepare b8_test_6; for d in b8_test_5 b8_test_6; do q -d $d -c "update crypto_b5.paper_config set since_at='$warm'"; done
  [[ $(wc -l < /w/reports.args) -ge 20 ]]
  ask() { # ask <database> <report function> <file> <skip function>: one line per question, errors as text
    { echo "create function pg_temp.ask(a jsonb) returns text language plpgsql as \$f\$begin return coalesce($2(a->>0,a->>1,a->>2,a->>3,(a->>4)::date,(a->>5)::date,a->>6,a->>7,(a->>8)::int,a->>9)::text,'NULL');exception when others then return 'ERROR '||sqlstate||' '||sqlerrm;end\$f\$;"; while read -r a; do echo "select pg_temp.ask('$a'::jsonb);"; done < /w/reports.args; echo "select $4()::text;"; } | PGOPTIONS='-c request.jwt.claim.sub=00000000-0000-0000-0000-000000000001' psql -XqAt -v ON_ERROR_STOP=1 -d "$1" -f - > "$3"; }
  ask mig_r_old public.crypto_b7_report "$out/report.old" public.crypto_skip_report; ask mig_r_new api.report "$out/report.new" api.skip_report
  ask b8_test_5 public.crypto_b7_report "$out/empty.old" public.crypto_skip_report; ask b8_test_6 api.report "$out/empty.new" api.skip_report
  # Six deliberate changes of money or time. Each has to be visible in the reports.
  i=0; while read -r change; do i=$((i+1)); copy mig_r_new mig_r_bad; q -d mig_r_bad -c 'set session_replication_role=replica' -c "$change" >/dev/null; ask mig_r_bad api.report "$out/bad.$i" api.skip_report; done <<'S'
update crypto_b5.paper_positions set pnl=pnl+0.00000001 where signal_id=(select min(signal_id) from crypto_b5.paper_positions where status='CLOSED')
update crypto_b5.paper_positions set funding_usd=funding_usd+0.00000001 where signal_id=(select min(signal_id) from crypto_b5.paper_positions where status='CLOSED')
update crypto_b5.paper_position_events set detail=jsonb_set(detail,'{fee}',to_jsonb((detail->>'fee')::numeric+0.00000001)) where event_key='OPENED' and signal_id=(select min(signal_id) from crypto_b5.paper_positions where status='CLOSED')
update crypto_b5.paper_equity set equity=equity-0.00000001 where as_of=(select max(as_of) from crypto_b5.paper_equity)
update crypto_b5.paper_positions set closed_ms=closed_ms-86400000 where signal_id=(select max(signal_id) from crypto_b5.paper_positions where status='CLOSED')
update crypto_skip.paper_positions set pnl=pnl+0.00000001 where signal_id=(select min(signal_id) from crypto_skip.paper_positions where status='CLOSED')
S
  # Archived: the same answers after the period has become read-only.
  db/period.sh archive "$name" >/dev/null; [[ "$(q -d "crypto_$name" -c 'show default_transaction_read_only')" == on ]]; ask() { PGUSER=crypto_report psql -XqAt -v ON_ERROR_STOP=1 -d "$1" -c "$2"; }
  for d in $H "crypto_$name"; do q -d "$d" -c "grant connect on database $d to crypto_report" 2>/dev/null || q -d postgres -c "grant connect on database $d to crypto_report"; ask $d "select (api.report('b4',null,null,null,null,null,'Europe/Sofia','symbol',0,null)-'health'-'jobs')::text||api.skip_report()::text" > "$out/state.$d"; done ;;
*) exit 2 ;; esac
finish
