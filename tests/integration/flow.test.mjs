// The whole chain with synthetic data: Scanner → API → PostgreSQL → Monitor → SKIPPED → reports → Dashboard in a browser.
// The live workflows do the same hours in a second database through the old RPC. What the owner sees has to be what that database counts.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { op, OPS, replay, through } from '../../n8n/test/repeat.mjs';
import { docker, down, names, sleep, token, up } from '../../n8n/test/stack.mjs';
import { close, facade, field, signedIn } from '../../dashboard/e2e/stack.mjs';
let s, h = -1, web, dir, first; const M = 60_000, H = 60 * M, T0 = Date.parse('2026-12-17T14:00:00Z'), L = 'crypto_live1', T = 'crypto_twin1', OLD = ['crypto_old2', 'crypto_old3'], iso = (t) => new Date(t).toISOString();
const number = (v) => (v == null ? 'N/A' : v.toLocaleString('bg-BG', { minimumFractionDigits: 2, maximumFractionDigits: 2 })), report = async (db) => (await s.sql(db, "select api.report('b4',null,null,null,null,null,'Europe/Sofia','symbol',0,null) r"))[0].r, skips = async (db) => (await s.sql(db, 'select api.skip_report() r'))[0].r;
const good = (r) => assert.deepEqual([r.mode, r.status, r.error], ['trigger', 'success', null], r.failed), same = async () => assert.deepEqual(await s.differ(), [], 'different tables');
const pair = async (kind, minute) => (await s.fire([`old ${kind}`, kind], T0 + h * H + minute * M, { wait: 100 })).forEach(good), twinSkip = (at) => s.sql(T, "select api.skip_finish(jsonb_build_object('job',g->>'job','pages',t.pages(g->'targets','good'))) from api.skip_begin($1) g", [iso(at)]);
const hour = async () => { h++; if (h >= 2 && h <= 8 && h % 2 === 0) await pair('scanner', 2); await pair('monitor', 5); const at = T0 + h * H + 10 * M; good(await s.fire('skipped', at)); await twinSkip(at); };
const metric = (page, name) => page.locator('.metrics section', { has: page.locator('small', { hasText: new RegExp(`^${name}$`) }) }).locator('strong').first(), ready = (page) => page.getByText('Зареждане…').waitFor({ state: 'detached' });
// The five pages of one period against the numbers of `db`.
const shows = async (page, period, db) => {
  const r = await report(db), k = await skips(db); await field(page, 'Период').selectOption(period); for (const [name, check] of Object.entries({
    Преглед: async () => { assert.equal(await metric(page, 'Баланс').textContent(), number(r.portfolio.balance)); assert.equal(await metric(page, 'Капитал').textContent(), number(r.portfolio.equity)); assert.equal(await metric(page, 'Затворени').textContent(), String(r.stats.trades)); assert.equal(await metric(page, 'Нетно').textContent(), number(r.stats.net)); },
    Позиции: () => page.getByRole('heading', { name: `Позиции · ${r.count}` }).waitFor(), Календар: async () => assert.equal(await page.locator('.cal a').count(), 31),
    Анализи: async () => assert.equal(await page.locator('table').first().locator('tbody tr').count(), r.groups.length), Пропуснати: async () => assert.equal(await metric(page, 'Пропуснати').textContent(), String(k.rows.length)) })) {
    await page.getByRole('link', { name, exact: true }).click(); await ready(page); await page.getByRole('button', { name: 'Обнови' }).click(); await ready(page); await check(); assert.equal(await field(page, 'Период').inputValue(), period); }
  await page.getByRole('link', { name: 'Преглед', exact: true }).click(); await ready(page); return r; };
before(async () => {
  s = await up(); web = `${names.api}-web`; docker('exec', names.db, 'bash', 'tests/integration/archives.sh'); docker('run', '-d', '--name', web, '--network', names.api.replace('-api', ''), '--memory', '128m', '--read-only', '--tmpfs', '/tmp:mode=1777,size=16m', 'crypto-ai-dashboard:dev');
  dir = mkdtempSync(join(tmpdir(), 'flow-')); await facade(names.api, web, dir); for (const k of ['monitor', 'scanner']) { await s.add(k); await s.add(k, true); } await s.add('skipped'); first = await Promise.all(OLD.map((d) => s.state(d)));
});
after(async () => { await close(); try { await s?.end(); } catch (e) { process.exitCode = 1; console.error(e); } try { docker('rm', '-fv', web); } catch { /* not started */ } down(); if (dir) rmSync(dir, { recursive: true, force: true }); });

test('from the scan to the page: one live and two archived periods, each with its own numbers', async () => {
  for (let i = 0; i < 6; i++) await hour(); await same(); const { page, bad, context } = await signedIn(), live = await shows(page, 'live1', T); assert.ok(live.count > 0 && (await skips(L)).rows.length > 0, 'NOT PROVEN');
  const [a, b] = [await shows(page, 'old2', OLD[0]), await shows(page, 'old3', OLD[1])]; assert.equal(new Set([live, a, b].map((x) => JSON.stringify([x.count, x.portfolio.balance, x.portfolio.equity]))).size, 3, 'NOT PROVEN: equal periods'); assert.deepEqual(bad, []); await context.close(); });
test('the database is lost at the scan: no request to TAAPI, the page says so, and after it the hours are made up without a double row', async () => {
  const { page, context } = await signedIn(); await ready(page); h++; const at = T0 + h * H + 2 * M; assert.equal(h % 2, 0);
  const r = await s.fire(['scanner'], at, { during: async () => { docker('stop', '-t', '1', names.db); } }); assert.equal(r[0].status, 'error'); assert.equal((await s.log()).filter((x) => x.host === 'v2.taapi.io').length, 0);
  await page.getByRole('button', { name: 'Обнови' }).click(); await page.getByRole('alert').getByText('временно не е достъпен').first().waitFor(); const health = await (await fetch(`${s.inside}/healthz`)).status; assert.equal(health, 503);
  docker('start', names.db); s.pools.clear(); for (let i = 0; i < 100; i++) { try { await s.sql(L, 'select 1'); if ((await fetch(`${s.inside}/healthz`)).ok) break; } catch { /* starts */ } await sleep(200); }
  await pair('monitor', 5); const at2 = T0 + h * H + 10 * M; good(await s.fire('skipped', at2)); await twinSkip(at2); await hour(); await hour(); await same(); await shows(page, 'live1', T); await context.close(); });
test('every call of a scan hour once more: each gives the agreed answer, no row changes, the page neither; and refusals or a wrong 200 are noticed although no row changes', async () => {
  const { page, context } = await signedIn(), send = through(s.mock, token), calls = [], keep = async () => calls.push(...(await s.log()).filter((x) => x.host === 'gate' && !x.url.endsWith('/period')));
  h = 25; // the next day: Monitor first, so that the scan is allowed
  await pair('monitor', 5); const early = T0 + h * H + 10 * M; good(await s.fire('skipped', early)); await twinSkip(early); h++; await pair('scanner', 2); await keep(); await pair('monitor', 5); await keep(); const at = T0 + h * H + 10 * M; good(await s.fire('skipped', at)); await keep(); await twinSkip(at); await same();
  assert.deepEqual([...new Set(calls.map(op))].sort(), [...OPS].sort(), 'NOT PROVEN: an operation is missing'); const now = await s.state(L), was = await shows(page, 'live1', T);
  const same0 = async () => assert.deepEqual((await s.state(L)).filter((x, i) => x !== now[i]).map((x) => x.split(' ')[0]).filter((t) => !['crypto_b7.slot_leases', 'crypto_b7.calls'].includes(t)), []);
  await s.faults(); const r = await replay(send, calls); console.log(calls.length, 'calls, three times:', JSON.stringify(r.seen)); assert.deepEqual(r.bad, []); await same0(); for (const x of OPS) assert.ok(r.seen[x] >= 3, x);
  // The controls: nothing reaches the database, so the rows are equal, and the check has to fail for every single call.
  for (const [name, fault] of [['500', { status: 500, text: '{"code":"XX000","message":"forced"}' }], ['200 with another status', { status: 200, text: '{"status":"PAUSED"}' }], ['200 with LOCKED for all', { status: 200, text: '{"status":"LOCKED"}' }], ['200 without a body', { status: 200, text: '' }]]) {
    await s.faults([{ match: 'gate', ...fault, times: 9999 }]); const x = await replay(send, calls, 1); assert.equal(x.bad.length, calls.length, name); await same0(); } await s.faults();
  assert.equal((await report(L)).count, was.count); await shows(page, 'live1', T); await context.close(); });
test('the archives are the same to the last row, and the role of the workflows cannot open them', async () => {
  assert.deepEqual(await Promise.all(OLD.map((d) => s.state(d))), first); for (const d of OLD) assert.throws(() => docker('exec', '-e', 'PGPASSWORD=api-password-api-password-api-password', names.db, 'psql', '-XqAt', '-h', '127.0.0.1', '-U', 'crypto_api', '-d', d, '-c', 'select 1'), /permission denied|not permitted|CONNECT/); });
