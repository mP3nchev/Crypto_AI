#!/usr/bin/env bash
# F01-04: guard.sh <backup image>. Each condition for real data is broken once; nothing here touches a real environment.
. "$(dirname "$0")/common.sh"
DB=postgres run src psql -Xq -c "create role crypto_backup login bypassrls password 'x'" -c 'grant pg_read_all_data to crypto_backup'
export CLASS=real RCPT=/w/sec/recipients REM=t:crypto-ai/test
reset() { run src bash -c 'rm -rf /w/sec; mkdir -p /w/sec; cp /w/key.pub /w/sec/recipients; printf "[t]\ntype = alias\nremote = /w/drive\n" > /w/rclone.conf'; }
g() { run src /opt/backup/guard.sh "$@"; }
in_env() { run src env "$@"; }
G=/opt/backup/guard.sh
echo '== Conditions for real data'
reset; g config | grep -q '^OK config class=real'; pass 'complete configuration accepted'
expect TEST_KEY_ENABLED 'TEST_KEY=yes' in_env TEST_KEY=yes $G config
run src touch /w/sec/test.key; expect TEST_KEY_LEFT 'test.key is still there' g config; reset
REQ=false expect OFFSITE_NOT_REQUIRED 'REQUIRE_OFFSITE=false' g config
run src rm /w/sec/recipients; expect RECIPIENT_MISSING 'no owner key' g config; reset
run src bash -c 'echo age1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq > /w/sec/recipients'; expect RECIPIENT_INVALID 'well formed key with a wrong checksum' g config; reset
run src bash -c 'cp /w/key /w/sec/recipients'; expect PRIVATE_KEY_AS_RECIPIENT 'private key in place of the public one' g config; reset
REM='' expect REMOTE_MISSING 'no off-site target' g config
REM=t: expect REMOTE_NOT_A_PROJECT_DIRECTORY 'target outside the project directory' g config
REM=x:crypto-ai/test expect REMOTE_NOT_CONFIGURED 'target without credentials' g config
run src rm /w/rclone.conf; expect RCLONE_CONFIG_MISSING 'no rclone configuration' g config; reset
CLASS='' expect TEST_KEY_ENABLED 'an unstated class is treated as real' in_env -u DATA_CLASS TEST_KEY=yes $G config
CLASS=demo expect DATA_CLASS_UNKNOWN 'unknown class' g config
for v in INSTANCE=prod DATABASE=crypto_tech3_2026_12 INSTANCE=production INSTANCE=main; do CLASS=test expect TEST_CLASS_IN_PRODUCTION "test class with $v" in_env $v $G config; done
CLASS=test REM='' REQ=false g config | grep -q 'class=test'; pass 'an empty test environment stays allowed when it is stated'
CLASS=test expect TEST_CLASS_IS_NEVER_READY 'a test environment is never ready for real data' g ready

echo '== The guard is enforced where it matters'
bk() { run src env PGUSER=crypto_backup "$@" /opt/backup/backup.sh; }
expect 'ERROR GUARD' 'backup refuses a test key' bk TEST_KEY=yes
[[ -z "$(run src bash -c 'ls -A /w/drive/crypto-ai/test /w/state/sets 2>/dev/null | grep 20 || true')" ]]; pass 'nothing was dumped or uploaded'
init() { docker run --rm --user 0 --network none -v "$work/is:/secrets" "$@" "$img" /opt/backup/init.sh secrets; }
mkdir -p "$work/is"; pub=$(cat "$work/key.pub" 2>/dev/null || run src cat /w/key.pub)
expect TEST_KEY_ENABLED 'first start: test key with real data' init -e TEST_KEY=yes
expect AGE_RECIPIENT_MISSING 'first start: no owner key' init
[[ -z "$(docker run --rm --user 0 -v "$work/is:/s" "$img" find /s -name test.key -o -name recipients)" ]]; pass 'no key was created'
last=q; [[ "$pub" != *q ]] || last=p # one key of 32 already ends with q
expect 'ERROR AGE_RECIPIENT' 'first start: invalid owner key' init -e AGE_RECIPIENT="${pub%?}$last"
expect REMOTE_MISSING 'first start: no off-site target' init -e AGE_RECIPIENT="$pub"
docker run --rm --user 0 -v "$work/is:/s" -v "$work/rclone.conf:/r:ro" "$img" cp /r /s/backup/rclone.conf
init -e AGE_RECIPIENT="$pub" -e REMOTE=$REM | grep -q 'OK secrets'; pass 'first start with a complete configuration'
docker run --rm --user 0 -v "$work/is:/s" "$img" bash -c 'echo old > /s/backup/test.key'
expect TEST_KEY_LEFT 'first start: test.key left by an earlier test' init -e AGE_RECIPIENT="$pub" -e REMOTE=$REM
[[ "$(docker run --rm --user 0 -v "$work/is:/s" "$img" cat /s/backup/test.key)" == old ]]; pass 'the old key was not deleted'

echo "== The owner's restore proof"
expect OWNER_RESTORE_PROOF_MISSING 'a valid key is not a proof' g ready
bk | grep -q 'offsite=yes$'; pass 'first real backup'
run src /opt/backup/health.sh | grep -q '^UNPROVEN'; pass 'health is not OK before the proof'
DB=postgres run dst psql -Xqc 'create role anon' -c 'create role authenticated' -c 'create role crypto_backup'; fresh r1
DB=r1 run dst /opt/backup/restore.sh latest /w/key b8_test > "$work/out"; grep -q 'from=offsite.*match=yes' "$work/out"; line=$(grep '^PROOF ' "$work/out"); pass 'restore of the downloaded copy prints the proof'
put() { run src bash -c 'echo "$0" > /w/sec/restore_proof' "$1"; }
put "${line%?}0"; [[ "${line: -1}" != 0 ]] || put "${line%?}1"; expect OWNER_RESTORE_PROOF_INVALID 'invented proof' g ready
put "$line"; g ready | grep -q '^OK ready'; pass 'correct proof accepted'
run src /opt/backup/health.sh | grep -q '^OK age'; pass 'health OK only now'
run src bash -c 'age-keygen -y /w/other > /w/sec/recipients'; expect OWNER_RESTORE_PROOF_INVALID 'a proof does not cover another key' g ready
echo "ALL PASS $n"
