// M4-04, M4-06, T5b, T7, T8, T9: the whole SKIPPED workflow with what can go wrong at Binance and between n8n and the database.
// The twin database gets the same hour without n8n: the pages that the database must have seen, given to the same SQL functions by hand.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { docker, down, names, sleep, up } from './stack.mjs';
let s, h = 0; const M = 60_000, H = 60 * M, T0 = Date.parse('2026-12-17T14:00:00Z'), L = 'crypto_live1', T = 'crypto_twin1', SLOT = () => T0 + h * H + 10 * M, iso = (t) => new Date(t).toISOString();
const ok = (r) => assert.deepEqual([r.mode, r.status, r.error], ['trigger', 'success', null], `${r.failed}: ${r.error}`);
const main = async (kind, min) => (await s.fire([`old ${kind}`, kind], T0 + h * H + min * M)).forEach(ok);
const twin = async (patch) => {
  const [{ g }] = await s.sql(T, 'select api.skip_begin($1) g', [iso(SLOT())]); assert.equal(g.status, 'PLANNED', `${JSON.stringify(g)} ${iso(SLOT())} ${JSON.stringify(await s.sql(T, 'select ts from tclock.t'))}`); if (patch === 'lost') return g;
  const [{ p }] = await s.sql(T, "select t.pages($1,'good') p", [JSON.stringify(g.targets)]), pages = p.map((x, i) => ({ ...x, ...patch?.(g.targets[i], x) }));
  return { ...g, r: (await s.sql(T, 'select api.skip_finish($1) r', [JSON.stringify({ job: g.job, pages })]))[0].r }; };
const same = async (...x) => assert.deepEqual(await s.differ(...x), [], 'different tables');
const asked = (log) => log.filter((x) => x.host === 'fapi.binance.com').map((x) => x.url);
// The hours go on as on the server: Scanner at 08:02 to 22:02, Monitor every hour. So there are always positions to look at.
const day = async () => { h++; const u = (14 + h) % 24; if (u >= 8 && u <= 22 && u % 2 === 0) await main('scanner', 2); await main('monitor', 5); };
// One hour of SKIPPED under faults, compared with the twin.
const hour = async (faults, patch, more = {}) => { await day(); const r = await s.fire(more.kinds ?? 'skipped', SLOT(), { faults, ...more }), log = await s.log(), t = await twin(patch); return { r, log, t, plan: t.targets.length }; };
const clean = async () => { const x = await hour([]); ok(x.r); assert.ok(x.plan > 0, 'NOT PROVEN: nothing to ask for'); assert.deepEqual(new Set(asked(x.log)).size, x.plan); await same(); return x; };
const status = (x) => x.r.out('SK Finish')[0].status;
before(async () => {
  s = await up(); for (const k of ['monitor', 'scanner']) { await s.add(k); await s.add(k, true); } await s.add('skipped'); await s.add('skipped', false, 'second');
  await main('monitor', 5); const r = await s.fire('skipped', SLOT()); ok(r); assert.equal(r.out('SK Begin')[0].targets.length, 0, 'empty targets'); assert.ok(!r.ran.includes('SK Binance')); assert.equal(r.last, 'SK Report'); await twin(); await same();
  for (let i = 0; i < 4; i++) { await day(); ok(await s.fire('skipped', SLOT())); await twin(); }
  await same();
});
after(async () => { try { await s?.end(); } finally { down(); } });

test('the bytes of Binance reach the database: n8n does not write the numbers again', async () => {
  h++; const text = '[[1.10,  2, 12345678901234567890, "é"]]', plan = JSON.stringify({ status: 'PLANNED', job: '00000000-0000-4000-8000-00000000ffff', targets: [{ kind: 'mark', symbol: 'BTCUSDT', lo: 1, hi: 2 }, { kind: 'mark', symbol: 'BTCUSDT', lo: 1, hi: 3 }] });
  ok(await s.fire('skipped', SLOT(), { faults: [{ match: 'skip/begin', status: 200, text: plan, times: 1 }, { match: 'endTime=1&', status: 200, text, times: 1 }, { match: 'endTime=2&', status: 200, text: '', times: 1 }, { match: 'skip/finish', status: 200, text: '{"status":"OK"}', times: 1 }] }));
  assert.deepEqual(JSON.parse((await s.log()).at(-1).body).pages, [{ seq: 0, status: 200, body: text }, { seq: 1, status: 200, body: '' }]); });
test('a full hour: one request for every target, the answers in the order of the plan, the rows of the twin', async () => {
  const { r, t, log } = await clean(), got = r.out('SK Pages')[0]; assert.deepEqual(got.pages.map((p) => p.seq), t.targets.map((_, i) => i));
  const sent = JSON.parse(log.find((x) => x.url === '/internal/v1/skip/finish').body); assert.deepEqual(sent.pages.map((p) => typeof p.body), t.targets.map(() => 'string')); // the text of Binance, not JSON made again
  const [{ p }] = await s.sql(T, "select t.pages($1,'good') p", [JSON.stringify(t.targets)]); assert.deepEqual(sent.pages, p);
  assert.equal(r.trigger.timestamp, iso(SLOT()).replace('Z', '+00:00')); assert.ok(log.filter((x) => x.host === 'gate').every((x) => x.auth === 'yes')); assert.equal(log.filter((x) => x.host === 'fapi.binance.com' && x.auth).length, 0);
});
for (const [name, faults, wait] of [
  ['429 with Retry-After: 4, once', [{ match: 'fapi.*markPriceKlines', status: 429, headers: { 'retry-after': '4' }, times: 1 }], 4000],
  ['500 for the first three requests', [{ match: 'fapi', status: 500, times: 3 }], 2000],
  ['no answer for 15 seconds, once', [{ match: 'fapi.*/klines', hang: 25000, times: 1 }], 2000],
]) test(`${name}: only those are asked for again, after a pause, and the result is that of a good hour`, async () => {
  const { r, log, plan } = await hour(faults, undefined, { wait: 90 }); ok(r); const f = log.filter((x) => x.fault), n = faults[0].times; assert.equal(f.length, n); assert.equal(asked(log).length, plan + n);
  for (const x of f) { const again = log.filter((y) => y.url === x.url); assert.equal(again.length, 2); assert.ok(again[1].at - x.at >= wait, `${again[1].at - x.at} ms`); } assert.equal(status({ r }), 'OK'); await same(); });
for (const [name, fault, patch, twice, kind = 'mark'] of [
  ['503 twice', { status: 503, text: 'busy' }, { status: 503, body: 'busy' }, true], ['429 with Retry-After: 300', { status: 429, text: '{}', headers: { 'retry-after': '300' } }, { status: 429, body: '{}' }, false],
  ['a page that is not JSON', { status: 200, text: '<html>' }, { status: 200, body: '<html>' }, false], ['an error object with status 200', { status: 200, text: '{"code":-1121}' }, { status: 200, body: '{"code":-1121}' }, false],
  ['an empty page of trades', { status: 200, text: '[]' }, { status: 200, body: '[]' }, false, 'trade'], ['no answer twice', { hang: 25000 }, { status: 0, body: '' }, true],
  ['a page without one minute', { cut: true }, null, false, 'trade'],
]) test(`${name}: the database refuses the hour as before, no price is made up, and the next hour goes on`, async () => {
  const x = await hour([{ match: kind === 'mark' ? 'fapi.*markPriceKlines' : 'fapi.*/klines', ...fault, times: 99 }], (t, p) => (t.kind !== kind ? {} : patch ?? { body: JSON.stringify(JSON.parse(p.body).toSpliced(3, 1)) }), { wait: 90 }); ok(x.r);
  const bad = x.t.targets.filter((t) => t.kind === kind).length; assert.ok(bad > 0, 'NOT PROVEN'); assert.equal(asked(x.log).length, x.plan + (twice ? bad : 0)); assert.equal(status(x), x.t.r.status); assert.notEqual(status(x), 'OK'); assert.equal(x.r.out('SK Report')[0].blocked_run, true); await same();
  const next = await clean(); assert.equal(status(next), 'OK'); });
test('a lost answer of begin: IN_PROGRESS at the second call, nothing is asked for, the next hour starts from the same minutes', async () => {
  const { r, log } = await hour([{ match: 'skip/begin', drop: true, times: 1 }], 'lost'); ok(r); assert.equal(log.filter((x) => x.url.endsWith('begin')).length, 2); assert.equal(r.out('SK Begin')[0].status, 'IN_PROGRESS'); assert.equal(asked(log).length, 0); await same(); await clean(); });
test('a lost answer of finish: the second call gets the recorded result, nothing is counted twice', async () => {
  const x = await hour([{ match: 'skip/finish', drop: true, times: 1 }]); ok(x.r); assert.equal(x.log.filter((y) => y.url.endsWith('finish')).length, 2); assert.equal(status(x), 'OK'); await same(); await clean(); });
test('the same slot and the same pages once more: DUPLICATE_SLOT and the recorded result, no row changes', async () => {
  const { r, log } = await clean(), was = await s.state(L), call = async (path, body) => (await s.inner('POST', path, body)).json(), sent = JSON.parse(log.find((x) => x.url.endsWith('finish')).body);
  assert.equal((await call('skip/begin', { scheduled_for: iso(SLOT()) })).status, 'DUPLICATE_SLOT'); assert.deepEqual(await call('skip/finish', sent), r.out('SK Finish')[0]); assert.deepEqual(await call('skip/finish', { ...sent, pages: [] }), r.out('SK Finish')[0]); assert.deepEqual(await s.state(L), was); });
test('two copies of the workflow at the same second: one works, the other stops, the rows are those of one', async () => {
  const { r } = await hour([], undefined, { kinds: ['skipped', 'second'] }); r.forEach(ok); assert.equal(r.filter((x) => x.last === 'SK Report').length, 1); assert.ok(r.some((x) => ['LOCKED', 'IN_PROGRESS', 'DUPLICATE_SLOT'].includes(x.out('SK Begin')[0].status))); await same(); });
test('no API: the execution fails and is visible, Binance is not asked, the next hour takes the minutes', async () => {
  await day(); const r = await s.fire('skipped', SLOT(), { faults: [{ match: 'gate', status: 503, text: '{}', times: 99 }] }); assert.deepEqual([r.status, r.last], ['error', 'SK Slot']); assert.equal(asked(await s.log()).length, 0); await same(); await clean(); });
test('n8n is killed between begin and finish: the job is left, the next hour closes it and starts from the same minutes', async () => {
  await assert.rejects(hour([{ match: 'fapi', hang: 25000, times: 99 }], 'lost', { wait: 3, during: async () => { for (let i = 0; i < 100 && !asked(await s.log()).length; i++) await sleep(200); docker('kill', names.n8n); } }));
  const t = await twin('lost'); assert.ok(t.targets.length > 0); docker('start', names.n8n); await s.ready(); await s.off('skipped'); await clean(); });
test('after the end of the period nothing is written', async () => {
  const was = await s.state(L); h = (Date.parse('2027-01-20T16:00:00Z') - T0) / H; const r = await s.fire('skipped', SLOT()); ok(r); assert.equal(r.last, 'SK Slot'); assert.deepEqual((await s.log()).map((x) => x.url), ['/internal/v1/period']); assert.deepEqual(await s.state(L), was); });
