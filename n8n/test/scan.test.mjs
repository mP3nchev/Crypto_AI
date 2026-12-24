// M4-03, M4-06, T7, T8, T9 for the Scanner: every call that writes loses its answer once, in the live workflow and in its copy.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { docker, down, names, sleep, up } from './stack.mjs';
let s, h = 0; const M = 60_000, H = 60 * M, T0 = Date.parse('2026-12-17T14:00:00Z'), L = 'crypto_live1', AT = { monitor: 5, scanner: 2 };
const same = async () => assert.deepEqual(await s.differ(), [], 'different tables');
const result = (r) => JSON.stringify([r.status, r.error?.replace(/http\S+/g, ''), r.last, r.last && r.out(r.last)]).replace(/"(job|owner|b7_owner|duration_ms|elapsed_ms)":("[^"]*"|\d+)/g, '');
const both = async (kind, faults = [], more = {}) => { const [a, b] = await s.fire([`old ${kind}`, kind], T0 + h * H + AT[kind] * M, { faults, wait: 100, ...more }); return { a, b, log: await s.log() }; };
const good = (x) => { assert.equal(result(x.b), result(x.a)); assert.deepEqual([x.b.status, x.b.error], ['success', null]); return x; };
// The next scan slot. The hours before it get their Monitor.
const slot = async () => { do { h++; if ((14 + h) % 24 < 8 || (14 + h) % 2) good(await both('monitor')); } while ((14 + h) % 24 < 8 || (14 + h) % 2); };
const clean = async () => { await slot(); const x = good(await both('scanner')), st = x.b.out(x.b.last)[0].status; assert.ok(['OK', 'NO_SIGNALS'].includes(st), st); good(await both('monitor')); await same(); };
before(async () => { s = await up(); for (const k of ['monitor', 'scanner']) { await s.add(k); await s.add(k, true); } await s.add('scanner', false, 'second'); good(await both('monitor')); h++; good(await both('monitor')); });
after(async () => { try { await s?.end(); } finally { down(); } });

for (const op of ['start', 'select', 'batch', 'done', 'stage', 'confirm']) test(`the answer of "${op}" is lost after the commit: the copy ends like the live workflow, with the same rows, and the next scan is whole`, async () => {
  await slot(); const x = await both('scanner', [{ match: `(old.test|gate).*"op":"${op}"`, body: true, drop: true, times: 2 }]); assert.equal(x.log.filter((l) => l.status === 'dropped').length, 2, 'NOT PROVEN'); assert.equal(result(x.b), result(x.a)); console.log(op, '→', x.b.status, x.b.last, x.b.out(x.b.last)[0]?.status ?? '');
  good(await both('monitor')); await same(); const [d] = await s.sql(L, 'select count(*)::int n from (select 1 from crypto_b4.telegram_signals group by scan_cycle_id,symbol having count(*)>1) x'); assert.equal(d.n, 0, 'a signal twice'); });
test('the answer of the check (receipts) is lost: the same end', async () => { await slot(); const x = await both('scanner', [{ match: '(old.test/.*receipts|gate.*receipts)', drop: true, times: 2 }]); assert.equal(x.log.filter((l) => l.status === 'dropped').length, 2); assert.equal(result(x.b), result(x.a)); good(await both('monitor')); await same(); });
for (const [name, fault] of [['TAAPI 429', { match: 'v2.taapi.io', status: 429, times: 99 }], ['TAAPI 500', { match: 'v2.taapi.io', status: 500, times: 99 }], ['Binance without the list of symbols', { match: 'exchangeInfo', status: 503, times: 99 }], ['TAAPI with a text', { match: 'v2.taapi.io', status: 200, text: '<html>', times: 99 }]])
  test(`${name}: as many requests, the same end and the same rows as the live workflow`, async () => { await slot(); const x = await both('scanner', [fault], { wait: 200 }); assert.ok(x.log.some((l) => l.fault), `NOT PROVEN: ${result(x.b).slice(0, 300)}`); assert.equal(result(x.b), result(x.a)); const n = x.log.filter((l) => l.host === 'v2.taapi.io').length; assert.equal(n % 2, 0); if (/TAAPI (429|500)/.test(name)) assert.equal(n / 2, 6, 'the Scanner keeps its one repeat for each request'); console.log(name, '→', x.b.status, x.b.last, x.b.out(x.b.last)[0]?.status ?? '', 'TAAPI requests', n / 2); good(await both('monitor')); await same();
    // The engine pauses the portfolio after a PARTIAL scan until a person looks at it. That is the rule of today; here it is lifted for the next case.
    for (const d of [L, 'crypto_twin1']) await s.sql(d, 'update crypto_b5.paper_config set paused=null'); });
test('n8n is killed in the middle of a scan: no signal of half a scan, and the next scan is whole', async () => {
  await slot(); await assert.rejects(both('scanner', [{ match: 'v2.taapi.io', hang: 50000, times: 99 }], { wait: 3, during: async () => { for (let i = 0; i < 200 && (await s.log()).filter((x) => x.host === 'v2.taapi.io').length < 2; i++) await sleep(200); docker('kill', names.n8n); } }));
  docker('start', names.n8n); await s.ready(); for (const k of ['old scanner', 'scanner']) await s.off(k); const [n] = await s.sql(L, 'select count(*)::int n from crypto_b4.telegram_signals t join crypto_b4.scan_cycles c using(scan_cycle_id) where c.finished_at is null'); assert.equal(n.n, 0); good(await both('monitor')); await same(); await clean(); });
// The last two leave more rows in the log of calls of one database.
test('two copies at the same second: one scan, the other gets SKIPPED_LOCKED before TAAPI', async () => {
  await slot(); const r = await s.fire(['old scanner', 'scanner', 'second'], T0 + h * H + 2 * M, { wait: 100 }), log = await s.log(); r.forEach((x) => assert.equal(x.status, 'success')); const st = r.slice(1).map((x) => x.out(x.last)[0].status); assert.equal(st.filter((x) => x === 'SKIPPED_LOCKED').length, 1, st.join());
  assert.equal(log.filter((l) => l.host === 'v2.taapi.io').length, 6, 'three for the live one, three for one copy'); good(await both('monitor')); 
  // The engine also counts the one request of the copy that stopped, the time of Binance. Nothing else in the row of the scan may differ.
  assert.deepEqual((await s.differ()).filter((t) => t !== 'crypto_b7.calls'), ['crypto_b4.scan_cycles']); const q = 'select to_jsonb(c) v from crypto_b4.scan_cycles c order by scan_cycle_id', [now, was] = await Promise.all([L, 'crypto_twin1'].map((d) => s.sql(d, q))); const last = was.at(-1).v;
  for (const m of [last.metrics, last.pending.metrics]) { m.binance++; m.requests++; } assert.deepEqual(now, was); });
test('the calls of a finished scan once more, to the API: the recorded answers, no second signal, position or candle', async () => {
  await slot(); const { log } = good(await both('scanner')), calls = log.filter((x) => x.host === 'gate' && x.method === 'POST'), was = await s.state(L); assert.deepEqual(calls.map((x) => JSON.parse(x.body).p.op), ['start', 'select', 'batch', 'batch', 'done', 'stage', 'confirm']);
  const out = {}; for (const x of calls) { const r = await s.inner('POST', 'control', JSON.parse(x.body)), b = await r.json(); out[JSON.parse(x.body).p.op] = r.status === 200 ? b.status ?? Object.keys(b)[0] : b.code; } console.log(JSON.stringify(out));
  const now = await s.state(L), changed = now.filter((x, i) => x !== was[i]).map((x) => x.split(' ')[0]); assert.deepEqual(changed.filter((t) => !['crypto_b7.slot_leases', 'crypto_b7.calls'].includes(t)), []); });
