#!/usr/bin/env bash
# M2-07: the first real slot of a clean database, with a controlled clock and the role of the API.
. "$(dirname "$0")/common.sh"
db=b8_test_1; new_db $db; q -d $db -v name=next1 -v warmup_from=2027-03-01T14:00Z -v starts_at=2027-03-01T16:00Z -v scan_end=2027-03-31T16:00Z -v drain_end=2027-04-04T16:00Z -f db/period.sql >/dev/null
q -d $db -f db/tests/fingerprint.sql > "$tmp/engine"; new_db b8_test_2; q -d b8_test_2 -f db/tests/fingerprint.sql | cmp - "$tmp/engine"; pass 'the engine is the baseline before the clock is replaced'
q -d $db -f db/tests/clock.sql; at() { q -d $db -c "select tclock.set('$1')"; }; s() { q -d $db -c "$1"; }
api() { psql -XqAt -v ON_ERROR_STOP=1 -U crypto_api -d $db -c "select api.control(\$x\${\"p\":$1}\$x\$)"; }
ms() { echo $(( $(date -u -d "$1" +%s) * 1000 )); }
T=$(ms 2027-03-01T16:00Z); start="{\"op\":\"start\",\"T\":$T,\"scan_cycle_id\":\"b4:USDM:2h:$T\",\"b7_schedule\":true,\"b7_owner\":\"exec-1\"}"
get() { s "select \$x\$$1\$x\$::jsonb->>'$2'"; }
eq 'initial balance 1000 USDT, no history' "$(s "select balance,initial_capital,(select count(*) from crypto_b5.paper_positions)+(select count(*) from crypto_b5.paper_monitor_runs)+(select count(*) from crypto_b4.scan_cycles) from crypto_b5.paper_config")" '1000|1000|0'
q -d postgres -c "create database b8_test_3 template $db"; q -d b8_test_3 -c "select tclock.set('2027-03-01T16:02:20Z')"
eq 'clean database without a Monitor' "$(psql -XqAt -U crypto_api -d b8_test_3 -c "select api.control(\$x\${\"p\":$start}\$x\$)->>'status'")" MONITOR_DELAYED
at 2027-03-01T14:30:00Z; eq 'dates at 14:30' "$(s "select (api.period()->>'scan_allowed')||' '||(api.period()->>'monitor_allowed')")" 'false true'
eq 'delayed' "$(s "select delayed from crypto_b7.paper_health_v where run_id='b4'")" t
at 2027-03-01T15:05:08Z; r=$(api '{"op":"paper_probe_b6"}'); at 2027-03-01T16:02:20Z; eq 'after a probe' "$(get "$(api "$start")" status)" MONITOR_DELAYED
at 2027-03-01T15:05:10Z; m="{\"op\":\"paper_get_monitor_targets\",\"b7_schedule\":true,\"slot_ms\":$(ms 2027-03-01T15:05Z)}"; r=$(api "$m"); job=$(get "$r" job); [[ -n "$job" ]]
at 2027-03-01T16:02:20Z; eq 'with an unfinished Monitor' "$(get "$(api "$start")" status)" MONITOR_DELAYED
at 2027-03-01T15:05:30Z; eq 'the preparatory Monitor' "$(get "$(api "{\"op\":\"paper_evaluate_positions\",\"job\":\"$job\"}")" status)" EMPTY
eq 'delayed is false' "$(s "select delayed from crypto_b7.paper_health_v where run_id='b4'")" f
for x in "2027-03-01T15:59:59Z" "2027-03-01T16:01:59Z"; do at $x; eq "at $x" "$(get "$(api "$start")" status)" OUTSIDE_SLOT; done
at 2027-03-01T16:02:00Z; r=$(api "$start"); eq 'the first slot is claimed' "$(s "select owner_id from crypto_b7.slot_leases")" exec-1
eq 'and the cycle is open' "$(s "select count(*)||' '||(count(*) filter(where finished_at is null)) from crypto_b4.scan_cycles")" '1 1'; eq 'the answer allows the work' "$(s "select coalesce(\$x\$$r\$x\$::jsonb->>'skip','no')")" no
eq 'another execution' "$(get "$(api "${start/exec-1/exec-2}")" status)" SKIPPED_LOCKED
eq 'period dates at the start' "$(s "select api.period()->>'scan_allowed'")" true
eq 'no manual record: one Monitor job, one probe, no position, balance 1000' "$(s "select (select count(*) from crypto_b5.paper_monitor_runs where not probe),(select count(*) from crypto_b5.paper_monitor_runs where probe),(select count(*) from crypto_b5.paper_positions),(select balance from crypto_b5.paper_config)")" '1|1|0|1000'
eq 'the slot plan shows it' "$(s "select status||' '||due from ops.slots where kind='scan' order by due limit 1")" 'RUNNING 2027-03-01 16:02:00+00'
at 2027-03-31T16:00:00Z; eq 'after the last scan' "$(s "select (api.period()->>'scan_allowed')||' '||(api.period()->>'monitor_allowed')")" 'false true'
at 2027-04-04T16:00:00Z; eq 'after the drain' "$(s "select (api.period()->>'scan_allowed')||' '||(api.period()->>'monitor_allowed')")" 'false false'
finish
