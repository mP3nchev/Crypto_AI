// M6-05, T8: the API, the database or n8n itself is killed in the middle of an hour, between two recorded steps. The live workflow has finished that hour
// without a break; the copy is held back before the step. Either the hour still ends the same, or it stops visibly and the next hour brings the same money.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { docker, down, names, sleep, up } from './stack.mjs';
let s, h = 0; const M = 60_000, H = 60 * M, T0 = Date.parse('2026-12-17T14:00:00Z'), L = 'crypto_live1', AT = { monitor: 5, scanner: 2, skipped: 10 }, HOLD = 9000;
const JOBS = ['crypto_b5.paper_monitor_runs', 'crypto_b5.receipts', 'crypto_b5.funding_windows', 'crypto_b5.paper_candles', 'crypto_b5.paper_funding'], CANDLES = "select md5(string_agg((to_jsonb(x)-'received_at')::text,'|' order by symbol,kind,open_time,feed)) m,count(*)::int n from crypto_b5.paper_candles x",
  // Funding and candles record when they were read; an interrupted hour reads them one hour later. Every other field has to be equal.
  FUNDING = "select jsonb_agg(to_jsonb(x)-'received_at' order by feed,symbol,at_ms) v from crypto_b5.paper_funding x";
const slot = (kind) => T0 + h * H + AT[kind] * M, both = async (kind, more) => { const [a, b] = await s.fire([`old ${kind}`, kind], slot(kind), { wait: 90, ...more }); return { a, b }; };
const ok = (x) => { for (const r of [x.a, x.b].filter(Boolean)) assert.deepEqual([r.status, r.error], ['success', null]); return x; };
const until = async (what, f) => { for (let i = 0; i < 300; i++) { if (await f().catch(() => false)) return; await sleep(100); } throw Error(`NOT PROVEN: ${what}`); };
const answers = async () => { await until('the API answers', async () => (await s.inner('GET', 'period')).ok); }, held = (op) => until(`${op} is held back`, async () => (await s.log()).some((l) => l.fault?.delay && `${l.url} ${l.body}`.includes(op)));
const same = async (...x) => { assert.deepEqual(await s.differ(...x), [], 'different tables'); const [c] = await s.sql(L, CANDLES); assert.ok(c.n > 0); assert.deepEqual([c], await s.sql('crypto_twin1', CANDLES)); assert.deepEqual(await s.sql(L, FUNDING), await s.sql('crypto_twin1', FUNDING)); };
const live = () => until('the live workflow has ended', async () => (await s.executions('old monitor')).some((x) => !s.seen['old monitor'].has(x.id) && x.status === 'success' && x.stoppedAt));
before(async () => { s = await up(); for (const k of ['monitor', 'scanner']) { await s.add(k); await s.add(k, true); } await s.add('skipped'); ok(await both('monitor')); for (let i = 0; i < 3; i++) { h++; if (h % 2 === 0) ok(await both('scanner')); ok(await both('monitor')); } await same(); });
after(async () => { try { await s?.end(); } finally { down(); } });
const next = async () => { h++; if (h % 2 === 0 && h <= 8) ok(await both('scanner')); return ok(await both('monitor')); };
const hour = (op, during) => { h++; return both('monitor', { faults: [{ match: `gate.*${op}`, body: true, delay: HOLD, times: 1 }], during: async () => { await held(op); await live(); await during(); } }); };

const EVALUATE = 'paper_evaluate_positions';
test('Monitor, the API restarts between ingest and evaluate and is back in time: the same hour ends the same', async () => {
  const x = await hour(EVALUATE, async () => { docker('kill', names.api); docker('start', names.api); await answers(); }); ok(x); await same(...JOBS); });
test('Monitor, the database is killed between ingest and evaluate and is back in time: the pages are still there, the same hour ends the same', async () => {
  const x = await hour(EVALUATE, async () => { docker('kill', names.db); docker('start', names.db); await until('PostgreSQL', async () => (await s.sql(L, 'select 1 x'))[0].x === 1); await answers(); }); ok(x); await same(...JOBS); });
for (const [what, name] of [['the API', 'api'], ['the database', 'db']]) test(`Monitor, ${what} is gone at evaluate: the copy stops visibly, one hour later the money is that of a run without a break`, async () => {
  const x = await hour(EVALUATE, async () => { docker('kill', names[name]); await until('the call failed', async () => (await s.log()).some((l) => l.fault?.delay && l.status >= 500)); docker('start', names[name]); if (name === 'db') await until('PostgreSQL', async () => (await s.sql(L, 'select 1 x'))[0].x === 1); await answers(); });
  assert.deepEqual([x.a.status, x.b.status], ['success', 'error']); await next(); await same(...JOBS); });
for (const op of ['paper_ingest_candles', EVALUATE]) test(`Monitor, n8n is killed before ${op}: no half position, one hour later the money is that of a run without a break`, async () => {
  await assert.rejects(both('monitor', (h++, { wait: 3, faults: [{ match: `gate.*${op}`, body: true, hang: 50_000, times: 99 }], during: async () => { await until('held', async () => (await s.log()).some((l) => l.fault && `${l.url} ${l.body}`.includes(op))); await live(); docker('kill', names.n8n); } })));
  docker('start', names.n8n); await s.ready(); for (const k of ['old monitor', 'monitor']) await s.off(k); await next(); await same(...JOBS); });
test('NOT PROVEN without a funding hour among the interrupted ones', async () => { const [f] = await s.sql(L, 'select count(*)::int n from crypto_b5.paper_funding'); assert.ok(f.n > 0); });
test('SKIPPED, the API restarts before finish and is back in time: one result, and the call once more gives the recorded one', async () => {
  const r = await s.fire('skipped', slot('skipped'), { faults: [{ match: 'gate.*skip/finish', delay: HOLD, times: 1 }], during: async () => { await until('held', async () => (await s.log()).some((l) => l.fault?.delay)); docker('kill', names.api); docker('start', names.api); await answers(); } }); ok({ b: r });
  const was = await s.state(L), call = (await s.log()).find((l) => l.url.endsWith('skip/finish')), again = await fetch(`${s.inside}/internal/v1/skip/finish`, { method: 'POST', headers: { authorization: `Bearer ${(await import('./stack.mjs')).token}`, 'content-type': 'application/json' }, body: call.body }); assert.equal(again.status, 200); assert.deepEqual(await again.json(), JSON.parse(call.answer)); assert.deepEqual(await s.state(L), was); });
