# Shared by the suites. They run inside a throwaway PostgreSQL 17 container that db/tests/run.sh starts; never against a real server.
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."; . db/tools/source.sh
[[ "${THROWAWAY:-}" == yes && "$PGHOST" == 127.0.0.1 ]] || { echo 'run this through db/tests/run.sh' >&2; exit 2; }
export LC_ALL=C DATA_CLASS=test; tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT; trap 'echo "FAIL $0 line $LINENO"' ERR; n=0
pass() { n=$((n+1)); echo "ok $n $1"; }
finish() { echo "ALL PASS $n"; }
expect() { # expect <text> <name> <command...>: must fail, with exactly this reason
  local text=$1 name=$2 out; shift 2
  if out=$("$@" 2>&1); then echo "FAIL: $name did not fail: $out"; exit 1; fi
  grep -q -- "$text" <<<"$out" || { echo "FAIL: $name: $out"; exit 1; }; pass "$name → $text"; }
eq() { [[ "$2" == "$3" ]] || { echo "FAIL: $1: expected '$3', got '$2'"; exit 1; }; pass "$1"; }
live_fingerprint() { psql -Xq -v ON_ERROR_STOP=1 -d "$1" -f db/live/fingerprint.sql | cmp - db/live/fingerprint.txt; }
new_db() { q -d postgres -f db/roles.sql; q -d postgres -c "drop database if exists $1" -c "create database $1 owner crypto_owner" 2>/dev/null; db/migrate.sh "$1" period >/dev/null; }
