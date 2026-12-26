// M4-02, M4-03, M4-06, T7, T8, T9: Monitor and Scanner under faults. The live workflow and its copy meet the same fault at the same step,
// and have to stop with the same status and leave the same rows. Then an hour without faults has to bring both on.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { docker, down, names, sleep, up } from './stack.mjs';
let s, h = 0; const M = 60_000, H = 60 * M, T0 = Date.parse('2026-12-17T14:00:00Z'), L = 'crypto_live1', AT = { monitor: 5, scanner: 2 };
const same = async (...x) => assert.deepEqual(await s.differ(...x), [], 'different tables');
const result = (r) => JSON.stringify([r.status, r.error?.replace(/http\S+/g, ''), r.failed, r.last, r.last && r.out(r.last)]).replace(/"(job|owner|b7_owner)":"[^"]*"/g, '');
const both = async (kind, faults = [], more = {}) => { const at = T0 + h * H + AT[kind] * M, [a, b] = await s.fire([`old ${kind}`, kind], at, { faults, wait: 90, ...more }); return { a, b, log: await s.log() }; };
const equal = (x) => { assert.equal(result(x.b), result(x.a)); return x; };
const good = (x) => { equal(x); assert.deepEqual([x.b.status, x.b.error], ['success', null]); return x; };
const next = async () => { h++; if (h % 2 === 0 && h <= 8) good(await both('scanner')); const x = good(await both('monitor')); await same(); return x; };
before(async () => { s = await up(); for (const k of ['monitor', 'scanner']) { await s.add(k); await s.add(k, true); await s.add(k, false, `second ${k}`); } good(await both('monitor')); await next(); await next(); await next(); });
after(async () => { try { await s?.end(); } finally { down(); } });

for (const [name, fault] of [
  ['429', { status: 429, headers: { 'retry-after': '4' } }], ['500', { status: 500 }], ['no answer', { hang: 40000 }], ['an empty page of trades', { kind: '/klines', status: 200, text: '[]' }],
  ['a page that is not JSON', { status: 200, text: '<html>' }], ['an error object with status 200', { status: 200, text: '{"code":-1121}' }], ['a page without one minute', { kind: '/klines', cut: true }],
]) test(`Monitor, ${name}: the status, the pause and the rows of the live workflow; no price is made up`, async () => {
  h++; if (h % 2 === 0 && h <= 8) good(await both('scanner')); const x = equal(await both('monitor', [{ match: `fapi.*${fault.kind ?? 'markPriceKlines'}`, ...fault, times: 2 }]));
  const hit = x.log.filter((l) => l.fault); assert.equal(hit.length, 2, 'NOT PROVEN: one for each'); assert.equal(hit[0].url, hit[1].url); await same(); const o = x.b.out('B5 Report')[0]; console.log(name, '→', x.b.status, o.status, 'errors', o.errors); assert.ok(o.errors >= 1 && o.earliest_gap, 'the gap is not reported');
  const n = equal(await both2()); await same(); console.log('  next hour →', n.b.out('B5 Report')[0]?.status); });
const both2 = async () => { h++; if (h % 2 === 0 && h <= 8) equal(await both('scanner')); return both('monitor'); };
test('the same slot twice at the same second: one Monitor works, one stops, the rows are those of one', async () => {
  h++; const at = T0 + h * H + 5 * M, r = await s.fire(['old monitor', 'monitor', 'second monitor'], at); r.forEach((x) => assert.equal(x.status, 'success')); assert.equal(r.slice(1).filter((x) => x.last === 'B5 Plan').length, 1); await same(); });
// Only the copy loses the answer; the live workflow works without a break. After the next hour the money has to be the same.
// Left out: the jobs with their pages, and which ranges and when they were read. The candles are compared without the time of reading.
const JOBS = ['crypto_b5.paper_monitor_runs', 'crypto_b5.receipts', 'crypto_b5.funding_windows', 'crypto_b5.paper_candles'], CANDLES = "select md5(string_agg((to_jsonb(x)-'received_at')::text,'|' order by symbol,kind,open_time,feed)) m,count(*)::int n from crypto_b5.paper_candles x";
for (const op of ['paper_ingest_candles', 'paper_evaluate_positions', 'paper_get_monitor_targets']) test(`Monitor, the answer of ${op} is lost after the commit: the copy stops visibly, and one hour later positions, events, funding and equity are those of a run without a break`, async () => {
  h++; const x = await both('monitor', [{ match: `gate.*${op}`, body: true, drop: true, times: 1 }]); assert.equal(x.log.filter((l) => l.status === 'dropped').length, 1); assert.deepEqual([x.a.status, x.b.status], ['success', 'error']);
  const n = await both2(); assert.deepEqual([n.a.status, n.b.status], ['success', 'success']); console.log(op, '→', n.b.out('B5 Report')[0]?.status); assert.deepEqual(await s.differ(...JOBS), []); const [c] = await s.sql(L, CANDLES); assert.ok(c.n > 0); assert.deepEqual([c], await s.sql('crypto_twin1', CANDLES)); });
test('no API: the copies fail visibly before TAAPI and Binance are asked, and no row changes', async () => {
  const was = await s.state(L); h += 24 - (h % 24); for (const [kind, node] of [['scanner', 'B2 Mode'], ['monitor', 'B5 Mode']]) { const r = await s.fire(kind, T0 + (h + 2) * H + AT[kind] * M, { faults: [{ match: 'gate', status: 503, text: '{}', times: 99 }] }); assert.deepEqual([r.status, r.last], ['error', node]); assert.deepEqual((await s.log()).map((x) => x.url), ['/internal/v1/period']); } h += 2; assert.deepEqual(await s.state(L), was); });
