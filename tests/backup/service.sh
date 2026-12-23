#!/usr/bin/env bash
# M1-07: service.sh <backup image>
. "$(dirname "$0")/common.sh"
echo '== Scheduled backup (M1-07)'
DB=postgres run src psql -Xq -c "create role crypto_backup login bypassrls password 'x'" -c 'grant pg_read_all_data to crypto_backup'
bk() { run src env PGUSER=crypto_backup /opt/backup/backup.sh; }
[[ "$(run src /opt/backup/health.sh)" == STARTING ]]; pass 'health before the first copy'
expect 'FAILED never' 'health without any copy after 30 minutes' run src bash -c 'echo 1 > /w/state/started; /opt/backup/health.sh'
run src rm /w/state/started
bk | grep -q 'offsite=no'; pass 'local copy is reported as not off-site'
expect 'FAILED never\|STARTING' 'a local copy does not satisfy the off-site requirement' run src bash -c 'echo 1 > /w/state/started; /opt/backup/health.sh'
REQ=false run src /opt/backup/health.sh | grep -q '^LOCAL_ONLY'; pass 'test environment reports LOCAL_ONLY, never OK'
export REM=t:crypto-ai/test
bk | grep -q 'offsite=yes$'; pass 'upload, read back and checksum'
run src /opt/backup/health.sh | grep -q '^TEST_ONLY'; pass 'test data never reports OK'
t=$(run src bash -c 'sed -n "s/.*last_offsite\":\([0-9]*\).*/\1/p" /w/state/status.json')
NOW=$((t+14400)) run src /opt/backup/health.sh | grep -q '^TEST_ONLY'; NOW=$((t+14401)) run src /opt/backup/health.sh | grep -q '^LATE'; NOW=$((t+21600)) run src /opt/backup/health.sh | grep -q '^LATE'; pass 'overdue after 4 h → LATE'
NOW=$((t+21601)) expect FAILED 'overdue after 6 h' run src /opt/backup/health.sh
roles() { DB=postgres run dst psql -Xq -c "do \$\$begin if not exists(select from pg_roles where rolname='anon') then create role anon; create role authenticated; end if; end\$\$"; }
roles; fresh r1
DB=r1 run dst /opt/backup/restore.sh latest /w/key b8_test | tee /dev/stderr | grep -q 'from=offsite.*match=yes'; pass 'restore of the off-site copy'
fresh r1; DB=r1 expect DECRYPT 'restore with a wrong key' run dst /opt/backup/restore.sh latest /w/other b8_test
last=$(run src bash -c 'ls /w/drive/crypto-ai/test | tail -1')
run src bash -c "printf x | dd of=/w/drive/crypto-ai/test/$last/b8_test.dump.age bs=1 seek=900 conv=notrunc 2>/dev/null"
DB=r1 expect CHECKSUM 'corrupted off-site copy' run dst /opt/backup/restore.sh latest /w/key b8_test
docker stop -t 5 $p-src >/dev/null; expect DUMP_b8_test 'database down' run src env PGUSER=crypto_backup /opt/backup/backup.sh
run dst cat /w/state/status.json | grep -q "\"last_offsite\":$t,\"error\":\"DUMP_b8_test\""; pass 'failure recorded, last success unchanged'
docker start $p-src >/dev/null; for _ in $(seq 40); do run src pg_isready -q && break; sleep 0.5; done
run src bash -c 'mv /w/drive /w/off; printf x > /w/drive'
expect UPLOAD 'storage unavailable' bk
run src bash -c 'rm /w/drive; mv /w/off /w/drive'; grep -q . <<<"$(run src bash -c 'ls /w/state/sets')"; pass 'local copy is kept after a failed upload'
REM=t: expect REMOTE_NOT_A_PROJECT_DIRECTORY 'root of the drive refused' bk
DB=postgres run src psql -Xqc 'alter role crypto_backup nobypassrls'; expect DUMP_b8_test 'missing right to read every row' bk; DB=postgres run src psql -Xqc 'alter role crypto_backup bypassrls'
run src bash -c 'mkdir -p /w/drive/crypto-ai/test/20200101T000000Z /w/drive/crypto-ai/test/keep-me /w/drive/other; for d in crypto-ai/test/20200101T000000Z crypto-ai/test/keep-me other; do echo x > /w/drive/$d/SHA256SUMS; done'
bk | grep -q 'offsite=yes$'
run src bash -c 'cd /w/drive; [[ ! -e crypto-ai/test/20200101T000000Z && -e crypto-ai/test/keep-me && -e other/SHA256SUMS ]]'; pass 'retention deletes only old sets of this project'
r=$(run src bash -c 'e=$(date -u -d "2027-06-15 12:25" +%s); for i in $(seq 0 3599); do date -u -d "@$((e-i*10800))" +%Y%m%dT%H%M%SZ; done > /w/all; /opt/backup/retention.sh $e < /w/all > /w/del; a=$(wc -l < /w/all); d=$(wc -l < /w/del); grep -vxFf /w/del /w/all | cut -c1-6 | sort -u | wc -l; echo $((a-d)); grep -c "^202706\(09\|1\)" /w/del || true')
[[ "$(sed -n 1p <<<"$r")" == 12 && "$(sed -n 3p <<<"$r")" == 0 ]] && k=$(sed -n 2p <<<"$r") && [[ $k -ge 85 && $k -le 95 ]]; pass "retention plan: 12 months, $k of 3600 sets kept"
echo "ALL PASS $n"
