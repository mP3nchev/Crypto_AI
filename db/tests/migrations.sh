#!/usr/bin/env bash
# M2-03, second half: db/migrate.sh repeated, interrupted, started twice, and with changed files.
. "$(dirname "$0")/common.sh"
q -d postgres -f db/roles.sql
mkdir "$tmp/m"; export MIGRATION_DIRS="$tmp/m"
new() { q -d postgres -c "create database $1 owner crypto_owner"; db=$1; }
put() { printf '%s\n' "$2" > "$MIGRATION_DIRS/$1"; }
m() { db/migrate.sh "$db" period "$@"; }
names() { q -d "$db" -c "select coalesce(string_agg(left(name,3),' ' order by name),'') from ops.migrations"; }
with() { # with <file> <text> <expected reason> <name>: a copy of the folder with one more or one changed file
  local d; d=$(mktemp -d "$tmp/case.XXXX"); cp "$tmp"/m/*.sql "$d/"; printf '%s\n' "$2" > "$d/$1"; MIGRATION_DIRS=$d expect "$3" "$4" m; }

new crypto_mig
put 001_a.sql 'create schema s; create table s.a(i int);'; put 002_b.sql 'insert into s.a values (1);'
eq 'first run' "$(m)" 'OK applied=2 total=2'; eq 'the second run changes nothing' "$(m)" 'OK applied=0 total=2'; eq 'the row was inserted once' "$(q -d $db -c 'select count(*) from s.a')" 1
put 003_c.sql 'create table s.c(i int); insert into s.c values (1); select 1/0;'
expect 'division by zero' 'a migration with an error' m; eq 'nothing of it is left' "$(names) $(q -d $db -c "select to_regclass('s.c') is null")" '001 002 t'
put 003_c.sql 'create table s.c(i int);'; eq 'the corrected file is applied' "$(m)" 'OK applied=1 total=3'
with 002_b.sql 'insert into s.a values (2);' 'MIGRATION_CHANGED 002_b.sql' 'an applied file was changed'
mkdir "$tmp/less"; cp "$tmp/m/001_a.sql" "$tmp/m/002_b.sql" "$tmp/less/"; MIGRATION_DIRS="$tmp/less" expect 'MIGRATION_UNKNOWN 003_c.sql' 'an applied file is missing' m
put 005_e.sql 'create table s.e(i int);'; m >/dev/null
with 004_d.sql 'select 1;' 'MIGRATION_OUT_OF_ORDER 004_d.sql' 'a new file before an applied one'
for t in 'commit;' 'BEGIN;' '  rollback ;' '\i x' 'end;' 'start transaction;'; do with 006_f.sql "$t" TRANSACTION_CONTROL_IN_006_f.sql "a file with: $t"; done
with 006_f.sql 'select 1; commit; select 2;' TRANSACTION_WAS_SPLIT 'a commit hidden in the middle of a line'
with 005_z.sql 'select 1;' BAD_MIGRATION_NAME 'two files with one number'
eq 'none of them left a record' "$(names)" '001 002 003 005'
eq 'the refused change was not run' "$(q -d $db -c 'select count(*) from s.a')" 1

put 006_f.sql 'create table s.f(i int); select pg_sleep(2);'
m > "$tmp/r1" 2>&1 & a=$!; m > "$tmp/r2" 2>&1 & b=$!; wait $a; wait $b
eq 'two runs at the same time' "$(cat "$tmp/r1" "$tmp/r2" | grep '^OK' | sort | tr '\n' ' ')" 'OK applied=0 total=5 OK applied=1 total=5 '
printf '%s\n' 'create table s.h(i int); select pg_sleep(30);' > "$tmp/h"; mkdir "$tmp/slow"; cp "$tmp"/m/*.sql "$tmp/slow/"; cp "$tmp/h" "$tmp/slow/007_h.sql"
MIGRATION_DIRS="$tmp/slow" m > "$tmp/r1" 2>&1 & a=$!
for _ in $(seq 100); do [[ "$(q -d postgres -c "select count(*) from pg_stat_activity where datname='crypto_mig' and wait_event='PgSleep'")" == 1 ]] && break; sleep 0.1; done
eq 'the running migration was stopped' "$(q -d postgres -c "select count(pg_terminate_backend(pid)) from pg_stat_activity where datname='crypto_mig'")" 1
rc=0; wait $a || rc=$?; [[ $rc != 0 ]]; eq 'nothing of the interrupted file is left' "$(names) $(q -d $db -c "select to_regclass('s.h') is null")" '001 002 003 005 006 t'
put 007_h.sql 'create table s.h(i int);'; eq 'the same command finishes the work' "$(m)" 'OK applied=1 total=6'

new crypto_full; q -d $db -c 'create table public.keep(i int)'; expect TARGET_NOT_EMPTY 'a database with other objects' m; eq 'it was not touched' "$(q -d $db -c "select to_regnamespace('ops') is null")" t
q -d postgres -c 'create database crypto_foreign'; db=crypto_foreign; expect DATABASE_NOT_OWNED 'a database of another owner' m
q -d postgres -c "create database crypto_c owner crypto_owner template template0 locale_provider libc locale 'C'"; db=crypto_c; expect DATABASE_LOCALE 'a database with another collation' m
new crypto_empty; expect NOT_MIGRATED '--check on an empty database' m --check
 expect NOT_A_RESTORED_ARCHIVE '--restored on an empty database' m --restored
finish
