// M4-07 is not done: no real request was sent. This is only the rehearsal of its procedure on the mock:
// the Scanner is started by hand, outside a scan slot and without being published.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { down, sleep, up } from './stack.mjs';
let s; const L = 'crypto_live1', T0 = Date.parse('2026-12-17T14:00:00Z'), M = 60_000;
before(async () => { s = await up(); for (const k of ['monitor', 'scanner']) await s.add(k); await s.fire('monitor', T0 + 5 * M); }); after(async () => { await s?.end(); down(); });
test('simulation of the smoke test: three TAAPI requests, PREVIEW, no signal and no position', async () => {
  await s.faults(); await s.clock(T0 + 80 * M); const was = await s.state(L), w = await s.rest('GET', `/workflows/${s.ids.scanner.id}`); assert.equal(w.active, false);
  const { executionId } = await s.rest('POST', `/workflows/${w.id}/run`, { workflowData: w, triggerToStartFrom: { name: 'When clicking ‘Execute workflow’' } });
  let x; for (let i = 0; i < 250; i++) { x = (await s.executions('scanner')).find((e) => e.id === executionId); if (x?.stoppedAt) break; await sleep(200); } const r = await s.result(executionId), log = await s.log(), t = log.filter((l) => l.host === 'v2.taapi.io');
  console.log(r.mode, r.status, r.error, r.last, JSON.stringify(r.out(r.last)?.[0]).slice(0, 300), 'TAAPI requests', t.length); assert.deepEqual([r.mode, r.status, r.error], ['manual', 'success', null]); assert.equal(t.length, 3); assert.ok(t.every((l) => l.status === 200 && l.auth));
  const changed = (await s.state(L)).filter((v, i) => v !== was[i]).map((v) => v.split(' ')[0]); console.log('changed tables:', changed.join()); for (const q of ["select count(*)::int n from crypto_b4.telegram_signals", "select count(*)::int n from crypto_b5.paper_positions"]) assert.equal((await s.sql(L, q))[0].n, 0); });
