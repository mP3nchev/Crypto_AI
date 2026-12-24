#!/usr/bin/env bash
# F3-03: the rights of the API could not be brought in line with the status. The command says so with exit code 5, and repeating it repairs.
. "$(dirname "$0")/common.sh"
P=db/period.sh; g=$(( $(date +%s) / 7200 * 7200 )); t() { date -u -d "@$((g + $1 * 3600))" +%FT%TZ; }
$P init isolated >/dev/null; $P create one "$(t 4)" "$(t 28)" "$(t 124)" "$(t 0)" >/dev/null
now() { echo "$(q -d crypto_app -c "select status from crypto_app.periods where name='one'") $(q -d crypto_one -c "select string_agg(has_function_privilege('crypto_api',f,'execute')::text,',') from unnest(array['api.control(jsonb)','api.skip_begin(timestamptz)','api.skip_finish(jsonb)']) f")"; }
logs() { q -d crypto_app -c "select count(*) from crypto_app.period_log where name='one'"; }
no=false,false,false; yes=true,true,true
# breaks <n> <text> <command>: the n-th statement of psql with this text fails, as with a lost connection
breaks() { : > "$tmp/count"; N=$1 AT=$2 COUNT="$tmp/count" bash -c 'psql(){ local q=""; [[ "$*" != *name=* ]] || q=$(cat); if [[ "$* $q" == *"$AT"* ]]; then echo >> "$COUNT"; [[ $(wc -l < "$COUNT") != "$N" ]] || { echo "psql: connection lost" >&2; return 2; }; fi
  if [[ -n "$q" ]]; then command psql "$@" <<<"$q"; else command psql "$@"; fi; }; export -f psql; shift 2; "$@"' _ "$@" > "$tmp/out" 2>&1 < /dev/null; }
# case5 <name> <n> <text> <reason> <state after the failure> <state after repeating> <command>
case5() { local name=$1 n1=$2 at=$3 reason=$4 bad=$5 good=$6 r=0 before; shift 6; before=$(logs)
  breaks "$n1" "$at" "$@" || r=$?; [[ $r == 5 ]] && grep -q "ERROR $reason" "$tmp/out" && [[ "$(now)" == "$bad" ]] || { echo "FAIL: $name: code $r, $(now)"; cat "$tmp/out"; exit 1; }
  "$@" > "$tmp/again" 2>&1 || { echo "FAIL: $name: repeated: $(cat "$tmp/again")"; exit 1; }
  eq "$name → 5 $reason; repeated: right, and one event in all" "$(now) $(($(logs)-before))" "$good ${EVENTS:-1}"; }
put() { q -d crypto_app -c "update crypto_app.periods set status='$1' where name='one'"; } # only the status of this test is written by hand
R=RIGHTS_NOT_SET

echo '== the last change of the rights fails'
case5 'warmup' 2 'grant execute' $R "WARMUP $yes" "WARMUP $yes" $P warmup one
q -d crypto_one -c "revoke execute on function api.control(jsonb),api.skip_begin(timestamptz),api.skip_finish(jsonb) from crypto_api"
EVENTS=0 case5  'warmup repeated on a closed API' 1 'grant execute' $R "WARMUP $no" "WARMUP $yes" $P warmup one
j=$(q -d crypto_one -c "select api.control('{\"p\":{\"op\":\"paper_get_monitor_targets\"}}')->>'job'"); q -d crypto_one -c "select api.control(jsonb_build_object('p',jsonb_build_object('op','paper_evaluate_positions','job','$j')))" >/dev/null
case5 'cancel' 2 'revoke execute' $R "PLANNED $no" "PLANNED $no" $P cancel one
put WARMUP; case5 'activate' 2 'grant execute' $R "ACTIVE $yes" "ACTIVE $yes" $P activate one
fence() { q -d crypto_one -c "$1 execute on function api.control(jsonb),api.skip_begin(timestamptz),api.skip_finish(jsonb) $2 crypto_api"; }
q -d crypto_app -c "alter table crypto_app.periods disable trigger all; update crypto_app.periods set warmup_from=warmup_from-interval '60 hours',starts_at=starts_at-interval '60 hours',scan_end=scan_end-interval '60 hours',drain_end=drain_end-interval '60 hours'; alter table crypto_app.periods enable trigger all"
fence revoke from; case5 'drain with a closed API' 1 'grant execute' $R "DRAINING $no" "DRAINING $yes" $P drain one
fence revoke from; EVENTS=0 case5 'drain repeated: ALREADY_DRAINING is not a success' 1 'grant execute' $R "DRAINING $no" "DRAINING $yes" $P drain one; grep -q ALREADY_DRAINING "$tmp/out"; pass 'the case of the audit'
case5 'close' 2 'revoke execute' $R "CLOSED $no" "CLOSED $no" $P close one --decision 'synthetic period, not finished'
fence grant to; EVENTS=0 case5 'close repeated with a right that was left' 1 'revoke execute' $R "CLOSED $yes" "CLOSED $no" $P close one

echo '== the register cannot be read, the lock is lost'
put ACTIVE; fence revoke from; case5 'the status cannot be read at the end' 1 'select status from crypto_app.periods' REGISTER_NOT_READ "DRAINING $no" "DRAINING $yes" $P drain one
put ACTIVE; fence revoke from; case5 'the lock is lost before the rights are set' 2 pg_locks LOCK_LOST "DRAINING $no" "DRAINING $yes" $P drain one

echo '== an earlier error keeps its code and its message'
r=0; $P cancel one > "$tmp/plain" 2>&1 || r=$?; [[ $r != 0 && $r != 5 ]]
put PLANNED; a=0; $P drain one > "$tmp/plain" 2>&1 || a=$?; b=0; breaks 1 'revoke execute' $P drain one || b=$?
[[ $a != 0 && $a != 5 && $a == "$b" ]] && grep -q "$(grep -o 'ERROR: .*' "$tmp/plain" | head -1)" "$tmp/out" && grep -q "ERROR $R" "$tmp/out"; pass "code $a with and without the second error, and both messages"
$P drain nobody > "$tmp/plain" 2>&1 && { echo 'FAIL: a period that does not exist'; exit 1; }; pass 'a period that does not exist is an error'
eq 'no lock is left' "$(q -d postgres -c "select count(*) from pg_locks where locktype='advisory' and classid=72152")" 0
finish
