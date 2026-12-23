#!/usr/bin/env bash
# M0-03 and F01-01: archive.sh <backup image>
. "$(dirname "$0")/common.sh"; . tests/backup/archive_common.sh
before=$(sql src "select sum(n_tup_ins+n_tup_upd+n_tup_del) from pg_stat_user_tables")
arch crypto_ai /w/arch | grep -q '^OK crypto_ai'; pass 'archive created'
set=$(run src bash -c 'ls -d /w/arch/crypto_ai-*')
files=$(run src bash -c "ls -A $set | LC_ALL=C sort | tr '\n' ' '")
[[ "$files" == 'SHA256SUMS cron.job.csv.age inventory.txt.age manifest.txt.age net._http_response.csv.age portable.dump.age source.dump.age ' ]] || { echo "$files"; exit 1; }; pass 'only encrypted files are left'
[[ "$(sql src "select sum(n_tup_ins+n_tup_upd+n_tup_del) from pg_stat_user_tables")" == "$before" ]]; pass 'the source did not change'

echo '== The target must be empty (F01-01)'
refuse() { # refuse <name> <statement>: refused before the first change, structure and data as before
  local a; fresh b8_test; sql dst "$2" >/dev/null; a=$(state_of b8_test)
  expect TARGET_NOT_EMPTY "$1" run dst backup/portable_restore.sh "$set" /w/key
  [[ "$(state_of b8_test)" == "$a" ]] || { echo "FAIL: $1 changed the target"; exit 1; }
}
refuse 'table with rows in public' 'create table public.keep(id int primary key,v text); insert into public.keep values (1,$$x$$),(2,$$y$$)'
refuse 'function in public' 'create function public.keep() returns int language sql as $$select 1$$'
refuse 'additional empty schema' 'create schema extra'
refuse 'schema named public_old' 'create schema public_old; create table public_old.t(i int); insert into public_old.t values (7)'
refuse 'sequence in public' 'create sequence public.keep_seq start 5'
refuse 'view in public' 'create view public.keep_v as select 1 one'
refuse 'type in public' "create type public.mood as enum ('a','b')"
refuse 'domain in public' 'create domain public.positive as int check(value>0)'
refuse 'extension' 'create extension pgcrypto'
refuse 'large object' 'select lo_from_bytea(0,$$x$$)'
fresh b8_test; sql dst 'create function public.keep() returns int language sql as $$select 1$$'
REM='' expect TARGET_NOT_EMPTY 'the scheduled restore uses the same check' run dst backup/restore.sh latest /w/key b8_test
DB=postgres expect TARGET_NOT_SUITABLE 'maintenance database' run dst backup/portable_restore.sh "$set" /w/key
DB=nope expect TARGET_CONNECT 'missing database' run dst backup/portable_restore.sh "$set" /w/key
fresh b8_test
run dst backup/portable_restore.sh "$set" /w/key | tee /dev/stderr | grep -q 'match=yes'; pass 'portable restore equals the manifest on plain PostgreSQL'
[[ "$(sql dst 'select count(*) from pg_trigger t join pg_class c on c.oid=tgrelid join pg_namespace n on n.oid=relnamespace where not tgisinternal and nspname like $$crypto%$$')" == 3 ]]; pass 'three triggers restored'
a=$(state_of b8_test); expect TARGET_NOT_EMPTY 'second restore' run dst backup/portable_restore.sh "$set" /w/key; [[ "$(state_of b8_test)" == "$a" ]]; pass 'the restored database is unchanged'

echo '== Damaged archives'
fresh b8_test
expect DECRYPT 'wrong key' run dst backup/portable_restore.sh "$set" /w/other
run src bash -c "cp -r $set /w/bad; printf x | dd of=/w/bad/portable.dump.age bs=1 seek=900 conv=notrunc 2>/dev/null"
expect CHECKSUM 'corrupted archive' run dst backup/portable_restore.sh /w/bad /w/key
run src bash -c "cd /w/bad && sha256sum *.age > SHA256SUMS"
expect DECRYPT 'corrupted archive with a new checksum' run dst backup/portable_restore.sh /w/bad /w/key
edit "$set" lie manifest.txt 's/^\(table crypto_b5.paper_positions rows=\)3/\14/'
expect MANIFEST_DIFFERS 'one row difference' run dst backup/portable_restore.sh /w/lie /w/key

echo "ALL PASS $n"
