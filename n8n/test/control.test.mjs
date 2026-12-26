// What the other suites stand on. F45-02: a real n8n takes the approved files and gives them back unchanged, and any change is found.
// F45-03: each slot has exactly one execution, of the right workflow, by its schedule, also when publishing is slow; and a second or a wrong one is noticed.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, before, test } from 'node:test';
import { docker, down, judge, names, sleep, up } from './stack.mjs';
let s, dir; const M = 60_000, H = 60 * M, T0 = Date.parse('2026-12-17T14:00:00Z'), KINDS = ['monitor', 'scanner', 'skipped'], GATE = 'http://gate:8081', tools = new URL('../tools/', import.meta.url).pathname, iso = (t) => new Date(t).toISOString();
before(async () => { s = await up(); dir = mkdtempSync(join(tmpdir(), 'export-')); for (const k of KINDS) await s.add(k); });
after(async () => { if (dir) rmSync(dir, { recursive: true, force: true }); try { await s?.end(); } finally { down(); } });
const check = (w, ...a) => { const f = join(dir, 'w.json'); writeFileSync(f, JSON.stringify(w)); try { return { code: 0, out: execFileSync('node', [`${tools}check.mjs`, 'export', f, ...a], { encoding: 'utf8', stdio: 'pipe' }) }; } catch (e) { return { code: e.status, out: e.stdout }; } };
// The way of n8n/README.md: the file of build.mjs, the credentials chosen by hand.
const imported = async (kind) => { const w = JSON.parse(execFileSync('node', [`${tools}build.mjs`, 'import', kind, GATE], { encoding: 'utf8' })); for (const n of w.nodes) for (const c of Object.values(n.credentials ?? {})) c.id = s.credential[c.name].id; return s.rest('POST', '/workflows', { ...w, active: false }); };

for (const [kind, blind] of [['monitor', 'B5 Mode'], ['scanner', 'B2 Mode'], ['skipped', 'SK Requests'], ['smoke', 'Smoke Budget']]) test(`${kind}: import, export and the strict check; the same workflow changed inside n8n is refused`, async () => {
  const { id } = await imported(kind), get = () => s.rest('GET', `/workflows/${id}`), cli = () => JSON.parse(docker('exec', '-e', 'NODE_OPTIONS=', names.n8n, 'n8n', 'export:workflow', `--id=${id}`).replace(/^[^[{]*/, ''));
  const good = await get(); for (const w of [good, cli()]) { const r = check(w, kind, GATE); assert.equal(r.code, 0, r.out); } assert.equal(check(good, kind, 'http://other:8081').code, 1); assert.equal(check(good, kind).code, 1, 'without the address there is no check');
  const save = async (change) => { const w = await get(); change(w); await s.rest('PATCH', `/workflows/${id}`, { nodes: w.nodes, connections: w.connections, settings: w.settings, versionId: w.versionId, name: w.name }); return check(await get(), kind, GATE); }, node = (w, name) => w.nodes.find((n) => n.name === name), back = async () => { const r = await save((w) => Object.assign(w, { nodes: structuredClone(good.nodes), connections: structuredClone(good.connections) })); assert.equal(r.code, 0, r.out); };
  const call = good.nodes.find((n) => n.credentials && n.parameters.jsonBody && n.credentials.httpHeaderAuth.name !== 'TAAPI v2').name;
  for (const [what, where, change] of [['code that does nothing', blind, (w) => { node(w, blind).parameters.jsCode = 'return [];'; }], ['another address', 'Config', (w) => { const c = node(w, 'Config').parameters; c.jsCode = c.jsCode.replace(GATE, 'http://gate:8082'); }],
    ['another credential', call, (w) => { node(w, call).credentials.httpHeaderAuth = { id: s.credential['TAAPI v2'].id, name: 'TAAPI v2' }; }], ['another payload', call, (w) => { node(w, call).parameters.jsonBody = '={{ {} }}'; }], ['another connection', 'Config', (w) => { w.connections.Config.main[0][0].node = blind; }]]) {
    const r = await save(change); assert.equal(r.code, 1, what); assert.ok(r.out.includes(`${where}: `), `${what}: ${r.out}`); await back(); }
});

test('a wrong slot, a second execution, a foreign one, a start by hand: each is refused', () => {
  const want = { workflow: 'a', trigger: 'T', slot: T0 }, run = { id: '1', workflowId: 'a', mode: 'trigger', node: 'T', timestamp: '2026-12-17T14:00:00.000+00:00' }; assert.deepEqual(judge(want, [run]), []);
  for (const runs of [[], [run, { ...run, id: '2' }], [{ ...run, timestamp: iso(T0 + H) }], [{ ...run, timestamp: iso(T0 + M) }], [{ ...run, timestamp: undefined }], [{ ...run, timestamp: '2026-12-17T14:00:00.000+02:00' }], [{ ...run, workflowId: 'b' }], [{ ...run, mode: 'manual' }], [{ ...run, node: 'X' }]]) assert.ok(judge(want, runs).length > 0, JSON.stringify(runs));
});
for (const [name, h, slow] of [['published at once', 0, 0], ['each published some seconds later than the one before', 1, 4000]]) test(`every workflow has one execution for its slot: ${name}`, async () => {
  for (const [k, min] of [['monitor', 5], ['skipped', 10]]) { const at = T0 + h * H + min * M, r = await s.fire(k, at, { slow }); assert.deepEqual([r.mode, r.status, Date.parse(r.trigger.timestamp)], ['trigger', 'success', at]); }
  const at = T0 + (h * 2 + 2) * H + 2 * M; if (h) { const r = await s.fire('scanner', at, { slow, wait: 100 }); assert.equal(Date.parse(r.trigger.timestamp), at); } await s.stray(); });
test('published only after the slot: nothing runs for the missed slot, and the next one has its own execution', async () => {
  const at = T0 + 5 * H + 5 * M; await s.clock(at + 20_000); await s.on('monitor'); await sleep(8000); assert.equal((await s.executions('monitor')).filter((x) => !s.seen.monitor.has(x.id)).length, 0); await s.off('monitor'); const r = await s.fire('monitor', at + H); assert.equal(Date.parse(r.trigger.timestamp), at + H); });
test('the test clock: an unreadable moment does not stop the scheduler', async () => { const at = T0 + 6 * H + 10 * M; await s.clock(at - 200_000); await s.torn(); const r = await s.fire('skipped', at); assert.equal(Date.parse(r.trigger.timestamp), at); });
test('two workflows with one schedule and one schedule written twice: the first are told apart, the second is noticed', async () => {
  await s.add('skipped', false, 'copy'); const at = T0 + 7 * H + 10 * M, r = await s.fire(['skipped', 'copy'], at); assert.equal(new Set(r.map((x) => x.id)).size, 2);
  await s.add('skipped', false, 'twice', (w) => { const { interval } = w.nodes.find((n) => n.type.endsWith('.scheduleTrigger')).parameters.rule; interval.push(structuredClone(interval[0])); });
  await assert.rejects(s.fire('twice', at + H).then(() => s.stray()), /2 executions|nobody asked for/); await s.stray(); });
