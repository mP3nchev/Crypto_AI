#!/usr/bin/env bash
# M2-01 and M2-02: the committed baseline is what the running system is made of.
. "$(dirname "$0")/common.sh"
db/tools/build_baseline.sh "$tmp/one" >/dev/null; db/tools/build_baseline.sh "$tmp/two" >/dev/null
cmp "$tmp/one" "$tmp/two"; pass 'two builds give the same file'
cmp "$tmp/one" db/baseline/001_crypto.sql; pass 'the committed baseline is that file'
build_source b8_test_1; live_fingerprint b8_test_1; pass 'the build equals the fingerprint of the running system'
new_db b8_test_2
print() { q -d "$1" -f db/tests/fingerprint.sql; }
print b8_test_1 > "$tmp/live"; print b8_test_2 > "$tmp/new"
cmp "$tmp/live" db/live/objects.txt; pass 'db/live/objects.txt lists the objects of the running system'
[[ $(grep -c '^function ' "$tmp/live") == 41 && $(grep -c '^function ' "$tmp/new") == 39 && $(wc -l < "$tmp/live") -gt 700 ]]; pass "$(wc -l < "$tmp/live") objects read, 41 functions in the running system and 39 in the baseline"
for k in column constraint default function index rls schema sequence trigger table view depends; do grep -q "^$k " "$tmp/live" || { echo "FAIL: no $k"; exit 1; }; done; pass 'every kind of object is present'
db/tools/check_objects.sh b8_test_2 >/dev/null; pass 'the check that a restore uses accepts the baseline'
delta() { diff "$tmp/live" "$1" | sed -n 's/^\([<>]\) /\1 /p' || true; }
grep -v '^#' db/tests/allowed_differences.txt > "$tmp/allowed"; [[ $(wc -l < "$tmp/allowed") == 14 ]]
delta "$tmp/new" > "$tmp/delta"; diff "$tmp/allowed" "$tmp/delta"; pass "the only differences are the $(wc -l < "$tmp/delta") allowed ones"
eq '39 functions in the new database' "$(q -d b8_test_2 -c "select count(*) from pg_proc p join pg_namespace n on n.oid=pronamespace where nspname like 'crypto\_%'")" 39
eq 'nothing refers to Supabase' "$(q -d b8_test_2 -c "select count(*) from pg_proc p join pg_namespace n on n.oid=pronamespace where nspname !~ '^(pg_|information_schema)' and prosrc ~ '\m(auth|net|cron|storage|vault|extensions)\.'")" 0
# Each changed object must be reported. Every case has its own database, so that one cannot hide another.
broken() { # broken <name> <statement> <expected text>
  q -d postgres -c 'drop database if exists b8_test_3' -c 'create database b8_test_3 template b8_test_2' 2>/dev/null
  q -d b8_test_3 -c "$2" >/dev/null; print b8_test_3 > "$tmp/bad"; delta "$tmp/bad" > "$tmp/bad.delta"
  if diff "$tmp/allowed" "$tmp/bad.delta" > "$tmp/why"; then echo "FAIL: not noticed: $1"; exit 1; fi
  if db/tools/check_objects.sh b8_test_3 >/dev/null 2>&1; then echo "FAIL: check_objects.sh accepts: $1"; exit 1; fi
  grep -q -- "$3" "$tmp/why" || { echo "FAIL: $1"; cat "$tmp/why"; exit 1; }; pass "negative: $1"; }
broken 'one digit in a function' "do \$\$declare f text:=pg_get_functiondef('crypto_b5.cash_exit'::regproc);g text:=replace(f,'/100 else','/99 else');begin if f=g then raise 'x';end if;execute g;end\$\$" 'function crypto_b5.cash_exit'
broken 'additional function' 'create function crypto_b5.extra() returns int language sql as $$select 1$$' 'function crypto_b5.extra'
broken 'overloaded function' 'create function crypto_b5.ms(text) returns int language sql as $$select 1$$' 'function crypto_b5.ms(text)'
broken 'column type' 'alter table crypto_skip.paper_equity alter equity type double precision' 'column crypto_skip.paper_equity.equity'
broken 'default' "alter table crypto_b5.paper_config alter fee set default 0.001" 'default crypto_b5.paper_config.fee'
broken 'not null' 'alter table crypto_b5.paper_positions alter symbol drop not null' 'column crypto_b5.paper_positions.symbol'
broken 'constraint' "do \$\$declare c text;begin select conname into c from pg_constraint where conrelid='crypto_b5.paper_candles'::regclass and contype='c' limit 1;execute format('alter table crypto_b5.paper_candles drop constraint %I',c);end\$\$" 'constraint crypto_b5.paper_candles'
broken 'index' "do \$\$declare c text;begin select indexrelid::regclass into c from pg_index where indrelid='crypto_b5.paper_monitor_runs'::regclass and indpred is not null limit 1;execute 'drop index '||c;end\$\$" 'index crypto_b5'
broken 'disabled trigger' 'alter table crypto_b4.telegram_signals disable trigger user' 'trigger crypto_b4.telegram_signals'
broken 'view' "do \$\$declare f text:=pg_get_viewdef('crypto_b7.tech3_slots'::regclass);begin execute 'create or replace view crypto_b7.tech3_slots with(security_invoker=true) as '||replace(f,'00:10:00','00:11:00');end\$\$" 'view crypto_b7.tech3_slots'
broken 'view without security_invoker' 'alter view crypto_b7.tech3_slots reset (security_invoker)' 'view crypto_b7.tech3_slots'
broken 'row level security' 'alter table crypto_b5.paper_positions disable row level security' 'rls crypto_b5.paper_positions'
broken 'search_path of a function' 'alter function crypto_b2.dispatch(jsonb) set search_path=public' 'function crypto_b2.dispatch'
broken 'SECURITY DEFINER' 'alter function crypto_b2.dispatch(jsonb) security definer' 'function crypto_b2.dispatch'
broken 'sequence' 'alter sequence crypto_b4.scan_results_id_seq increment 2' 'sequence crypto_b4.scan_results_id_seq'
broken 'missing table' 'drop table crypto_skip.trade_proof cascade' 'table crypto_skip.trade_proof'
finish
