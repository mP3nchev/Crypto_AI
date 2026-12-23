#!/usr/bin/env bash
# M0-03: archive.sh <backup image>
. "$(dirname "$0")/common.sh"
echo '== Source and portable archives (M0-03)'
before=$(sql src "select sum(n_tup_ins+n_tup_upd+n_tup_del) from pg_stat_user_tables")
run src backup/source_archive.sh crypto_ai /w/arch | grep -q '^OK crypto_ai'; pass 'archive created'
set=$(run src bash -c 'ls -d /w/arch/crypto_ai-*')
files=$(run src bash -c "ls -A $set | LC_ALL=C sort | tr '\n' ' '")
[[ "$files" == 'SHA256SUMS cron.job.csv.age manifest.txt.age net._http_response.csv.age portable.dump.age source.dump.age ' ]] || { echo "$files"; exit 1; }; pass 'only encrypted files are left'
[[ "$(sql src "select sum(n_tup_ins+n_tup_upd+n_tup_del) from pg_stat_user_tables")" == "$before" ]]; pass 'the source did not change'
sql dst 'create database b8_test' >/dev/null 2>&1 || DB=postgres sql dst 'create database b8_test'
run dst backup/portable_restore.sh "$set" /w/key | tee /dev/stderr | grep -q 'match=yes'; pass 'portable restore equals the manifest on plain PostgreSQL'
[[ "$(sql dst 'select count(*) from pg_trigger t join pg_class c on c.oid=tgrelid join pg_namespace n on n.oid=relnamespace where not tgisinternal and nspname like $$crypto%$$')" == 3 ]]; pass 'three triggers restored'
expect TARGET_NOT_EMPTY 'second restore' run dst backup/portable_restore.sh "$set" /w/key
fresh b8_test
expect DECRYPT 'wrong key' run dst backup/portable_restore.sh "$set" /w/other
run src bash -c "cp -r $set /w/bad; printf x | dd of=/w/bad/portable.dump.age bs=1 seek=900 conv=notrunc 2>/dev/null"
expect CHECKSUM 'corrupted archive' run dst backup/portable_restore.sh /w/bad /w/key
run src bash -c "cd /w/bad && sha256sum *.age > SHA256SUMS"
expect DECRYPT 'corrupted archive with a new checksum' run dst backup/portable_restore.sh /w/bad /w/key
run src bash -c "cp -r $set /w/lie; cd /w/lie; age -d -i /w/key manifest.txt.age | sed 's/^\(table crypto_b5.paper_positions rows=\)3/\14/' | age -R /w/key.pub -o m; mv m manifest.txt.age; sha256sum *.age > SHA256SUMS"
expect MANIFEST_DIFFERS 'one row difference' run dst backup/portable_restore.sh /w/lie /w/key
expect OUTPUT_INSIDE_GIT 'output inside Git' docker run --rm -v "$work:/w" -e AGE_RECIPIENTS=/w/key.pub -v "$PWD:/repo" --user 0 "$img" bash -c 'command -v git >/dev/null || { printf "#!/bin/sh\necho true\n" > /usr/local/bin/git; chmod +x /usr/local/bin/git; }; ANY_MINUTE=1 /opt/backup/source_archive.sh crypto_ai /repo/x'
RCPT=/w/key expect PRIVATE_KEY_AS_RECIPIENT 'private key as recipient' run src backup/source_archive.sh crypto_ai /w/arch2
DB=nope expect DB_CONNECT 'database missing' run src backup/source_archive.sh crypto_ai /w/arch2
expect 'relation "cron.job"\|CSV_cron.job' 'incomplete source' bash -c "$(declare -f run); p=$p work=$work img=$img; run src psql -Xqc 'alter table cron.job rename to job2'; run src backup/source_archive.sh crypto_ai /w/arch2; r=\$?; run src psql -Xqc 'alter table cron.job2 rename to job'; exit \$r"
[[ -z "$(run src bash -c 'ls -A /w/arch2 2>/dev/null')" ]]; pass 'a failed archive leaves nothing behind'
echo "ALL PASS $n"
