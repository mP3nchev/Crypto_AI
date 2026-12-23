#!/usr/bin/env bash
# Batch 9, Batch 10 and A1 checks on a throwaway PostgreSQL 17 at 127.0.0.1. Never connects to Supabase.
# A zero exit code is not enough: every suite must also print its PASS lines, and a broken assert must fail.
set -Eeuo pipefail
cd "$(dirname "$0")/../.."
[[ "${PGHOST:-}" == 127.0.0.1 && "${PGDATABASE:-}" == b8_test ]] || { echo 'needs PGHOST=127.0.0.1 PGDATABASE=b8_test'; exit 2; }
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
q() { psql -Xq -v ON_ERROR_STOP=1 "$@"; }
[[ "$(q -d postgres -Atc "select current_setting('server_version_num')::int/10000")" == 17 ]] || { echo 'needs PostgreSQL 17'; exit 2; }

fresh() { # setup.sql creates cluster-wide roles, so a clean start removes them as well
  q -d postgres -c 'drop database if exists b8_test' -c 'drop role if exists anon' -c 'drop role if exists authenticated' -c 'create database b8_test' 2>/dev/null
  q -f batch9/setup.sql
}
build_live() { # the same order in which the running system was built
  fresh
  q -c "insert into crypto_b2.access_guard values (encode(sha256('dummy'),'hex'),now()+interval '2 hours')"
  for f in batch9/upgrade.sql batch9/windows.sql batch9/tech.sql batch10/shadow.sql; do q -f "$f"; done
}
need() { # need <log> <count> <text>
  local n; n=$(grep -cF -- "$3" "$1" || true)
  [[ "$n" == "$2" ]] || { echo "FAIL: expected $2 x '$3', found $n"; cat "$1"; exit 1; }
  echo "ok $2 x $3"
}
inject() { # inject <source> <marker> <target>: one broken assert right before the PASS line
  awk -v m="$2" '{l[NR]=$0} index($0,m){p=NR} END{for(i=1;i<=NR;i++){if(i==p)print " assert false,'"'"'INJECTED'"'"';";print l[i]}}' "$1" > "$3"
  ! cmp -s "$1" "$3" || { echo "FAIL: nothing injected into $1"; exit 1; }
}
must_fail() { # must_fail <file> <marker>: the same suite with a broken assert has to be reported
  local log="$out/negative.log"
  inject "$1" "$2" "$out/broken.sql"
  if q -f "$out/broken.sql" > "$log" 2>&1; then echo "FAIL: a broken assert in $1 was not reported"; exit 1; fi
  grep -q INJECTED "$log" && ! grep -qF -- "$2" "$log" || { echo "FAIL: $1 failed for another reason"; cat "$log"; exit 1; }
  echo "ok broken assert in $1 is reported"
}
must_fail_b9() { # the whole batch9/check.sh, from a copy of the tree with one broken file
  local log="$out/negative.log" tree="$out/tree"
  rm -rf "$tree"; mkdir "$tree"; cp -r batch? "$tree/"
  inject "$1" "$2" "$tree/$1"
  fresh > /dev/null 2>&1
  if (cd "$tree" && bash -o pipefail batch9/check.sh) > "$log" 2>&1; then echo "FAIL: a broken assert in $1 was not reported"; exit 1; fi
  grep -q INJECTED "$log" || { echo "FAIL: $1 failed for another reason"; cat "$log"; exit 1; }
  echo "ok broken assert in $1 stops batch9/check.sh"
}

echo '== Build from Git equals the running system'
build_live > "$out/build.log" 2>&1 || { cat "$out/build.log"; exit 1; }
psql -Xq -v ON_ERROR_STOP=1 -f db/live/fingerprint.sql > "$out/fingerprint.txt"
diff -u db/live/fingerprint.txt "$out/fingerprint.txt"; echo "ok $(wc -l < "$out/fingerprint.txt") fingerprint lines"

echo '== Batch 10 and A1'
q -f batch10/test.sql > "$out/b10.log" 2>&1 || { cat "$out/b10.log"; exit 1; }
need "$out/b10.log" 1 'PASS isolation, overlapping asset, skip replay, gap, access'
for f in first_scan skip_partial_commit; do q -f "tests/a1/$f.sql" > "$out/$f.log" 2>&1 || { cat "$out/$f.log"; exit 1; }; need "$out/$f.log" 1 'PASS A1'; done
must_fail batch10/test.sql 'PASS isolation, overlapping asset'
must_fail tests/a1/first_scan.sql 'PASS A1 first scan'
must_fail tests/a1/skip_partial_commit.sql 'PASS A1 partial commit'

echo '== Batch 9'
fresh > "$out/setup.log" 2>&1 || { cat "$out/setup.log"; exit 1; }
bash -o pipefail batch9/check.sh > "$out/b9.log" 2>&1 || { cat "$out/b9.log"; exit 1; }
need "$out/b9.log" 1 'PASS unique monitor slot, manual isolation, anon denial'
need "$out/b9.log" 2 'PASS replay'
need "$out/b9.log" 1 'PASS 12 pages and retained evidence'
need "$out/b9.log" 1 'PASS TECH3, duplicate batch, retry and cost ledger'
need "$out/b9.log" 1 'PASS scanner scope and monitor guards'
if grep -nE '(ERROR|FATAL):' "$out/b9.log"; then echo 'FAIL: SQL error in the batch 9 log'; exit 1; fi
must_fail_b9 batch9/check.sql 'PASS unique monitor slot'
must_fail_b9 batch9/check.sql 'PASS replay'
must_fail_b9 batch9/pages.sql 'PASS 12 pages'
must_fail_b9 batch9/cycle.sql 'PASS TECH3'
echo 'ALL PASS'
