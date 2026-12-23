#!/usr/bin/env bash
# T5b and T7: the old system (public RPC, pg_net) and the new one (api.*) live through the same period with the same market and clock.
# Every answer is compared as text and every table row by row. Decimals count.
. "$(dirname "$0")/common.sh"
from=2026-12-17T14:00Z; to=2026-12-27T14:00Z; [[ "${FULL:-}" != yes ]] || to=2027-01-20T16:00Z # the first ten days, or the whole period
build_source b8_test_1; live_fingerprint b8_test_1; pass 'the old side equals the running system'
new_db b8_test_2; q -d b8_test_2 -v name=tech3 -v warmup_from=$from -v starts_at=2026-12-17T16:00Z -v scan_end=2027-01-16T16:00Z -v drain_end=2027-01-20T16:00Z -f db/period.sql >/dev/null
for d in "1 old" "2 new"; do set -- $d
  q -d "b8_test_$1" -c "alter database b8_test_$1 set timezone='UTC'"
  q -d "b8_test_$1" -f db/tests/clock.sql
  q -d "b8_test_$1" -c "update crypto_b5.paper_config set since_at='$from'" -f db/tests/world.sql -f "db/tests/rpc_$2.sql" -f db/tests/hour.sql
done
# The engine is changed on one side only: the comparison has to notice it.
q -d postgres -c 'create database b8_test_3 template b8_test_2 owner crypto_owner'
q -d b8_test_3 <<'S'
alter database b8_test_3 set timezone='UTC';
alter table crypto_b5.paper_config disable trigger user; update crypto_b5.paper_config set slip=0.00051;
S
live() { # one transaction per hour, as in production
  q -d "$1" -c "select format('select t.hour(%L);',h) from generate_series('$from'::timestamptz,'$2'::timestamptz,interval '1 hour') h" > "$tmp/$1.hours"
  q -d "$1" -f "$tmp/$1.hours" >/dev/null
  q -d "$1" -c 'select at,step,r from t.log order by n' > "$tmp/$1.log"; q -d "$1" -c 'select t.state()' > "$tmp/$1.state"; }
live b8_test_1 "$to" & a=$!; live b8_test_2 "$to" & b=$!; live b8_test_3 2026-12-18T10:00Z & c=$!
wait $a; wait $b; wait $c
same() { cmp -s "$tmp/$1" "$tmp/$2" || { diff "$tmp/$1" "$tmp/$2" | head -6 | cut -c1-600; echo "FAIL: $1 and $2 differ"; exit 1; }; }
# The one allowed difference in an answer: health.credential_expires was the expiry of the header token (crypto_b2.access_guard), which no longer exists.
k=$(grep -c '|report .*"credential_expires": "2100-01-01T00:00:00+00:00"' "$tmp/b8_test_1.log"); eq 'credential_expires is null in every new report' "$(grep -c '|report .*"credential_expires": null' "$tmp/b8_test_2.log")" "$k"
sed -i 's/"credential_expires": "2100-01-01T00:00:00+00:00"/"credential_expires": null/' "$tmp/b8_test_1.log"
same b8_test_1.log b8_test_2.log; pass "$(wc -l < "$tmp/b8_test_1.log") answers are the same text"
same b8_test_1.state b8_test_2.state; [[ $(wc -l < "$tmp/b8_test_1.state") -ge 40 ]]; pass "$(wc -l < "$tmp/b8_test_1.state") tables have the same rows"
lines=$(wc -l < "$tmp/b8_test_3.log"); [[ $lines -gt 100 ]]; ! cmp -s <(head -"$lines" "$tmp/b8_test_1.log") "$tmp/b8_test_3.log"; pass 'negative: slippage of 0.051 % instead of 0.05 % is noticed'
# An empty comparison is not a proof: what the period must have contained.
q -d b8_test_2 -c "select k||' '||n from (values
 ('scans',(select count(*) from crypto_b4.scan_cycles where finished_at is not null)),('monitor_jobs',(select count(*) from crypto_b5.paper_monitor_runs where status in ('OK','EMPTY'))),('monitor_incomplete',(select count(*) from crypto_b5.paper_monitor_runs where status='INCOMPLETE')),
 ('main_closed',(select count(*) from crypto_b5.paper_positions where status='CLOSED' and pnl is not null)),('main_tp3',(select count(*) from crypto_b5.paper_positions where reason='TP3')),('main_stop',(select count(*) from crypto_b5.paper_positions where reason='STOP')),
 ('main_funding',(select count(*) from crypto_b5.paper_position_events where event_key like 'FUNDING:%')),('skipped',(select count(*) from crypto_b5.paper_positions where status='SKIPPED')),('skip_closed',(select count(*) from crypto_skip.paper_positions where status='CLOSED' and pnl is not null)),
 ('skip_partial',(select count(*) from crypto_skip.paper_monitor_runs where errors>0 and status<>'FAILED')),('skip_abandoned',(select count(*) from crypto_skip.paper_monitor_runs where status='FAILED')),('skip_invalid_pages',(select count(*) from crypto_skip.receipts where problem='INVALID_BATCH')),
 ('trade_pages',(select count(*) from crypto_b7.evidence)),('reports',(select count(*) from t.log where step like 'report %' and r like '{%')),('report_errors',(select count(*) from t.log where step like 'report %' and r not like '{%'))) v(k,n)" > "$tmp/facts"
cat "$tmp/facts"
[[ $(wc -l < "$tmp/facts") == 15 && -z "$(awk '$2+0<1' "$tmp/facts")" ]]; pass 'the period contained every kind of event'
want=80; [[ "${FULL:-}" != yes ]] || want=240; eq "all $want scans were claimed and finished" "$(sed -n 's/^scans //p' "$tmp/facts")" $want
for m in missing http text object empty ohlc close symbol abandon; do [[ $(grep -c "|skip $m|" "$tmp/b8_test_2.log") -ge 1 ]] || { echo "FAIL: no $m"; exit 1; }; done; pass 'nine kinds of broken Binance answers'
q -d b8_test_2 -c "do \$\$begin if exists(select from crypto_skip.requests) or (select count(*) from crypto_skip.paper_monitor_runs where scheduled_for is null)>0 then raise exception 'x';end if;end\$\$"; pass 'the new side uses no pg_net table and every job has its slot'
finish
