# Rebuilds the running system from the historical batch files, in the order in which it was built. Throwaway PostgreSQL 17 only.
# Used by build_baseline.sh and by the tests. Source it from the repository root.
set -Eeuo pipefail
q() { psql -XqAt -v ON_ERROR_STOP=1 "$@"; }
build_source() { # build_source <database b8_test...>: drops and rebuilds that database
  local db=$1 f
  [[ "$db" =~ ^b8_test[0-9_]*$ && "${PGHOST:-}" == 127.0.0.1 ]] || { echo 'SOURCE: only b8_test* at 127.0.0.1' >&2; return 1; }
  [[ "$(q -d postgres -c "select current_setting('server_version_num')::int/10000")" == 17 ]] || { echo 'SOURCE: needs PostgreSQL 17' >&2; return 1; }
  q -d postgres -c "drop database if exists $db" -c "create database $db" 2>/dev/null
  # The two Supabase roles belong to the whole server; every other line of setup.sql is used unchanged.
  q -d postgres -c "do \$\$begin create role anon; exception when duplicate_object then null; end\$\$" -c "do \$\$begin create role authenticated; exception when duplicate_object then null; end\$\$"
  sed -E '/^create role (anon|authenticated);$/d; s#^\\ir \.\./#\\i #' batch9/setup.sql | q -d "$db" -f - >/dev/null
  q -d "$db" -c "insert into crypto_b2.access_guard values (encode(sha256('dummy'),'hex'),now()+interval '2 hours')"
  for f in batch9/upgrade.sql batch9/windows.sql batch9/tech.sql batch10/shadow.sql; do q -d "$db" -f "$f" >/dev/null; done
}
