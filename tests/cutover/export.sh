#!/usr/bin/env bash
# M7-01 on a synthetic old system that has reached the end of its drain: refusals, the decision of the owner, both archives, two copies.
#   tests/cutover/export.sh   (needs crypto-ai-backup:dev)
set -Eeuo pipefail
if [[ "${THROWAWAY:-}" != yes ]]; then cd "$(dirname "$0")/../.."; c=exp$$; trap 'docker rm -fv $c >/dev/null 2>&1' EXIT
  docker run -d --name $c --network none --tmpfs /w:mode=1777 -v "$PWD:/repo:ro" -w /repo -e THROWAWAY=yes -e PGHOST=127.0.0.1 -e PGUSER=postgres -e POSTGRES_PASSWORD=x -e PGPASSWORD=x -e TO=2026-12-18T11:00Z -e POSTGRES_INITDB_ARGS='--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8' --entrypoint docker-entrypoint.sh crypto-ai-backup:dev postgres -c timezone=UTC -c fsync=off -c listen_addresses='*' >/dev/null
  for i in $(seq 120); do docker exec $c psql -Xqc 'select 1' >/dev/null 2>&1 && break; [[ $i != 120 ]]; sleep 0.5; done; docker exec $c bash tests/cutover/export.sh; exit; fi
. "$(dirname "$0")/../../db/tests/common.sh"
bash tests/migration/synthetic.sh source; export PGDATABASE=b8_test_2 ANY_MINUTE=1 GIT_SHA=test AGE_RECIPIENTS=$tmp/pub; age-keygen -o "$tmp/key" 2>/dev/null; age-keygen -y "$tmp/key" > "$AGE_RECIPIENTS"; mkdir -m 0777 "$tmp/out"; ARCHIVE_DIR_TOKEN=$(backup/host_check.sh "$tmp/out" | sed 's/.*=//'); export ARCHIVE_DIR_TOKEN
js() { [[ "$(q -d postgres -v j="$(cat "$r")" <<<"select ($1) from (select :'j'::jsonb j) x")" == t ]] || { cat "$r"; exit 1; }; }; E=ops/export.sh; X=tech3_2026_12; money() { q -d b8_test_2 -f db/tests/state.sql | md5sum; }; m0=$(money)
[[ $(date -u +%s) -ge $(date -u -d 2027-01-20T16:15Z +%s) ]] || expect TOO_EARLY 'the real period, before 20.01.2027 16:15 UTC' $E check $X
expect TIME_ONLY_IN_SIMULATION 'another time without the word simulation' env NOW=2027-02-01T00:00Z $E check $X; expect PERIOD_NOT_IN_ARCHIVED_PERIODS 'an unknown period' $E check other
export SIMULATION=yes DRAIN_END=2026-12-18T11:00Z
NOW=2026-12-18T11:14:59Z expect TOO_EARLY 'one second too early' $E check $X; export NOW=2026-12-18T11:15:00Z
DRAIN_END=2026-12-18T12:00Z NOW=2026-12-18T12:15Z expect NOT_DRAINED 'the last Monitor before the end of the drain' $E check $X
left=$($E check $X || true); grep -qE "^LEFT $X main\.(OPEN|PENDING|QUEUED)=" <<<"$left"; pass "what is left is named: ${left#LEFT "$X" }"
expect OWNER_DECISION_REQUIRED 'an open position without a decision' $E run $X "$tmp/out"
printf 'LEFT %s main.OPEN=99\nDECISION Archived with its status, the owner accepts it.\nOWNER 2026-12-18\n' $X > "$tmp/d"; expect DECISION_IS_ABOUT_ANOTHER_STATE 'a decision about another state' $E run $X "$tmp/out" --decision "$tmp/d"
printf '%s\nDECISION ok\nOWNER 2026-12-18\n' "$left" > "$tmp/d"; expect DECISION_INCOMPLETE 'a decision without a reason' $E run $X "$tmp/out" --decision "$tmp/d"
eq 'nothing was exported' "$(ls "$tmp/out")" ''
printf '%s\nDECISION Archived with its status, the owner accepts it.\nOWNER 2026-12-18\n' "$left" > "$tmp/d"
expect SOURCE_CHANGED_DURING_EXPORT 'somebody writes during the export' env bash -c 'age() { [[ -e '"$tmp"'/hit || "$*" != *manifest* ]] || { touch '"$tmp"'/hit; psql -Xqc "insert into crypto_b5.paper_monitor_runs(run_id,probe,until_ms) values(null,false,1)" >&2; }; command age "$@"; }; export -f age; exec "$@"' _ $E run $X "$tmp/out" --decision "$tmp/d"
q -d b8_test_2 -c 'delete from crypto_b5.paper_monitor_runs where until_ms=1'; [[ -z "$(find "$tmp/out" -name '*.json')" ]]; pass 'and no result was written'; rm -rf "$tmp"/out/crypto_ai-*; sleep 1
$E run $X "$tmp/out" --decision "$tmp/d" | tail -1 | grep -q '^OK exported'; r=$(ls "$tmp"/out/*.json); s=${r%.json}; pass 'exported with the decision'
eq 'Source, Portable, manifest, inventory and two tables of evidence' "$(cd "$s" && ls | xargs)" 'SHA256SUMS cron.job.csv.age inventory.txt.age manifest.txt.age net._http_response.csv.age portable.dump.age source.dump.age'
js "(j->>'synthetic')::boolean and (j->>'copies')='0' and j->>'left'<>'' and j->>'decision' ~ 'owner accepts' and j->>'sums' ~ '^[0-9a-f]{64}\$' and (j->'facts'->>'main_drained')::boolean"; pass 'the result holds the facts, the decision, and says that it is synthetic'
eq 'no number of the source has changed' "$(money)" "$m0"
mkdir "$tmp/c1" "$tmp/c2"; cp "$s"/* "$tmp/c1/"; cp "$s"/* "$tmp/c2/"; expect THE_SAME_COPY_TWICE 'one copy named twice' $E confirm "$r" "$tmp/key" "$tmp/c1" "$tmp/c1/../c1"
printf x >> "$tmp/c2/portable.dump.age"; expect CHECKSUM_2 'a damaged copy' $E confirm "$r" "$tmp/key" "$tmp/c1" "$tmp/c2"; (cd "$tmp/c2" && sha256sum -- *.age > SHA256SUMS); expect ANOTHER_ARCHIVE 'a copy with sums of its own' $E confirm "$r" "$tmp/key" "$tmp/c1" "$tmp/c2"; cp "$s"/* "$tmp/c2/"
age-keygen -o "$tmp/other" 2>/dev/null; expect NOT_READABLE 'another key' $E confirm "$r" "$tmp/other" "$tmp/c1" "$tmp/c2"; $E confirm "$r" "$tmp/key" "$tmp/c1" "$tmp/c2" | grep -q OK; js "j->>'copies'='2' and j->>'confirmed_at' is not null"; pass 'two whole copies are recorded'
# The same without anything left: no decision is needed, and none is accepted. Only this copy of the synthetic data is changed.
q -d b8_test_2 -c "set session_replication_role=replica; update crypto_b5.paper_positions set status='EXPIRED' where status in ('QUEUED','PENDING','OPEN','AMBIGUOUS'); update crypto_skip.paper_positions set status='EXPIRED' where status in ('QUEUED','PENDING','OPEN','AMBIGUOUS'); update crypto_b5.paper_config set paused=null; update crypto_skip.paper_config set paused=null; delete from crypto_b5.paper_positions a where status='SKIPPED' and not exists(select from crypto_skip.paper_positions b where b.signal_id=a.signal_id)"
eq 'a finished period' "$($E check $X)" "OK finished $X"; expect NOTHING_TO_DECIDE 'a decision about nothing' $E run $X "$tmp/out" --decision "$tmp/d"
finish
