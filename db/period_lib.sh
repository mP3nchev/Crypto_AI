# Shared by period.sh and restore_period.sh: the check before every change, and one operation at a time for each period. Needs backup/lib.sh.
app=${APP_DATABASE:-crypto_app}
sq() { psql -XqAt -v ON_ERROR_STOP=1 "$@"; }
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
    DATA_CLASS=real DATABASE="crypto_$n" backup/guard.sh $need >/dev/null || die BACKUP_NOT_READY ;;
  *) die TARGET_UNKNOWN ;;
  esac
}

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
db_comment() { sq -d postgres -c "select coalesce(shobj_description(oid,'pg_database'),'-') from pg_database where datname='$1'"; }
set_comment() { sq -d postgres -c "comment on database \"$1\" is '$2 restore_period.sh archive=$3'"; }
