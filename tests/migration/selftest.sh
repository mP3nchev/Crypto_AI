#!/usr/bin/env bash
# The harness itself: twice the same result, NOT PROVEN without inputs, and an exit that is not zero for a difference.
set -Eeuo pipefail
cd "$(dirname "$0")/../.."; h=tests/migration; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT; n=0
code() { local want=$1 name=$2 rc=0; shift 2; "$@" > "$t/log" 2>&1 || rc=$?; [[ $rc == "$want" ]] || { tail -40 "$t/log"; echo "FAIL $name: exit $rc, expected $want"; exit 1; }; n=$((n+1)); echo "ok $n $name → exit $rc"; }
field() { node -p "JSON.parse(require('fs').readFileSync('$1/summary.json','utf8')).$2"; }
mkdir "$t"/{w,o1,o2,o3}; ($h/run.sh --out "$t/o1" --work "$t/w" > "$t/first" 2>&1; echo $? > "$t/rc1") & a=$!; ($h/run.sh --out "$t/o2" > "$t/second" 2>&1; echo $? > "$t/rc2") & b=$!; wait $a || true; wait $b || true
sed -n '/^== comparison/,$p' "$t/first"; [[ "$(cat "$t/rc1") $(cat "$t/rc2")" == '0 0' ]] || { tail -60 "$t/first" "$t/second"; exit 1; }
[[ "$(field "$t/o1" result_sha256)" == "$(field "$t/o2" result_sha256)" ]]; n=1; echo "ok 1 two runs from zero give the same result $(field "$t/o1" result_sha256)"
code 3 'no archive' $h/run.sh --archive "$t/none" --key "$t/none" --out "$t/o3"; [[ "$(field "$t/o3" result)" == 'NOT PROVEN' ]]
cp -r "$t/w/set" "$t/bad"; echo x >> "$t/bad/manifest.txt.age"; echo k > "$t/key"; code 1 'an archive that differs from its checksums' $h/run.sh --archive "$t/bad" --key "$t/key" --out "$t/o3"
again() { rm -rf "$t/x"; cp -r "$t/w" "$t/x"; "$1"; code "$2" "$3" node $h/data.mjs compare "$t/x" "$t/o3" synthetic; grep -q "$4" "$t/log" || { cat "$t/log"; exit 1; }; }
a() { sed -i '0,/^position .*"pnl": -\?[0-9]/s/"pnl": \(-\?[0-9]*\)/"pnl": 9\1/' "$t/x/out/new"; }; again a 1 'one other profit in the new engine' 'FAIL .*T3 .*: pnl'
b() { sed -i '/^equity/{x;s/^/x/;/^x\{5\}$/{x;d};x}' "$t/x/out/new"; }; again b 1 'one missing hour of equity' 'FAIL .*T4'
c() { sed -i 's/"total_score": /"total_score": 1/' "$t/x/out/cycles.b8_test_1" "$t/x/out/cycles.b8_test_2"; }; again c 1 'another recorded score' 'FAIL .*T2 .*total_score'
d() { sed -i 's/"net_r": \(-\?\)\([0-9]\)/"net_r": \11\2/g' "$t/x/out/report.new"; }; again d 1 'another number in a report' 'FAIL .*T6'
e() { rm "$t/x/out/history"; }; again e 3 'no history: NOT PROVEN, not passed' 'NOT PROVEN T3  H'
f() { rm "$t/x/out/scenario.new" "$t/x/out/scenario.old"; }; again f 3 'no scenarios: NOT PROVEN' 'RESULT NOT PROVEN'
echo "MIGRATION HARNESS ALL PASS $n"
