// M4-07 is not done: no real request was sent. This is only the rehearsal of its procedure on the mock: the copy with a budget (build.mjs import smoke)
// is started by hand, outside a scan slot. F45-04: never more than three requests leave n8n, repeats included, and no table changes.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { down, sleep, up } from './stack.mjs';
let s; const L = 'crypto_live1', T0 = Date.parse('2026-12-17T14:00:00Z'), M = 60_000;
before(async () => { s = await up(); for (const k of ['monitor', 'smoke']) await s.add(k); await s.fire('monitor', T0 + 5 * M); await s.clock(T0 + 80 * M); }); after(async () => { try { await s?.end(); } finally { down(); } });
const start = async (faults = []) => {
  await s.faults(faults); const was = await s.state(L), w = await s.rest('GET', `/workflows/${s.ids.smoke.id}`); assert.equal(w.active, false); assert.ok(was.length > 10);
  const { executionId } = await s.rest('POST', `/workflows/${w.id}/run`, { workflowData: w, triggerToStartFrom: { name: 'When clicking ‘Execute workflow’' } });
  let x; for (let i = 0; i < 600; i++) { x = (await s.executions('smoke')).find((e) => e.id === executionId); if (x?.stoppedAt) break; await sleep(200); } assert.ok(x?.stoppedAt, 'it did not end');
  const r = await s.result(executionId), t = (await s.log()).filter((l) => l.host === 'v2.taapi.io'); assert.equal(r.mode, 'manual'); assert.ok(t.length <= 3, `${t.length} requests`); assert.deepEqual((await s.state(L)).filter((v, i) => v !== was[i]), [], 'a table changed'); return { r, t }; };
test('three good answers: three requests, PREVIEW, no table changes', async () => {
  const { r, t } = await start(); assert.deepEqual([r.status, r.error, r.last, t.length], ['success', null, 'B8 scanner evidence', 3]); assert.ok(t.every((l) => l.status === 200 && l.auth)); assert.equal(r.out(r.last)[0].status, 'PREVIEW', JSON.stringify(r.out(r.last)[0]).slice(0, 300)); });
for (const [name, faults, sent] of [['429 for all', [{ match: 'v2.taapi.io', status: 429, times: 99 }], 2], ['500 for all', [{ match: 'v2.taapi.io', status: 500, times: 99 }], 2], ['no answer for 60 seconds', [{ match: 'v2.taapi.io', hang: 90_000, times: 99 }], 2], ['429 for the third only', [{ match: 'v2.taapi.io.*SOLUSDT_1h', body: true, status: 429, times: 99 }], 3],
  ['an answer that points to another address', [{ match: 'v2.taapi.io', status: 307, headers: { location: 'https://v2.taapi.io/again' }, times: 99 }], 3]]) test(`${name}: the fourth request is refused before it is sent`, async () => {
  const { r, t } = await start(faults); assert.equal(t.length, sent, `${r.error}`); if (faults[0].status !== 307) { assert.equal(r.status, 'error'); assert.match(r.error, /SMOKE_BUDGET/); assert.equal(r.last, 'Smoke Budget'); } });
test('published by mistake it still does not start at a scan slot', async () => {
  const at = T0 + 242 * M, n = (await s.executions('smoke')).length; await s.faults(); await s.clock(at - 20_000); await s.on('smoke'); await s.clock(at - 3000); await sleep(12_000); await s.off('smoke');
  assert.equal((await s.executions('smoke')).length, n); assert.equal((await s.log()).length, 0); });
