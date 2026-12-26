#!/usr/bin/env bash
# M0-03, M1-07 and M2-08 on the computer of the owner, the only place with the private key. Downloads the archives and the last backup again and restores
# all of them in one throwaway PostgreSQL 17 without a port. Changes nothing on the server, in Supabase or in Google Drive. Prints no amounts.
#   owner_check.sh <private directory> <crypto_ai set> <legacy set>      the directory, outside Git, holds `key` and `rclone.conf`
# Leaves in <private directory>/check-<time>: result.txt, restore_proof (for the server), archive.json, and func/ with a copy for crypto-ai-func under a one-time key.
set -Eeuo pipefail
cd "$(dirname "$0")/.."; dir=$(cd "${1:?private directory}" && pwd -P); new=${2:-}; old=${3:-}; img=${IMAGE:-crypto-ai-backup:dev}; root=${REMOTE_ROOT:-cryptoai:crypto-ai}
[[ "$new" =~ ^crypto_ai-[0-9TZ]{16}$ && "$old" =~ ^legacy-[0-9TZ]{16}$ && -s "$dir/key" && -s "$dir/rclone.conf" ]] || { sed -n '4,5p' "$0" >&2; exit 2; }
backup/host_check.sh "$dir" >/dev/null # refuses a directory inside a Git checkout
out="$dir/check-$(date -u +%Y%m%dT%H%M%SZ)"; mkdir -m 0700 "$out"; c=crypto-ai-check-$$; trap 'docker stop -t 2 "$c" >/dev/null 2>&1 || true' EXIT
# --rm removes the container with its database; the decrypted files are only in memory.
docker run -d --rm --name "$c" --tmpfs /tmp:mode=1777,size=1g -v "$PWD:/repo:ro" -v "$dir/key:/in/key:ro" -v "$dir/rclone.conf:/in/rclone.conf:ro" -v "$out:/out" -w /repo -e RCLONE_CONFIG=/in/rclone.conf -e PGHOST=127.0.0.1 -e PGUSER=postgres -e PGPASSWORD=x -e POSTGRES_PASSWORD=x \
  -e POSTGRES_INITDB_ARGS='--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8' --user 0 --entrypoint docker-entrypoint.sh "$img" postgres -c timezone=UTC -c listen_addresses=127.0.0.1 >/dev/null
for i in $(seq 120); do docker exec "$c" psql -Xqc 'select 1' >/dev/null 2>&1 && break; [[ $i != 120 ]] || { echo 'ERROR DATABASE_NOT_STARTED' >&2; exit 1; }; sleep 0.5; done
docker exec -i -e ROOT="$root" -e NEW="$new" -e OLD="$old" -e SYNTHETIC="${SYNTHETIC:-no}" -e ME="$(id -u):$(id -g)" "$c" bash -s <<'S'
set -Eeuo pipefail; umask 077; trap 'chown -R "$ME" /out' EXIT; trap 'echo "FAILED at: $step" | tee -a /out/result.txt >&2' ERR
note() { echo "$(date -u +%FT%TZ) $*" | tee -a /out/result.txt; }
ok() { local r; r=$("${@:2}" | tail -1); [[ "$r" == OK* ]]; note "$1: $r"; } # ok <name> <command>: a failed command ends the check
new() { createdb "$1"; export PGDATABASE=$1; }
step=download; cp /in/rclone.conf /tmp/r.conf; export RCLONE_CONFIG=/tmp/r.conf
for s in "$NEW" "$OLD"; do rclone copy "$ROOT/source/$s" "/tmp/a/$s"; (cd "/tmp/a/$s" && sha256sum --quiet -c SHA256SUMS); note "downloaded $s sums=$(sha256sum < "/tmp/a/$s/SHA256SUMS" | cut -d' ' -f1)"; done
a=/tmp/a/$NEW; l=/tmp/a/$OLD
step='portable archive'; new check_portable; ok portable backup/portable_restore.sh "$a" /in/key
step='period and rights'; export PGDATABASE=postgres DATA_CLASS=real; db/period.sh init isolated >/dev/null
read -r _ warm from scan drain _ < <(grep '^tech3_2026_12 ' db/archived_periods.txt)
ok period db/restore_period.sh "$a" /in/key tech3_2026_12 "$from" "$scan" "$drain" "$warm" --decision 'Test restore of a period that is still running.'
db/period.sh archive tech3_2026_12 >/dev/null; ops/archive_check.sh tech3_2026_12 "$a" /in/key > /tmp/checks; tail -1 /tmp/checks > /out/archive.json; note "rights, sequences, amounts and reports: $(grep -c '^ok ' /tmp/checks) checks, FAIL $(grep -c '^FAIL' /tmp/checks || true)"
step='source archives'; new check_source; ok "source crypto_ai" backup/source_restore.sh crypto_ai "$a" /in/key
new check_legacy; ok "source legacy" backup/source_restore.sh legacy "$l" /in/key
step='last backup'; psql -Xq <<<"select 'create role crypto_backup nologin' where not exists(select from pg_roles where rolname='crypto_backup') \\gexec"; new check_backup; REMOTE="$ROOT/func" backup/restore.sh latest /in/key crypto_func > /tmp/b; grep '^PROOF ' /tmp/b > /out/restore_proof; note "backup: $(tail -1 /tmp/b)"
# The private key never goes to the server: the same files, checked above, under a key that is made now and opens nothing else.
step='copy for the server'; mkdir -p /out/func/set; age-keygen -o /out/func/key 2>/dev/null; age-keygen -y /out/func/key > /tmp/pub
for f in portable.dump manifest.txt; do age -d -i /in/key "$a/$f.age" | age -R /tmp/pub -o "/out/func/set/$f.age"; done; (cd /out/func/set && sha256sum -- *.age > SHA256SUMS)
note 'PASS'
S
echo "Result: $out/result.txt"
