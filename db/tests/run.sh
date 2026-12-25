#!/usr/bin/env bash
# M2-09: all database tests, the same locally and in CI. Needs Docker, Node 22 and psql.
#   db/tests/run.sh [suite ...]        default: all, one container each, in parallel
# A suite counts only when it exits with 0, prints ALL PASS and has made at least the number of checks written here.
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
declare -A checks=([baseline]=26 [rights]=52 [migrations]=29 [equal]=9 [equal_full]=9 [skip]=52 [period]=87 [first_scan]=22 [batches]=11 [restore]=59 [admin]=145 [settle]=14 [recover]=53)
order=(baseline rights migrations equal equal_full skip period first_scan batches restore admin settle recover); [[ $# == 0 ]] || order=("$@")
img=${TEST_IMAGE:-crypto-ai-backup:dev}; logs=$(mktemp -d); id=dbt$$
trap 'for s in "${order[@]}"; do docker rm -f "$id-$s" >/dev/null 2>&1 || true; done; rm -rf "$logs"' EXIT
docker image inspect "$img" >/dev/null 2>&1 || docker build -q -f deploy/backup/Dockerfile -t "$img" . >/dev/null
one() {
  local s=$1 c="$id-$1"
  docker run -d --name "$c" -p 127.0.0.1::5432 -v "$PWD:/repo:ro" -w /repo -e THROWAWAY=yes -e PGHOST=127.0.0.1 -e PGUSER=postgres -e POSTGRES_PASSWORD=x -e PGPASSWORD=x \
    -e POSTGRES_INITDB_ARGS='--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8' --entrypoint docker-entrypoint.sh "$img" postgres -c timezone=UTC -c fsync=off -c listen_addresses='*' >/dev/null
  for i in $(seq 120); do docker exec "$c" psql -Xqc 'select 1' >/dev/null 2>&1 && break; [[ $i != 120 ]] || { docker logs "$c"; return 1; }; sleep 0.5; done
  docker exec "$c" bash "${SUITE_DIR:-db/tests}/$s.sh" || return 1
  if [[ $s == batches ]]; then # the Batch 8 replay is a Node program that calls psql
    PGHOST=127.0.0.1 PGPORT=$(docker port "$c" 5432/tcp | head -1 | sed 's/.*://') PGUSER=postgres PGPASSWORD=x PGDATABASE=b8_test_2 node batch8/test.cjs || return 1
  fi
}
declare -A pid; for s in "${order[@]}"; do [[ -n "${checks[$s]:-}" ]] || { echo "unknown suite $s"; exit 2; }; (one "$s") > "$logs/$s" 2>&1 & pid[$s]=$!; done
bad=0; total=0
for s in "${order[@]}"; do
  rc=0; wait "${pid[$s]}" || rc=$?
  echo "== $s"; cat "$logs/$s"
  n=$(sed -n 's/^ALL PASS \([0-9]*\)$/\1/p' "$logs/$s"); ok=$(grep -c '^ok ' "$logs/$s" || true)
  if [[ $rc == 0 && -n "$n" && "$n" == "$ok" && "$n" -ge ${checks[$s]} ]] && { [[ $s != batches ]] || grep -q '^IT13 synthetic replay' "$logs/$s"; }; then total=$((total+n)); else echo "SUITE FAILED: $s (exit $rc, ${n:-0} of ${checks[$s]} checks)"; bad=$((bad+1)); fi
done
echo "TOTAL passed=$total failed_suites=$bad"; [[ $bad == 0 ]]
