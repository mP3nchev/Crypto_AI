# Shared by all backup scripts. Connection settings come from libpq (PGSERVICEFILE, PGPASSFILE or PG* variables).
# Nothing here prints a connection string, a password or a key.
set -Eeuo pipefail
umask 077
die() { echo "ERROR $1" >&2; exit "${2:-1}"; }
need() { for c in "$@"; do command -v "$c" >/dev/null || die "MISSING_TOOL_$c"; done; }
backup_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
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
