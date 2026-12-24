// M4-02, M4-03, M4-04: the live workflows and their copies are started by the same schedule at the same second, on the same market.
// The old ones write through the old RPC into one database, the copies through the API into another. The rows have to be the same.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { down, up } from './stack.mjs';
let s; const M = 60_000, H = 60 * M, T0 = Date.parse('2026-12-17T14:00:00Z'), L = 'crypto_live1', T = 'crypto_twin1', runs = { monitor: 0, scanner: 0, skipped: 0 };
before(async () => { s = await up(); for (const k of ['monitor', 'scanner']) { await s.add(k); await s.add(k, true); } await s.add('skipped'); });
after(async () => { try { await s?.end(); } finally { down(); } });
const good = (r, name) => { assert.deepEqual([r.mode, r.status, r.error], ['trigger', 'success', null], `${name}: ${r.failed}`); runs[name.replace('old ', '')]++; };
const both = async (kind, at) => {
  const pair = [`old ${kind}`, kind], [a, b] = await s.fire(pair, at), log = await s.log(); good(a, pair[0]); good(b, kind);
  assert.equal(a.trigger.timestamp, new Date(at).toISOString().replace('Z', '+00:00'), 'the slot is in UTC');
  const old = log.filter((x) => x.host === 'old.test'), now = log.filter((x) => x.host === 'gate' && x.url !== '/internal/v1/period');
  const owner = (x) => (x.body ? x.body.replace(/"b7_owner":"\d+"/, '"b7_owner":"x"') : decodeURIComponent(x.url.split('?')[1]));
  assert.deepEqual(now.map(owner), old.map(owner), 'the same calls in the same order, letter by letter'); assert.ok(now.every((x) => x.auth === 'yes'));
  return { a, b, log };
};
const skip = async (at) => {
  const r = await s.fire('skipped', at, { db: at + 8000 }); good(r, 'skipped');
  await s.sql(T, "select api.skip_finish(jsonb_build_object('job',g->>'job','pages',t.pages(g->'targets','good'))) from api.skip_begin($1) g", [new Date(at).toISOString()]); return r; };
const same = async () => assert.deepEqual(await s.differ(), [], 'different tables');

test('ten hours of Scanner, Monitor and SKIPPED: the same calls, the same requests to TAAPI and Binance, the same rows', async () => {
  let taapi = 0;
  for (let h = 0; h <= 9; h++) {
    const at = T0 + h * H;
    if (h >= 2 && h % 2 === 0) {
      const { b, log } = await both('scanner', at + 2 * M), t = log.filter((x) => x.host === 'v2.taapi.io'); taapi += t.length;
      assert.ok(['OK', 'PARTIAL'].includes(b.out(b.last)[0].status), JSON.stringify(b.out(b.last)[0]).slice(0, 400));
      assert.equal(t.length, 6, 'three for each workflow'); assert.deepEqual(t.map((x) => x.body).sort().filter((x, i, l) => l.indexOf(x) === i).length, 3); assert.equal(t.filter((x) => x.auth).length, 6);
      const count = {}; for (const x of log.filter((l) => l.host === 'fapi.binance.com')) count[x.url] = (count[x.url] ?? 0) + 1; assert.ok(Object.values(count).every((n) => n === 2), JSON.stringify(count));
    }
    await both('monitor', at + 5 * M); await skip(at + 10 * M); await same();
  }
  const [n] = await s.sql(L, "select (select count(*)::int from crypto_b4.scan_cycles) cycles,(select count(*)::int from crypto_b4.telegram_signals) signals,(select count(*)::int from crypto_b5.paper_positions where status='SKIPPED') skipped,(select count(*)::int from crypto_skip.paper_positions) runs,(select count(*)::int from crypto_b5.paper_position_events) events,(select count(*)::int from crypto_skip.paper_candles) candles");
  console.log(JSON.stringify({ runs, taapi, ...n })); assert.ok(n.cycles === 4 && n.signals >= 3 && n.runs >= 1 && n.events >= 3 && n.candles > 0, JSON.stringify(n));
});
