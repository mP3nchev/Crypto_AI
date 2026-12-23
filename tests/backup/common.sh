# Shared setup: two throwaway PostgreSQL 17 containers, synthetic data and throwaway keys.
# Proves the scripts, not a real archive or a real off-site copy.
set -Eeuo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
img=${1:?}; pg=$(sed -n 's/^FROM \(postgres:17[^ ]*\).*/\1/p' deploy/backup/Dockerfile); p=cait$$; n=0
work=$(mktemp -d); chmod 0777 "$work"
clean() { docker rm -f $p-src $p-dst >/dev/null 2>&1 || true; docker network rm $p >/dev/null 2>&1 || true; docker run --rm -v "$work:/w" --user 0 "$img" bash -c 'rm -rf /w/*' || true; rm -rf "$work"; }
trap clean EXIT; trap 'echo "FAIL at line $LINENO"' ERR
docker network create $p >/dev/null
start() { docker run -d --name "$p-$1" --network $p --network-alias "$1" -e POSTGRES_PASSWORD=x -e POSTGRES_INITDB_ARGS='--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8' "$pg" >/dev/null
  for _ in $(seq 60); do docker exec "$p-$1" psql -h 127.0.0.1 -U postgres -Xqc 'select 1' >/dev/null 2>&1 && return; sleep 0.5; done; return 1; }
start src & start dst & wait %1; wait %2
run() { local h=$1; shift; docker run --rm --network $p -v "$PWD:/repo:ro" -v "$work:/w" -w /repo -e PGHOST="$h" -e PGUSER=postgres -e PGPASSWORD=x -e PGDATABASE="${DB:-b8_test}" \
  -e ANY_MINUTE=1 -e AGE_RECIPIENTS="${RCPT:-/w/key.pub}" -e STATE_DIR=/w/state -e DATABASES="${DBS:-b8_test}" -e REMOTE="${REM-}" -e RCLONE_CONFIG=/w/rclone.conf -e REQUIRE_OFFSITE="${REQ:-true}" -e NOW="${NOW:-}" -e DATA_CLASS="${CLASS-test}" -e BACKUP_SECRETS=/w/sec -e ARCHIVE_DIR_TOKEN="${TOKEN:-}" "$img" "$@"; }
pass() { n=$((n+1)); echo "ok $n $1"; }
expect() { # expect <text> <name> <command...>: must fail with exactly this reason
  local text=$1 name=$2 out; shift 2
  if out=$("$@" 2>&1); then echo "FAIL: $name did not fail"; exit 1; fi
  grep -q -- "$text" <<<"$out" || { echo "FAIL: $name: $out"; exit 1; }; pass "$name → $text"; }
fresh() { DB=postgres run dst psql -Xq -c "drop database if exists $1" -c "create database $1" 2>/dev/null; }
sql() { run "$1" psql -XqAt -v ON_ERROR_STOP=1 -c "$2"; }

run src bash -c 'mkdir -p /w/state /w/sec /w/drive/crypto-ai/test; age-keygen -o /w/key 2>/dev/null; age-keygen -y /w/key > /w/key.pub; age-keygen -o /w/other 2>/dev/null; printf "[t]\ntype = alias\nremote = /w/drive\n" > /w/rclone.conf'
run src bash -c 'set -e; psql -Xqd postgres -c "create database b8_test"; sed "s/^do .*LOCAL_B8_TEST_ONLY.*$//" batch9/setup.sql | sed "s#^\\\\ir \.\./#\\\\i #" | psql -Xq -v ON_ERROR_STOP=1; psql -Xq -c "insert into crypto_b2.access_guard values (encode(sha256(\$\$d\$\$),\$\$hex\$\$),now()+interval \$\$2 hours\$\$)"; for f in batch9/upgrade.sql batch9/windows.sql batch9/tech.sql batch10/shadow.sql tests/backup/seed.sql; do psql -Xq -v ON_ERROR_STOP=1 -f $f; done' >/dev/null 2>"$work/build.log" || { tail -5 "$work/build.log"; exit 1; }
DB=postgres run src psql -Xqc 'create database legacy'; DB=legacy run src psql -Xq -f tests/backup/seed_legacy.sql
pass 'synthetic Supabase-like sources'

