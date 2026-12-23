#!/usr/bin/env bash
# Starts the whole func stack on this machine with throwaway secrets and checks isolation, limits, persistence and restore.
#   tests/deploy/run.sh   (needs crypto-ai-{api,dashboard,backup}:dev)
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
export COMPOSE_PROJECT_NAME=ci-crypto-$$ INSTANCE=ci$$ DATABASE=crypto_func N8N_NETWORK=ci-n8n-$$ API_ALIAS=crypto-api-func AGE_RECIPIENT='' TEST_KEY=yes BACKUP_REMOTE='' REQUIRE_OFFSITE=false
export IMAGE_POSTGRES IMAGE_API=crypto-ai-api:dev IMAGE_DASHBOARD=crypto-ai-dashboard:dev IMAGE_BACKUP=crypto-ai-backup:dev PUBLIC_HOST=example.invalid
IMAGE_POSTGRES=$(sed -n 's/^IMAGE_POSTGRES=//p' deploy/env.example)
export SECRETS_DIR; SECRETS_DIR=$(mktemp -d); n=0
dc() { docker compose -f deploy/compose.yaml "$@"; }
clean() { dc down -v --remove-orphans >/dev/null 2>&1 || true; docker network rm "$N8N_NETWORK" >/dev/null 2>&1 || true; docker run --rm --user 0 -v "$SECRETS_DIR:/s" "$IMAGE_BACKUP" bash -c 'rm -rf /s/*' || true; rmdir "$SECRETS_DIR" || true; }
trap clean EXIT; trap 'echo "FAIL at line $LINENO"; dc ps -a; dc logs --tail 20' ERR
pass() { n=$((n+1)); echo "ok $n $1"; }
no() { if "$@" >/dev/null 2>&1; then echo "FAIL: succeeded: $*"; exit 1; fi; }
[[ $(wc -c < deploy/compose.yaml) -le 8192 ]]; pass 'fits in Docker Manager'
cfg=$(dc config --format json)
node -e '
const c=JSON.parse(process.argv[1]).services,bad=[];
for(const [k,s] of Object.entries(c)){
 if(s.ports)bad.push(k+" publishes a port"); if(!s.mem_limit)bad.push(k+" memory"); if(!s.read_only)bad.push(k+" writable");
 if(!s.cap_drop?.includes("ALL"))bad.push(k+" capabilities"); if(s.logging?.options?.["max-size"]!=="10m")bad.push(k+" logs");
 if(s.privileged||(s.volumes||[]).some(v=>/docker\.sock/.test(v.source)))bad.push(k+" privileged");
 if(s.restart!=="no"&&!s.healthcheck)bad.push(k+" health"); if(s.labels)bad.push(k+" labels")}
if(Object.keys(c.postgres.networks).join()!=="db")bad.push("postgres networks");
if(bad.length){console.log(bad);process.exit(1)}' "$cfg"; pass 'no ports, limits, health, log rotation, read-only, no capabilities'
docker compose -f deploy/compose.yaml -f deploy/compose.tls.yaml config | grep -q 'loadbalancer.server.port: "8080"'; [[ -z "$(grep -vE '^#' deploy/compose.tls.yaml | grep 8081 || true)" ]]; pass 'TLS overlay routes only 8080'
docker network create "$N8N_NETWORK" >/dev/null
dc up -d --wait --wait-timeout 90 postgres api dashboard backup >/dev/null 2>&1; pass 'all services healthy'
cid() { dc ps -q "$1"; }
peer() { docker run --rm --network "$N8N_NETWORK" node:22-alpine "$@"; }
peer wget -qO- http://crypto-api-func:8081/healthz | grep -q '"database":true'; pass 'n8n network reaches the internal API'
no peer wget -qO- http://crypto-api-func:8081/internal/v1/ping; pass 'no token → refused'
docker run --rm --network "$N8N_NETWORK" -v "$SECRETS_DIR/api:/s:ro" node:22-alpine sh -c 'wget -qO- --header "Authorization: Bearer $(cat /s/internal_token)" http://crypto-api-func:8081/internal/v1/ping' | grep -q pong; pass 'correct token → accepted'
no peer nc -z -w 2 postgres 5432; pass 'n8n network does not reach PostgreSQL'
no docker run --rm --network "${COMPOSE_PROJECT_NAME}_db" node:22-alpine wget -T 3 -qO- http://1.1.1.1; pass 'database network has no way out'
[[ "$(PGPASSWORD='' docker exec "$(cid postgres)" psql -w -h postgres -U postgres -XAtc 'select 1' 2>&1 || true)" == *password* ]]; pass 'network login needs a password'
s() { docker exec "$(cid postgres)" psql -U postgres -h /var/run/postgresql -XAt -v ON_ERROR_STOP=1 -d "${2:-$DATABASE}" -c "$1"; }
[[ "$(s "select current_setting('server_version_num')::int/10000||' '||current_setting('timezone')||' '||datlocprovider::text||' '||pg_encoding_to_char(encoding)||' '||current_setting('data_checksums') from pg_database where datname=current_database()")" == '17 UTC i UTF8 on' ]]; pass 'PostgreSQL 17, UTC, ICU, UTF-8, checksums'
modes=$(docker run --rm --user 0 -v "$SECRETS_DIR:/s" "$IMAGE_BACKUP" find /s -type f -printf '%m\n' | sort -u); [[ "$modes" == 400 ]]; pass 'secret files are 0400'
sums=$(docker run --rm --user 0 -v "$SECRETS_DIR:/s" "$IMAGE_BACKUP" bash -c 'find /s -type f | sort | xargs sha256sum')
leak=$( { dc logs --no-color; docker inspect $(dc ps -aq); } 2>/dev/null); while read -r v; do [[ "$leak" != *"$v"* ]] || { echo 'FAIL: secret in logs or inspect'; exit 1; }; done < <(docker run --rm --user 0 -v "$SECRETS_DIR:/s" "$IMAGE_BACKUP" bash -c 'cat /s/postgres/superuser /s/api/internal_token; cut -d: -f5 /s/backup/pgpass; tail -1 /s/backup/test.key'); pass 'no secret in logs or container metadata'
s "create schema crypto_selftest; create table crypto_selftest.t(id int primary key, v numeric); insert into crypto_selftest.t select i,i*1.1 from generate_series(1,1000) i; alter table crypto_selftest.t enable row level security" >/dev/null
dc up -d --force-recreate --wait --wait-timeout 90 postgres api dashboard backup >/dev/null 2>&1
[[ "$(s 'select count(*),sum(v) from crypto_selftest.t')" == '1000|550550.0' ]]; pass 'data survives new containers'
[[ "$sums" == "$(docker run --rm --user 0 -v "$SECRETS_DIR:/s" "$IMAGE_BACKUP" bash -c 'find /s -type f | sort | xargs sha256sum')" ]]; pass 'secrets are not overwritten'
docker exec "$(cid backup)" /opt/backup/backup.sh | grep -q 'offsite=no'; docker exec "$(cid backup)" /opt/backup/health.sh | grep -q LOCAL_ONLY; pass 'backup from the service, marked LOCAL_ONLY'
s 'create database restore_test' postgres >/dev/null
docker run --rm --network "${COMPOSE_PROJECT_NAME}_db" -v "$SECRETS_DIR/postgres:/p:ro" -v "$SECRETS_DIR/backup:/b:ro" -v "crypto_backup_$INSTANCE:/state:ro" -e STATE_DIR=/state -e PGHOST=postgres -e PGUSER=postgres -e PGDATABASE=restore_test "$IMAGE_BACKUP" bash -c 'export PGPASSWORD=$(cat /p/superuser); /opt/backup/restore.sh latest /b/test.key crypto_func' | grep -q 'match=yes'; pass 'restore into an empty database'
no docker exec "$(cid backup)" psql -h postgres -U crypto_backup -d crypto_func -Xc 'insert into crypto_selftest.t values (0,0)'; pass 'backup role cannot write'
echo "ALL PASS $n"
