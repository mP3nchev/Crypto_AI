#!/usr/bin/env bash
# M2-05: api.skip_begin and api.skip_finish as the API will use them: real connections of crypto_api, repeats, faults, interruptions.
. "$(dirname "$0")/common.sh"
new_db b8_test_1; q -d b8_test_1 -v name=tech3 -v warmup_from=2026-12-17T14:00Z -v starts_at=2026-12-17T16:00Z -v scan_end=2027-01-16T16:00Z -v drain_end=2027-01-20T16:00Z -f db/period.sql >/dev/null
q -d b8_test_1 -c "alter database b8_test_1 set timezone='UTC'"; q -d b8_test_1 -f db/tests/clock.sql
q -d b8_test_1 -c "update crypto_b5.paper_config set since_at='2026-12-17T14:00Z'" -f db/tests/world.sql -f db/tests/rpc_new.sql -f db/tests/hour.sql
d=b8_test_1; s() { q -d "$d" -c "$1"; }
api() { psql -XqAt -v ON_ERROR_STOP=1 -U crypto_api -d "$d" -c "$1"; }
at() { s "select tclock.set('$1')" >/dev/null; }
# A main portfolio with SKIPPED signals and three days of history, then a stop just before 2026-12-18 23:10.
s "select format('select t.hour(%L);',h) from generate_series('2026-12-17T14:00Z'::timestamptz,'2026-12-18T22:00Z',interval '1 hour') h" > "$tmp/h"; q -d $d -f "$tmp/h" >/dev/null
s "select tclock.set('2026-12-18T23:05:08Z'),t.monitor()" >/dev/null
state() { s 'select t.state()'; }
main() { s 'select t.state()' | grep -v '^crypto_skip\.'; }
H=2026-12-18T23:10:00Z; at 2026-12-18T23:10:05Z; main0=$(main)
[[ "$(s "select count(*)>0 from crypto_skip.paper_positions where status='OPEN'")" == t ]]; pass 'a SKIPPED position is open'

echo '== skip_begin'
for x in "2026-12-18T23:00:00Z" "2026-12-18T22:10:00Z" "2026-12-19T00:10:00Z" "2026-12-18T23:10:02Z"; do eq "slot $x" "$(api "select api.skip_begin('$x')")" '{"status": "OUTSIDE_SLOT"}'; done
eq 'slot null' "$(api 'select api.skip_begin(null)')" '{"status": "OUTSIDE_SLOT"}'
at 2026-12-18T23:26:00Z; eq 'more than 15 minutes late' "$(api "select api.skip_begin('$H')")" '{"status": "OUTSIDE_SLOT"}'; at 2026-12-18T23:10:05Z
q -d postgres -c 'create database b8_test_2 template b8_test_1' # used later, before any job of this hour
(psql -Xq -d $d -c 'begin; select pg_advisory_xact_lock(810,1); select pg_sleep(2); commit' >/dev/null &) ; sleep 0.7
before=$(state); eq 'another job holds the lock' "$(api "select api.skip_begin('$H')")" '{"status": "LOCKED"}'; eq 'LOCKED writes nothing' "$(state)" "$before"; sleep 1.6
g=$(api "select api.skip_begin('$H')"); job=$(s "select '$g'::jsonb->>'job'")
eq 'the plan is returned' "$(s "select '$g'::jsonb->>'status'")" PLANNED
eq 'the job has its slot' "$(s "select scheduled_for='$H' and run_id='SKIPPED' and status='RUNNING' from crypto_skip.paper_monitor_runs where id='$job'")" t
eq 'targets are stored in the order in which they were returned' "$(s "select targets='$g'::jsonb->'targets' and jsonb_array_length(targets)>=3 from crypto_skip.paper_monitor_runs where id='$job'")" t
eq 'a second begin within five minutes' "$(api "select api.skip_begin('$H')")" "{\"job\": \"$job\", \"status\": \"IN_PROGRESS\"}"

echo '== skip_finish: input that is refused writes nothing'
good=$(s "select t.pages('$g'::jsonb->'targets','good')"); body() { s "select jsonb_build_object('job','$job','pages',$1)"; }
finish_with() { printf "select api.skip_finish(\$x\$%s\$x\$)" "$1" > "$tmp/q"; psql -XqAt -v ON_ERROR_STOP=1 -U crypto_api -d "$d" -f "$tmp/q"; }
P="(select '$(sed "s/'/''/g" <<<"$good")'::jsonb)"
before=$(state)
expect BAD_REQUEST 'no pages' finish_with "{\"job\":\"$job\"}"
expect BAD_REQUEST 'no job' finish_with '{"pages":[]}'
expect UNKNOWN_JOB 'unknown job' finish_with '{"job":"11111111-1111-4111-8111-111111111111","pages":[]}'
expect INVALID_PAGE 'seq that was not planned' finish_with "$(body "$P||'[{\"seq\":99,\"status\":200,\"body\":\"[]\"}]'")"
for x in -1 1.5 '"0"' null; do expect INVALID_PAGE "seq $x" finish_with "$(body "$P||'[{\"seq\":$x,\"status\":200,\"body\":\"[]\"}]'")"; done
expect INVALID_PAGE 'page without seq' finish_with "$(body "$P||'[{}]'")"
eq 'nothing was written' "$(state)" "$before"

echo '== Interruption before the commit'
printf "begin; select api.skip_finish(\$x\$%s\$x\$); select pg_sleep(30); commit;" "$(body "$P")" > "$tmp/slow"
psql -Xq -U crypto_api -d $d -f "$tmp/slow" >/dev/null 2>&1 & a=$!
for _ in $(seq 100); do [[ "$(q -d postgres -c "select count(*) from pg_stat_activity where usename='crypto_api' and wait_event='PgSleep'")" == 1 ]] && break; sleep 0.1; done
eq 'a second finish during the first one' "$(finish_with "$(body "$P")")" '{"status": "LOCKED"}'
eq 'the connection was cut' "$(q -d postgres -c "select count(pg_terminate_backend(pid)) from pg_stat_activity where usename='crypto_api' and wait_event='PgSleep'")" 1; wait $a || true
eq 'no page, candle or result is left' "$(state)" "$before"

echo '== Success, lost answer, repeats'
q -d postgres -c 'create database b8_test_3 template b8_test_1' -c 'create database b8_test_4 template b8_test_1' -c 'create database b8_test_6 template b8_test_1'
r=$(finish_with "$(body "$P")"); eq 'finished' "$(s "select '$r'::jsonb->>'status' in ('OK','EMPTY') and '$r'::jsonb->>'errors'='0'")" t
after=$(state); [[ "$after" != "$before" ]]; pass 'the result was written'
eq 'the same call after a lost answer' "$(finish_with "$(body "$P")")" "$r"
eq 'other pages after the end get the recorded result' "$(finish_with "$(body "'[]'::jsonb")")" "$r"
eq 'pages that were never planned, after the end' "$(finish_with "{\"job\":\"$job\",\"pages\":[{\"seq\":77}]}")" "$r"
eq 'no repeat wrote anything: cash, events, equity, candles' "$(state)" "$after"
eq 'begin for a finished slot' "$(s "select (api.skip_begin('$H')-'job_status')::text")" "{\"job\": \"$job\", \"status\": \"DUPLICATE_SLOT\"}"
eq 'DUPLICATE_SLOT writes nothing' "$(state)" "$after"
eq 'the main portfolio did not change' "$(main)" "$main0"

d=b8_test_6; printf "select api.skip_finish(\$x\$%s\$x\$)" "$(body "$P")" > "$tmp/many"
for i in $(seq 8); do psql -XqAt -U crypto_api -d $d -f "$tmp/many" > "$tmp/many.$i" 2>&1 & done; wait
eq 'eight finishes at once: one result, the rest LOCKED or the same result' "$(cat "$tmp"/many.? | sort -u | grep -vc LOCKED) $(cat "$tmp"/many.? | grep -v LOCKED | sort -u)" "1 $r"
eq 'the same rows as after one finish' "$(state)" "$after"; d=b8_test_1

echo '== The order and the duplicates of the pages do not matter'
d=b8_test_3; eq 'pages in reverse order, one of them twice' "$(finish_with "$(body "(select jsonb_agg(v order by o desc) from jsonb_array_elements($P||jsonb_build_array($P->0)) with ordinality z(v,o))")")" "$r"
eq 'the same rows as before' "$(state)" "$after"

echo '== Two different answers for one page'
d=b8_test_4; x=$(finish_with "$(body "$P||jsonb_build_array(jsonb_set($P->1,'{body}','\"[]\"'))")")
eq 'the page is invalid and the job is partial' "$(s "select '$x'::jsonb->>'status'||' '||('$x'::jsonb->>'errors')")" 'PARTIAL 1'
eq 'the reason is on that page only' "$(s "select string_agg(seq||' '||problem,',') from crypto_skip.receipts where job='$job' and problem is not null")" '1 INVALID_BATCH'
eq 'the main portfolio did not change' "$(main)" "$main0"
at 2026-12-19T00:10:05Z; eq 'the next hour asks again from the same minute' "$(s "with a as (select t2 from jsonb_array_elements('$g'::jsonb->'targets') t2), b as (select t2 from jsonb_array_elements(api.skip_begin('2026-12-19T00:10Z')->'targets') t2) select (select min((t2->>'lo')::bigint) from a)=(select min((t2->>'lo')::bigint) from b)")" t

echo '== Abandoned job'
d=b8_test_2; at 2026-12-18T23:10:05Z; g2=$(api "select api.skip_begin('$H')"); j2=$(s "select '$g2'::jsonb->>'job'")
at 2026-12-18T23:15:06Z; eq 'after five minutes the slot is closed and not planned again' "$(api "select (api.skip_begin('$H'))->>'status'")" DUPLICATE_SLOT
eq 'the job is FAILED' "$(s "select status||errors from crypto_skip.paper_monitor_runs where id='$j2'")" FAILED1
before=$(state); eq 'its late pages are ignored' "$(finish_with "{\"job\":\"$j2\",\"pages\":$(s "select t.pages('$g2'::jsonb->'targets','good')")}")" "{\"job\": \"$j2\", \"status\": \"FAILED\"}"; eq 'nothing was written' "$(state)" "$before"
at 2026-12-19T00:10:05Z; eq 'the next hour starts from the same minute' "$(s "select (select min((v->>'lo')::bigint) from jsonb_array_elements('$g2'::jsonb->'targets') v)=(select min((v->>'lo')::bigint) from jsonb_array_elements(api.skip_begin('2026-12-19T00:10Z')->'targets') v)")" t

echo '== Nothing to do, and a foreign symbol'
new_db b8_test_5; d=b8_test_5; q -d $d -f db/tests/clock.sql; at 2026-12-19T00:10:05Z
g=$(api "select api.skip_begin('2026-12-19T00:10Z')"); eq 'no targets' "$(s "select '$g'::jsonb->>'targets'")" '[]'
eq 'finish without pages' "$(finish_with "{\"job\":\"$(s "select '$g'::jsonb->>'job'")\",\"pages\":[]}" >/dev/null; s "select status||errors from crypto_skip.paper_monitor_runs")" OK0 # the old finish of an empty hour gives the same
d=b8_test_1; at 2026-12-19T01:10:05Z; s "update crypto_skip.paper_positions set symbol='XRPUSDT' where status in ('OPEN','QUEUED','PENDING','AMBIGUOUS')"; before=$(state)
if [[ "$(s "select count(*) from crypto_skip.paper_positions where symbol='XRPUSDT'")" -gt 0 ]]; then expect SCOPE 'a symbol outside the three' api "select api.skip_begin('2026-12-19T01:10Z')"; eq 'the plan was rolled back' "$(state)" "$before"; else echo 'FAIL: no position for the SCOPE test'; exit 1; fi
finish
