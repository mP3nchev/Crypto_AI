// The whole chain with synthetic data: Scanner → API → PostgreSQL → Monitor → SKIPPED → reports → Dashboard in a browser.
// The live workflows do the same hours in a second database through the old RPC. What the owner sees has to be what that database counts.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { docker, down, names, sleep, up } from '../../n8n/test/stack.mjs';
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
after(async () => { await close(); await s?.end(); try { docker('rm', '-fv', web); } catch { /* not started */ } down(); if (dir) rmSync(dir, { recursive: true, force: true }); });

test('from the scan to the page: one live and two archived periods, each with its own numbers', async () => {
  for (let i = 0; i < 6; i++) await hour(); await same(); const { page, bad, context } = await signedIn(), live = await shows(page, 'live1', T); assert.ok(live.count > 0 && (await skips(L)).rows.length > 0, 'NOT PROVEN');
  const [a, b] = [await shows(page, 'old2', OLD[0]), await shows(page, 'old3', OLD[1])]; assert.equal(new Set([live, a, b].map((x) => JSON.stringify([x.count, x.portfolio.balance, x.portfolio.equity]))).size, 3, 'NOT PROVEN: equal periods'); assert.deepEqual(bad, []); await context.close(); });
test('the database is lost at the scan: no request to TAAPI, the page says so, and after it the hours are made up without a double row', async () => {
  const { page, context } = await signedIn(); await ready(page); h++; const at = T0 + h * H + 2 * M; assert.equal(h % 2, 0);
  const r = await s.fire(['scanner'], at, { during: async () => { docker('stop', '-t', '1', names.db); } }); assert.equal(r[0].status, 'error'); assert.equal((await s.log()).filter((x) => x.host === 'v2.taapi.io').length, 0);
  await page.getByRole('button', { name: 'Обнови' }).click(); await page.getByRole('alert').getByText('временно не е достъпен').first().waitFor(); const health = await (await fetch(`${s.inside}/healthz`)).status; assert.equal(health, 503);
  docker('start', names.db); s.pools.clear(); for (let i = 0; i < 100; i++) { try { await s.sql(L, 'select 1'); if ((await fetch(`${s.inside}/healthz`)).ok) break; } catch { /* starts */ } await sleep(200); }
  await pair('monitor', 5); const at2 = T0 + h * H + 10 * M; good(await s.fire('skipped', at2)); await twinSkip(at2); await hour(); await hour(); await same(); await shows(page, 'live1', T); await context.close(); });
test('every call of the last hour once more: no row of the portfolio changes, and the page neither', async () => {
  const { page, context } = await signedIn(), was = await shows(page, 'live1', L), before = await s.state(L); h++; await pair('monitor', 5); const calls = (await s.log()).filter((x) => x.host === 'gate' && x.method === 'POST'), now = await s.state(L); assert.ok(calls.length > 0 && before.length === now.length);
  for (let i = 0; i < 3; i++) await Promise.all(calls.map((c) => s.inner('POST', c.url.replace('/internal/v1/', ''), JSON.parse(c.body)))); const left = (await s.state(L)).filter((x, i) => x !== now[i]).map((x) => x.split(' ')[0]).filter((t) => !['crypto_b7.slot_leases', 'crypto_b7.calls'].includes(t)); assert.deepEqual(left, []); assert.ok((await report(L)).count === was.count); await shows(page, 'live1', T); await context.close(); });
test('the archives are the same to the last row, and the role of the workflows cannot open them', async () => {
  assert.deepEqual(await Promise.all(OLD.map((d) => s.state(d))), first); for (const d of OLD) assert.throws(() => docker('exec', '-e', 'PGPASSWORD=api-password-api-password-api-password', names.db, 'psql', '-XqAt', '-h', '127.0.0.1', '-U', 'crypto_api', '-d', d, '-c', 'select 1'), /permission denied|not permitted|CONNECT/); });
