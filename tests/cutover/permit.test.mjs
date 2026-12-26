// F67-07: without a decision that is valid for exactly this action nothing is changed. The real programs run; docker, curl, psql and n8n are stand-ins that
// write down every call, so "nothing was changed" is counted, not assumed. The commands of the database are tested in db/tests/admin.sh.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { spawn } from 'node:child_process';
import http from 'node:http';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { approval, permit, refused } from '../../ops/gate.mjs';
import { checkout, KEYS } from '../../ops/release.mjs';
import { approved } from '../../n8n/tools/build.mjs';
import { decision } from './decision.mjs';
import { copy, env, HOST, images, iso, PROJECT, release } from './fixtures.mjs';
const root = new URL('../..', import.meta.url).pathname, H = 3_600_000, HEAD = 'd'.repeat(40);
// A copy of git, too: the files under test may be changed while they are written.
const GIT = `#!/bin/sh\ncase "$1" in status) [ ! -e "$MOCK/changed" ] || echo ' M ops/gate.mjs';; rev-parse) echo ${HEAD};; esac\n`;
const DOCKER = `#!/bin/sh
echo "docker $*" >> "$MOCK/calls"
case "$*" in
  "ps "*) for s in postgres api dashboard backup; do case "$*" in *--no-trunc*service=$s*) cat "$MOCK/image_$s";; *service=$s*) sed 's/@sha256:.*//' "$MOCK/image_$s";; esac; done;; # like docker: no digest without --no-trunc
  "inspect -f {{.State.Running}} old-dashboard") cat "$MOCK/old";;
  "inspect -f {{.State.Health.Status}} "*) echo healthy;;
  "inspect old-dashboard") ;;
  "stop old-dashboard") echo false > "$MOCK/old";;
  "start old-dashboard") echo true > "$MOCK/old";;
  "compose "*" ps -q "*) echo c1;;
esac
`;
const CURL = `#!/bin/sh
if [ "$(cat "$MOCK/old")" = true ]; then page='<h1>OLD</h1>'; elif [ -e "$MOCK/broken" ]; then page=''; else page='<div id="root"></div>'; fi
case "$*" in *http_code*/api/*) printf 401;; *http_code*) printf 404;; */internal/*) ;; *) printf '%s' "$page";; esac
`;
const PSQL = `#!/bin/sh
echo "psql $*" >> "$MOCK/calls"
case "$*" in *'select kind from'*) echo operational;; *md5*) cat "$MOCK/config";; *to_jsonb*) cat "$MOCK/row";; *coalesce*status*) echo PLANNED;; esac
`;
const CHANGE = /docker (stop|start|update|rm|compose .* (up|stop|down))|psql .*(update|insert|delete|create|drop|alter) |^period |^routing |^dump |n8n (POST|PUT|PATCH|DELETE)/;
const run = (cmd, args, e, dir) => new Promise((ok) => { const c = spawn(cmd, args, { cwd: root, env: { ...process.env, PATH: `${dir}/bin:${process.env.PATH}`, MOCK: dir, NO_PROXY: '*', no_proxy: '*', ...e } }); let out = ''; c.stdout.on('data', (d) => { out += d; }); c.stderr.on('data', (d) => { out += d; }); c.on('close', (code) => ok({ code, out })); });
function place() {
  const dir = mkdtempSync(join(tmpdir(), 'permit-')), put = (f, x, o) => writeFileSync(join(dir, f), typeof x === 'string' ? x : JSON.stringify(x), o); mkdirSync(join(dir, 'bin')); for (const [k, v] of Object.entries({ git: GIT, docker: DOCKER, curl: CURL, psql: PSQL, sleep: '#!/bin/sh\n' })) put(`bin/${k}`, v, { mode: 0o755 });
  const r = { ...release(), git_sha: HEAD }; put('env', `${Object.entries({ ...env(), PUBLIC: 'false' }).map(([k, v]) => `${k}=${v}`).join('\n')}\n`); for (const [k, v] of Object.entries(images)) put(`image_${k}`, `${v}\n`); put('old', 'true\n'); put('config', r.config_hash); put('calls', ''); put('journal', '');
  return { dir, put, r, read: (f) => readFileSync(join(dir, f), 'utf8'), changes: () => readFileSync(join(dir, 'calls'), 'utf8').split('\n').filter((l) => CHANGE.test(l)), end: () => rmSync(dir, { recursive: true }) };
}
const NOW = Date.now(), later = (d) => { const x = copy(d); x.at = iso(NOW + H); x.expires_at = iso(NOW + 5 * H); return x; };
// What can be wrong with the file and with the line of the owner. `null` is no file.
const wrong = (stage, r) => { const d = decision(stage, r), other = stage === 'start' ? 'switch' : 'start', y = approval(stage, d); return [
  ['no file', null, y], ['no approval', d, null], ['an empty approval', d, ''], ['the approval of another stage', d, approval(other, d)], ['the approval of another release', d, y.replace(/\w+$/, 'f'.repeat(64))], ['a line that only contains it', d, `not ${y}`],
  ['not JSON', 'GO', y], ['another stage', decision(other, r), y], ['the first stage', decision('prepare', r), y], ['NO-GO', { ...d, decision: 'NO-GO' }, y], ['a failed condition inside', { ...d, conditions: d.conditions.map((c, i) => i ? c : { ...c, result: 'NO-GO' }) }, y], ['a condition is missing', { ...d, conditions: d.conditions.slice(1) }, y], ['no conditions', { ...d, conditions: [] }, y], ['a condition is missing, the numbers fit', { ...d, conditions: d.conditions.slice(1), go: d.go - 1, all: d.all - 1 }, y], ['a condition of another name', { ...d, conditions: d.conditions.map((c, i) => i ? c : { ...c, id: 'other' }) }, y], ['a condition of another stage', { ...d, conditions: d.conditions.map((c, i) => i ? c : { ...c, stage: 'finish' }) }, y], ['other numbers', { ...d, go: d.go - 1 }, y], ['another period at its head', { ...d, period: 'other' }, y],
  ['expired', { ...d, at: iso(NOW - 25 * H), expires_at: iso(NOW - H) }, y], ['from the future', later(d), y], ['valid for a week', { ...d, expires_at: iso(NOW + 7 * 24 * H) }, y], ['no times', { ...d, at: undefined, expires_at: undefined }, y], ['synthetic', { ...d, synthetic: true }, y], ['not marked', { ...d, synthetic: undefined }, y], ['changed after the approval', { ...d, release: { ...d.release, image_api: images.backup } }, y] ]; };
const again = (r, k) => { const x = copy(r); if (k.startsWith('image_')) x.images[k.slice(6)] = images[k === 'image_api' ? 'backup' : 'api']; else if (k.startsWith('workflow_')) x.workflows[k.slice(9)] = 'v9'; else if (k === 'period') x.period.name = 'other_period'; else if (/_from|_at|_end/.test(k)) x.period[k] = iso(Date.parse(x.period[k]) + 2 * H); else x[k] = { environment: 'isolated', project: 'other', host: 'other.example.test', git_sha: 'e'.repeat(40), config_hash: 'e'.repeat(32) }[k]; return x; };

test('ops/routing.sh switch: refused before the first change; restore never asks', async () => {
  const p = place(), e = { COMPOSE_ENV: join(p.dir, 'env'), OLD_DASHBOARD: 'old-dashboard', OLD_TEXT: 'OLD', GATE: join(p.dir, 'gate'), APPROVAL: join(p.dir, 'ok'), JOURNAL: join(p.dir, 'journal') }, go = (mode, more = {}) => run('bash', ['ops/routing.sh', mode, '--execute'], { ...e, ...more }, p.dir);
  try {
    const give = (d, line) => { for (const [f, x] of [['gate', d], ['ok', line]]) if (x === null) rmSync(join(p.dir, f), { force: true }); else p.put(f, x); }, none = async (name, more) => { const was = p.read('env'), r = await go('switch', more); assert.equal(r.code, 1, `${name}: ${r.out}`); assert.match(r.out, /NOT_ALLOWED|JOURNAL_MISSING|ISOLATED_WITH_REAL_DATA/, name); assert.deepEqual(p.changes(), [], name); assert.equal(p.read('env'), was, name); assert.equal(p.read('journal'), '', name); };
    for (const [name, d, line] of wrong('switch', p.r)) { give(d, line); await none(name); }
    const d = decision('switch', p.r), good = () => give(d, approval('switch', d)); for (const k of ['environment', 'project', 'host', ...KEYS.filter((x) => x.startsWith('image_')), 'git_sha']) { const x = decision('switch', again(p.r, k)); give(x, approval('switch', x)); await none(`decided and approved for another ${k}`); }
    good(); for (const s of ['postgres', 'api', 'dashboard', 'backup']) { p.put(`image_${s}`, 'ghcr.io/x/y@sha256:other\n'); await none(`another ${s} runs`); p.put(`image_${s}`, `${images[s]}\n`); } p.put('changed', ''); await none('a changed file in this checkout'); rmSync(join(p.dir, 'changed')); await none('no journal', { JOURNAL: '' }); await none('the switch for rehearsals', { ISOLATED: 'yes' });
    // The whole set fits: now it changes, and the journal names the decision.
    const r = await go('switch'); assert.equal(r.code, 0, r.out); assert.match(r.out, /OK new/); assert.ok(p.changes().length >= 3); const [j] = p.read('journal').trim().split('\n').map((l) => JSON.parse(l)); assert.equal(j.action, 'switch'); assert.equal(j.decision, permit('switch', e.GATE, e.APPROVAL).sha); assert.match(p.read('env'), /^PUBLIC=true$/m);
    give(null, null); const back = await go('restore', { JOURNAL: e.JOURNAL }); assert.equal(back.code, 0, back.out); assert.equal(p.read('old').trim(), 'true'); assert.match(p.read('env'), /^PUBLIC=false$/m); assert.match(p.read('journal'), /"action":"restore"/);
    good(); p.put('broken', ''); const bad = await go('switch', { PROBE: '' }); assert.equal(bad.code, 1); assert.match(bad.out, /SWITCH_FAILED_OLD_RESTORED/); assert.equal(p.read('old').trim(), 'true', 'a switch that fails goes back by itself');
  } finally { p.end(); } });

test('ops/cutover.mjs start: refused before the first change in n8n and in the database; rollback never asks', async () => {
  const p = place(), WF = 'http://172.17.0.1:18081', flows = Object.fromEntries(['scanner', 'monitor', 'skipped'].map((k) => [k, { ...approved(k, WF), id: `w-${k}`, versionId: `${k[0]}1`, active: false }])); p.r.workflows = { scanner: 's1', monitor: 'm1', skipped: 's1' };
  for (const k of ['scanner', 'monitor']) flows[`old-${k}`] = { name: `old ${k}`, id: `w-old-${k}`, versionId: 'o1', active: true, nodes: [] };
  const n8n = http.createServer((q, a) => { const calls = join(p.dir, 'calls'); writeFileSync(calls, `n8n ${q.method} ${q.url}\n`, { flag: 'a' }); const w = Object.values(flows).find((x) => q.url.includes(`/workflows/${x.id}`)); if (w && /unpublish/.test(q.url)) w.active = false; a.setHeader('content-type', 'application/json'); a.end(JSON.stringify(w ?? { data: [] })); }); await new Promise((ok) => n8n.listen(0, '127.0.0.1', ok));
  const row = { name: p.r.period.name, ...Object.fromEntries(Object.entries(p.r.period).filter(([k]) => k !== 'name').map(([k, v]) => [k, v.replace('Z', '+00:00')])), git_sha: p.r.git_sha, config_hash: p.r.config_hash }; p.put('row', row); p.put('key', 'k');
  for (const k of ['period', 'dump', 'routing']) p.put(`bin/${k}`, `#!/bin/sh\necho "${k} $*" >> "$MOCK/calls"\n`, { mode: 0o755 });
  const plan = { environment: 'operational', project: PROJECT, period: p.r.period.name, journal: join(p.dir, 'journal'), gate: join(p.dir, 'gate'), approval: join(p.dir, 'ok'), n8n: { url: `http://127.0.0.1:${n8n.address().port}`, key_file: join(p.dir, 'key') }, api: { workflow_url: WF, token_file: join(p.dir, 'key') }, public: { origin: `https://${HOST}` }, run: { psql: ['psql'], period: ['period'], dump: ['dump'], routing: ['routing'] }, images, old: { scanner: { id: 'w-old-scanner', versionId: 'o1' }, monitor: { id: 'w-old-monitor', versionId: 'o1' } }, new: { scanner: { id: 'w-scanner', versionId: 's1' }, monitor: { id: 'w-monitor', versionId: 'm1' }, skipped: { id: 'w-skipped', versionId: 's1' } } };
  const go = (mode, x = plan) => { p.put('plan', x); return run('node', ['ops/cutover.mjs', mode, join(p.dir, 'plan'), '--execute'], {}, p.dir); }, give = (d, line) => { for (const [f, x] of [['gate', d], ['ok', line]]) if (x === null) rmSync(join(p.dir, f), { force: true }); else p.put(f, x); };
  try {
    const none = async (name, x) => { const r = await go('start', x); assert.equal(r.code, 1, `${name}: ${r.out}`); assert.match(r.out, /^REFUSED {2}(no decision|the decision|the written approval|what is here|this server)/, name); assert.deepEqual(p.changes(), [], name); assert.ok(!p.read('calls').includes('n8n'), `${name}: n8n was not even asked`); };
    for (const [name, d, line] of wrong('start', p.r)) { give(d, line); await none(name); }
    for (const k of KEYS) { const x = decision('start', again(p.r, k)); give(x, approval('start', x)); await none(`decided and approved for another ${k}`); }
    const d = decision('start', p.r); give(d, approval('start', d)); for (const [name, change] of [['another project', (x) => { x.project = 'other'; }], ['another image in the plan', (x) => { x.images.api = images.backup; }], ['no image in the plan', (x) => { delete x.images.backup; }], ['another version of the Monitor', (x) => { x.new.monitor.versionId = 'm2'; }], ['another address', (x) => { x.public.origin = 'https://other.example.test'; }], ['no decision in the plan', (x) => { delete x.gate; }], ['isolated on an operational server', (x) => { x.environment = 'isolated'; }]]) { const x = copy(plan); change(x); await none(name, x); }
    for (const [k, v] of [['config_hash', 'e'.repeat(32)], ['git_sha', 'e'.repeat(40)], ['starts_at', '2099-01-01T18:00:00+00:00']]) { p.put('row', { ...row, [k]: v }); await none(`another ${k} in the register`); } p.put('row', '{}'); await none('no such period'); p.put('row', row);
    p.put('config', 'e'.repeat(32)); await none('the configuration in the database was changed after the approval'); p.put('config', ''); await none('no configuration in the database'); p.put('config', p.r.config_hash); p.put('image_backup', 'x\n'); await none('another image runs'); p.put('image_backup', `${images.backup}\n`); p.put('changed', ''); await none('a changed file in this checkout'); rmSync(join(p.dir, 'changed'));
    // It fits: the permission is given, and the next check (the Dashboard, which is not there) stops it, still before a change.
    const ok = await go('start'); assert.match(ok.out, /OK +allowed/, ok.out); assert.equal(ok.code, 1); assert.deepEqual(p.changes(), []);
    // The way out works without a decision and starts nothing old.
    give(null, null); for (const k of ['scanner', 'monitor', 'skipped']) flows[k].active = true; for (const k of ['scanner', 'monitor']) flows[`old-${k}`].active = false; const back = await go('rollback'); assert.equal(back.code, 0, back.out); assert.ok(Object.values(flows).every((w) => !w.active), 'the old Scanner stays stopped'); assert.ok(p.changes().some((l) => l.startsWith('routing restore'))); assert.ok(!p.changes().some((l) => /\/publish/.test(l)));
  } finally { n8n.close(); n8n.closeAllConnections(); p.end(); } });

test('ops/gate.mjs permit: the exit code, and the revision of the files themselves', async () => {
  const p = place(), d = decision('prepare', p.r); try { p.put('gate', d); p.put('ok', approval('prepare', d)); const go = (...a) => run('node', ['ops/gate.mjs', 'permit', ...a], {}, p.dir), f = [join(p.dir, 'gate'), join(p.dir, 'ok')];
    const ok = await go('prepare', ...f, `period=${p.r.period.name}`); assert.equal(ok.code, 0, ok.out); assert.match(ok.out, /^[0-9a-f]{64}\n$/); assert.equal((await go('prepare', ...f, 'period=x')).code, 1); assert.equal((await go('switch', ...f)).code, 1); assert.equal((await go('finish', ...f)).code, 2); assert.equal((await go('prepare', ...f, 'unknown=1')).code, 2);
    assert.equal(refused(d, 'prepare', NOW), ''); const h = checkout(); assert.ok(h === null || /^[0-9a-f]{40}$/.test(h)); assert.ok(existsSync(join(root, 'ops/gate.mjs'))); } finally { p.end(); } });
