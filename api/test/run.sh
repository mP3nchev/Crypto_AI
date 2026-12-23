#!/usr/bin/env bash
# Tests of the API against a real PostgreSQL 17 with the real migrations. Needs Docker, Node 22 and `npm ci` in api/.
#   api/test/run.sh [contract|access|openapi|limits|load ...]     default: all, each with its own server, in parallel
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
suites=("$@"); [[ $# -gt 0 ]] || suites=(contract access openapi limits load)
img=${TEST_IMAGE:-crypto-ai-backup:dev}; tmp=$(mktemp -d); id=apit$$
trap 'for s in "${suites[@]}"; do docker rm -f "$id-$s" >/dev/null 2>&1 || true; done; rm -rf "$tmp"' EXIT
docker image inspect "$img" >/dev/null 2>&1 || docker build -q -f deploy/backup/Dockerfile -t "$img" . >/dev/null
(cd api && npm run -s build)
one() {
  local s=$1 c="$id-$1" port; port=$(node -e 'const s=require("net").createServer().listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})')
  docker run -d --name "$c" -p "127.0.0.1:$port:5432" -v "$PWD:/repo:ro" -w /repo -e THROWAWAY=yes -e PGHOST=127.0.0.1 -e PGUSER=postgres -e POSTGRES_PASSWORD=x -e PGPASSWORD=x \
    -e POSTGRES_INITDB_ARGS='--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8' --entrypoint docker-entrypoint.sh "$img" postgres -c timezone=UTC -c fsync=off -c max_connections=20 -c listen_addresses='*' >/dev/null
  for i in $(seq 120); do docker exec "$c" psql -Xqc 'select 1' >/dev/null 2>&1 && break; [[ $i != 120 ]] || { docker logs "$c"; return 1; }; sleep 0.5; done
  docker exec "$c" bash api/test/setup.sh "$s" || return 1
  TEST_DB_PORT=$port TEST_CONTAINER=$c node --test --test-reporter=spec --test-timeout=$([[ $s == load ]] && echo 180000 || echo 60000) "api/test/$s.test.ts"
}
declare -A pid; for s in "${suites[@]}"; do one "$s" > "$tmp/$s" 2>&1 & pid[$s]=$!; done
bad=0; for s in "${suites[@]}"; do wait "${pid[$s]}" || bad=1; echo "== $s"; cat "$tmp/$s"; grep -q '^ℹ pass [1-9]' "$tmp/$s" && grep -q '^ℹ skipped 0' "$tmp/$s" || bad=1; done
[[ $bad == 0 ]] && echo 'API ALL PASS'
