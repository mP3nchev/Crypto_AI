#!/usr/bin/env bash
# M1-07, on the computer of the owner: the last automatic backup of crypto-ai-func is taken from Google Drive, opened with the private key and restored,
# all databases, in a throwaway PostgreSQL 17 without a port (ops/recover.sh). Then the proof of it is stored on the server: health.sh says OK, not UNPROVEN.
#   owner_backup_check.sh <private directory> <age identity> <rclone.conf>      the directory is outside Git
# The key and the data stay here and the decrypted files are only in memory. On the server only secrets/backup/restore_proof changes. Can be repeated.
set -Eeuo pipefail; umask 077
cd "$(dirname "$0")/.."; dir=$(cd "${1:?private directory}" && pwd -P); key=${2:-}; rc=${3:-}; to=${SERVER:-root@trading-func.sotirov-penchev.com}; project=crypto-ai-func; dbs='crypto_func crypto_app crypto_tech3_2026_12'
img=${IMAGE_BACKUP:-ghcr.io/mp3nchev/crypto_ai/backup@sha256:2d6ef1798d65df87e8067934a99d8e34dd53cb5700d73c1a3aff1b8f61dd9938}
[[ -s "$key" && -s "$rc" ]] || { sed -n '4p' "$0" >&2; exit 2; }
backup/host_check.sh "$dir" >/dev/null # refuses a directory inside a Git checkout
read -ra dk <<<"${DOCKER:-sudo docker}"; c=crypto-ai-check-$$; step=start; tmp=$(mktemp -d "$dir/.check.XXXXXX")
trap '"${dk[@]}" stop -t 2 "$c" >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT; trap 'echo "СПРЯ НА: $step" >&2' ERR
mkdir "$tmp/in"; tr -d '\r' < "$key" > "$tmp/in/key"; tr -d '\r' < "$rc" > "$tmp/in/rclone.conf"

step='празна база на този компютър'; echo "== $step"
"${dk[@]}" run -d --rm --name "$c" --tmpfs /tmp:mode=1777,size=1g -v "$PWD:/repo:ro" -v "$tmp/in:/in:ro" -w /repo -e PGHOST=127.0.0.1 -e PGUSER=postgres -e PGPASSWORD=x -e POSTGRES_PASSWORD=x \
  -e POSTGRES_INITDB_ARGS='--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8' --user 0 --entrypoint docker-entrypoint.sh "$img" postgres -c timezone=UTC -c listen_addresses=127.0.0.1 >/dev/null
for i in $(seq 120); do "${dk[@]}" exec "$c" psql -Xqc 'select 1' >/dev/null 2>&1 && break; [[ $i != 120 ]]; sleep 0.5; done

step='изтегляне и възстановяване на последния архив'; echo "== $step (няколко минути)"
"${dk[@]}" exec -i -e R="${REMOTE_ROOT:-cryptoai:crypto-ai}/func" -e DBS="$dbs" "$c" bash -s > "$tmp/out" <<'S'
set -Eeuo pipefail; umask 077; cp /in/rclone.conf /tmp/r.conf; export RCLONE_CONFIG=/tmp/r.conf
set=$(rclone lsf -R --files-only --include '/*/SHA256SUMS' "$R" | cut -d/ -f1 | grep -E '^[0-9]{8}T[0-9]{6}Z$' | sort | tail -1); [[ -n "$set" ]] || { echo 'ERROR NO_BACKUP_FOUND' >&2; exit 1; }
rclone copy "$R/$set" "/tmp/$set"
for d in $DBS; do [[ -s "/tmp/$set/$d.dump.age" ]] || { echo "ERROR SET_WITHOUT_$d" >&2; exit 1; }; done
age -d -i /in/key -o /tmp/proof "/tmp/$set/proof.age" || { echo 'ERROR WRONG_KEY' >&2; exit 1; }
psql -Xqd postgres -c 'create role crypto_backup nologin'
ops/recover.sh "/tmp/$set" /in/key --execute
echo "PROOF $set $(cat /tmp/proof)"
S
grep -v '^PROOF ' "$tmp/out"; grep '^PROOF ' "$tmp/out" > "$tmp/proof"; [[ $(wc -l < "$tmp/proof") == 1 ]]

step='записване на доказателството на сървъра'; echo "== $step"; read -ra sshopt <<<"${SSH_OPTIONS:-}"
ssh "${sshopt[@]}" "$to" "set -e; umask 077; cd /opt/crypto-ai/func/secrets/backup; cat > restore_proof.new; test -s restore_proof.new; chown 999:999 restore_proof.new; chmod 0400 restore_proof.new; mv -f restore_proof.new restore_proof
docker exec $project-backup-1 /opt/backup/guard.sh ready $dbs; docker exec $project-backup-1 /opt/backup/health.sh" < "$tmp/proof"
echo 'ГОТОВО: автоматичният архив се отваря с вашия ключ и трите бази са възстановени без разлики'
