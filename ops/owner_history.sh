#!/usr/bin/env bash
# SHORT_PLAN step 5, on the computer of the owner: the login file of the Dashboard and the history of TECH3 for crypto-ai-func.
#   owner_history.sh <private directory> <crypto_ai set> <age identity> <rclone.conf>      the directory is outside Git and holds `recipients` and `archives/<set>`
# The private key stays here: the archive is decrypted in a container on this computer and the rows go to the new, empty database through an SSH tunnel.
# On the server it adds secrets/api/login, the register crypto_app and the database crypto_tech3_2026_12, closed and read-only. It never replaces
# a login or a finished database, so it can be repeated. It does not touch Supabase, n8n or other projects.
set -Eeuo pipefail; umask 077
cd "$(dirname "$0")/.."; dir=$(cd "${1:?private directory}" && pwd -P); set=${2:-}; key=${3:-}; rc=${4:-}; to=${SERVER:-root@trading-func.sotirov-penchev.com}; project=crypto-ai-func; name=tech3_2026_12
backup=${IMAGE_BACKUP:-ghcr.io/mp3nchev/crypto_ai/backup@sha256:2d6ef1798d65df87e8067934a99d8e34dd53cb5700d73c1a3aff1b8f61dd9938}
api=${IMAGE_API:-ghcr.io/mp3nchev/crypto_ai/api@sha256:4ad6ea9b8ddf794f37cf1cce3ec37fd8f3803db3b12cfb6946bf001d449cd6b2}
[[ "$set" =~ ^crypto_ai-[0-9TZ]{16}$ && -s "$dir/archives/$set/SHA256SUMS" && -s "$dir/recipients" && -s "$key" && -s "$rc" ]] || { sed -n '3p' "$0" >&2; exit 2; }
backup/host_check.sh "$dir" >/dev/null # refuses a directory inside a Git checkout
read -ra dk <<<"${DOCKER:-sudo docker}"; read -ra sshopt <<<"${SSH_OPTIONS:-}"
step=start; tmp=$(mktemp -d "$dir/.history.XXXXXX"); s() { ssh "${sshopt[@]}" -o ControlPath="$tmp/ssh" "$to" "$@"; }
trap 'ssh -o ControlPath="$tmp/ssh" -O exit "$to" >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT; trap 'echo "СПРЯ НА: $step" >&2' ERR

step='връзка със сървъра'; echo "== $step"; ssh "${sshopt[@]}" -o ControlMaster=yes -o ControlPath="$tmp/ssh" -o ControlPersist=30m -o ServerAliveInterval=30 "$to" true
secrets=/opt/crypto-ai/func/secrets
step='вход за Dashboard'; echo "== $step"
if [[ "$(s "test -s $secrets/api/login && echo yes || echo no")" == yes ]]; then echo 'Вече има вход, не го сменям.'
else
  echo 'Измислете име и парола за новия Dashboard. Паролата е поне 14 знака и не се вижда, докато я пишете.'; mkdir "$tmp/login"
  until "${dk[@]}" run --rm -it --user "$(id -u):$(id -g)" --network none -v "$tmp/login:/out" "$api" node tools/hash-password.mjs /out/login; do echo 'Опитайте пак. За отказ: Ctrl+C.'; done
  s "umask 077; cat > $secrets/api/login.new && chown 1000:1000 $secrets/api/login.new && chmod 0400 $secrets/api/login.new && mv -n $secrets/api/login.new $secrets/api/login && test -s $secrets/api/login" < "$tmp/login/login"; echo 'OK вход'
fi

step='тунел до новата база'; echo "== $step"
ip=$(s "docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' $project-postgres-1"); [[ "$ip" =~ ^[0-9.]+$ ]]
mkdir "$tmp/in"; { printf '127.0.0.1:*:*:postgres:'; s "cat $secrets/postgres/superuser"; echo; } > "$tmp/in/pgpass"
port=$((20000+RANDOM%20000)); ssh -o ControlPath="$tmp/ssh" -O forward -o ExitOnForwardFailure=yes -L "127.0.0.1:$port:$ip:5432" "$to"
cp "$key" "$tmp/in/key"; tr -d '\r' < "$rc" > "$tmp/in/rclone.conf"; cp "$dir/recipients" "$tmp/in/recipients"; cp -r "$dir/archives/$set" "$tmp/in/$set"

step='история на TECH3'; echo "== $step (няколко минути)"
# recovery: the only mode in which an operational server takes an archive before its own backup is proven; the result is always closed for writing.
"${dk[@]}" run --rm -i --network host --user "$(id -u):$(id -g)" --tmpfs /tmp:mode=1777,size=1g -v "$PWD:/repo:ro" -v "$tmp/in:/in:ro" -w /repo -e PGHOST=127.0.0.1 -e PGPORT="$port" -e PGUSER=postgres -e PGPASSFILE=/in/pgpass \
  -e DATA_CLASS=real -e INSTANCE=func -e BACKUP_SECRETS=/in -e AGE_RECIPIENTS=/in/recipients -e RCLONE_CONFIG=/in/rclone.conf -e REMOTE=cryptoai:crypto-ai/func -e SYNTHETIC="${SYNTHETIC:-no}" "$backup" bash -s "$set" "$name" <<'S'
set -Eeuo pipefail; umask 077; a=/in/$1; n=$2
db/period.sh init operational >/dev/null; echo 'OK регистър'
read -r _ warm from scan drain _ < <(grep "^$n " db/archived_periods.txt)
RESTORE_MODE=recovery db/restore_period.sh "$a" /in/key "$n" "$from" "$scan" "$drain" "$warm" --decision 'The owner ended TECH3 early on 2026-12-24.'
db/period.sh archive "$n" >/dev/null; db/period.sh list
ops/archive_check.sh "$n" "$a" /in/key > /tmp/checks || { grep '^FAIL' /tmp/checks >&2; exit 1; }
echo "OK проверки=$(grep -c '^ok ' /tmp/checks)"
S
echo 'ГОТОВО: историята на TECH3 е в новата база'
