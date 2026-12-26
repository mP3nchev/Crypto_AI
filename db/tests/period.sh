#!/usr/bin/env bash
# M2-06 and M2-07: life of a period and the first scan of a clean database.
. "$(dirname "$0")/common.sh"
P=db/period.sh; status() { q -d crypto_app -c "select status from crypto_app.periods where name='$1'"; }
$P init isolated >/dev/null; eq 'init can be repeated' "$($P init)" 'OK applied=0 total=4'
# Dates relative to now, because the register uses the clock of the database.
g=$(( $(date +%s) / 7200 * 7200 )); t() { date -u -d "@$((g + $1 * 3600))" +%FT%TZ; }

echo '== create'
eq 'the TECH3 dates give 240 scans and 720 monitor slots' "$(new_db crypto_dates; q -d crypto_dates -v name=tech3 -v warmup_from=2026-12-17T14:00Z -v starts_at=2026-12-17T16:00Z -v scan_end=2027-01-16T16:00Z -v drain_end=2027-01-20T16:00Z -f db/period.sql | tail -1)" 'OK slots scan=240 monitor=720'
eq 'they are the slots of the running system, one by one' "$(q -d crypto_dates -c "with a as (select kind,due from ops.slots), b as (select kind,due from crypto_b7.tech3_slots) select (select count(*) from b)||' '||(select count(*) from ((table a except table b) union all (table b except table a)) x)")" '960 0'
eq 'period.sql again changes nothing' "$(q -d crypto_dates -v name=tech3 -v warmup_from=2026-12-17T14:00Z -v starts_at=2026-12-17T16:00Z -v scan_end=2027-01-16T16:00Z -v drain_end=2027-01-20T16:00Z -f db/period.sql | tail -1)" 'OK slots scan=240 monitor=720'
expect OTHER_PERIOD_IN_DATABASE 'other dates in the same database' q -d crypto_dates -v name=tech3 -v warmup_from=2026-12-17T14:00Z -v starts_at=2026-12-17T16:00Z -v scan_end=2027-01-18T16:00Z -v drain_end=2027-01-22T16:00Z -f db/period.sql
$P create first "$(t 4)" "$(t 724)" "$(t 820)" "$(t 0)" | grep -qx 'OK created first'; pass 'first period, 30 days'
eq 'the same command again' "$($P create first "$(t 4)" "$(t 724)" "$(t 820)" "$(t 0)" | tail -1)" 'OK created first'
$P create second "$(t 964)" "$(t 1300)" "$(t 1396)" "$(t 960)" | grep -qx 'OK created second'; pass 'second period with other dates, without any change of the engine'
eq 'slots of the second period: 14 days' "$(q -d crypto_second -c "select count(*) filter(where kind='scan')||' '||count(*) filter(where kind='monitor') from ops.slots")" '112 336'
eq 'both databases have the same engine' "$(for x in first second; do q -d crypto_$x -f db/tests/fingerprint.sql | md5sum; done | sort -u | wc -l)" 1
expect PERIOD_EXISTS_WITH_OTHER_DATES 'the same name with other dates' $P create first "$(t 6)" "$(t 724)" "$(t 820)"
expect periods_tstzrange_excl 'overlap with the drain of another period' $P create third "$(t 816)" "$(t 840)" "$(t 916)"
expect START_IN_THE_PAST 'start in the past' $P create third "$(t -48)" "$(t -24)" "$(t 52)"
expect violates 'start outside the 2 hour grid' $P create third "$(t 1401)" "$(t 1500)" "$(t 1600)"
expect violates 'less than one hour of warmup' $P create third "$(t 1500)" "$(t 1524)" "$(t 1600)" "$(t 1500)"
expect violates 'drain shorter than 74 hours' $P create third "$(t 1500)" "$(t 1524)" "$(t 1590)"
q -d postgres -c 'create database crypto_taken'; expect DATABASE_EXISTS 'a database with that name exists' $P create taken "$(t 3000)" "$(t 3024)" "$(t 3100)"
eq 'refused periods leave no row' "$(q -d crypto_app -c "select string_agg(name,' ' order by name) from crypto_app.periods")" 'first second'
eq 'nor a database' "$(q -d postgres -c "select count(*) from pg_database where datname='crypto_third'")" 0

echo '== Interrupted create'
expect 'CREATE_DATABASE' 'the database cannot be created' env PGOPTIONS='-c default_transaction_read_only=off' bash -c 'psql(){ if [[ "$*" == *"create database"* ]]; then return 1; fi; command psql "$@"; }; export -f psql; '"$P"' create fourth '"$(t 2000)"' '"$(t 2024)"' '"$(t 2100)"
eq 'the row waits as PLANNED and not prepared' "$(q -d crypto_app -c "select status||(prepared_at is null) from crypto_app.periods where name='fourth'")" PLANNEDtrue
expect OUTSIDE_WARMUP 'it cannot be used' q -d crypto_app -c "select crypto_app.move('fourth','PLANNED','WARMUP')"
$P create fourth "$(t 2000)" "$(t 2024)" "$(t 2100)" | grep -qx 'OK created fourth'; pass 'the same command finishes the work'
eq 'discard frees the dates and keeps the database' "$($P discard fourth) $(q -d postgres -c "select count(*) from pg_database where datname='crypto_fourth'")" 'DISCARDED 1'

echo '== A database with trading data is not new'
q -d postgres -c 'create database crypto_dirty owner crypto_owner'; db/migrate.sh crypto_dirty period >/dev/null
q -d crypto_dirty -c "insert into crypto_b5.paper_candles(symbol,kind,open_time,o,h,l,c,v,quote_volume,source) values('BTCUSDT','trade',60000,1,1,1,1,1,1,'x')"
expect PERIOD_NOT_EMPTY 'one candle is enough' q -d crypto_dirty -v name=dirty -v warmup_from="$(t 0)" -v starts_at="$(t 2)" -v scan_end="$(t 26)" -v drain_end="$(t 100)" -f db/period.sql
eq 'no period was written' "$(q -d crypto_dirty -c 'select count(*) from ops.period')" 0

q -d crypto_dirty -c "delete from ops.migrations where name='003_api.sql'"; expect 'MIGRATION_MISSING 003_api.sql' 'check finds a missing migration' db/migrate.sh crypto_dirty period --check
eq 'and does not apply it' "$(q -d crypto_dirty -c 'select count(*) from ops.migrations')" 2

echo '== warmup and activate'
eq 'api.period during the warmup' "$(q -d crypto_first -c "select (api.period()->>'scan_allowed')||' '||(api.period()->>'monitor_allowed')")" 'false true'
expect OUTSIDE_WARMUP 'warmup of a period that is far away' $P warmup second
eq 'warmup' "$($P warmup first)" WARMUP; eq 'warmup again' "$($P warmup first)" ALREADY_WARMUP
eq 'the API sees the period, the Scanner is not approved' "$(psql -XqAt -U crypto_api -d crypto_app -c "select crypto_app.live()")" '{"name": "first", "status": "WARMUP", "database": "crypto_first", "scanner_approved": false}'
expect MONITOR_NOT_PROVEN 'activate before any Monitor' $P activate first; eq 'the status is as before' "$(status first)" WARMUP
f() { q -d crypto_first -c "$1"; }
f "select crypto_b2.dispatch('{\"op\":\"paper_get_monitor_targets\",\"probe\":true}')" >/dev/null; expect MONITOR_NOT_PROVEN 'a probe is not enough' $P activate first
job=$(f "select api.control('{\"p\":{\"op\":\"paper_get_monitor_targets\"}}')->>'job'"); expect MONITOR_NOT_PROVEN 'an unfinished Monitor is not enough' $P activate first
eq 'the Monitor finished' "$(f "select api.control(jsonb_build_object('p',jsonb_build_object('op','paper_evaluate_positions','job','$job')))->>'status'")" EMPTY
expect 'one_live_period' 'a second live period' q -d crypto_app -c "update crypto_app.periods set status='ACTIVE' where name='second'"
expect BAD_TRANSITION 'skipping a state' q -d crypto_app -c "select crypto_app.move('second','PLANNED','ACTIVE')"
# A failure between the checks and the change of the status.
expect ERROR 'the register is unreachable at the last step' env bash -c 'psql(){ if [[ "$*" == *"t=ACTIVE"* ]]; then echo ERROR >&2; return 2; fi; command psql "$@"; }; export -f psql; '"$P"' activate first'
eq 'the status is as before' "$(status first)" WARMUP
($P activate first > "$tmp/a1" 2>&1)& x=$!; ($P activate first > "$tmp/a2" 2>&1)& y=$!; wait $x; wait $y
eq 'two activations at the same time' "$(sort "$tmp/a1" "$tmp/a2" | tr '\n' ' ')" 'ACTIVE ALREADY_ACTIVE '
eq 'one change in the log' "$(q -d crypto_app -c "select count(*) from crypto_app.period_log where to_status='ACTIVE'")" 1
eq 'the Scanner is approved' "$(psql -XqAt -U crypto_api -d crypto_app -c "select crypto_app.live()->>'scanner_approved'")" true

echo '== drain and close'
expect STATUS_IS_ACTIVE 'close before the drain' $P close first
expect SCANS_NOT_FINISHED 'drain before the last scan' $P drain first
# The last scan is in the past: only the clock of this test differs, no trading record.
q -d crypto_app -c "create schema tclock; create function tclock.now() returns timestamptz language sql stable as \$\$select pg_catalog.clock_timestamp()+interval '727 hours'\$\$; grant usage on schema tclock to public; grant execute on function tclock.now() to public" -c "do \$\$begin execute replace(pg_get_functiondef('crypto_app.move'::regproc),'clock_timestamp()','tclock.now()');end\$\$"
eq 'drain' "$($P drain first)" DRAINING
f "create function pg_temp.sig(sym text,st text) returns void language sql as \$\$insert into crypto_b5.paper_positions(signal_id,run_id,scan_cycle_id,symbol,status,source,side,available_at) values('c:'||sym,'b4','c',sym,st,'{}',1,now())\$\$; select pg_temp.sig('BTCUSDT','OPEN')" >/dev/null
money() { f "select md5(string_agg(to_jsonb(p)::text,'' order by signal_id)),(select balance from crypto_b5.paper_config) from crypto_b5.paper_positions p"; }
m0=$(money); expect PERIOD_NOT_FINISHED 'an open position' $P close first; eq 'the status is as before' "$(status first)" DRAINING
eq 'the API can go on writing' "$(psql -XqAt -U crypto_api -d crypto_first -c "select has_function_privilege('api.control(jsonb)','execute')")" t
f "update crypto_b5.paper_positions set status='SKIPPED'" >/dev/null; expect PERIOD_NOT_FINISHED 'a SKIPPED signal that was not simulated' $P close first
f "insert into crypto_skip.paper_positions select * from crypto_b5.paper_positions; update crypto_skip.paper_positions set run_id='skip:'||signal_id,status='AMBIGUOUS'" >/dev/null; expect PERIOD_NOT_FINISHED 'an unresolved SKIPPED simulation' $P close first
f "update crypto_skip.paper_positions set status='CLOSED',data_status='DATA_GAP'" >/dev/null; expect PERIOD_NOT_FINISHED 'a data gap' $P close first
f "update crypto_skip.paper_positions set data_status='OK'; update crypto_b5.paper_config set paused='CONFLICT:x'" >/dev/null; expect PERIOD_NOT_FINISHED 'a paused portfolio' $P close first
f "update crypto_b5.paper_config set paused=null; select crypto_b2.dispatch('{\"op\":\"paper_get_monitor_targets\"}')" >/dev/null; expect PERIOD_NOT_FINISHED 'an unfinished job' $P close first
expect DECISION_TOO_SHORT 'a decision without a reason' $P close first --decision ok
can() { psql -XqAt -U crypto_api -d crypto_first -c "select has_function_privilege('api.control(jsonb)','execute')"; }
expect ERROR 'close stops at the register' env bash -c 'psql(){ if [[ "$*" == *"o=One job"* ]]; then echo ERROR >&2; return 2; fi; command psql "$@"; }; export -f psql; '"$P"' close first --decision "One job was left open"'
eq 'the period is still open for the API' "$(status first) $(can)" 'DRAINING t'
m0=$(money); eq 'close with a recorded decision of the owner' "$($P close first --decision 'One job was left open; accepted by the owner.')" CLOSED
eq 'the decision and the facts are kept' "$(q -d crypto_app -c "select owner_decision||' '||(close_facts->>'open_jobs') from crypto_app.periods where name='first'")" 'One job was left open; accepted by the owner. 1'
eq 'no number was changed' "$(money)" "$m0"
expect 'permission denied' 'the API cannot write in a closed period' psql -XqAt -v ON_ERROR_STOP=1 -U crypto_api -d crypto_first -c 'select api.control(null)'

echo '== archive'
expect MANIFEST_DIFFERS 'the restored copy differs' env bash -c 'pg_restore(){ command pg_restore "$@" && psql -Xqd crypto_verify_first -c "update crypto_b5.paper_config set fee=0.1"; }; export -f pg_restore; '"$P"' archive first'
eq 'the status is as before' "$(status first)" CLOSED
$P archive first | grep -qx ARCHIVED; pass 'archive after a verified restore; the copy of the failed run is replaced'
eq 'archive again' "$($P archive first)" ALREADY_ARCHIVED
eq 'no temporary database is left' "$(q -d postgres -c "select count(*) from pg_database where datname like 'crypto\_verify%'")" 0
expect 'permission denied for database' 'the API cannot enter the archive' psql -XqAt -U crypto_api -d crypto_first -c 'select 1'
eq 'the archive can be read' "$(psql -XqAt -U crypto_report -d crypto_first -c "select api.report()->>'run'")" b4
expect 'read-only transaction' 'the archive is read-only' q -d crypto_first -c 'update crypto_b5.paper_config set balance=1'
expect 'permission denied' 'also when the session turns read-only off' psql -XqAt -v ON_ERROR_STOP=1 -U crypto_report -d crypto_first -c 'set default_transaction_read_only=off' -c 'update crypto_b5.paper_config set balance=1'

echo '== The next period starts from zero'
q -d crypto_app -c "do \$\$begin execute replace(pg_get_functiondef('crypto_app.move'::regproc),'tclock.now()','(tclock.now()+interval ''234 hours'')');end\$\$"
eq 'warmup of the second period' "$($P warmup second)" WARMUP
eq 'balance 1000, no position, no signal' "$(q -d crypto_second -c "select balance,initial_capital,(select count(*) from crypto_b5.paper_positions),(select count(*) from crypto_b4.telegram_signals) from crypto_b5.paper_config")" '1000|1000|0|0'
eq 'cancel before the first scan' "$($P cancel second)" PLANNED
eq 'the old period is still archived with its data' "$(status first) $(q -d crypto_first -c 'select count(*) from crypto_b5.paper_positions')" 'ARCHIVED 1'

echo '== abort: a cutover that went wrong'
expect STATUS_IS_PLANNED 'a period that never started is discarded, not aborted' $P abort second --decision 'Stopped after a failed cutover.'
$P warmup second >/dev/null; q -d crypto_app -c "update crypto_app.periods set status='ACTIVE' where name='second'" # only the status is written by hand
q -d crypto_second -c "insert into crypto_b5.paper_positions(signal_id,run_id,scan_cycle_id,symbol,status,source,side,available_at) values('c:x','b4','c','BTCUSDT','OPEN','{}',1,now())"
expect periods_tstzrange_excl 'while it is live its dates are taken' $P create fifth "$(t 1000)" "$(t 1024)" "$(t 1100)"
expect DECISION_REQUIRED 'without a decision nothing is stopped' $P abort second; expect DECISION_REQUIRED 'nor in the register itself' q -d crypto_app -c "select crypto_app.move('second','ACTIVE','ABORTED','x')"
m0=$(q -d crypto_second -f db/tests/state.sql); eq 'abort' "$($P abort second --decision 'Stopped after a failed cutover.')" ABORTED; eq 'abort again' "$($P abort second --decision 'Stopped after a failed cutover.')" ALREADY_ABORTED
eq 'no row was changed: the open position stays open in the record' "$(q -d crypto_second -f db/tests/state.sql)" "$m0"
eq 'the decision and the facts are kept' "$(q -d crypto_app -c "select owner_decision||' '||(close_facts->>'live') from crypto_app.periods where name='second'")" 'Stopped after a failed cutover. 1'
expect 'permission denied' 'the API cannot write in it' psql -XqAt -v ON_ERROR_STOP=1 -U crypto_api -d crypto_second -c 'select api.control(null)'
expect BAD_TRANSITION 'it never starts again' q -d crypto_app -c "select crypto_app.move('second','ABORTED','ACTIVE','A long enough reason')"
$P create fifth "$(t 1000)" "$(t 1024)" "$(t 1100)" | grep -qx 'OK created fifth'; pass 'its dates are free for a new period with a clean balance'
finish
