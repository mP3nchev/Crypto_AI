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
# F67-07: decide <stage> <name> <file> [set of a jsonb value …]: a decision like that of ops/gate.mjs, with its fingerprint, and the line of the owner.
config=$(q -d crypto_app -c "select config_hash from crypto_app.periods where name='one'"); export GIT_SHA; GIT_SHA=$(printf 'a%.0s' $(seq 40)); keys=(environment project host period warmup_from starts_at scan_end drain_end git_sha config_hash image_postgres image_api image_dashboard image_backup workflow_scanner workflow_monitor workflow_skipped)
# The conditions come from the file that ops/gate.mjs uses too (F67R-04).
declare -A asked; for s in prepare start; do asked[$s]=$(q -d postgres -v f="$(cat db/gate_conditions.json)" -v s=$s <<<"select '['||string_agg(format('{\"id\":%s,\"stage\":%s,\"result\":\"GO\"}',x->0,x->1),',' order by o)||']' from jsonb_array_elements((:'f'::jsonb)->:'s') with ordinality t(x,o)"); done
decide() { local stage=$1 name=$2 file=$3 k v t='' r sha; shift 3
  for k in "${keys[@]}"; do case $k in environment) v=operational ;; period) v=$name ;; warmup_from) v=$(t 196) ;; starts_at) v=$(t 200) ;; scan_end) v=$(t 224) ;; drain_end) v=$(t 298) ;; git_sha) v=$GIT_SHA ;; config_hash) v=$config ;; *) v="x-$k" ;; esac
    [[ "${1:-}" != "$k="* ]] || v=${1#*=}; t+="${t:+$'\n'}$k=$v"; done
  sha=$(printf %s "$t" | sha256sum | cut -d' ' -f1); r=$(sed 's/\([^=]*\)=\(.*\)/"\1":"\2"/' <<<"$t" | paste -sd,)
  printf '{"kind":"gate","stage":"%s","decision":"GO","synthetic":false,"at":"%s","expires_at":"%s","release_sha":"%s","release":{%s},"environment":"%s","period":"%s","go":%s,"all":%s,"conditions":%s}' "$stage" "$(date -u -d '-1 min' +%FT%TZ)" "$(date -u -d '+23 hours' +%FT%TZ)" "$sha" "$r" "$(sed -n 's/^environment=//p' <<<"$t")" "$(sed -n 's/^period=//p' <<<"$t")" "$(grep -o '"id"' <<<"${asked[$stage]}" | wc -l)" "$(grep -o '"id"' <<<"${asked[$stage]}" | wc -l)" "${asked[$stage]}" > "$file"; echo "APPROVED ${stage^^} $name $sha" > "$file.ok"; }
G=$tmp/gate; two() { GATE=$1 APPROVAL=${2:-$1.ok} mk two 200; }
# Every refusal leaves the server exactly as it was: no row, no log, no database.
none() { eq "nothing was changed: $1" "$(q -d crypto_ops -c "select (select count(*) from crypto_app.periods)||' '||(select count(*) from crypto_app.period_log)") $(q -d postgres -c "select count(*) from pg_database where datname='crypto_two'")" '0 0 0'; }
expect 'NOT_ALLOWED no decision for prepare' 'create without a decision' mk two 200; none 'no decision'
decide prepare two "$G"; expect 'NOT_ALLOWED no decision' 'a decision without an approval' two "$G" "$tmp/nothing"
refuse() { local text=$1 name=$2 edit=$3; sed "$edit" "$G" > "$G.x"; expect "NOT_ALLOWED $text" "$name" two "$G.x" "$G.ok"; }
refuse 'no decision for prepare' 'the decision of another stage' 's/"stage":"prepare","decision"/"stage":"switch","decision"/'; refuse 'the decision is simulated' 'a simulated decision' 's/"synthetic":false/"synthetic":true/'; refuse 'the decision is simulated' 'one that does not say it is real' 's/"synthetic":false,//'
refuse 'the decision is not GO' 'a NO-GO' 's/"decision":"GO"/"decision":"NO-GO"/'; refuse 'the decision is not GO' 'a condition that failed' 's/"result":"GO"/"result":"NO-GO"/'; other='the decision does not have the conditions of its stage'; refuse "$other" 'the same condition twice' 's/"id":"copies"/"id":"export"/'; refuse "$other" 'a condition left out' 's/,{"id":"copies"[^}]*}//'
refuse "$other" 'one left out, and the numbers fit' 's/,{"id":"copies"[^}]*}//; s/"go":10,"all":10/"go":9,"all":9/'; refuse "$other" 'a condition of another name' 's/"id":"copies"/"id":"copy"/'; refuse "$other" 'one too many' 's/}\]}$/},{"id":"other","stage":"prepare","result":"GO"}]}/; s/"go":10,"all":10/"go":11,"all":11/'; refuse "$other" 'a condition of another stage' 's/"id":"copies","stage":"prepare"/"id":"copies","stage":"start"/'; refuse "$other" 'another order' 's/"id":"copies"/"id":"X"/; s/"id":"archive"/"id":"copies"/; s/"id":"X"/"id":"archive"/'; refuse "$other" 'one invented condition' 's/"conditions":.*/"conditions":[{"id":"a","stage":"prepare","result":"GO"}]}/; s/"go":10,"all":10/"go":1,"all":1/'
refuse 'the decision is not GO' 'a number that does not fit' 's/"go":10/"go":9/'; refuse 'the decision contradicts itself' 'another period at its head' 's/"period":"two","go"/"period":"three","go"/'; refuse 'the decision is not in force' 'a time without its zone' 's/\("at":"[^"]*\)Z"/\1"/'
refuse 'the decision is not in force' 'an expired decision' "s/\"expires_at\":\"[^\"]*\"/\"expires_at\":\"$(date -u -d '-1 sec' +%FT%TZ)\"/"; refuse 'the decision is not in force' 'a decision of tomorrow' "s/\"at\":\"[^\"]*\"/\"at\":\"$(date -u -d '+2 hours' +%FT%TZ)\"/"; refuse 'the decision is not in force' 'a decision for a week' "s/\"expires_at\":\"[^\"]*\"/\"expires_at\":\"$(date -u -d '+7 days' +%FT%TZ)\"/"
refuse 'the decision is not in force' 'a decision without its time' 's/"at":"[^"]*",//'; refuse 'the decision is not in force' 'a decision without an end' 's/"expires_at":"[^"]*",//'
for k in "${keys[@]}"; do refuse 'the decision contradicts itself' "changed after the approval: $k" "s/\"$k\":\"/&z/"; done; expect 'NOT_ALLOWED the decision is not readable' 'a file that is not a decision' two "$0" "$G.ok"
# Decided and approved again, but for something else than what this command would do.
for c in 'environment=isolated|for another period' 'period=three|for another period' "starts_at=$(t 202)|for other dates" "warmup_from=$(t 195)|for other dates" 'git_sha=bbbb|for another revision'; do decide prepare two "$G.x" "${c%|*}"; expect "NOT_ALLOWED the decision is ${c#*|}" "another ${c%%=*}, approved" two "$G.x"; done
echo "APPROVED PREPARE two $(printf 'f%.0s' $(seq 64))" > "$G.x"; expect 'NOT_ALLOWED the written approval' 'the approval of another release' two "$G" "$G.x"; sed 's/PREPARE/START/' "$G.ok" > "$G.x"; expect 'NOT_ALLOWED the written approval' 'the approval of another stage' two "$G" "$G.x"; none 'after all refusals'
eq 'no database was created' "$(q -d postgres -c "select count(*) from pg_database where datname='crypto_two'")" 0
decide prepare two "$G.c" "config_hash=$(printf 'c%.0s' $(seq 32))"; expect CONFIG_DIFFERS 'another configuration than the approved one is never prepared' two "$G.c"; eq 'it is not ready' "$(q -d crypto_ops -c "select prepared_at is null from crypto_app.periods where name='two'")" t
q -d postgres -c 'drop database crypto_two'; q -d crypto_ops -c 'delete from crypto_app.period_log' -c 'delete from crypto_app.periods'
two "$G" | grep -qx 'OK created two'; pass 'create with a complete configuration and its decision'; eq 'the log names the decision' "$(q -d crypto_ops -c "select note from crypto_app.period_log where name='two'")" "decision $(sha256sum < "$G" | cut -d' ' -f1)"
decide start two "$G.s"; two "$G" >/dev/null; eq 'repeated: one line in the log' "$(q -d crypto_ops -c 'select count(*) from crypto_app.period_log')" 1
for c in "$P warmup two" "$P activate two" "${R[*]}" "${A[*]}"; do expect OWNER_RESTORE_PROOF_MISSING "without the proof of the owner: ${c%% 20*}" $c; done
export RESTORE_MODE=recovery
expect TEST_KEY_ENABLED 'recovery with a test key' env TEST_KEY=yes "${R[@]}"
expect CHECKSUM 'recovery after a disaster passes without the proof and reaches the archive' "${R[@]}"
q -d postgres -c 'drop database crypto_tech3_2026_12'; expect NOT_A_VERIFIED_RESTORE 'adopt in recovery still needs a verified copy' "${A[@]}"
expect RESTORE_MODE_UNKNOWN 'recovery never opens a period' $P warmup two; unset RESTORE_MODE
number=$(printf 'a%.0s' $(seq 64)); echo "PROOF s1 $number" > "$tmp/sec/restore_proof"; echo "s1 $(sha256sum <<<"$number" | cut -d' ' -f1) $(sha256sum < "$tmp/sec/recipients" | cut -d' ' -f1)" > "$tmp/state/proofs"
# F67-08: the proven set has to hold the register and every period. Without the list of an older version nothing is proven.
expect BACKUP_NOT_READY 'a proof that does not name its databases' $P warmup two; line=$(cat "$tmp/state/proofs"); echo "$line crypto_ops" > "$tmp/state/proofs"; expect 'PROVEN_SET_WITHOUT crypto_two' 'a proof without this period' $P warmup two; echo "$line crypto_ops crypto_two" > "$tmp/state/proofs"
expect 'NOT_ALLOWED no decision for start' 'warmup without a decision' $P warmup two; expect 'NOT_ALLOWED no decision for start' 'activate without a decision' $P activate two; expect 'NOT_ALLOWED no decision for start' 'warmup with the decision to prepare' env GATE="$G" APPROVAL="$G.ok" $P warmup two
decide start two "$G.x" "config_hash=$(printf 'c%.0s' $(seq 32))"; expect 'for another configuration' 'the register has another configuration' env GATE="$G.x" APPROVAL="$G.x.ok" $P warmup two; decide start two "$G.x" git_sha=bbbb; expect 'for another revision' 'the register has another revision' env GATE="$G.x" APPROVAL="$G.x.ok" $P warmup two
same() { eq "and nothing was changed: $1" "$(st two) $(can two) $(q -d crypto_ops -c 'select count(*) from crypto_app.period_log')" "${2:-PLANNED} f 1"; }; same 'another decision'; export GATE=$G.s APPROVAL=$G.s.ok
# F67R-04: what counts is the configuration that is in the database now. The register still names the approved one.
conf() { q -d crypto_two -c "update crypto_b5.paper_config set initial_capital=$1 where run_id='b4'"; }; into() { q -d crypto_ops -c "update crypto_app.periods set status='$1' where name='two'"; }
conf 1001; for s in PLANNED:warmup WARMUP:warmup WARMUP:activate ACTIVE:activate; do into ${s%:*}; expect CONFIG_DIFFERS "a changed configuration: ${s#*:} of a period that is ${s%:*}" $P ${s#*:} two; same "$s" ${s%:*}; done; into PLANNED; conf 1000
# Changed after the check: the status stays and the rights are taken back.
late() { bash -c 'psql() { local q=""; if [[ "$*" == *name=* ]]; then q=$(cat); command psql "$@" <<<"$q" || return; else command psql "$@" || return; fi; [[ "$q" != *"grant execute"* ]] || command psql -Xq -d crypto_two -c "update crypto_b5.paper_config set initial_capital=1001"; }; export -f psql; "$@"' _ "$@"; }
expect CONFIG_DIFFERS 'a configuration changed between the check and the change' late $P warmup two; same 'changed in between'; conf 1000
# F67R-05: the query about the registered periods fails, at once or after its first rows: never a shorter list.
lost() { local rows=$1; shift; ROWS=$rows bash -c 'psql() { [[ "$*" != *"select database from crypto_app.periods"* ]] || { printf "%s" "$ROWS"; return 3; }; command psql "$@"; }; export -f psql; "$@"' _ "$@"; }
for r in '' $'crypto_two\n'; do for s in PLANNED:warmup WARMUP:activate ACTIVE:drain ACTIVE:resume; do into ${s%:*}; c=($P ${s#*:} two); [[ $s != *resume ]] || c+=(--decision 'Not possible in this test.'); expect REGISTER_NOT_READ "the register cannot be read, ${r:+after its first row, }${s#*:}" lost "$r" "${c[@]}"; same "$s" ${s%:*}; done; done; into PLANNED
expect PERIOD_NOT_PREPARED 'a period that is not in the list' $P warmup nobody
expect OUTSIDE_WARMUP 'with the proof only the date is left' $P warmup two; eq 'and the API may not write' "$(st two) $(can two)" 'PLANNED f'
expect CHECKSUM 'a normal restore with the proof reaches the archive' "${R[@]}"; q -d postgres -c 'drop database crypto_tech3_2026_12'
unset GATE APPROVAL GIT_SHA APP_DATABASE BACKUP_SECRETS RCLONE_CONFIG REMOTE STATE_DIR; export DATA_CLASS=test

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
