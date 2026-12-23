#!/usr/bin/env bash
# M2-09: the suites of Batch 6 to 10 and A1 on the new baseline. The files are run as they are; what has to differ is written here.
. "$(dirname "$0")/common.sh"
new_db b8_test_1
suite() { # suite <file> <number of PASS lines> [sed script]
  local want=$2 out; sed "${3:-}" "$1" > "$tmp/suite.sql"
  [[ -z "${3:-}" ]] || ! cmp -s "$1" "$tmp/suite.sql" || { echo "FAIL: $1 was not adapted"; exit 1; }
  # -f keeps \copy and \gset working; the assertions are switched on by the files themselves and once more here.
  out=$(PGOPTIONS='-c plpgsql.check_asserts=on' psql -Xq -v ON_ERROR_STOP=1 -d b8_test_1 -f "$tmp/suite.sql" 2>&1) || { echo "$out" | tail -5; echo "FAIL: $1"; exit 1; }
  [[ $(grep -cE 'NOTICE: .*(PASS|passed)' <<<"$out") == "$want" ]] || { echo "$out" | tail -5; echo "FAIL: $1: not $want PASS lines"; exit 1; }
  # The same file with a broken assertion has to fail.
  awk '{l[NR]=$0} /raise notice .*(PASS|passed)/{p=NR} END{for(i=1;i<=NR;i++){if(i==p)print " assert false,'"'"'INJECTED'"'"';";print l[i]}}' "$tmp/suite.sql" > "$tmp/broken.sql"
  if out=$(psql -Xq -v ON_ERROR_STOP=1 -d b8_test_1 -f "$tmp/broken.sql" 2>&1); then echo "FAIL: broken assertion in $1 not reported"; exit 1; fi
  grep -q INJECTED <<<"$out" || { echo "$out" | tail -3; echo "FAIL: $1 broke for another reason"; exit 1; }
  pass "$1: $want PASS, and a broken assertion is reported"; }
suite batch6/regression.sql 2
# Batch 9 replaced 6 pages of 10 seconds by 12 pages of 5 seconds.
suite batch6/tests.sql 3 "s/jsonb_array_length(j->'targets')-6,/jsonb_array_length(j->'targets')-12,/; s/for page in reverse 5\.\.1 loop/for page in reverse 11..1 loop/"
suite batch7/history.sql 1
# The login of the Dashboard is replaced by the role crypto_report; the "other user" case belongs to the sessions of phase 3.
suite batch7/tests.sql 3 "/OTHER_USER/d; s/public\.crypto_b7_report/api.report/g; s/role anon/role crypto_api/; s/'authenticated'/'crypto_report'/; s/role authenticated/role crypto_report/; /insert into auth.users/d; /^insert into reader/d; /request.jwt.claim.sub/d"
suite batch9/pages.sql 1
suite batch9/cycle.sql 1
# Batch 9 needs a slot of the present hour. Only this test database accepts any minute, as batch9/check.sh does.
q -d b8_test_1 -c "do \$\$declare f text:=pg_get_functiondef('crypto_b2.dispatch(jsonb)'::regprocedure);g text:=replace(f,'slot+interval ''15 minutes''','slot+interval ''60 minutes''');begin if f=g then raise 'x';end if;execute g;end\$\$"
suite batch9/check.sql 2 "s/has_function_privilege('anon',/has_function_privilege('crypto_api',/; s/^ begin perform public.crypto_b2_control('{}');.*/ set local role crypto_report; begin perform api.control('{}');raise exception 'UNAUTHORIZED';exception when insufficient_privilege then null;end; reset role;/"
suite batch10/test.sql 1 "/^select set_config('request.headers'/d; s/has_function_privilege('anon','public.crypto_skip_report()'/has_function_privilege('crypto_api','api.skip_report()'/"
suite tests/a1/first_scan.sql 1
suite tests/a1/skip_partial_commit.sql 1
eq 'no suite left a record' "$(q -d b8_test_1 -c "select (select count(*) from crypto_b5.paper_positions)+(select count(*) from crypto_b5.paper_candles)+(select count(*) from crypto_b5.paper_monitor_runs)+(select count(*) from crypto_b4.scan_cycles)")" 0
new_db b8_test_2 # for batch8/test.cjs, which db/tests/run.sh starts outside this container
finish
