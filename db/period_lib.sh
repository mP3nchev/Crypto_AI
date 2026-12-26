# Shared by period.sh and restore_period.sh: the check before every change, and one operation at a time for each period. Needs backup/lib.sh.
app=${APP_DATABASE:-crypto_app}
sq() { psql -XqAt -v ON_ERROR_STOP=1 "$@"; }
hash_sql=$(cat "$(dirname "${BASH_SOURCE[0]}")/config_hash.sql") # fingerprint of the configuration in a period database; ops/cutover.mjs reads the same file
utc() { date -u -d "$1" +%FT%TZ; }

# server_facts: "<crypto_backup can log in> <connected through this machine only>". The entry point of an operational server has a backup role.
server_facts() { sq -d postgres <<<"select coalesce((select rolcanlogin from pg_roles where rolname='crypto_backup'),false)||' '||(coalesce(host(inet_server_addr()),'127.0.0.1') in ('127.0.0.1','::1'))"; }
isolated() { [[ "$(server_facts)" == 'false true' ]] || die TARGET_NOT_ISOLATED; }

# preflight <operation> <name>: runs before the first change, also when a finished command is repeated.
#   isolated     the server is a throwaway: loopback only, no backup role. New periods hold synthetic data only (DATA_CLASS=test).
#                An archive may be restored without a proof, because that restore is what gives the proof.
#   operational  DATA_CLASS=real always. Writing needs guard.sh ready. RESTORE_MODE=recovery allows a restore after a disaster with
#                guard.sh config only. A restored period is always closed for writing, so this never starts trading.
preflight() {
  local op=$1 n=$2 class=${DATA_CLASS:-real} kind mode=${RESTORE_MODE:-normal} need=config
  [[ "$class" == test || "$class" == real ]] || die DATA_CLASS_UNKNOWN
  [[ "$mode" == normal || ( "$mode" == recovery && "$op" =~ ^(restore|adopt)$ ) ]] || die RESTORE_MODE_UNKNOWN
  kind=$(sq -d "$app" -c 'select kind from crypto_app.environment' 2>/dev/null) || die TARGET_UNKNOWN
  case $kind in
  isolated)
    isolated
    [[ "$op" =~ ^(restore|adopt)$ ]] && return
    [[ "$class" == test ]] || die MODE_CONFLICT
    DATA_CLASS=test DATABASE="crypto_$n" backup/guard.sh config >/dev/null || die MODE_CONFLICT ;;
  operational)
    [[ "$class" == real ]] || die MODE_CONFLICT
    [[ "$op" == create || "$mode" == recovery ]] || need=ready
    # Before anything is written the proven copy has to hold every registered period, also the archived and the aborted ones (F67-08).
    local all=() list; if [[ "$op" =~ ^(warmup|activate|drain|resume)$ ]]; then list=$(registered) || die REGISTER_NOT_READ; mapfile -t all <<<"$list"; [[ "${all[0]}" == "$app" ]] || die REGISTER_NOT_READ; [[ " ${all[*]} " == *" crypto_$n "* ]] || die PERIOD_NOT_PREPARED; fi # an error of the query is not a short list (F67R-05)
    DATA_CLASS=real DATABASE="crypto_$n" backup/guard.sh $need "${all[@]}" >/dev/null || die BACKUP_NOT_READY
    decision=''; case $op in create) permit prepare "$n" ;; warmup|activate) permit start "$n"; approved_config "$n" ;; esac ;;
  *) die TARGET_UNKNOWN ;;
  esac
}

registered() { echo "$app"; sq -d "$app" -c "select database from crypto_app.periods where status<>'DISCARDED' and prepared_at is not null order by 1"; }

# permit <stage> <name>: on an operational server the decision of ops/gate.mjs (GATE) and the line of the owner (APPROVAL) come before the first change
# (F67-07). The same rules, for the same conditions (gate_conditions.json, F67R-04), as "permit" in ops/gate.mjs, in SQL, because there is no Node next to the database. Prints nothing; sets $decision to the sha256.
# Images and workflows are checked by ops/cutover.mjs and ops/routing.sh.
permit() {
  local stage=$1 n=$2 out line
  [[ -s "${GATE:-}" && -s "${APPROVAL:-}" ]] || die "NOT_ALLOWED no decision for $stage"
  out=$(sq -d "$app" -v asked="$(cat "$(dirname "${BASH_SOURCE[0]}")/gate_conditions.json")" -v j="$(cat "$GATE")" -v s="$stage" -v n="$n" -v w="${want_dates:-}" -v g="${GIT_SHA:-}" <<'S'
set timezone='UTC';
with d as (select :'j'::jsonb j), k as (select * from unnest(array['environment','project','host','period','warmup_from','starts_at','scan_end','drain_end','git_sha','config_hash','image_postgres','image_api','image_dashboard','image_backup','workflow_scanner','workflow_monitor','workflow_skipped']) with ordinality x(k,o)),
r as (select encode(sha256(convert_to(string_agg(k||'='||(j->'release'->>k),E'\n' order by o),'UTF8')),'hex') sha,count(*) filter(where jsonb_typeof(j->'release'->k)='string' and j->'release'->>k<>'' and j->'release'->>k !~ '\s') n from d,k),
c as (select count(*) n,count(*) filter(where x->'result'='"GO"') ok,jsonb_agg(jsonb_build_array(x->'id',x->'stage') order by o) list from d,jsonb_array_elements(j->'conditions') with ordinality t(x,o)),
-- What is used: the arguments of "create", otherwise the row of the register.
u as (select coalesce((select concat_ws(' ',to_char(warmup_from,'YYYY-MM-DD"T"HH24:MI:SS"Z"'),to_char(starts_at,'YYYY-MM-DD"T"HH24:MI:SS"Z"'),to_char(scan_end,'YYYY-MM-DD"T"HH24:MI:SS"Z"'),to_char(drain_end,'YYYY-MM-DD"T"HH24:MI:SS"Z"')) from crypto_app.periods where name=:'n' and :'s'<>'prepare'),:'w') dates,
 case when :'s'='prepare' then :'g' else (select git_sha from crypto_app.periods where name=:'n') end git,(select config_hash from crypto_app.periods where name=:'n' and :'s'<>'prepare') config,
 '^\d{4}-\d\d-\d\dT\d\d:\d\d(:\d\d(\.\d+)?)?(Z|\+00:00)$' utc)
select case when j->>'kind' is distinct from 'gate' or j->>'stage' is distinct from :'s' then 'no decision for '||:'s'
 when j->'synthetic' is distinct from 'false' then 'the decision is simulated'
 when j->>'decision' is distinct from 'GO' or c.n=0 or c.ok<>c.n then 'the decision is not GO'
 when c.list is distinct from (:'asked'::jsonb)->:'s' then 'the decision does not have the conditions of its stage'
 when j->'go' is distinct from to_jsonb(c.n) or j->'all' is distinct from to_jsonb(c.n) then 'the decision is not GO'
 when r.n<>17 or j->>'release_sha' is distinct from r.sha or j->'period' is distinct from j->'release'->'period' or j->'environment' is distinct from j->'release'->'environment' then 'the decision contradicts itself'
 when j->'release'->>'environment'<>'operational' or j->'release'->>'period'<>:'n' then 'the decision is for another period'
 when (j->>'at' ~ u.utc and j->>'expires_at' ~ u.utc) is not true then 'the decision is not in force'
 when ((j->>'at')::timestamptz<=clock_timestamp() and (j->>'expires_at')::timestamptz>=clock_timestamp() and (j->>'expires_at')::timestamptz-(j->>'at')::timestamptz between interval '1 millisecond' and interval '24 hours') is not true then 'the decision is not in force'
 when u.dates is distinct from concat_ws(' ',j->'release'->>'warmup_from',j->'release'->>'starts_at',j->'release'->>'scan_end',j->'release'->>'drain_end') then 'the decision is for other dates'
 when u.git is distinct from j->'release'->>'git_sha' then 'the decision is for another revision'
 when :'s'<>'prepare' and u.config is distinct from j->'release'->>'config_hash' then 'the decision is for another configuration'
 else 'OK '||r.sha||' '||(j->'release'->>'config_hash') end from d,r,c,u
S
  ) || die 'NOT_ALLOWED the decision is not readable'
  [[ "$out" =~ ^OK\ ([0-9a-f]{64})\ ([0-9a-f]{32})$ ]] || die "NOT_ALLOWED ${out:-the decision is not readable}"
  allowed_config=${BASH_REMATCH[2]}; line="APPROVED ${stage^^} $n ${BASH_REMATCH[1]}"
  tr -d '\r' < "$APPROVAL" | grep -qxF "$line" || die "NOT_ALLOWED the written approval of the owner is missing: $line"
  decision="decision $(sha256sum < "$GATE" | cut -d' ' -f1)"
}
# The configuration that is really in the period database now, not only the one that the register noted when it was created. Asked with the decision and
# again directly before the change of the status; without a decision (isolated) there is nothing to compare with.
approved_config() { [[ -z "${decision:-}" || "$(sq -d "crypto_$1" -c "$hash_sql")" == "$allowed_config" ]] || die 'CONFIG_DIFFERS the configuration in the database is not the approved one'; }

# One operation at a time for each period, from the first check to the last change, across both databases. The lock belongs to a session
# of its own. Every child process holds its input open, so after kill -9 the lock ends together with the last statement that was running.
lock_key() { echo "72152 and objid=(hashtext('$1')&2147483647)::oid"; }
lock_period() { # lock_period <name>
  local i
  if [[ -n "${PERIOD_LOCK:-}" ]]; then lock_held "$1"; return; fi # taken by restore_period.sh for its call of adopt
  lock_dir=$(mktemp -d)
  exec {lock_fd}> >(exec psql -XqAt -v ON_ERROR_STOP=1 -d postgres > "$lock_dir/out" 2>&1)
  echo "set lock_timeout='${LOCK_WAIT:-120s}'; select pg_advisory_lock(72152,hashtext('$1')&2147483647) \\g /dev/null
select 'pid '||pg_backend_pid();" >&"$lock_fd"
  for i in $(seq 1300); do
    if grep -q '^pid ' "$lock_dir/out"; then PERIOD_LOCK=$(sed -n 's/^pid //p' "$lock_dir/out"); export PERIOD_LOCK; rm -rf "$lock_dir"; return; fi
    ! grep -q 'ERROR\|FATAL\|could not' "$lock_dir/out" || break; sleep 0.1; done
  rm -rf "$lock_dir"; die ANOTHER_OPERATION_IS_RUNNING; }
lock_held() { # asked again directly before the last change
  [[ "$PERIOD_LOCK" =~ ^[0-9]+$ && "$(sq -d postgres -c "select count(*) from pg_locks where locktype='advisory' and granted and pid=$PERIOD_LOCK and classid=$(lock_key "$1")")" == 1 ]] || die LOCK_LOST; }

# archived_dates <name> <starts_at> <scan_end> <drain_end> <warmup_from>: the arguments are the dates of db/archived_periods.txt
archived_dates() {
  local want; want=$(awk -v n="$1" '$1==n {print $2,$3,$4,$5}' db/archived_periods.txt)
  [[ -n "$want" ]] || die PERIOD_NOT_IN_ARCHIVED_PERIODS
  [[ "$want" == "$(utc "$5") $(utc "$2") $(utc "$3") $(utc "$4")" ]] || die DATES_DIFFER_FROM_ARCHIVED_PERIODS
}
# The comment of a restored database: its state and the archive. Only "unfinished" or "verified", and only without a row in the register, may be replaced.
archive_sha() { sha256sum < "$1/SHA256SUMS" | cut -d' ' -f1; }
# Databases that recover.sh has brought back stay closed for writing until "period.sh resume": their comment says so, on the server itself.
held() { local c; c=$(db_comment "crypto_$1") && [[ -n "$c" ]] || return 2; [[ "$c" == *finished\ recover.sh* ]]; } # 2: the server did not answer
db_comment() { sq -d postgres -c "select coalesce(shobj_description(oid,'pg_database'),'-') from pg_database where datname='$1'"; }
set_comment() { sq -d postgres -c "comment on database \"$1\" is '$2 restore_period.sh archive=$3'"; }
