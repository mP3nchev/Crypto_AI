#!/usr/bin/env bash
# One server from nothing to disaster and back, on this machine, with synthetic data and keys made here (M6-07, M6-08, M7-02, M7-03, M7-05):
# the real compose stack, a real Traefik with HTTPS, an old Dashboard, the archive of an old period, a new period, the address switched and given back,
# then the server is destroyed with its secrets and built again from the downloaded encrypted copy.
#   tests/cutover/server.sh   (needs crypto-ai-{api,dashboard,backup}:dev)
set -Eeuo pipefail
cd "$(dirname "$0")/../.."; id=$$; w=$(mktemp -d); n=0; img=crypto-ai-backup:dev; HOST=crypto-$id.test; PORT=$((20000 + id % 20000)); began=$(date +%s)
TRAEFIK=traefik:v3.6@sha256:31267173a15b4944e797a76ffd9c419707c8d8b32fe5b610f80cd0cfa05f372d
for x in COMPOSE_PROJECT_NAME INSTANCE DATABASE BACKUP_DATABASES PUBLIC PUBLIC_HOST DATA_CLASS; do unset $x; done
pass() { n=$((n+1)); echo "ok $n $1"; }
eq() { [[ "$2" == "$3" ]] || { echo "FAIL: $1: expected '$3', got '$2'"; exit 1; }; pass "$1"; }
no() { local text=$1 name=$2 out; shift 2; if out=$("$@" 2>&1); then echo "FAIL: $name did not fail: $out"; exit 1; fi; grep -q -- "$text" <<<"$out" || { echo "FAIL: $name: $out"; exit 1; }; pass "$name → $text"; }
use() { P=srv$1-$id; E=$w/$1/env; K=$w/$1/secrets; } # the server that the next commands are for
dc() { docker compose -f deploy/compose.yaml --env-file "$E" "$@"; }
root() { docker run --rm -i --user 0 --network none -v "$w:/w" "$img" bash -c "$1"; }
clean() { rc=$?; trap - ERR; [[ $rc == 0 ]] || { for c in $(docker ps -aq --filter "name=srv[ab]-$id"); do docker logs --tail 5 "$c" 2>&1 | cut -c1-300; done; }; for s in a b; do use $s; [[ ! -f "$E" ]] || dc down -v --remove-orphans >/dev/null 2>&1 || true; done; docker rm -fv srv-traefik-$id srv-old-$id srv-src-$id srv-proof-$id >/dev/null 2>&1 || true; root 'rm -rf /w/*' || true; rm -rf "$w"; exit $rc; }
trap clean EXIT; trap 'echo "FAIL at line $LINENO"' ERR
server() { # server <a|b> <address of the bridge>: directories and settings as in deploy/env.example, for real data; the owner's public key and rclone.conf come from outside
  use "$1"; mkdir -p "$K"; chmod 0755 "$w/$1"; root "mkdir -p /w/$1/secrets/backup; printf '[off]\ntype = alias\nremote = /state/offsite\n' > /w/$1/secrets/backup/rclone.conf; chown -R 999:999 /w/$1/secrets/backup; chmod 0700 /w/$1/secrets/backup; chmod 0400 /w/$1/secrets/backup/rclone.conf"
  sed -e "s#^COMPOSE_PROJECT_NAME=.*#COMPOSE_PROJECT_NAME=$P#; s#^INSTANCE=.*#INSTANCE=$1$id#; s#^SECRETS_DIR=.*#SECRETS_DIR=$K#; s#^INTERNAL_BIND=.*#INTERNAL_BIND=172.17.0.1:$2#; s#^IMAGE_API=.*#IMAGE_API=crypto-ai-api:dev#; s#^IMAGE_DASHBOARD=.*#IMAGE_DASHBOARD=crypto-ai-dashboard:dev#; s#^IMAGE_BACKUP=.*#IMAGE_BACKUP=$img#; s#^DATA_CLASS=.*#DATA_CLASS=real#; s#^AGE_RECIPIENT=.*#AGE_RECIPIENT=$pub#; s#^BACKUP_REMOTE=.*#BACKUP_REMOTE=off:crypto-ai/$1#; s#^PUBLIC_HOST=.*#PUBLIC_HOST=$HOST#; s#^BACKUP_DATABASES=.*#BACKUP_DATABASES=crypto_app#" deploy/env.example > "$E"; }
admin() { docker run --rm -i --network "${P}_db" -v "$K/postgres:/p:ro" -v "$K/backup:/b:ro" -v "crypto_backup_${P:3:1}$id:/state:ro" -v "$PWD:/repo:ro" -v "$w/in:/in:ro" -w /repo -e PGHOST=postgres -e PGUSER=postgres -e DATA_CLASS=real -e BACKUP_SECRETS=/b -e RCLONE_CONFIG=/b/rclone.conf -e REMOTE="off:crypto-ai/${P:3:1}" -e STATE_DIR=/state "$img" bash -c 'export PGPASSWORD=$(cat /p/superuser); "$@"' - "$@"; }
sql() { admin psql -XqAt -v ON_ERROR_STOP=1 -d "$1" -c "$2"; }
login_file() { printf 'owner\n%s\n%s\n' "$password" "$password" | node api/tools/hash-password.mjs "$w/login" 2>/dev/null; root "cat /w/login > /w/${P:3:1}/secrets/api/login; rm /w/login; chown 1000:1000 /w/${P:3:1}/secrets/api/login; chmod 0400 /w/${P:3:1}/secrets/api/login"; }
web() { curl --noproxy '*' -s -m 10 --resolve "$HOST:$PORT:127.0.0.1" --cacert "$w/in/cert.pem" "$@"; }
code() { web -o /dev/null -w '%{http_code}' "${@:2}" "https://$HOST:$PORT$1"; }
signed() { web -D "$w/jar" -o /dev/null -H "Origin: https://$HOST" -H 'Content-Type: application/json' --data-binary @- "https://$HOST:$PORT/api/login" <<<"{\"username\":\"owner\",\"password\":\"$password\"}"; cookie=$(sed -n 's/^set-cookie: \(__Host-crypto_session=[^;]*\);.*/\1/ip' "$w/jar"); [[ -n "$cookie" ]]; }
report() { web -H "Cookie: $cookie" "https://$HOST:$PORT/api/report?period=$1" | node -e 'const r=JSON.parse(require("fs").readFileSync(0));delete r.health;delete r.jobs;if(!r.stats)process.exit(1);console.log(JSON.stringify(r))' | sha256sum | cut -c1-16; }
routing() { COMPOSE_ENV=$E OLD_DASHBOARD=srv-old-$id OLD_TEXT='OLD DASHBOARD' PROBE=127.0.0.1:$PORT PROBE_CA=$w/in/cert.pem ops/routing.sh "$@"; }
backup() { docker exec "$(dc ps -q backup)" /opt/backup/backup.sh | tee "$w/backup"; grep -q 'offsite=yes$' "$w/backup"; } >/dev/null
download() { rm -rf "$w/in/copy"; mkdir -p "$w/in/copy"; docker cp -q "$(dc ps -q backup):/state/offsite/crypto-ai/${P:3:1}/." "$w/in/copy"; set_name=$(ls "$w/in/copy" | sort | tail -1); chmod -R a+rX "$w/in/copy"; }
databases() { sed -i "s/^BACKUP_DATABASES=.*/BACKUP_DATABASES=$1/" "$E"; dc up -d --no-deps --wait --wait-timeout 120 backup >/dev/null 2>&1; }

echo '== outside the server: key of the owner, certificate, the archive of the old period'
mkdir -p "$w/in"; docker run --rm --user 0 --network none -v "$w:/w" "$img" bash -c 'age-keygen -o /w/in/key 2>/dev/null; age-keygen -y /w/in/key > /w/pub; chmod 0644 /w/in/key /w/pub'; pub=$(cat "$w/pub"); password=$(head -c 24 /dev/urandom | base64 | tr -d '/+=\n')x
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$w/in/cert.key" -out "$w/in/cert.pem" -days 2 -subj "/CN=$HOST" -addext "subjectAltName=DNS:$HOST" 2>/dev/null
mkdir "$w/src"; chmod 0777 "$w/src"; docker run -d --name srv-src-$id --network none -v "$PWD:/repo:ro" -v "$w/src:/w" -w /repo -e THROWAWAY=yes -e PGHOST=127.0.0.1 -e PGUSER=postgres -e POSTGRES_PASSWORD=x -e PGPASSWORD=x -e TO=2026-12-18T10:00Z -e POSTGRES_INITDB_ARGS='--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8' --entrypoint docker-entrypoint.sh "$img" postgres -c timezone=UTC -c fsync=off -c listen_addresses='*' >/dev/null
for i in $(seq 120); do docker exec srv-src-$id psql -Xqc 'select 1' >/dev/null 2>&1 && break; [[ $i != 120 ]]; sleep 0.5; done
docker exec srv-src-$id bash tests/migration/synthetic.sh source >/dev/null; docker exec srv-src-$id bash tests/migration/synthetic.sh archive >/dev/null; docker exec srv-src-$id sh -c 'chmod a+r /w/key; chmod -R a+rX /w/set'; cp -r "$w/src/set" "$w/in/crypto_ai-set"; cp "$w/src/key" "$w/in/tech3.key"
pass 'archive of the old period, made like the real one'

echo '== a new server'
server a $((PORT + 1)); t0=$(date +%s); dc up -d --wait --wait-timeout 120 postgres dashboard backup >/dev/null 2>&1; login_file; admin db/period.sh init operational >/dev/null; dc up -d --wait --wait-timeout 90 api >/dev/null 2>&1; pass "the stack is healthy after $(($(date +%s)-t0)) s"
# Test dates after the plan of the old period, because two periods may not overlap; the register is told that it is already then.
now2h=$(( $(date +%s) / 7200 * 7200 )); g=$(date -u -d 2027-01-21T00:00Z +%s); [[ $g -gt $now2h ]] || g=$now2h; t() { date -u -d "@$((g + $1 * 3600))" +%FT%TZ; }; NEW=test_period_next; D=("$(t 4)" "$(t 28)" "$(t 124)" "$(t 0)")
[[ $g == "$now2h" ]] || sql crypto_app "do \$\$begin execute replace(pg_get_functiondef('crypto_app.move'::regproc),'clock_timestamp()','(clock_timestamp()+interval ''$((g - now2h)) seconds'')');end\$\$" >/dev/null
admin db/period.sh create $NEW "${D[@]}" >/dev/null; eq 'the new period: balance 1000, no position, no signal, 8 and 24 slots' "$(sql crypto_$NEW "select balance,initial_capital,(select count(*) from crypto_b5.paper_positions),(select count(*) from crypto_b4.telegram_signals),(select count(*) from ops.slots where kind='scan'),(select count(*) from ops.slots where kind='monitor') from crypto_b5.paper_config")" '1000|1000|0|0|8|24'
databases "crypto_app crypto_$NEW"; no BACKUP_NOT_READY 'warmup without the proof of a restore' admin db/period.sh warmup $NEW
backup; download
docker run -d --name srv-proof-$id --network none -v "$w/in:/in:ro" -v "$PWD:/repo:ro" -e PGHOST=127.0.0.1 -e PGUSER=postgres -e POSTGRES_PASSWORD=x -e PGPASSWORD=x -e POSTGRES_INITDB_ARGS='--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8' --entrypoint docker-entrypoint.sh "$img" postgres -c listen_addresses='*' >/dev/null; for i in $(seq 120); do docker exec srv-proof-$id psql -Xqc 'select 1' >/dev/null 2>&1 && break; [[ $i != 120 ]]; sleep 0.5; done
docker exec srv-proof-$id sh -c 'psql -Xq -f /repo/db/roles.sql; createdb -O crypto_owner x'; proof=$(docker exec -e PGDATABASE=x -e REMOTE=dl:crypto-ai/copy srv-proof-$id bash -c "mkdir -p /tmp/crypto-ai; ln -s /in/copy /tmp/crypto-ai/copy; printf '[dl]\ntype = alias\nremote = /tmp\n' > /tmp/rclone.conf; RCLONE_CONFIG=/tmp/rclone.conf /repo/backup/restore.sh latest /in/key crypto_$NEW")
grep -q 'match=yes' <<<"$proof"; grep '^PROOF ' <<<"$proof" | root 'cat > /w/a/secrets/backup/restore_proof; chown 999:999 /w/a/secrets/backup/restore_proof'; docker rm -fv srv-proof-$id >/dev/null; pass 'the downloaded copy was restored with the private key, and its proof stored'
# ops/prepare.mjs on a real server. Images built here have no digest, so exactly those checks and the machine's own size may fail; everything else has to pass.
export P K w img id; export -f admin; hash=$(sql crypto_app "select config_hash from crypto_app.periods where name='$NEW'")
node -e 'const [f,name,w,s,e,d,hash,env]=process.argv.slice(1),r=JSON.parse(require("fs").readFileSync("deploy/release.example.json")),run=(c)=>["bash","-c",`admin ${c} "$@"`,"_"];r.period={name,warmup_from:w,starts_at:s,scan_end:e,drain_end:d};r.approval=`APPROVED PERIOD ${name} ${w} ${s} ${e} ${d}`;r.git_sha="a".repeat(40);r.config_hash=hash;r.env_file=env;r.run={psql:run("psql"),period:run("db/period.sh"),guard:run("backup/guard.sh")};require("fs").writeFileSync(f,JSON.stringify(r))' "$w/release.json" $NEW "${D[3]}" "${D[0]}" "${D[1]}" "${D[2]}" "$hash" "$E"
prepared() { { node ops/prepare.mjs "$w/release.json" --json || :; } | node -e 'const r=JSON.parse(require("fs").readFileSync(0));console.log(r.synthetic,r.checks.length>30,r.checks.filter(c=>c.result!=="PASS"&&!/by digest|^(20|1.5) GB free|runs healthy, from/.test(c.name)).map(c=>c.name).join("|")||"clean")'; }
eq 'the new environment is prepared (M7-03), marked as a test' "$(prepared)" 'true true clean'
sql crypto_$NEW 'update crypto_b5.paper_config set balance=1000.01' >/dev/null; eq 'one cent of another period is found' "$(prepared)" 'true true database, migrations, plan and configuration|clean balance of 1000, nothing inherited'; sql crypto_$NEW 'update crypto_b5.paper_config set balance=1000' >/dev/null
eq 'warmup after the proof' "$(admin db/period.sh warmup $NEW)" WARMUP
api() { docker run --rm -v "$K/api:/s:ro" --user 1000 "node:22-alpine" sh -c "wget -qO- --header \"Authorization: Bearer \$(cat /s/internal_token)\" http://172.17.0.1:$(sed -n 's/^INTERNAL_BIND=.*://p' "$E")/internal/v1/$1"; }
eq 'the Monitor may work, the Scanner may not' "$(api period | node -e 'const p=JSON.parse(require("fs").readFileSync(0));console.log(p.name,p.status,p.scan_allowed)')" "$NEW WARMUP false"
no MONITOR_NOT_PROVEN 'activate without a Monitor' admin db/period.sh activate $NEW

echo '== the archive of the old period (M7-02)'
T=(tech3_2026_12 2026-12-17T16:00Z 2027-01-16T16:00Z 2027-01-20T16:00Z 2026-12-17T14:00Z); R=(db/restore_period.sh /in/crypto_ai-set /in/tech3.key "${T[@]}" --decision 'Synthetic archive of a rehearsal.')
last() { "$@" 2>/dev/null | tail -1; }; out="$(last admin "${R[@]}")|$(last admin "${R[@]}")|$(last admin db/period.sh archive tech3_2026_12)|$(last admin "${R[@]}")"; [[ "$out" == 'OK restored tech3_2026_12|OK already restored tech3_2026_12|ARCHIVED|OK already restored tech3_2026_12' ]] || { echo "FAIL: $out"; exit 1; }; pass 'restored, repeated, ARCHIVED, repeated: the registered database is not replaced'
eq 'read only, and closed for the internal API' "$(sql crypto_tech3_2026_12 "select current_setting('default_transaction_read_only'),has_database_privilege('crypto_api',current_database(),'connect'),has_database_privilege('crypto_report',current_database(),'connect')")" 'on|f|t'
admin ops/archive_check.sh tech3_2026_12 /in/crypto_ai-set /in/tech3.key > "$w/a3" || { cat "$w/a3"; exit 1; }; tail -1 "$w/a3" | node -e 'const r=JSON.parse(require("fs").readFileSync(0));if(r.result!=="PASS"||!r.synthetic||!(r.reports>0&&r.tables>10))process.exit(1)'; pass "the evidence for A3: $(grep -c '^ok' "$w/a3") checks, tried as both roles, marked synthetic"
databases "crypto_app crypto_$NEW crypto_tech3_2026_12"

echo '== the address (M7-05)'
printf 'tls:\n  certificates:\n    - {certFile: /in/cert.pem, keyFile: /in/cert.key}\n' > "$w/in/tls.yml"
docker run -d --name srv-traefik-$id --network host -v /var/run/docker.sock:/var/run/docker.sock:ro -v "$w/in:/in:ro" $TRAEFIK --entrypoints.websecure.address=127.0.0.1:$PORT --providers.docker --providers.docker.exposedbydefault=false --providers.docker.constraints="Label(\`rehearsal\`,\`$id\`)||Label(\`com.docker.compose.project\`,\`srva-$id\`)||Label(\`com.docker.compose.project\`,\`srvb-$id\`)" --providers.file.filename=/in/tls.yml >/dev/null
docker run -d --name srv-old-$id --restart unless-stopped --label rehearsal=$id --label traefik.enable=true --label "traefik.http.routers.old-$id.rule=Host(\`$HOST\`)" --label traefik.http.routers.old-$id.tls=true --label traefik.http.services.old-$id.loadbalancer.server.port=8080 node:22-alpine node -e 'require("http").createServer((q,r)=>r.end("<h1>OLD DASHBOARD</h1>")).listen(8080)' >/dev/null
for i in $(seq 40); do [[ "$(routing show)" != *answers=old ]] || break; [[ $i != 40 ]]; sleep 0.5; done; eq 'before' "$(routing show)" 'old=running public=false answers=old'
[[ "$(routing switch)" == 'WOULD stop'* ]]; eq 'a dry run changes nothing' "$(routing show)" 'old=running public=false answers=old'
no SWITCH_FAILED_OLD_RESTORED 'a new Dashboard that does not start' env IMAGE_DASHBOARD=node:22-alpine COMPOSE_ENV="$E" OLD_DASHBOARD=srv-old-$id OLD_TEXT='OLD DASHBOARD' PROBE=127.0.0.1:$PORT PROBE_CA="$w/in/cert.pem" ops/routing.sh switch --execute
eq 'the old one answers again' "$(routing show)" 'old=running public=false answers=old'; no NOT_HEALTHY 'the broken one is refused before anything is stopped' routing switch --execute
dc up -d --wait --wait-timeout 90 api dashboard >/dev/null 2>&1; s0=$(date +%s); eq 'switch' "$(routing switch --execute)" 'OK new'; took=$(($(date +%s)-s0)); eq 'switch again' "$(routing switch --execute)" 'OK already new'; eq 'after' "$(routing show)" 'old=stopped public=true answers=new'
eq 'no session, no report; the internal address does not exist' "$(code /api/session) $(code /api/report) $(code /internal/v1/period) $(code /internal/v1/health)" '401 401 404 404'
signed; periods=$(web -H "Cookie: $cookie" "https://$HOST:$PORT/api/periods" | node -e 'console.log(JSON.parse(require("fs").readFileSync(0)).map(p=>p.name+" "+p.status).sort().join())'); eq 'login over HTTPS; the new period and the old archive can be chosen' "$periods" "tech3_2026_12 ARCHIVED,$NEW WARMUP"
old_report=$(report tech3_2026_12); new_report=$(report $NEW); [[ "$old_report" != "$new_report" ]]; pass 'both reports are shown'
eq 'nothing listens for PostgreSQL, and 8081 only on the bridge' "$(docker ps --filter "label=com.docker.compose.project=$P" --format '{{.Ports}}' | grep -oE '[0-9.]+:[0-9]+->[0-9]+' | sort -u)" "172.17.0.1:$((PORT + 1))->8081"
eq 'the way back' "$(routing restore --execute)" 'OK old'; eq 'the way back again' "$(routing restore --execute)" 'OK already old'; eq 'the old Dashboard was never deleted' "$(routing show)" 'old=running public=false answers=old'; routing switch --execute >/dev/null

echo '== measurements (M6-08)'
echo "{\"project\":\"$P\",\"healthz\":\"http://172.17.0.1:$((PORT + 1))/healthz\",\"synthetic\":true}" > "$w/watch.json"; backup; sample() { node ops/watch.mjs sample "$w/watch.json"; }; for i in 1 2 3; do sample; done > "$w/samples"
node -e 'const l=require("fs").readFileSync(process.argv[1],"utf8").trim().split("\n").map(JSON.parse);for(const s of l)for(const [k,c] of Object.entries(s.containers))if(!(c.memory>1e6&&c.limit>1e6&&c.cpu>=0&&c.oom===0&&c.running&&c.health==="healthy"))throw Error(k+JSON.stringify(c));if(!(l[0].connections>0&&l[0].database_bytes>1e6&&l[0].disk_free>0&&l[0].health.database&&l[0].backup.offsite>0))throw Error(JSON.stringify(l[0]))' "$w/samples"; pass 'every value is really measured'
r=0; out=$(node ops/watch.mjs resources "$w/samples" --hours 72) || r=$?; [[ $r == 3 || $r == 1 ]] && grep -q 'NOT PROVEN 72 h observed' <<<"$out"; pass 'some samples are not 72 hours'
for s in api postgres; do c=$(dc ps -q $s); docker exec -u 0 "$c" sh -c 'kill -9 $(ls /proc | grep -E "^[0-9]+$" | sort -n | sed -n 2p)' || true; done; for i in $(seq 90); do [[ "$(api period 2>/dev/null)" != *"$NEW"* ]] || break; [[ $i != 90 ]]; sleep 1; done; pass 'PostgreSQL and the API were killed and came back by themselves'
for i in $(seq 90); do [[ "$(docker inspect -f '{{.State.Health.Status}}' "$(dc ps -q api)" "$(dc ps -q postgres)" | sort -u)" != healthy ]] || break; [[ $i != 90 ]]; sleep 1; done; sample >> "$w/samples"; r=0; out=$(node ops/watch.mjs resources "$w/samples" --hours 72) || r=$?; [[ $r == 1 ]] && grep -q 'FAIL.*api: restarts: 1' <<<"$out" && grep -q 'FAIL.*postgres: restarts: 1' <<<"$out"; pass 'and the measurements show both restarts'
signed; eq 'the reports are the same after the restart' "$(report tech3_2026_12) $(report $NEW)" "$old_report $new_report"

echo '== the server is gone (M6-08, spec 9.3)'
backup; download; dc down -v >/dev/null 2>&1; root 'rm -rf /w/a/secrets'; rm -rf "$w/src"; i0=$(date +%s)
server b $((PORT + 2)); dc up -d --wait --wait-timeout 120 postgres dashboard >/dev/null 2>&1; login_file; infra=$(($(date +%s)-i0)); r0=$(date +%s); rec=(ops/recover.sh "/in/copy/$set_name" /in/key)
[[ "$(admin "${rec[@]}")" == 'WOULD restore'* ]]; eq 'a dry run changes nothing' "$(sql postgres "select count(*) from pg_database where datname in ('crypto_app','crypto_$NEW')")" 0
no RESTORE_crypto_te 'interrupted at the second database' admin bash -c 'pg_restore() { [[ "$*" != *crypto_test* && "$PGDATABASE" != crypto_test* ]] || return 1; command pg_restore "$@"; }; export -f pg_restore; "$@"' _ "${rec[@]}" --execute
eq 'without the register the API knows no period' "$(sql postgres "select count(*) from pg_database where datname='crypto_app'")" 0
admin "${rec[@]}" --execute > "$w/rec"; grep -q '^OK recovered' "$w/rec"; grep -q '^OK already crypto_tech3_2026_12' "$w/rec"; [[ "$(admin "${rec[@]}" --execute | grep -c '^OK already')" == 3 ]]; pass 'the same command goes on, and changes nothing the third time'
dc up -d --wait --wait-timeout 90 api >/dev/null 2>&1; docker rm -f srv-old-$id >/dev/null; sed -i 's/^PUBLIC=.*/PUBLIC=true/' "$E"; dc up -d --no-deps --wait --wait-timeout 90 api dashboard >/dev/null 2>&1; for i in $(seq 40); do [[ "$(code /api/session)" != 401 ]] || break; [[ $i != 40 ]]; sleep 0.5; done
signed; eq 'login, and the same two reports as before the disaster' "$(report tech3_2026_12) $(report $NEW)" "$old_report $new_report"; app=$(($(date +%s)-r0)); [[ $app -le 7200 ]]
eq 'the archive is again read only; the live period is closed for writing until the owner decides' "$(sql crypto_tech3_2026_12 "select current_setting('default_transaction_read_only'),has_database_privilege('crypto_api',current_database(),'connect')") $(sql crypto_$NEW "select has_function_privilege('crypto_api','api.control(jsonb)','execute')")" 'on|f f'
no BACKUP_NOT_READY 'going on needs a proven backup of the new server' admin db/period.sh warmup $NEW
no SERVER_HAS_A_REGISTER 'another copy never replaces a register' admin bash -c 'mkdir -p /tmp/x; cp -r "$1" "/tmp/x/20200101T000000Z"; cd "/tmp/x/20200101T000000Z"; rm proof.age; sha256sum -- *.age > SHA256SUMS; exec /repo/ops/recover.sh "/tmp/x/20200101T000000Z" /in/key --execute' _ "/in/copy/$set_name"
echo "MEASURED switch ${took}s, new stack ${infra}s, application from the start of the restore to login and report ${app}s (limit 7200), all $(($(date +%s)-began))s; synthetic data"
echo "SERVER ALL PASS $n"
