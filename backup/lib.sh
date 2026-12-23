# Shared by all backup scripts. Connection settings come from libpq (PGSERVICEFILE, PGPASSFILE or PG* variables).
# Nothing here prints a connection string, a password or a key.
set -Eeuo pipefail
umask 077
die() { echo "ERROR $1" >&2; exit "${2:-1}"; }
need() { for c in "$@"; do command -v "$c" >/dev/null || die "MISSING_TOOL_$c"; done; }
backup_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# The target of a restore must be a separate database without a single user object. Anything unclear stops before the first change.
require_empty_target() {
  local r; [[ -n "${PGDATABASE:-}" ]] || die TARGET_DATABASE_MISSING 2
  r=$(psql -XqAt -v ON_ERROR_STOP=1 -c "select current_setting('server_version_num')::int/10000||' '||(current_database()=\$n\$$PGDATABASE\$n\$)||' '||(current_database() in ('postgres','template0','template1'))||' '||pg_is_in_recovery()||' '||current_setting('transaction_read_only')") || die TARGET_CONNECT
  [[ "$r" == 17\ * ]] || die SERVER_NOT_17
  [[ "$r" == '17 true false false off' ]] || die TARGET_NOT_SUITABLE
  r=$(psql -XqAt -v ON_ERROR_STOP=1 -f "$backup_dir/target_empty.sql") || die TARGET_CHECK
  [[ "$r" == empty ]] || { echo "target holds: ${r:-unknown}" >&2; die TARGET_NOT_EMPTY; }
}
# The output directory of an archive: real path, no visible checkout above it, and the token of host_check.sh for what a container cannot see.
require_private_output() { # require_private_output <directory>; sets out_real
  local d
  [[ -d "$1" ]] || die OUTPUT_NOT_A_DIRECTORY 2
  out_real=$(cd -P -- "$1" && pwd -P) || die OUTPUT_NOT_A_DIRECTORY 2
  d=$out_real
  while :; do
    [[ ! -e "$d/.git" && ! -L "$d/.git" ]] && [[ ! ( -e "$d/HEAD" && -d "$d/objects" && -d "$d/refs" ) ]] || die OUTPUT_INSIDE_GIT 2
    [[ "$d" != / ]] || break
    d=$(dirname -- "$d")
  done
  [[ "${ARCHIVE_DIR_TOKEN:-}" =~ ^[0-9a-f]{32}$ && -f "$out_real/.crypto-ai-archive" && "$(cat "$out_real/.crypto-ai-archive")" == "$ARCHIVE_DIR_TOKEN" \
     && -z "$(find "$out_real/.crypto-ai-archive" -mmin +1440)" ]] || die OUTPUT_NOT_VERIFIED_ON_HOST 2
}
# rclone writes a refreshed access token back to its configuration. The secret stays mounted read-only; each run works on a private copy.
rclone_session() { # rclone_session <private temporary directory>
  [[ -s "${RCLONE_CONFIG:-}" ]] || return 1
  cp -- "$RCLONE_CONFIG" "$1/rclone.conf" && chmod 0600 "$1/rclone.conf" && export RCLONE_CONFIG="$1/rclone.conf"
}
# One read-only snapshot shared by every dump and by the manifest.
snapshot_open() {
  coproc SNAP { psql -XqAt -v ON_ERROR_STOP=1 2>"$1"; }
  snap_in=${SNAP[1]}; snap_out=${SNAP[0]}; snap_pid=$SNAP_PID
  echo "begin isolation level repeatable read read only; set local lock_timeout='10s'; set local idle_in_transaction_session_timeout=0; select pg_export_snapshot();" >&"$snap_in" || die DB_CONNECT
  IFS= read -r -t 60 SNAPSHOT <&"$snap_out" || die DB_CONNECT
  [[ "$SNAPSHOT" =~ ^[0-9A-F]+-[0-9A-F]+-[0-9]+$ ]] || die SNAPSHOT
}
snapshot_close() { # The dumps are only valid if the snapshot was still held at the end.
  echo "select 'held'; commit; \\q" >&"$snap_in" || die SNAPSHOT_LOST
  local r; IFS= read -r -t 60 r <&"$snap_out" || die SNAPSHOT_LOST
  [[ "$r" == held ]] || die SNAPSHOT_LOST
  wait "$snap_pid" || die SNAPSHOT_LOST
}
manifest() { # manifest <schema regex> <reports yes|no> [snapshot]
  { [[ -z "${3:-}" ]] || printf "begin isolation level repeatable read read only; set transaction snapshot '%s';\n" "$3"
    cat "$backup_dir/manifest.sql"; } | PGOPTIONS='-c statement_timeout=0' psql -XqAt -v ON_ERROR_STOP=1 -v schemas="$1" -v reports="$2" -f -
}
inventory() { # inventory <schema regex> [snapshot]: roles, owners, privileges, RLS, policies and extensions
  { [[ -z "${2:-}" ]] || printf "begin isolation level repeatable read read only; set transaction snapshot '%s';\n" "$2"
    cat "$backup_dir/inventory.sql"; } | PGOPTIONS='-c statement_timeout=0' psql -XqAt -v ON_ERROR_STOP=1 -v schemas="$1" -f -
}
# inventory_complete <inventory> <manifest>: every kind is present, every archived table is described and nothing was cut off.
inventory_complete() {
  local k n
  [[ "$(tail -1 "$1")" == "end $(($(wc -l < "$1")-1))" ]] || return 1
  for k in role extension 'owner schema' 'owner table' 'grant table' rls; do grep -q "^$k " "$1" || return 1; done
  n=$(grep -c '^table ' "$2")
  [[ $n -gt 0 && "$(sed -n 's/^rls \([^ ]*\) .*/\1/p' "$1" | grep -cxFf <(sed -n 's/^table \([^ ]*\) .*/\1/p' "$2"))" == "$n" ]]
}
# dump_encrypted <out.age> <pg_dump arguments>: the plain dump never reaches the disk; its table of contents is checked on the way.
dump_encrypted() {
  local out=$1; shift
  pg_dump -Fc --lock-wait-timeout=10s "$@" \
    | tee >(pg_restore -l > "$out.toc" 2>/dev/null; cat >/dev/null) \
    | age -R "$AGE_RECIPIENTS" -o "$out.part" || { rm -f "$out.part" "$out.toc"; return 1; }
  for _ in 1 2 3 4 5; do grep -q '^; Selected TOC' "$out.toc" && break; sleep 0.2; done
  grep -q '^; Selected TOC' "$out.toc" || { rm -f "$out.part"; return 1; }
  rm -f "$out.toc"; mv "$out.part" "$out"
}
