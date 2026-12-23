#!/usr/bin/env bash
# F2-02: the check before every change, for each kind of server. F2-04: two commands for one period at the same time, and kill -9 between the steps.
. "$(dirname "$0")/common.sh"
P=db/period.sh; g=$(( $(date +%s) / 7200 * 7200 )); t() { date -u -d "@$((g + $1 * 3600))" +%FT%TZ; }
st() { q -d "${APP_DATABASE:-crypto_app}" -c "select status from crypto_app.periods where name='$1'"; }
can() { q -d "crypto_$1" -c "select has_function_privilege('crypto_api','api.control(jsonb)','execute')"; }
logs() { q -d crypto_app -c "select count(*) from crypto_app.period_log where name='$1' and to_status='$2'"; }

echo '== F2-02: the target has to be declared'
expect usage 'init without the kind of server' $P init
eq 'nothing was created' "$(q -d postgres -c "select count(*) from pg_database where datname='crypto_app'")" 0
expect TARGET_UNKNOWN 'create before init' $P create one "$(t 4)" "$(t 28)" "$(t 124)" "$(t 0)"
q -d postgres -c "create role crypto_backup login"; expect TARGET_NOT_ISOLATED 'a server with a backup role is not isolated' $P init isolated; q -d postgres -c 'alter role crypto_backup nologin'
expect TARGET_NOT_ISOLATED 'nor one that is reached over the network' env PGHOST="$(hostname -i | cut -d' ' -f1)" $P init isolated
$P init isolated >/dev/null; expect ENVIRONMENT_IS_isolated 'the kind cannot change' $P init operational
q -d crypto_app -c "alter table crypto_app.environment rename to e2"; expect TARGET_UNKNOWN 'no answer about the target' $P create one "$(t 4)" "$(t 28)" "$(t 124)" "$(t 0)"; q -d crypto_app -c "alter table crypto_app.e2 rename to environment"

echo '== Isolated server'
mk() { $P create "$1" "$(t "$2")" "$(t $(($2+24)))" "$(t $(($2+98)))" "$(t $(($2-4)))"; }
DATA_CLASS=real expect MODE_CONFLICT 'a new period with real data' mk one 4
DATA_CLASS=demo expect DATA_CLASS_UNKNOWN 'an unknown class' mk one 4
expect MODE_CONFLICT 'the test class with a production name' mk tech3_next 4
eq 'no row and no database' "$(q -d crypto_app -c 'select count(*) from crypto_app.periods') $(q -d postgres -c "select count(*) from pg_database where datname in ('crypto_one','crypto_tech3_next')")" '0 0'
mk one 4 | grep -qx 'OK created one'; pass 'synthetic data'
DATA_CLASS=real expect MODE_CONFLICT 'warmup with real data' $P warmup one
q -d postgres -c 'alter role crypto_backup login'; expect TARGET_NOT_ISOLATED 'the server got a backup role later' $P warmup one; q -d postgres -c 'alter role crypto_backup nologin'
expect RESTORE_MODE_UNKNOWN 'the recovery mode is only for a restore' env RESTORE_MODE=recovery $P warmup one
eq 'the status is as before' "$(st one)" PLANNED
eq 'warmup with synthetic data' "$($P warmup one)" WARMUP
DATA_CLASS=real expect MODE_CONFLICT 'a finished warmup is checked again when it is repeated' $P warmup one
DATA_CLASS=real expect MODE_CONFLICT 'activate with real data' $P activate one; eq 'the status is as before' "$(st one)" WARMUP

echo '== Operational server'
export APP_DATABASE=crypto_ops; $P init operational >/dev/null
age-keygen -o "$tmp/key" 2>/dev/null; mkdir "$tmp/sec" "$tmp/state" "$tmp/set"; age-keygen -y "$tmp/key" > "$tmp/sec/recipients"; printf '[t]\ntype = alias\nremote = /tmp\n' > "$tmp/sec/rclone.conf"; echo x > "$tmp/set/SHA256SUMS"
export BACKUP_SECRETS="$tmp/sec" RCLONE_CONFIG="$tmp/sec/rclone.conf" REMOTE=t:crypto-ai/test STATE_DIR="$tmp/state"
R=(db/restore_period.sh "$tmp/set" "$tmp/key" tech3_2026_12 2026-12-17T16:00Z 2027-01-16T16:00Z 2027-01-20T16:00Z 2026-12-17T14:00Z); A=($P adopt "${R[@]:3}")
for c in "mk two 200" "$P warmup two" "$P activate two" "${R[*]}" "${A[*]}"; do expect MODE_CONFLICT "test class: ${c%% 20*}" $c; done
export DATA_CLASS=real
expect 'TEST_KEY_ENABLED' 'create with a test key' env TEST_KEY=yes $P create two "$(t 200)" "$(t 224)" "$(t 298)" "$(t 196)"
REMOTE='' expect REMOTE_MISSING 'create without an off-site target' mk two 200
eq 'no database was created' "$(q -d postgres -c "select count(*) from pg_database where datname='crypto_two'")" 0
mk two 200 | grep -qx 'OK created two'; pass 'create with a complete configuration'
for c in "$P warmup two" "$P activate two" "${R[*]}" "${A[*]}"; do expect OWNER_RESTORE_PROOF_MISSING "without the proof of the owner: ${c%% 20*}" $c; done
export RESTORE_MODE=recovery
expect TEST_KEY_ENABLED 'recovery with a test key' env TEST_KEY=yes "${R[@]}"
expect CHECKSUM 'recovery after a disaster passes without the proof and reaches the archive' "${R[@]}"
q -d postgres -c 'drop database crypto_tech3_2026_12'; expect NOT_A_VERIFIED_RESTORE 'adopt in recovery still needs a verified copy' "${A[@]}"
expect RESTORE_MODE_UNKNOWN 'recovery never opens a period' $P warmup two; unset RESTORE_MODE
number=$(printf 'a%.0s' $(seq 64)); echo "PROOF s1 $number" > "$tmp/sec/restore_proof"; echo "s1 $(sha256sum <<<"$number" | cut -d' ' -f1) $(sha256sum < "$tmp/sec/recipients" | cut -d' ' -f1)" > "$tmp/state/proofs"
expect OUTSIDE_WARMUP 'with the proof only the date is left' $P warmup two; eq 'and the API may not write' "$(st two) $(can two)" 'PLANNED f'
expect CHECKSUM 'a normal restore with the proof reaches the archive' "${R[@]}"; q -d postgres -c 'drop database crypto_tech3_2026_12'
unset APP_DATABASE BACKUP_SECRETS RCLONE_CONFIG REMOTE STATE_DIR; export DATA_CLASS=test

echo '== F2-04: opposite commands at the same moment'
monitor() { local j; j=$(q -d "crypto_$1" -c "select api.control('{\"p\":{\"op\":\"paper_get_monitor_targets\"}}')->>'job'"); q -d "crypto_$1" -c "select api.control(jsonb_build_object('p',jsonb_build_object('op','paper_evaluate_positions','job','$j')))" >/dev/null; }
# slow <text in the arguments of psql> <command>: the command waits two seconds before that statement
slow() { local at=$1; shift; AT=$at bash -c 'psql(){ if [[ "$*" == *"$AT"* ]]; then sleep 2; fi; command psql "$@"; }; export -f psql; "$@"' _ "$@"; }
# dead <text of the statement> <command>: kill -9 directly after that statement; "$$" is the script, also inside $( )
dead() { local at=$1; shift; AT=$at bash -c 'psql(){ local q=""; if [[ "$*" == *name=* ]]; then q=$(cat); command psql "$@" <<<"$q" || return; else command psql "$@" || return; fi; if [[ "$q" == *"$AT"* ]]; then kill -9 $$; fi; }; export -f psql; "$@"' _ "$@" > "$tmp/dead" 2>&1 || true; }
rounds=0; monitor one
for i in 1 2 3; do
  (r=0; slow t=PLANNED $P cancel one > "$tmp/c" 2>&1 || r=$?; echo $r >> "$tmp/c")& x=$!; sleep 0.5; (r=0; $P activate one > "$tmp/a" 2>&1 || r=$?; echo $r >> "$tmp/a")& y=$!; wait $x $y
  [[ "$(st one) $(can one) $(tail -1 "$tmp/c")" == 'PLANNED f 0' && "$(tail -1 "$tmp/a")" != 0 ]] && grep -q STATUS_IS_PLANNED "$tmp/a" && rounds=$((rounds+1)); $P warmup one >/dev/null; done
eq 'cancel first, activate waits and is refused, three times' "$rounds $(logs one ACTIVE)" '3 0'
for i in 1 2 3 4; do ($P cancel one > "$tmp/c$i" 2>&1 || true)& done; wait; eq 'four cancels: one change' "$(cat "$tmp"/c[1-4] | sort | uniq -c | xargs) $(can one)" '3 ALREADY_PLANNED 1 PLANNED f'
$P warmup one >/dev/null
($P activate one > "$tmp/a" 2>&1 || true)& x=$!; ($P cancel one > "$tmp/c" 2>&1 || true)& y=$!; wait $x $y
case "$(st one)" in ACTIVE) want=t ;; PLANNED) want=f ;; *) want=none ;; esac; eq "both at once: $(st one), and the rights fit" "$(can one)" $want
# Back to WARMUP, whoever won: only the status of this test is written by hand.
q -d crypto_app -c "update crypto_app.periods set status='WARMUP' where name='one'"
dead 'revoke execute' $P cancel one; eq 'cancel killed after the API was closed' "$(st one) $(can one)" 'WARMUP f'
eq 'activate opens the API again' "$($P activate one) $(can one)" 'ACTIVE t'

echo '== close'
q -d crypto_app -c "update crypto_app.periods set status='DRAINING' where name='one'"
dead 'revoke execute' $P close one; eq 'close killed after the API was closed' "$(st one) $(can one)" 'DRAINING f'
expect STATUS_IS_DRAINING 'another command in between: activate' $P activate one
eq 'drain opens it again' "$($P drain one) $(can one)" 'ALREADY_DRAINING t'
($P close one > "$tmp/1" 2>&1 || true)& x=$!; ($P close one > "$tmp/2" 2>&1 || true)& y=$!; wait $x $y
eq 'two closes: one change' "$(sort "$tmp/1" "$tmp/2" | xargs) $(logs one CLOSED) $(can one)" 'ALREADY_CLOSED CLOSED 1 f'
q -d crypto_one -c 'grant execute on function api.control(jsonb) to crypto_api'; eq 'close again takes a right away that was left' "$($P close one) $(can one)" 'ALREADY_CLOSED f'

echo '== The lock'
psql -Xq -d postgres -c "select pg_advisory_lock(72152,hashtext('one')&2147483647),pg_sleep(4)" >/dev/null & x=$!; sleep 0.5
expect ANOTHER_OPERATION_IS_RUNNING 'no answer in time' env LOCK_WAIT=1s $P archive one; mk three 500 | grep -qx 'OK created three'; pass 'another period does not wait'; wait $x
$P archive one | grep -qx ARCHIVED; pass 'the command goes on when the lock is free'
eq 'no lock is left' "$(q -d postgres -c "select count(*) from pg_locks where locktype='advisory' and classid=72152")" 0
expect LOCK_LOST 'a number that does not hold the lock' env PERIOD_LOCK=1 $P discard three; eq 'and nothing changed' "$(st three)" PLANNED
finish
