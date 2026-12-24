#!/usr/bin/env bash
# M2-06: life of a period. Each period has its own database; balance and positions are never carried over.
#   period.sh init [isolated|operational]     what this server is for; declared once, needed the first time
#   period.sh create <name> <starts_at> <scan_end> <drain_end> [warmup_from]    new database, PLANNED
#   period.sh check <name>       read only
#   period.sh warmup <name>      PLANNED -> WARMUP    the Monitor works in the new database
#   period.sh activate <name>    WARMUP -> ACTIVE     only after a successful Monitor; allows the Scanner
#   period.sh cancel <name>      WARMUP -> PLANNED    the Scanner never started
#   period.sh discard <name>     PLANNED -> DISCARDED frees the dates; the database stays
#   period.sh drain <name>       ACTIVE -> DRAINING   after the last scan
#   period.sh close <name> [--decision "text"]         DRAINING -> CLOSED
#   period.sh adopt <name> <starts_at> <scan_end> <drain_end> <warmup_from> [--decision "text"]   a restored database, as CLOSED
#   period.sh abort <name> --decision "text"   ACTIVE or DRAINING -> ABORTED: stopped for good after a failed cutover; database and numbers stay
#   period.sh archive <name>     CLOSED -> ARCHIVED   after a verified restore; read-only
#   period.sh resume <name> --decision "text"   after ops/recover.sh: allows writing again; needs a proven backup of the new server with every period
#   period.sh list
# Connection: PG* of a superuser. Databases cannot share a transaction, so each command first makes the period database safe and changes
# the register last, in one transaction. After an interruption the status is the old one and the same command is repeated.
# On an operational server create needs the decision of the stage prepare, warmup and activate the one of start: GATE=<file> APPROVAL=<file> (ops/gate.mjs).
# One period has one operation at a time (lock_period), and every command that can lead to writing starts with preflight. See period_lib.sh.
set -Eeuo pipefail
cd "$(dirname "$0")/.."; . backup/lib.sh; . db/period_lib.sh
cmd=${1:-}; name=${2:-}
a() { sq -d "$app" -v name="$name" "$@"; }
p() { sq -d "crypto_$name" -v name="$name" "$@"; }
[[ "$cmd" =~ ^(init|list)$ || "$name" =~ ^[a-z][a-z0-9_]{2,40}$ ]] || die 'usage: period.sh <command> <name> …' 2
status() { a <<<"select status from crypto_app.periods where name=:'name'"; }
at() { [[ "$(status)" == "$1" ]] || die "STATUS_IS_$(status)_NOT_$1"; }
move() { a -v f="$1" -v t="$2" -v n="${3:-}" <<<"set role crypto_owner; select crypto_app.move(:'name',:'f',:'t',nullif(:'n',''))"; }
hash_sql="select md5((to_jsonb(c)-'balance'-'cursor_ms'-'paused'-'since_at'-'enabled')::text) from crypto_b5.paper_config c where run_id='b4'"
# One reading of everything that decides about a period. "traded" counts what only the Scanner can cause.
facts() { p <<'S'
select jsonb_build_object(
 'positions',(select count(*) from crypto_b5.paper_positions),'signals',(select count(*) from crypto_b4.telegram_signals),'cycles',(select count(*) from crypto_b4.scan_cycles),
 'live',(select count(*) from crypto_b5.paper_positions where status in ('QUEUED','PENDING','OPEN','AMBIGUOUS')),'live_skip',(select count(*) from crypto_skip.paper_positions where status in ('QUEUED','PENDING','OPEN','AMBIGUOUS')),
 -- A SKIPPED signal that was never copied to its own simulation still has to be processed.
 'skip_waiting',(select count(*) from crypto_b5.paper_positions a where a.status='SKIPPED' and a.available_at is not null and not exists(select from crypto_skip.paper_positions b where b.signal_id=a.signal_id)),
 'gaps',(select count(*) from crypto_b5.paper_positions where data_status='DATA_GAP')+(select count(*) from crypto_skip.paper_positions where data_status='DATA_GAP'),
 'paused',(select count(*) from crypto_b5.paper_config where paused is not null)+(select count(*) from crypto_skip.paper_config where paused is not null),
 'open_jobs',(select count(*) from crypto_b5.paper_monitor_runs where finished_at is null and not probe)+(select count(*) from crypto_skip.paper_monitor_runs where finished_at is null)+(select count(*) from crypto_b4.scan_cycles where finished_at is null),
 'balance',(select balance from crypto_b5.paper_config where run_id='b4'),'initial',(select initial_capital from crypto_b5.paper_config where run_id='b4'),'runs',(select count(*) from crypto_b5.paper_config),
 'delayed',(select delayed from crypto_b7.paper_health_v where run_id='b4'),
 'last_monitor',(select status||':'||errors from crypto_b5.paper_monitor_runs where run_id='b4' and not probe order by started_at desc limit 1));
S
}
is() { sq -d "$app" -v j="$1" <<<"select ($2) is true from (select :'j'::jsonb j) x"; } # is <facts> <condition on j>
clean="(j->>'positions')::int=0 and (j->>'signals')::int=0 and (j->>'cycles')::int=0 and (j->>'live_skip')::int=0 and (j->>'paused')::int=0 and (j->>'runs')::int=1 and (j->>'balance')::numeric=(j->>'initial')::numeric"
verify() { # the database is the one in the register: dates, migrations, slots, configuration, and nothing was traded
  local f want
  want=$(a <<<"select concat_ws('|',name,extract(epoch from warmup_from)::bigint,extract(epoch from starts_at)::bigint,extract(epoch from scan_end)::bigint,extract(epoch from drain_end)::bigint) from crypto_app.periods where name=:'name'")
  [[ -n "$want" && "$want" == "$(p <<<"select concat_ws('|',name,extract(epoch from warmup_from)::bigint,extract(epoch from starts_at)::bigint,extract(epoch from scan_end)::bigint,extract(epoch from drain_end)::bigint) from ops.period")" ]] || die PERIOD_DIFFERS_FROM_REGISTER
  db/migrate.sh "crypto_$name" period --check >/dev/null || die MIGRATIONS
  f=$(facts); [[ "$(is "$f" "$clean")" == t ]] || { echo "$f" >&2; die PERIOD_NOT_EMPTY; }
}
finished="(j->>'live')::int+(j->>'live_skip')::int+(j->>'skip_waiting')::int+(j->>'gaps')::int+(j->>'paused')::int+(j->>'open_jobs')::int=0"
fence() { # fence revoke|grant: the writing functions for the role of the internal API
  local w=from; [[ $1 == revoke ]] || w=to
  p <<<"set default_transaction_read_only=off; set role crypto_owner; begin; $1 execute on function api.control(jsonb),api.skip_begin(timestamptz),api.skip_finish(jsonb) $w crypto_api; commit;"
}
quiet() { # calls that began before the fence have to end before anything is counted
  for _ in $(seq 60); do [[ "$(p <<<"select count(*) from pg_stat_activity where datname=current_database() and usename='crypto_api' and state<>'idle'")" == 0 ]] && return; sleep 1; done; die API_STILL_WRITING; }

# However a command ends, the rights of the API match the status. After kill -9 the next command of the period does it.
# Exit code 5: the command itself succeeded, but the rights were not brought in line. Repeating it is safe. An earlier error keeps its code.
settle() {
  (lock_held "$name") || return 5; local st; st=$(status) && [[ -n "$st" ]] || { echo "ERROR REGISTER_NOT_READ the rights of the API are unknown: repeat the command" >&2; return 5; }
  case $st in WARMUP|ACTIVE|DRAINING) local h=0; held "$name" || h=$?; case $h in 0) fence revoke ;; 1) fence grant ;; *) false ;; esac ;; PLANNED|CLOSED|ABORTED) fence revoke ;; *) true ;; esac || { echo "ERROR RIGHTS_NOT_SET status $st, but the rights of the API do not match it: repeat the command" >&2; return 5; }
}
settled() { trap 'rc=$?; settle || { [[ $rc != 0 ]] || rc=5; }; exit $rc' EXIT; }
moved() { lock_held "$name"; move "$@"; }

decision=''; want_dates=''
if [[ "$cmd" == create ]]; then
  [[ $# == 5 || $# == 6 ]] || die 'usage: period.sh create <name> <starts_at> <scan_end> <drain_end> [warmup_from]' 2
  s=$(date -u -d "$3" +%FT%TZ) && e=$(date -u -d "$4" +%FT%TZ) && d=$(date -u -d "$5" +%FT%TZ) && w=$(date -u -d "${6:-$s - 2 hours}" +%FT%TZ) || die BAD_DATE 2
  want_dates="$w $s $e $d"
fi
case $cmd in
create|warmup|activate|adopt|drain|resume|cancel|discard|close|abort|archive) lock_period "$name"
  # A register that recover.sh has not finished may still miss a database: nothing goes on before the same recovery is repeated.
  [[ "$(db_comment "$app")" != 'unfinished recover.sh'* ]] || die RECOVERY_NOT_FINISHED
  [[ ! "$cmd" =~ ^(warmup|activate|drain)$ ]] || { h=0; held "$name" || h=$?; [[ $h != 0 ]] || die WRITE_HOLD_USE_RESUME; }
  [[ ! "$cmd" =~ ^(create|warmup|activate|adopt|drain|resume)$ ]] || preflight "$cmd" "$name" ;;
esac
note=$decision
case $cmd in
init)
  kind=$(sq -d "$app" -c 'select kind from crypto_app.environment' 2>/dev/null) || kind=''
  want=${2:-$kind}; [[ "$want" == isolated || "$want" == operational ]] || die 'usage: period.sh init <isolated|operational>' 2
  [[ -z "$kind" || "$kind" == "$want" ]] || die "ENVIRONMENT_IS_$kind"
  [[ "$want" != isolated ]] || isolated
  sq -d postgres -f db/roles.sql
  [[ "$(sq -d postgres -v d="$app" <<<"select count(*) from pg_database where datname=:'d'")" == 1 ]] || sq -d postgres -v d="$app" <<<"create database :\"d\" owner crypto_owner"
  db/migrate.sh "$app" app
  [[ -n "$kind" ]] || sq -d "$app" -v k="$want" <<<"insert into crypto_app.environment(kind) values(:'k')" ;;
create)
  # The row comes first. A database that exists without a row is not ours and is never touched.
  a -v s="$s" -v e="$e" -v d="$d" -v w="$w" -v g="${GIT_SHA:-}" -v v="${STRATEGY_VERSION:-FIX}" -v o="$note" <<'S' || die CREATE_REFUSED
set role crypto_owner;
begin;
select set_config('p.n',:'name',true),set_config('p.v',concat_ws('|',:'w',:'s',:'e',:'d'),true) \g /dev/null
do $$declare q crypto_app.periods; v text[]:=string_to_array(current_setting('p.v'),'|');begin
 perform pg_advisory_xact_lock(72151,3);
 select * into q from crypto_app.periods where name=current_setting('p.n');
 if found then
 if (q.warmup_from,q.starts_at,q.scan_end,q.drain_end) is distinct from (v[1]::timestamptz,v[2]::timestamptz,v[3]::timestamptz,v[4]::timestamptz) then raise exception 'PERIOD_EXISTS_WITH_OTHER_DATES';end if;
 if q.status<>'PLANNED' then raise exception 'PERIOD_EXISTS_AS_%',q.status;end if;
 else
 if exists(select from pg_database where datname='crypto_'||current_setting('p.n')) then raise exception 'DATABASE_EXISTS';end if;
 if v[2]::timestamptz<=clock_timestamp() then raise exception 'START_IN_THE_PAST';end if;
 end if;
end$$;
insert into crypto_app.periods(name,database,warmup_from,starts_at,scan_end,drain_end,git_sha,strategy_version) values(:'name','crypto_'||:'name',:'w',:'s',:'e',:'d',nullif(:'g',''),:'v') on conflict(name) do nothing;
insert into crypto_app.period_log(name,to_status,note) select :'name','PLANNED',:'o' where :'o'<>'' and not exists(select from crypto_app.period_log where name=:'name');
commit;
S
  [[ "$(a <<<"select count(*) from pg_database where datname='crypto_'||:'name'")" == 1 ]] || sq -d postgres -c "create database \"crypto_$name\" owner crypto_owner" || die CREATE_DATABASE
  db/migrate.sh "crypto_$name" period
  p -v warmup_from="$w" -v starts_at="$s" -v scan_end="$e" -v drain_end="$d" -f db/period.sql || die PERIOD
  [[ -z "$note" || "$(p <<<"$hash_sql")" == "$allowed_config" ]] || die 'CONFIG_DIFFERS the created configuration is not the approved one; discard the period'
  verify; fence revoke # until warmup nobody writes, also when the register were wrong
  a -v h="$(p <<<"$hash_sql")" <<<"set role crypto_owner; update crypto_app.periods set prepared_at=coalesce(prepared_at,clock_timestamp()),config_hash=:'h' where name=:'name' and status='PLANNED'"
  echo "OK created $name" ;;
check) verify; [[ "$(p <<<"$hash_sql")" == "$(a <<<"select config_hash from crypto_app.periods where name=:'name'")" ]] || die CONFIG_CHANGED; echo "OK $name $(status) $(facts)" ;;
warmup)
  [[ "$(status)" == WARMUP ]] || { at PLANNED; "$0" check "$name" >/dev/null; }
  settled; [[ "$(status)" == WARMUP ]] || fence grant
  moved PLANNED WARMUP "$note" ;;
activate)
  [[ "$(status)" == ACTIVE ]] || { at WARMUP; "$0" check "$name" >/dev/null; f=$(facts)
    [[ "$(is "$f" "(j->>'last_monitor') in ('OK:0','EMPTY:0') and (j->>'delayed')::boolean is false")" == t ]] || { echo "$f" >&2; die MONITOR_NOT_PROVEN; }; }
  settled; fence grant # a cancel that was killed may have left the API closed
  moved WARMUP ACTIVE "$note" ;;
cancel) # the Scanner may have been published by mistake: only an untouched period goes back
  [[ "$(status)" == PLANNED ]] || { at WARMUP; settled; fence revoke; quiet; f=$(facts); [[ "$(is "$f" "$clean")" == t ]] || { echo "$f" >&2; die PERIOD_NOT_EMPTY; }; }
  settled; moved WARMUP PLANNED ;;
discard) moved PLANNED DISCARDED "${3:-}" ;;
drain) settled; moved ACTIVE DRAINING ;;
resume)
  [[ "${3:-}" == --decision && ${#4} -ge 10 ]] || die DECISION_REQUIRED 2
  st=$(status); [[ "$st" =~ ^(PLANNED|WARMUP|ACTIVE|DRAINING)$ ]] || die "STATUS_IS_${st:-NONE}_NOTHING_TO_RESUME" # PLANNED stays closed until its warmup
  h=0; held "$name" || h=$?; [[ $h != 2 ]] || die TARGET_CONNECT
  settled; if [[ $h == 0 ]]; then
    # The note is written before the hold ends. The comment of the database is the hold itself; settle gives the rights after it.
    a -v s="$st" -v o="resumed after recovery: $4" <<<"set role crypto_owner; insert into crypto_app.period_log(name,from_status,to_status,note) select :'name',:'s',:'s',:'o' where not exists(select from crypto_app.period_log where name=:'name' and note=:'o' and at>clock_timestamp()-interval '1 hour')"
    lock_held "$name"; sq -d postgres -c "comment on database \"crypto_$name\" is '$(db_comment "crypto_$name" | sed 's/^finished/resumed/')'"; echo "RESUMED $st"
  else echo "ALREADY_RESUMED $st"; fi ;;
close)
  decision=''; [[ "${3:-}" != --decision ]] || { decision=${4:-}; [[ ${#decision} -ge 10 ]] || die DECISION_TOO_SHORT; }
  if [[ "$(status)" != CLOSED ]]; then
    at DRAINING; settled; fence revoke; quiet; f=$(facts)
    if [[ "$(is "$f" "$finished")" != t && -z "$decision" ]]; then
      echo "$f" >&2; die PERIOD_NOT_FINISHED; fi
    lock_held "$name"
    # The numbers stay as they are. Only the owner's decision and the facts at that moment are recorded.
    a -v f="$f" -v o="$decision" <<<"set role crypto_owner; begin; update crypto_app.periods set close_facts=:'f',owner_decision=nullif(:'o','') where name=:'name' and status='DRAINING'; select crypto_app.move(:'name','DRAINING','CLOSED',nullif(:'o','')); commit"
  else settled; echo ALREADY_CLOSED; fi ;;
abort) # nothing is closed, calculated or corrected: open positions stay open in the record
  [[ "${3:-}" == --decision && ${#4} -ge 10 ]] || die DECISION_REQUIRED 2
  st=$(status); [[ "$st" =~ ^(ACTIVE|DRAINING|ABORTED)$ ]] || die "STATUS_IS_${st}_NOT_ACTIVE"
  settled; if [[ "$st" == ABORTED ]]; then echo ALREADY_ABORTED; else
    fence revoke; quiet; f=$(facts); lock_held "$name"
    a -v s="$st" -v f="$f" -v o="$4" <<<"set role crypto_owner; begin; update crypto_app.periods set close_facts=:'f',owner_decision=:'o' where name=:'name' and status=:'s'; select crypto_app.move(:'name',:'s','ABORTED',:'o'); commit"; fi ;;
adopt) # called by db/restore_period.sh after every check of the restored data; nothing is calculated or corrected
  [[ $# == 6 || ( $# == 8 && "$7" == --decision && ${#8} -ge 10 ) ]] || die 'usage: period.sh adopt <name> <starts_at> <scan_end> <drain_end> <warmup_from> [--decision "text of 10 or more"]' 2
  s=$(date -u -d "$3" +%FT%TZ) && e=$(date -u -d "$4" +%FT%TZ) && d=$(date -u -d "$5" +%FT%TZ) && w=$(date -u -d "$6" +%FT%TZ) || die BAD_DATE 2
  archived_dates "$name" "$s" "$e" "$d" "$w"
  comment=$(db_comment "crypto_$name"); [[ "$comment" =~ ^(verified|finished)\ restore_period\.sh\ archive=([0-9a-f]{64})$ ]] || die NOT_A_VERIFIED_RESTORE
  sha=${BASH_REMATCH[2]}
  [[ "$(p <<<"select count(*) from ops.migrations where source='restored'")" == 1 ]] || die NOT_A_RESTORED_DATABASE
  # What the engine itself recorded and planned. Nothing here comes from the arguments.
  [[ "$(p <<'S'
set timezone='UTC';
select concat_ws(' ',(select since_at from crypto_b7.schedule_origin where kind='scan')-interval '2 minutes',(select since_at from crypto_b7.schedule_origin where kind='monitor')-interval '5 minutes',
 min(due) filter(where kind='monitor')-interval '5 minutes',max(due) filter(where kind='monitor')+interval '55 minutes',count(*) filter(where kind='scan'),count(*) filter(where kind='monitor')) from crypto_b7.tech3_slots
S
  )" == "$(p -v s="$s" -v e="$e" <<<"set timezone='UTC'; select concat_ws(' ',:'s'::timestamptz,:'s'::timestamptz,:'s'::timestamptz,:'e'::timestamptz,(select count(*) from generate_series(:'s'::timestamptz,:'e'::timestamptz-interval '1 hour',interval '2 hours') h where extract(hour from h at time zone 'UTC') between 8 and 22),(extract(epoch from :'e'::timestamptz-:'s'::timestamptz)/3600)::int)")" ]] || die DATES_DIFFER_FROM_ARCHIVE
  f=$(facts); [[ "$(is "$f" "$finished")" == t || -n "${8:-}" ]] || { echo "$f" >&2; die PERIOD_NOT_FINISHED; }
  p -v s="$s" -v e="$e" -v d="$d" -v w="$w" <<'S' || die ADOPT_REFUSED
set role crypto_owner; begin; set local timezone='UTC';
insert into ops.period(name,warmup_from,starts_at,scan_end,drain_end,origin) values(:'name',:'w',:'s',:'e',:'d','restored') on conflict do nothing;
select set_config('p.v',concat_ws('|',:'name',:'w',:'s',:'e',:'d'),true) \g /dev/null
do $$declare v text[]:=string_to_array(current_setting('p.v'),'|');begin
 if not exists(select from ops.period where (name,warmup_from,starts_at,scan_end,drain_end,origin)=(v[1],v[2]::timestamptz,v[3]::timestamptz,v[4]::timestamptz,v[5]::timestamptz,'restored')) then raise exception 'OTHER_PERIOD_IN_DATABASE';end if;
end$$;
commit;
S
  fence revoke; lock_held "$name" # closed for writing before it is known to anyone
  a -v s="$s" -v e="$e" -v d="$d" -v w="$w" -v f="$f" -v x="$sha" -v o="${8:-}" -v h="$(p <<<"$hash_sql")" -v g="${GIT_SHA:-}" <<'S' || die ADOPT_REFUSED
set role crypto_owner; begin;
insert into crypto_app.periods(name,database,warmup_from,starts_at,scan_end,drain_end,origin,status,prepared_at,close_facts,owner_decision,config_hash,git_sha,archive_sha)
 values(:'name','crypto_'||:'name',:'w',:'s',:'e',:'d','restored','CLOSED',clock_timestamp(),:'f',nullif(:'o',''),:'h',nullif(:'g',''),:'x') on conflict(name) do nothing;
insert into crypto_app.period_log(name,to_status,note) select :'name','CLOSED','restored from the portable archive' where not exists(select from crypto_app.period_log where name=:'name');
select set_config('p.v',concat_ws('|',:'name',:'w',:'s',:'e',:'d',:'x'),true) \g /dev/null
do $$declare v text[]:=string_to_array(current_setting('p.v'),'|');begin
 if not exists(select from crypto_app.periods where (name,warmup_from,starts_at,scan_end,drain_end,origin,archive_sha)=(v[1],v[2]::timestamptz,v[3]::timestamptz,v[4]::timestamptz,v[5]::timestamptz,'restored',v[6]) and status in ('CLOSED','ARCHIVED')) then raise exception 'PERIOD_EXISTS_WITH_OTHER_DATA';end if;
end$$;
commit;
S
  echo "OK adopted $name" ;;
archive)
  if [[ "$(status)" != ARCHIVED ]]; then
    at CLOSED; need pg_dump pg_restore; t="crypto_verify_$name"; tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
    # A left-over copy of an interrupted run carries this marker; a database without it is never dropped.
    if [[ "$(sq -d postgres -v t="$t" <<<"select count(*) from pg_database where datname=:'t'")" == 1 ]]; then
      [[ "$(sq -d postgres -v t="$t" <<<"select shobj_description(oid,'pg_database') from pg_database where datname=:'t'")" == 'temporary copy of period.sh' ]] || die VERIFY_DATABASE_EXISTS
      sq -d postgres -c "drop database \"$t\""; fi
    sq -d postgres -c "create database \"$t\" owner crypto_owner" -c "comment on database \"$t\" is 'temporary copy of period.sh'"
    export PGDATABASE="crypto_$name"; manifest '.' yes > "$tmp/before"; pg_dump -Fc -f "$tmp/dump"
    pg_restore --exit-on-error --single-transaction -d "$t" "$tmp/dump" || die RESTORE
    (export PGDATABASE=$t; manifest '.' yes) > "$tmp/copy"; manifest '.' yes > "$tmp/after"
    [[ -s "$tmp/before" ]] && cmp -s "$tmp/before" "$tmp/copy" && cmp -s "$tmp/before" "$tmp/after" || die MANIFEST_DIFFERS
    sq -d postgres -c "drop database \"$t\""; unset PGDATABASE
    # Rights are the protection; the read-only default is a second line. Open connections of the API are ended.
    fence revoke
    sq -d postgres -c "revoke connect on database \"crypto_$name\" from crypto_api" -c "alter database \"crypto_$name\" set default_transaction_read_only=on" \
      -c "select pg_terminate_backend(pid) from pg_stat_activity where datname='crypto_$name' and usename in ('crypto_api','crypto_report')" >/dev/null
  fi
  moved CLOSED ARCHIVED ;;
list) a -F ' ' <<<"select name,status,to_char(starts_at at time zone 'UTC','YYYY-MM-DD HH24:MI'),to_char(scan_end at time zone 'UTC','YYYY-MM-DD HH24:MI'),to_char(drain_end at time zone 'UTC','YYYY-MM-DD HH24:MI') from crypto_app.periods order by starts_at" ;;
*) die 'unknown command' 2 ;;
esac
