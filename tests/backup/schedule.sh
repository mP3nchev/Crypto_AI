#!/usr/bin/env bash
# F01-05: schedule.sh <backup image>. Accelerated windows and a stand-in for Google.
# Does not replace the proof on the server: two real windows, the real Google Drive and a restore of the downloaded copy.
. "$(dirname "$0")/common.sh"
DB=postgres run src psql -Xq -c "create role crypto_backup login bypassrls password 'x'" -c 'grant pg_read_all_data to crypto_backup'
export REM=t:crypto-ai/test
bk() { run src env PGUSER=crypto_backup /opt/backup/backup.sh; }
sets() { run src bash -c 'ls /w/drive/crypto-ai/test 2>/dev/null | grep -c "^20" || true'; }
wait_for() { for _ in $(seq "$1"); do ! eval "$2" || return 0; sleep 1; done; echo "FAIL: timeout: $2"; docker logs $p-svc 2>&1 | tail -5; return 1; }
trap 'docker rm -f $p-svc $p-google >/dev/null 2>&1 || true; clean' EXIT

echo '== Lock and incomplete sets'
run src bash -c 'exec 9>/w/state/.lock; flock 9; PGUSER=crypto_backup /opt/backup/backup.sh; r=$?; [[ $r == 4 ]]' 2>&1 | grep -q ALREADY_RUNNING; pass 'a second run at the same time is refused with code 4'
(bk > "$work/p1" 2>&1 || true) & (bk > "$work/p2" 2>&1 || true) & wait %1 %2 || true
[[ "$(cat "$work/p1" "$work/p2" | grep -c 'offsite=yes$')" -ge 1 && -z "$(cat "$work/p1" "$work/p2" | grep -vE 'offsite=yes$|ALREADY_RUNNING' || true)" ]]; pass 'two parallel starts: no mixed result'
last=$(run src bash -c 'ls /w/drive/crypto-ai/test | tail -1')
fut=$(date -u -d '+1 hour' +%Y%m%dT%H%M%SZ); old=$(date -u -d '-3 days' +%Y%m%dT%H%M%SZ)
run src bash -c "cd /w/drive/crypto-ai/test; mkdir $fut $old; cp $last/b8_test.dump.age $fut; cp $last/b8_test.dump.age $old"
DB=postgres run dst psql -Xqc 'create role anon' -c 'create role authenticated' -c 'create role crypto_backup'; fresh r1
DB=r1 run dst /opt/backup/restore.sh latest /w/key b8_test | grep -q "set=$last from=offsite.*match=yes"; pass 'restore of the downloaded copy skips a newer incomplete set'
expect SET_NOT_FOUND 'incomplete set by name' run dst env PGDATABASE=r1x bash -c 'psql -Xqd postgres -c "create database r1x"; /opt/backup/restore.sh '"$fut"' /w/key b8_test'
sleep 1; bk | grep -q 'offsite=yes$'; run src bash -c "cd /w/drive/crypto-ai/test; [[ -e $fut && ! -e $old && -e $last/SHA256SUMS ]]"; pass 'incomplete sets are removed after a day, not earlier'
run src bash -c "rm -r /w/drive/crypto-ai/test/$fut"

echo '== Scheduler: automatic start, retry, next window'
run src bash -c 'rm -rf /w/state/* /w/drive; echo blocked > /w/drive'
docker run -d --name $p-svc --network $p -v "$work:/w" -e PGHOST=src -e PGUSER=crypto_backup -e PGPASSWORD=x -e AGE_RECIPIENTS=/w/key.pub -e STATE_DIR=/w/state -e DATABASES=b8_test -e REMOTE=$REM -e RCLONE_CONFIG=/w/rclone.conf -e DATA_CLASS=test \
  -e PERIOD_SECONDS=20 -e OFFSET_SECONDS=0 -e RETRY_SECONDS=3 -e TICK_SECONDS=1 "$img" >/dev/null
wait_for 30 '[[ $(docker logs $p-svc 2>&1 | grep -c "ERROR UPLOAD") -ge 2 ]]'; pass 'started without a command; a failed upload is retried inside the window'
run src /opt/backup/health.sh | grep -q '^STARTING'; [[ "$(run src cat /w/state/status.json)" == *'"last_offsite":0,"error":"UPLOAD"'* ]]; pass 'no success is recorded while the storage is down'
run src bash -c 'rm /w/drive; mkdir -p /w/drive/crypto-ai/test'
wait_for 40 '[[ $(sets) -ge 1 ]]'; pass 'the retry succeeds after the storage is back'
wait_for 60 '[[ $(docker logs $p-svc 2>&1 | grep -c "offsite=yes$") -ge 3 ]]'
[[ "$(docker logs $p-svc 2>&1 | sed -n 's/^OK set=.*T\(..\)\(..\)\(..\)Z.*/\1 \2 \3/p' | awk '{print int(($1*3600+$2*60+$3)/20)}' | sort | uniq -d | wc -l)" == 0 ]]; pass 'the next windows start by themselves, one set per window'
docker restart -t 5 $p-svc >/dev/null; a=$(sets); sleep 4; [[ $(sets) -le $((a+1)) ]]; pass 'a restart does not repeat a finished window'
time0=$(date +%s); docker stop -t 20 $p-svc >/dev/null; [[ $(($(date +%s)-time0)) -lt 15 ]]; docker rm $p-svc >/dev/null; pass 'stops on request'

echo '== OAuth refresh with a read-only rclone.conf'
mkdir -p "$work/m"; chmod 0777 "$work/m"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -keyout "$work/m/k.pem" -out "$work/m/c.pem" -subj /CN=googleapis -addext 'subjectAltName=DNS:www.googleapis.com,DNS:oauth2.googleapis.com' 2>/dev/null; chmod 0644 "$work/m"/*.pem
docker run -d --name $p-google --network $p --network-alias www.googleapis.com --network-alias oauth2.googleapis.com -e TTL=2 -v "$work/m:/m" -v "$PWD/tests/backup/drive_mock.cjs:/x.cjs:ro" node:22-alpine node /x.cjs >/dev/null
mkdir -p "$work/ro"; printf '[g]\ntype = drive\nscope = drive.file\nclient_id = c\nclient_secret = s\ntoken = {"access_token":"OLD","token_type":"Bearer","refresh_token":"R1","expiry":"2020-01-01T00:00:00Z"}\n' > "$work/ro/rclone.conf"; chmod 0444 "$work/ro/rclone.conf"
sum=$(sha256sum < "$work/ro/rclone.conf")
gd() { docker run --rm --read-only --tmpfs /tmp:mode=1777,size=64m --network $p -v "$work:/w" -v "$work/ro:/secrets:ro" -e PGHOST=src -e PGUSER=crypto_backup -e PGPASSWORD=x -e AGE_RECIPIENTS=/w/key.pub -e STATE_DIR=/w/gstate -e DATABASES=b8_test -e REMOTE=g:crypto-ai/test -e RCLONE_CONFIG=/secrets/rclone.conf -e RCLONE_CA_CERT=/w/m/c.pem -e DATA_CLASS=test "$img" "$@"; }
mkdir -p "$work/gstate"; chmod 0777 "$work/gstate"; sleep 1
gd /opt/backup/backup.sh | grep -q 'offsite=yes$'; pass 'backup with an expired access token and a read-only configuration'
r1=$(grep -c '^refresh A' "$work/m/log"); sleep 3; gd /opt/backup/backup.sh | grep -q 'offsite=yes'; r2=$(grep -c '^refresh A' "$work/m/log"); [[ $r2 -gt $r1 && -z "$(grep '^401' "$work/m/log" || true)" ]]; pass "a later run refreshes again ($r1 → $r2 refreshes, no rejected call)"
[[ "$(sha256sum < "$work/ro/rclone.conf")" == "$sum" ]]; pass 'the secret file did not change'
gd bash -c 'rclone lsf g:crypto-ai/test -vv 2>&1' > "$work/direct.log" || true; grep -qi 'failed to save config' "$work/direct.log"; pass 'without the private copy rclone cannot store the new token (the reason for the copy)'
gd bash -c '. /opt/backup/lib.sh; d=$(mktemp -d); rclone_session "$d"; rclone lsf g:crypto-ai/test -vv 2>&1' > "$work/copy.log"; [[ -z "$(grep -i 'failed to save config' "$work/copy.log" || true)" ]]; pass 'with the private copy it can'
expect 'REASON TLS_CERTIFICATE' 'a certificate that nobody trusts' gd env -u RCLONE_CA_CERT /opt/backup/backup.sh
touch "$work/m/revoked"; sleep 3; expect 'REASON ACCESS' 'revoked or expired refresh token' gd /opt/backup/backup.sh
echo "ALL PASS $n"
