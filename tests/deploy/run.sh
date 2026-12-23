#!/usr/bin/env bash
# Starts the whole func stack on this machine with throwaway secrets and checks isolation, limits, persistence and restore.
#   tests/deploy/run.sh   (needs crypto-ai-{api,dashboard,backup}:dev)
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
export COMPOSE_PROJECT_NAME=ci-crypto-$$ INSTANCE=ci$$ DATABASE=crypto_func INTERNAL_BIND=172.17.0.1:18099 N8N_LIKE=ci-n8n-$$ AGE_RECIPIENT='' TEST_KEY=yes DATA_CLASS=test BACKUP_REMOTE='' REQUIRE_OFFSITE=false
export IMAGE_POSTGRES IMAGE_API=crypto-ai-api:dev IMAGE_DASHBOARD=crypto-ai-dashboard:dev IMAGE_BACKUP=crypto-ai-backup:dev PUBLIC_HOST=example.invalid
IMAGE_POSTGRES=$(sed -n 's/^IMAGE_POSTGRES=//p' deploy/env.example)
export SECRETS_DIR; SECRETS_DIR=$(mktemp -d); n=0
dc() { docker compose -f deploy/compose.yaml "$@"; }
clean() { dc down -v --remove-orphans >/dev/null 2>&1 || true; docker network rm "$N8N_LIKE" >/dev/null 2>&1 || true; docker run --rm --user 0 -v "$SECRETS_DIR:/s" "$IMAGE_BACKUP" bash -c 'rm -rf /s/*' || true; rmdir "$SECRETS_DIR" || true; }
trap clean EXIT; trap 'echo "FAIL at line $LINENO"; dc ps -a; dc logs --tail 20' ERR
pass() { n=$((n+1)); echo "ok $n $1"; }
no() { if "$@" >/dev/null 2>&1; then echo "FAIL: succeeded: $*"; exit 1; fi; }
[[ $(wc -c < deploy/compose.yaml) -le 8192 ]]; pass 'fits in Docker Manager'
cfg=$(dc config --format json)
node -e '
const c=JSON.parse(process.argv[1]).services,bad=[];
for(const [k,s] of Object.entries(c)){
 if((s.ports||[]).some(p=>!/^172[.]17[.]/.test(p.host_ip)||p.target!==8081||k!=="api"))bad.push(k+" publishes a port"); if(!s.mem_limit)bad.push(k+" memory"); if(!s.read_only)bad.push(k+" writable");
 if(!s.cap_drop?.includes("ALL"))bad.push(k+" capabilities"); if(s.logging?.options?.["max-size"]!=="10m")bad.push(k+" logs");
 if(s.privileged||(s.volumes||[]).some(v=>/docker\.sock/.test(v.source)))bad.push(k+" privileged");
 if(s.restart!=="no"&&!s.healthcheck)bad.push(k+" health"); if(s.labels&&!(["api","dashboard"].includes(k)&&s.labels["traefik.enable"]==="false"))bad.push(k+" labels")}
if(Object.keys(c.postgres.networks).join()!=="db")bad.push("postgres networks");
if(bad.length){console.log(bad);process.exit(1)}' "$cfg"; pass 'only the internal API is bound, and only to the bridge; limits, health, log rotation, read-only, no capabilities'
r=$(PUBLIC=true PUBLIC_HOST=example.test docker compose -f deploy/compose.yaml config)
[[ $(grep -c "loadbalancer.server.port: \"8080\"" <<<"$r") == 2 && $(grep -c "traefik.enable: \"true\"" <<<"$r") == 2 ]]; [[ -z "$(grep -E "traefik.*(8081|INSTANCE)" <<<"$r" || true)" ]]; grep -q 'routers.crypto-web-.*rule: Host(`example.test`)$' <<<"$r"
[[ $(docker compose -f deploy/compose.yaml config | grep -c "traefik.enable: \"false\"") == 2 ]]; pass "Traefik routes only 8080, only when PUBLIC=true, with names of this environment"
no env DATA_CLASS= docker compose -f deploy/compose.yaml config; pass 'the class of data must be stated'
no env DATA_CLASS=real docker compose -p "$COMPOSE_PROJECT_NAME" -f deploy/compose.yaml run --rm --no-deps secrets
[[ -z "$(ls -A "$SECRETS_DIR")" ]]; pass 'DATA_CLASS=real with a test key stops before any file is created'
docker network create "$N8N_LIKE" >/dev/null
cid() { dc ps -q "$1"; }
dc up -d --wait --wait-timeout 90 postgres dashboard backup >/dev/null 2>&1
# As on a new server: the owner's login file, the register from db/period.sh, and only then the API.
password=$(head -c 24 /dev/urandom | base64 | tr -d '/+=\n')x; printf 'owner\n%s\n%s\n' "$password" "$password" | node api/tools/hash-password.mjs "$SECRETS_DIR.login" 2>/dev/null
docker run --rm -i --user 0 -v "$SECRETS_DIR:/s" "$IMAGE_BACKUP" bash -c 'cat > /s/api/login' < "$SECRETS_DIR.login"; rm -f "$SECRETS_DIR.login"; dc up secrets >/dev/null 2>&1
admin() { docker run --rm --network "${COMPOSE_PROJECT_NAME}_db" -v "$SECRETS_DIR/postgres:/p:ro" -v "$PWD:/repo:ro" -w /repo -e PGHOST=postgres -e PGUSER=postgres "$IMAGE_BACKUP" bash -c 'export PGPASSWORD=$(cat /p/superuser); "$@"' - "$@"; }
admin db/period.sh init operational >/dev/null; pass 'the register is created on a server with real roles'
dc up -d --wait --wait-timeout 90 api >/dev/null 2>&1; pass 'all services healthy'
peer() { docker run --rm --network "$N8N_LIKE" node:22-alpine "$@"; }
peer wget -qO- http://172.17.0.1:18099/healthz | grep -q '"database":true'; pass 'a container in another network, like n8n, reaches the internal API'
no peer wget -qO- http://172.17.0.1:18099/internal/v1/period; pass 'no token → refused'
docker run --rm --network "$N8N_LIKE" -v "$SECRETS_DIR/api:/s:ro" node:22-alpine sh -c 'wget -SO- --header "Authorization: Bearer $(cat /s/internal_token)" http://172.17.0.1:18099/internal/v1/period 2>&1 || true' | grep -q '409 Conflict'; pass 'correct token → accepted, and no period is live yet'
# Traefik runs in the network of the host, so its requests reach port 8080 from the gateway of the edge network, like these.
edge=$(docker inspect -f "{{(index .NetworkSettings.Networks \"${COMPOSE_PROJECT_NAME}_edge\").IPAddress}}" "$(cid api)")
web() { curl --noproxy '*' -s -m 10 -o /dev/null -w '%{http_code}' -H 'Origin: https://example.invalid' -H 'Content-Type: application/json' "$@"; }
try() { web -H "X-Forwarded-For: $1" --data-binary @- "http://$edge:8080/api/login" <<<"{\"username\":\"owner\",\"password\":\"$2\"}"; }
jar="$(mktemp)"; [[ "$(web -D "$jar" --data-binary @- "http://$edge:8080/api/login" <<<"{\"username\":\"owner\",\"password\":\"$password\"}")" == 204 ]]
cookie=$(sed -n 's/^set-cookie: \(__Host-crypto_session=[^;]*\);.*/\1/ip' "$jar"); rm -f "$jar"
[[ "$(web -H "Cookie: $cookie" "http://$edge:8080/api/session") $(web "http://$edge:8080/api/session") $(web -H "Cookie: $cookie" "http://$edge:8080/api/report") $(web "http://$edge:8080/internal/v1/period")" == '200 401 404 404' ]]; pass 'login with the file of the owner; no period yet; no internal route on 8080'
for i in 1 2 3 4 5; do [[ "$(try 10.1.1.1 wrong)" == 401 ]]; done; [[ "$(try 10.1.1.1 "$password") $(try 10.1.1.2 "$password")" == '429 204' ]]; pass 'the address of the visitor is taken from the proxy'
docker run --rm --network "${COMPOSE_PROJECT_NAME}_edge" node:22-alpine node -e '(async()=>{const o=[];for(let i=0;i<6;i++)o.push((await fetch("http://api:8080/api/login",{method:"POST",headers:{origin:"https://example.invalid","content-type":"application/json","x-forwarded-for":"10.3.3."+i},body:JSON.stringify({username:"owner",password:"wrong"})})).status);console.log(o.join())})()' | grep -qx '401,401,401,401,401,429'; pass 'another container cannot forge it'
[[ "$(docker inspect -f '{{.Config.User}} {{.HostConfig.ReadonlyRootfs}}' "$(cid api)")" == '1000:1000 true' ]]; pass 'the API is not root and its files are read-only'
pgip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$(dc ps -q postgres)"); no peer nc -z -w 2 "$pgip" 5432; no peer nc -z -w 2 172.17.0.1 5432; pass 'another network does not reach PostgreSQL'
host=$(hostname -I | tr ' ' '\n' | grep -vE '^172[.]1[78]|:|^$' | head -1); [[ -n "$host" ]]; no curl --noproxy '*' -s -m 2 "http://$host:18099/healthz"; no curl --noproxy '*' -s -m 2 http://127.0.0.1:18099/healthz; pass 'the internal port is closed on the other addresses of the host'
no docker run --rm --network "${COMPOSE_PROJECT_NAME}_db" node:22-alpine wget -T 3 -qO- http://1.1.1.1; pass 'database network has no way out'
[[ "$(PGPASSWORD='' docker exec "$(cid postgres)" psql -w -h postgres -U postgres -XAtc 'select 1' 2>&1 || true)" == *password* ]]; pass 'network login needs a password'
s() { docker exec "$(cid postgres)" psql -U postgres -h /var/run/postgresql -XAt -v ON_ERROR_STOP=1 -d "${2:-$DATABASE}" -c "$1"; }
[[ "$(s "select current_setting('server_version_num')::int/10000||' '||current_setting('timezone')||' '||datlocprovider::text||' '||pg_encoding_to_char(encoding)||' '||current_setting('data_checksums') from pg_database where datname=current_database()")" == '17 UTC i UTF8 on' ]]; pass 'PostgreSQL 17, UTC, ICU, UTF-8, checksums'
modes=$(docker run --rm --user 0 -v "$SECRETS_DIR:/s" "$IMAGE_BACKUP" find /s -type f -printf '%m\n' | sort -u); [[ "$modes" == 400 ]]; pass 'secret files are 0400'
sums=$(docker run --rm --user 0 -v "$SECRETS_DIR:/s" "$IMAGE_BACKUP" bash -c 'find /s -type f | sort | xargs sha256sum')
leak=$( { dc logs --no-color; docker inspect $(dc ps -aq); } 2>/dev/null); while read -r v; do [[ "$leak" != *"$v"* ]] || { echo 'FAIL: secret in logs or inspect'; exit 1; }; done < <(docker run --rm --user 0 -v "$SECRETS_DIR:/s" "$IMAGE_BACKUP" bash -c 'cat /s/postgres/superuser /s/postgres/crypto_api /s/postgres/crypto_report /s/api/internal_token /s/api/login; echo '"$password"'; cut -d: -f5 /s/backup/pgpass; tail -1 /s/backup/test.key'); pass 'no secret in logs or container metadata'
s "create schema crypto_selftest; create table crypto_selftest.t(id int primary key, v numeric); insert into crypto_selftest.t select i,i*1.1 from generate_series(1,1000) i; alter table crypto_selftest.t enable row level security" >/dev/null
dc up -d --force-recreate --wait --wait-timeout 90 postgres api dashboard backup >/dev/null 2>&1
[[ "$(s 'select count(*),sum(v) from crypto_selftest.t')" == '1000|550550.0' ]]; pass 'data survives new containers'
[[ "$sums" == "$(docker run --rm --user 0 -v "$SECRETS_DIR:/s" "$IMAGE_BACKUP" bash -c 'find /s -type f | sort | xargs sha256sum')" ]]; pass 'secrets are not overwritten'
docker exec "$(cid backup)" /opt/backup/backup.sh | grep -q 'offsite=no'; docker exec "$(cid backup)" /opt/backup/health.sh | grep -q LOCAL_ONLY; for i in $(seq 30); do peer wget -qO- http://172.17.0.1:18099/healthz | grep -q '"backup":"LOCAL_ONLY"' && break; [[ $i != 30 ]]; sleep 1; done; pass 'backup from the service, marked LOCAL_ONLY, also in /healthz'
s 'create database restore_test' postgres >/dev/null
docker run --rm --network "${COMPOSE_PROJECT_NAME}_db" -v "$SECRETS_DIR/postgres:/p:ro" -v "$SECRETS_DIR/backup:/b:ro" -v "crypto_backup_$INSTANCE:/state:ro" -e STATE_DIR=/state -e PGHOST=postgres -e PGUSER=postgres -e PGDATABASE=restore_test "$IMAGE_BACKUP" bash -c 'export PGPASSWORD=$(cat /p/superuser); /opt/backup/restore.sh latest /b/test.key crypto_func' | grep -q 'match=yes'; pass 'restore into an empty database'
no docker exec "$(cid backup)" psql -h postgres -U crypto_backup -d crypto_func -Xc 'insert into crypto_selftest.t values (0,0)'; pass 'backup role cannot write'
echo "ALL PASS $n"
