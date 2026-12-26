#!/usr/bin/env bash
# T10 (M6-06): one night of the new Monitor and SKIPPED on a copy of the running period, compared in the morning with what the old system did.
# No Scanner and no TAAPI. A night has its own throwaway server: "period.sh init isolated", loopback only, removed afterwards.
#   night.sh start <evening set> <identity> <name>        archive of 22:20-22:55 UTC, after the 22:02 scan; opens the copy for Monitor and SKIPPED
#   night.sh stop <name> <directory>                      before 08:02 UTC: closes the copy and writes the facts and the canonical rows
#   night.sh morning <morning set> <identity> <directory> archive of the old system of the same morning, before its 08:02 scan
#   node ops/night.mjs compare <directory>                the result
# Without an open position a night proves only the connection and the schedule. For the engine a moment is chosen BEFORE the test:
#   night.sh choose <name> <directory>                    a recorded night with an open position, from the restored history
#                                                       write it down before the first night and give it to every night: MOMENT=<file> night.sh start …
#   night.sh replay <name> <directory>                    the same night again from the recorded inputs; then "night.mjs replay <directory>"
# Connection: PG* of a superuser. NIGHT_NOW is only for simulations and marks the result as simulated.
set -Eeuo pipefail
cd "$(dirname "$0")/.."; . backup/lib.sh; . db/period_lib.sh
cmd=${1:-}; usage() { sed -n '2,13p' "$0"; exit 2; }
now() { date -u -d "${NIGHT_NOW:-now}" +"$1"; }; hm() { echo $((10#$(now %H) * 60 + 10#$(now %M))); }
own() { isolated; [[ "$(sq -d "$app" -c 'select kind from crypto_app.environment' 2>/dev/null)" == isolated ]] || die TARGET_NOT_ISOLATED; }
p() { sq -d "crypto_$name" "$@"; }
known() { [[ "$name" =~ ^[a-z][a-z0-9_]{2,40}$ ]] || usage; }
cursors="select jsonb_build_object('main',(select cursor_ms from crypto_b5.paper_config where run_id='b4'),'monitor',(select max(until_ms) from crypto_b5.paper_monitor_runs where not probe and finished_at is not null))"
active="select (select count(*) from crypto_b5.paper_positions where status in ('QUEUED','PENDING','OPEN')) + (select count(*) from crypto_skip.paper_positions where status in ('QUEUED','PENDING','OPEN'))"
case $cmd in
start)
  [[ $# == 4 ]] || usage; name=$4; known; own; t=$(hm); [[ $t -ge 1340 && $t -le 1439 ]] || die OUTSIDE_22_20_TO_24_00
  moment=''; [[ -z "${MOMENT:-}" ]] || { [[ -s "$MOMENT" ]] || die MOMENT_NOT_READABLE; moment=$(sha256sum < "$MOMENT" | cut -d' ' -f1); }
  read -r _ w s e d < <(awk -v n="$name" '$1==n' db/archived_periods.txt) || die PERIOD_NOT_IN_ARCHIVED_PERIODS
  made=$(basename "$(realpath "$2")"); made=${made##*-}; evening=$(now %Y-%m-%d)
  [[ -n "${NIGHT_NOW:-}" ]] || { m=$(date -u -d "$(sed -E 's/^(.{4})(..)(..)T(..)(..)(..)Z$/\1-\2-\3 \4:\5:\6/' <<<"$made")" +'%F %H%M') || die SET_WITHOUT_TIME; [[ "$m" > "$evening 2219" && "$m" < "$evening 2256" ]] || die ARCHIVE_IS_NOT_OF_THIS_EVENING; }
  db/restore_period.sh "$2" "$3" "$name" "$s" "$e" "$d" "$w" --decision 'T10: a copy for one night on a throwaway server.'
  [[ "$(p -c "select count(*) from crypto_b5.paper_monitor_runs where finished_at is null and not probe")" == 0 && "$(p -c "select count(*) from crypto_b4.scan_cycles where finished_at is null")" == 0 ]] || die SOURCE_WAS_WORKING
  facts=$(p -c "select jsonb_build_object('name','$name','start','$(now %FT%TZ)','simulated',$([[ -n "${NIGHT_NOW:-}" ]] && echo true || echo false),'archive','$(archive_sha "$2")','moment',nullif('$moment',''),'cursor',($cursors),'active',($active),'scans',(select count(*) from crypto_b4.scan_cycles),'calls',(select count(*) from crypto_b7.calls),'paused',(select paused from crypto_b5.paper_config where run_id='b4'))")
  # The scans end now, so a Scanner that was started by mistake is refused by the dates and by the status.
  p -v f="$facts" -v t="$(now %FT%TZ)" <<'S'
set default_transaction_read_only=off; begin; create schema night; create table night.facts(f jsonb not null); insert into night.facts values(:'f');
update ops.period set scan_end=to_timestamp(floor(extract(epoch from :'t'::timestamptz)/7200)*7200);
set role crypto_owner; grant execute on function api.control(jsonb),api.skip_begin(timestamptz),api.skip_finish(jsonb) to crypto_api; commit;
S
  sq -d "$app" -c "update crypto_app.periods set status='DRAINING' where name='$name' and status='CLOSED'"; echo "OK night open $name active=$(p -c "$active")" ;;
stop)
  [[ $# == 3 ]] || usage; name=$2; known; own; t=$(hm); [[ $t -ge 426 && $t -lt 482 ]] || die OUTSIDE_07_06_TO_08_02
  p -c 'set default_transaction_read_only=off' -c 'set role crypto_owner' -c 'revoke execute on function api.control(jsonb),api.skip_begin(timestamptz),api.skip_finish(jsonb) from crypto_api'
  sq -d "$app" -c "update crypto_app.periods set status='CLOSED' where name='$name' and status='DRAINING'"; mkdir -p "$3"
  p -c "select f||jsonb_build_object('stop','$(now %FT%TZ)','end_cursor',($cursors),'end_scans',(select count(*) from crypto_b4.scan_cycles),'end_calls',(select count(*) from crypto_b7.calls),
   'monitor',(select coalesce(jsonb_agg(jsonb_build_object('until',until_ms,'status',status,'errors',errors) order by until_ms),'[]') from crypto_b5.paper_monitor_runs where not probe and until_ms>(f->'cursor'->>'monitor')::bigint),
   'skipped',(select coalesce(jsonb_agg(jsonb_build_object('at',scheduled_for,'status',status) order by scheduled_for),'[]') from crypto_skip.paper_monitor_runs where scheduled_for>to_timestamp((f->'cursor'->>'monitor')::bigint/1000)+interval '30 minutes')) from night.facts" > "$3/facts.json"
  p -f ops/night.sql > "$3/new"; echo "OK night closed $name" ;;
morning)
  [[ $# == 4 ]] || usage; own; [[ -s "$4/facts.json" ]] || die NIGHT_NOT_STOPPED; db=crypto_night_morning
  [[ "$(sq -d postgres -c "select count(*) from pg_database where datname='$db'")" == 0 ]] || { [[ "$(db_comment $db)" == 'copy of night.sh' ]] || die DATABASE_EXISTS; sq -d postgres -c "drop database $db"; }
  sq -d postgres -c "create database $db owner crypto_owner" -c "comment on database $db is 'copy of night.sh'"; name=night_morning
  PGDATABASE=$db PGOPTIONS='-c role=crypto_owner -c client_min_messages=error' backup/portable_restore.sh "$2" "$3"
  p -c "select jsonb_build_object('archive','$(archive_sha "$2")','cursor',($cursors),'cycles',(select count(*) from crypto_b4.scan_cycles),'monitor',(select coalesce(jsonb_agg(until_ms order by until_ms),'[]') from crypto_b5.paper_monitor_runs where not probe and finished_at is not null))" > "$4/morning.json"
  p -f ops/night.sql > "$4/old"; echo 'OK morning copy' ;;
choose) # the first recorded night in which a position was open at both ends of an hour of the Monitor; written down once
  [[ $# == 3 ]] || usage; name=$2; known; own; mkdir -p "$3"; [[ ! -e "$3/moment.json" ]] || die ALREADY_CHOSEN
  p -c "with n as (select extract(epoch from d+interval '22 hours 30 minutes')::bigint*1000 lo,extract(epoch from d+interval '31 hours 30 minutes')::bigint*1000 hi from (select generate_series(date_trunc('day',min(available_at),'UTC'),max(available_at),interval '1 day') d from crypto_b5.paper_positions) x)
   select jsonb_build_object('from',lo,'to',hi,'chosen','$(now %FT%TZ)','simulated',$([[ -n "${NIGHT_NOW:-}" ]] && echo true || echo false),'archive','$(db_comment "crypto_$name" | sed 's/.*=//')','main',count(*) filter(where not s),'skipped',count(*) filter(where s)) from n join (select false s,model_entry_ms a,closed_ms b from crypto_b5.paper_positions union all select true,model_entry_ms,closed_ms from crypto_skip.paper_positions) z on a<lo and coalesce(b,9e18)>lo+3600000
   where hi<(select cursor_ms from crypto_b5.paper_config where run_id='b4') group by lo,hi order by (count(*) filter(where not s)>0) desc,lo limit 1" > "$3/moment.json"
  [[ -s "$3/moment.json" ]] || { rm "$3/moment.json"; die NO_NIGHT_WITH_A_POSITION; }; echo "OK $(cat "$3/moment.json")" ;;
replay)
  [[ $# == 3 ]] || usage; name=$2; known; own; [[ -s "$3/moment.json" ]] || die CHOOSE_FIRST; lo=$(sed -E 's/.*"from": *([0-9]+).*/\1/' "$3/moment.json"); hi=$(sed -E 's/.*"to": *([0-9]+).*/\1/' "$3/moment.json")
  copy=crypto_night_replay; [[ "$(sq -d postgres -c "select count(*) from pg_database where datname='$copy'")" == 0 ]] || { [[ "$(db_comment $copy)" == 'copy of night.sh' ]] || die DATABASE_EXISTS; sq -d postgres -c "drop database $copy"; }
  sq -d postgres -c "create database $copy template \"crypto_$name\" owner crypto_owner" -c "comment on database $copy is 'copy of night.sh'"
  sq -d $copy -v lo="$lo" -v hi="$hi" -f ops/night_replay.sql >/dev/null
  eq=$(sq -d $copy -c "select coalesce(cursor_ms,0) from crypto_b5.paper_config where run_id='b4'"); [[ $eq -gt $lo ]] || die REPLAY_DID_NOT_MOVE
  p -v hi="$hi" -v eq="$eq" -f ops/night_rows.sql > "$3/history"; sq -d $copy -v hi="$hi" -v eq="$eq" -f ops/night_rows.sql > "$3/replayed"
  # Which archive this history came from, as the server knows it; not copied from the choice.
  printf '{"archive":"%s","moment":"%s","at":"%s","simulated":%s}\n' "$(db_comment "crypto_$name" | sed 's/.*=//')" "$(sha256sum < "$3/moment.json" | cut -d' ' -f1)" "$(now %FT%TZ)" "$([[ -n "${NIGHT_NOW:-}" ]] && echo true || echo false)" > "$3/replayed.json"; echo "OK replayed rows=$(wc -l < "$3/replayed")" ;;
*) usage ;;
esac
