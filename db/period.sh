#!/usr/bin/env bash
# M2-06: life of a period. Each period has its own database; balance and positions are never carried over.
#   period.sh init
#   period.sh create <name> <starts_at> <scan_end> <drain_end> [warmup_from]    new database, PLANNED
#   period.sh check <name>       read only
#   period.sh warmup <name>      PLANNED -> WARMUP    the Monitor works in the new database
#   period.sh activate <name>    WARMUP -> ACTIVE     only after a successful Monitor; allows the Scanner
#   period.sh cancel <name>      WARMUP -> PLANNED    the Scanner never started
#   period.sh discard <name>     PLANNED -> DISCARDED frees the dates; the database stays
#   period.sh drain <name>       ACTIVE -> DRAINING   after the last scan
#   period.sh close <name> [--decision "text"]         DRAINING -> CLOSED
#   period.sh adopt <name> <starts_at> <scan_end> <drain_end> <warmup_from> [--decision "text"]   a restored database, as CLOSED
#   period.sh archive <name>     CLOSED -> ARCHIVED   after a verified restore; read-only
#   period.sh list
# Connection: PG* of a superuser. Databases cannot share a transaction, so each command first makes the period database safe and changes
# the register last, in one transaction. After an interruption the status is the old one and the same command is repeated.
set -Eeuo pipefail
cd "$(dirname "$0")/.."; . backup/lib.sh
app=${APP_DATABASE:-crypto_app}; cmd=${1:-}; name=${2:-}
sq() { psql -XqAt -v ON_ERROR_STOP=1 "$@"; }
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

# When close or cancel stops before the status has changed, the API gets its rights back. After a kill -9 the same command is repeated.
reopen() { trap 'rc=$?; [[ $rc == 0 || "$(status)" != '"$1"' ]] || fence grant || echo "ERROR the API is still closed: repeat the command" >&2' EXIT; }

case $cmd in
init)
  sq -d postgres -f db/roles.sql
  [[ "$(sq -d postgres -v d="$app" <<<"select count(*) from pg_database where datname=:'d'")" == 1 ]] || sq -d postgres -v d="$app" <<<"create database :\"d\" owner crypto_owner"
  db/migrate.sh "$app" app ;;
create)
  [[ $# == 5 || $# == 6 ]] || die 'usage: period.sh create <name> <starts_at> <scan_end> <drain_end> [warmup_from]' 2
  s=$(date -u -d "$3" +%FT%TZ) && e=$(date -u -d "$4" +%FT%TZ) && d=$(date -u -d "$5" +%FT%TZ) && w=$(date -u -d "${6:-$s - 2 hours}" +%FT%TZ) || die BAD_DATE 2
  # The row comes first. A database that exists without a row is not ours and is never touched.
  a -v s="$s" -v e="$e" -v d="$d" -v w="$w" -v g="${GIT_SHA:-}" -v v="${STRATEGY_VERSION:-FIX}" <<'S' || die CREATE_REFUSED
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
commit;
S
  [[ "$(a <<<"select count(*) from pg_database where datname='crypto_'||:'name'")" == 1 ]] || sq -d postgres -c "create database \"crypto_$name\" owner crypto_owner" || die CREATE_DATABASE
  db/migrate.sh "crypto_$name" period
  p -v warmup_from="$w" -v starts_at="$s" -v scan_end="$e" -v drain_end="$d" -f db/period.sql || die PERIOD
  verify
  a -v h="$(p <<<"$hash_sql")" <<<"set role crypto_owner; update crypto_app.periods set prepared_at=coalesce(prepared_at,clock_timestamp()),config_hash=:'h' where name=:'name' and status='PLANNED'"
  echo "OK created $name" ;;
check) verify; [[ "$(p <<<"$hash_sql")" == "$(a <<<"select config_hash from crypto_app.periods where name=:'name'")" ]] || die CONFIG_CHANGED; echo "OK $name $(status) $(facts)" ;;
warmup)
  [[ "$(status)" == WARMUP ]] || { at PLANNED; "$0" check "$name" >/dev/null; [[ "${DATA_CLASS:-real}" == test ]] || backup/guard.sh ready || die BACKUP_NOT_READY; fence grant; }
  move PLANNED WARMUP ;;
activate)
  [[ "$(status)" == ACTIVE ]] || { at WARMUP; "$0" check "$name" >/dev/null; f=$(facts)
    [[ "$(is "$f" "(j->>'last_monitor') in ('OK:0','EMPTY:0') and (j->>'delayed')::boolean is false")" == t ]] || { echo "$f" >&2; die MONITOR_NOT_PROVEN; }; }
  move WARMUP ACTIVE ;;
cancel) # the Scanner may have been published by mistake: only an untouched period goes back
  [[ "$(status)" == PLANNED ]] || { at WARMUP; reopen WARMUP; fence revoke; quiet; f=$(facts); [[ "$(is "$f" "$clean")" == t ]] || { echo "$f" >&2; die PERIOD_NOT_EMPTY; }; }
  move WARMUP PLANNED ;;
discard) move PLANNED DISCARDED "${3:-}" ;;
drain) move ACTIVE DRAINING ;;
close)
  decision=''; [[ "${3:-}" != --decision ]] || { decision=${4:-}; [[ ${#decision} -ge 10 ]] || die DECISION_TOO_SHORT; }
  if [[ "$(status)" != CLOSED ]]; then
    at DRAINING; reopen DRAINING; fence revoke; quiet; f=$(facts)
    if [[ "$(is "$f" "$finished")" != t && -z "$decision" ]]; then
      echo "$f" >&2; die PERIOD_NOT_FINISHED; fi
    # The numbers stay as they are. Only the owner's decision and the facts at that moment are recorded.
    a -v f="$f" -v o="$decision" <<<"set role crypto_owner; begin; update crypto_app.periods set close_facts=:'f',owner_decision=nullif(:'o','') where name=:'name' and status='DRAINING'; select crypto_app.move(:'name','DRAINING','CLOSED',nullif(:'o','')); commit"
  else echo ALREADY_CLOSED; fi ;;
adopt) # called by db/restore_period.sh after every check of the restored data; nothing is calculated or corrected
  [[ $# == 6 || ( $# == 8 && "$7" == --decision && ${#8} -ge 10 ) ]] || die 'usage: period.sh adopt <name> <starts_at> <scan_end> <drain_end> <warmup_from> [--decision "text of 10 or more"]' 2
  s=$(date -u -d "$3" +%FT%TZ) && e=$(date -u -d "$4" +%FT%TZ) && d=$(date -u -d "$5" +%FT%TZ) && w=$(date -u -d "$6" +%FT%TZ) || die BAD_DATE 2
  [[ "$(p <<<"select count(*) from ops.migrations where source='restored'")" == 1 ]] || die NOT_A_RESTORED_DATABASE
  f=$(facts); [[ "$(is "$f" "$finished")" == t || -n "${8:-}" ]] || { echo "$f" >&2; die PERIOD_NOT_FINISHED; }
  p -v s="$s" -v e="$e" -v d="$d" -v w="$w" <<'S' || die ADOPT_REFUSED
set role crypto_owner; begin; set local timezone='UTC';
insert into ops.period(name,warmup_from,starts_at,scan_end,drain_end,origin) values(:'name',:'w',:'s',:'e',:'d','restored') on conflict do nothing;
select set_config('p.v',concat_ws('|',:'name',:'w',:'s',:'e',:'d'),true) \g /dev/null
do $$declare v text[]:=string_to_array(current_setting('p.v'),'|');begin
 if not exists(select from ops.period where (name,warmup_from,starts_at,scan_end,drain_end,origin)=(v[1],v[2]::timestamptz,v[3]::timestamptz,v[4]::timestamptz,v[5]::timestamptz,'restored')) then raise exception 'OTHER_PERIOD_IN_DATABASE';end if;
 -- The engine wrote the origin itself: other dates would describe another period.
 if (select array_agg(since_at order by kind) from crypto_b7.schedule_origin) is distinct from array[v[3]::timestamptz+interval '5 minutes',v[3]::timestamptz+interval '2 minutes'] then raise exception 'DATES_DIFFER_FROM_SCHEDULE_ORIGIN';end if;
end$$;
commit;
S
  a -v s="$s" -v e="$e" -v d="$d" -v w="$w" -v f="$f" -v o="${8:-}" -v h="$(p <<<"$hash_sql")" -v g="${GIT_SHA:-}" <<'S' || die ADOPT_REFUSED
set role crypto_owner; begin;
insert into crypto_app.periods(name,database,warmup_from,starts_at,scan_end,drain_end,origin,status,prepared_at,close_facts,owner_decision,config_hash,git_sha)
 values(:'name','crypto_'||:'name',:'w',:'s',:'e',:'d','restored','CLOSED',clock_timestamp(),:'f',nullif(:'o',''),:'h',nullif(:'g','')) on conflict(name) do nothing;
insert into crypto_app.period_log(name,to_status,note) select :'name','CLOSED','restored from the portable archive' where not exists(select from crypto_app.period_log where name=:'name');
select set_config('p.v',concat_ws('|',:'name',:'w',:'s',:'e',:'d'),true) \g /dev/null
do $$declare v text[]:=string_to_array(current_setting('p.v'),'|');begin
 if not exists(select from crypto_app.periods where (name,warmup_from,starts_at,scan_end,drain_end,origin)=(v[1],v[2]::timestamptz,v[3]::timestamptz,v[4]::timestamptz,v[5]::timestamptz,'restored') and status in ('CLOSED','ARCHIVED')) then raise exception 'PERIOD_EXISTS_WITH_OTHER_DATES';end if;
end$$;
commit;
S
  fence revoke; echo "OK adopted $name" ;;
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
  move CLOSED ARCHIVED ;;
list) a -F ' ' <<<"select name,status,to_char(starts_at at time zone 'UTC','YYYY-MM-DD HH24:MI'),to_char(scan_end at time zone 'UTC','YYYY-MM-DD HH24:MI'),to_char(drain_end at time zone 'UTC','YYYY-MM-DD HH24:MI') from crypto_app.periods order by starts_at" ;;
*) die 'unknown command' 2 ;;
esac
