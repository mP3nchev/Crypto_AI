// M6-07, M7-04 and the way back, from zero in a real n8n of the server's version: a new period, the old workflows stopped, the new ones published in
// the order of ops/cutover.mjs, failures on the way, and the way back. The clock is moved, the market is synthetic, all dates are test dates.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { execFileSync, spawn } from 'node:child_process';
import http from 'node:http';
import https from 'node:https';
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { agreed, answers } from './equal.mjs';
import { docker, down, names, place, sleep, token, up } from '../../n8n/test/stack.mjs';
const root = new URL('../..', import.meta.url).pathname, M = 60_000, H = 60 * M, P = 'test_2028_02', DB = `crypto_${P}`, START = Date.parse('2028-02-07T16:00:00Z'), iso = (t) => new Date(t).toISOString(), DATES = [START, START + 14 * 24 * H, START + 18 * 24 * H, START - 3 * H].map(iso);
let s, plan, proxy, front, fault = null, began, times = {}; const file = (n) => join(place, n), mark = (n) => { times[n] = Date.now(); };
const db = (...a) => docker('exec', '-e', 'DATA_CLASS=test', names.db, ...a), live = async (d = DB) => (await s.sql(d, "select (select count(*) from crypto_b4.scan_cycles)::int scans,(select count(*) from crypto_b5.paper_monitor_runs)::int monitors,(select count(*) from crypto_skip.paper_monitor_runs)::int skips"))[0];
const status = async () => (await s.sql('crypto_app', 'select status from crypto_app.periods where name=$1', [P]))[0]?.status, taapi = async () => (await s.log()).filter((x) => x.host === 'v2.taapi.io').length;
// The tool as a program, like on the server. Answers: exit code and text.
const run = (mode, ...more) => new Promise((ok) => { writeFileSync(file('plan.json'), JSON.stringify(plan)); const c = spawn('node', ['ops/cutover.mjs', mode, file('plan.json'), ...more], { cwd: root, env: { ...process.env, NODE_EXTRA_CA_CERTS: file('front.pem'), NO_PROXY: '*', no_proxy: '*', HTTPS_PROXY: '', HTTP_PROXY: '' } }); let out = ''; c.stdout.on('data', (d) => { out += d; }); c.stderr.on('data', (d) => { out += d; }); c.on('close', (code) => ok({ code, out })); });
const does = async (code, text, mode, ...more) => { const r = await run(mode, ...more); assert.equal(r.code, code, r.out); assert.match(r.out, text); return r.out; };
const on = async () => Object.fromEntries(await Promise.all(Object.keys(s.ids).map(async (k) => [k, (await s.rest('GET', `/workflows/${s.ids[k].id}`)).active]))), active = async () => Object.entries(await on()).filter(([, a]) => a).map(([k]) => k).sort().join();
// The clock of n8n only goes forward: its scheduler plans the next look by the clock and after a step back it would sleep that long.
// The published workflows live through a moment: the clock goes to three seconds before it, and the executions that begin there have to end.
const through = async (at, kinds) => { const seen = {}; for (const k of kinds) seen[k] = new Set((await s.executions(k)).map((x) => x.id)); await s.clock(at + 8000, at - 3000);
  for (const k of kinds) { let fresh; for (let i = 0; i < 400; i++) { fresh = (await s.executions(k)).filter((x) => !seen[k].has(x.id)); if (fresh.length && fresh.every((x) => x.stoppedAt && !['running', 'waiting', 'new'].includes(x.status))) break; await sleep(200); } assert.equal(fresh.length, 1, `${k} at ${iso(at)}: ${fresh.length} executions`); assert.equal(fresh[0].status, 'success', `${k} at ${iso(at)}`); s.seen[k].add(fresh[0].id); } };
const at = (h, m) => START + h * H + m * M, calm = (h) => s.clock(at(h, 20));

before(async () => {
  began = Date.now(); s = await up([['tests/cutover/setup.sh'], ['crypto_twin1']][0], ['crypto_twin1']); mark('server');
  const k = await s.rest('POST', '/api-keys', { label: 'cutover', expiresAt: null, scopes: ['workflow:read', 'workflow:list', 'workflow:activate', 'workflow:deactivate', 'execution:read', 'execution:list'] }); writeFileSync(file('n8n.key'), k.rawApiKey); writeFileSync(file('api.token'), token);
  for (const x of ['scanner', 'monitor']) await s.add(x, true); for (const x of ['scanner', 'monitor', 'skipped']) await s.add(x, false, x, (w) => w.name);
  // In front of n8n: loses answers when told to. In front of the Dashboard: HTTPS, and an address that belongs to the old or to the new one.
  proxy = http.createServer((req, res) => { const parts = []; req.on('data', (d) => parts.push(d)).on('end', async () => { const hit = fault && new RegExp(fault.match).test(`${req.method} ${req.url}`) && fault.times-- > 0 ? fault : null; if (hit?.before) return req.socket.destroy(); const r = await fetch(s.n8n + req.url, { method: req.method, headers: { 'X-N8N-API-KEY': req.headers['x-n8n-api-key'], 'content-type': 'application/json' }, body: parts.length ? Buffer.concat(parts) : undefined }), t = await r.text(); if (hit) return req.socket.destroy(); res.writeHead(r.status, { 'content-type': 'application/json' }); res.end(t); }); }); await new Promise((ok) => proxy.listen(0, '127.0.0.1', ok));
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', file('front.key'), '-out', file('front.pem'), '-days', '2', '-subj', '/CN=localhost', '-addext', 'subjectAltName=DNS:localhost'], { stdio: 'pipe' }); writeFileSync(file('route'), 'old');
  docker('run', '-d', '--name', `${names.api}-web`, '--network', names.api.replace('-api', ''), '--memory', '128m', '--read-only', '--tmpfs', '/tmp:mode=1777,size=16m', 'crypto-ai-dashboard:dev'); const web = docker('inspect', `${names.api}-web`, '-f', '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}');
  front = https.createServer({ key: readFileSync(file('front.key')), cert: readFileSync(file('front.pem')) }, async (req, res) => { if (readFileSync(file('route'), 'utf8') !== 'new') { res.end('<h1>old Dashboard</h1>'); return; } try { const r = await fetch(`${req.url.startsWith('/api/') ? s.public : `http://${web}:8080`}${req.url}`); res.writeHead(r.status, { 'content-type': r.headers.get('content-type') ?? 'text/plain' }); res.end(await r.text()); } catch { res.writeHead(502); res.end(); } }); await new Promise((ok) => front.listen(0, '127.0.0.1', ok));
  // What ops/routing.sh does with Traefik (tests/cutover/server.sh); here only the address changes its owner.
  writeFileSync(file('routing.sh'), `#!/bin/sh\n[ ! -e ${file('routing.broken')} ] || { echo 'ERROR ROUTING' >&2; exit 1; }\n[ "$1 $2" = "restore --execute" ] && printf old > ${file('route')}\n`, { mode: 0o755 }); docker('exec', names.db, 'sh', '-c', 'age-keygen -o /tmp/key 2>/dev/null; age-keygen -y /tmp/key > /tmp/pub; mkdir -p /tmp/keep');
  const id = (k) => ({ id: s.ids[k].id, versionId: s.ids[k].versionId }), inside = ['docker', 'exec', '-e', 'DATA_CLASS=test', '-e', 'AGE_RECIPIENTS=/tmp/pub', names.db];
  plan = { environment: 'isolated', project: 'rehearsal', period: P, journal: file('journal'), n8n: { url: `http://127.0.0.1:${proxy.address().port}`, key_file: file('n8n.key') }, api: { workflow_url: 'http://gate:8081', token_file: file('api.token') }, public: { origin: `https://localhost:${front.address().port}` },
    run: { psql: [...inside, 'psql'], period: [...inside, 'db/period.sh'], dump: [...inside, 'ops/keep.sh', '/tmp/keep'], routing: [file('routing.sh')] }, old: { scanner: id('old scanner'), monitor: id('old monitor') }, new: { scanner: id('scanner'), monitor: id('monitor'), skipped: id('skipped') }, images: { api: 'sha256:test' } };
});
after(async () => { front?.close(); front?.closeAllConnections(); proxy?.close(); try { await s?.end(); } catch (e) { process.exitCode = 1; console.error(e); } try { docker('rm', '-fv', `${names.api}-web`); } catch { /* not started */ } down(); });

test('from zero: a new period with a clean balance and the right slots; the old workflows still work, the new ones are refused', async () => {
  db('db/period.sh', 'create', P, ...DATES); db('db/period.sh', 'create', P, ...DATES); db('bash', 'tests/cutover/clock.sh', P); s.databases = [DB, 'crypto_app', 'crypto_twin1']; mark('period');
  const [p] = await s.sql(DB, "select balance::text,initial_capital::text,(select count(*) from crypto_b5.paper_positions)::int+(select count(*) from crypto_b4.telegram_signals)::int+(select count(*) from crypto_skip.paper_positions)::int n,(select count(*) filter(where kind='scan') from ops.slots)::int scans,(select count(*) filter(where kind='monitor') from ops.slots)::int monitors from crypto_b5.paper_config"); assert.deepEqual(p, { balance: '1000', initial_capital: '1000', n: 0, scans: 112, monitors: 336 });
  await s.clock(at(-2, 20)); for (const k of ['old scanner', 'old monitor']) await s.on(k); assert.equal((await s.inner('GET', 'period')).status, 409); assert.equal(await status(), 'PLANNED'); });

test('F67R-04: every decision gets the same answer from ops/gate.mjs and from the database tools', async () => {
  const [p] = await s.sql('crypto_app', 'select config_hash from crypto_app.periods where name=$1', [P]), utc = (t) => iso(t).replace('.000Z', 'Z'), [starts_at, scan_end, drain_end, warmup_from] = DATES.map(utc), r = agreed({ config_hash: p.config_hash, period: { name: P, warmup_from, starts_at, scan_end, drain_end } }); await s.sql('crypto_app', 'update crypto_app.periods set git_sha=$1 where name=$2', [r.git_sha, P]);
  for (const stage of ['prepare', 'start']) { const js = answers(stage, r, file(`equal-${stage}`)); docker('cp', file(`equal-${stage}`), `${names.db}:/tmp/equal-${stage}`);
    const sql = docker('exec', '-e', `GIT_SHA=${stage === 'prepare' ? r.git_sha : ''}`, '-e', `want_dates=${stage === 'prepare' ? `${warmup_from} ${starts_at} ${scan_end} ${drain_end}` : ''}`, names.db, 'tests/cutover/equal.sh', stage, `/tmp/equal-${stage}`, P).split('\n'); assert.equal(sql.length, js.length);
    assert.deepEqual(js.flatMap((x, n) => x.js === x.allowed && (sql[n] === '1') === x.allowed ? [] : [`${x.name}: allowed ${x.allowed}, gate.mjs ${x.js}, period_lib.sh ${sql[n] === '1'}`]), []); assert.ok(js.length > 150 && js.filter((x) => x.allowed).length === 2); }
  await s.sql('crypto_app', 'update crypto_app.periods set git_sha=null where name=$1', [P]); });

test('refusals before anything is changed: another server, no Dashboard, a changed or foreign workflow, a version that nobody approved', async () => {
  const good = structuredClone(plan), bad = async (text, change) => { plan = structuredClone(good); await change(plan); await does(1, text, 'start', '--execute'); plan = good; };
  await bad(/this server is isolated/, (p) => { p.environment = 'operational'; }); await bad(/new Dashboard does not answer/, () => {}); writeFileSync(file('route'), 'new');
  await bad(/another version/, (p) => { p.new.scanner.versionId = p.new.monitor.versionId; }); await bad(/monitor differs|scanner differs/, (p) => { p.api.workflow_url = 'http://other:8081'; }); await bad(/named twice/, (p) => { p.new.scanner = p.new.monitor; }); await bad(/id and the version of five/, (p) => { delete p.new.skipped; });
  await s.add('monitor', false, 'stranger'); await s.on('stranger'); await does(1, new RegExp(`other active workflows use this system: ${s.ids.stranger.id}`), 'start', '--execute'); await s.off('stranger');
  // The same id and name, but one node returns nothing.
  await s.add('scanner', false, 'empty', (w) => { w.nodes.find((n) => n.name === 'B2 Mode').parameters.jsCode = 'return [];'; return w.name; }); await bad(/scanner differs from the approved workflow: B2 Mode/, (p) => { p.new.scanner = { id: s.ids.empty.id, versionId: s.ids.empty.versionId }; });
  assert.equal(await active(), 'old monitor,old scanner'); assert.equal(await status(), 'PLANNED'); assert.deepEqual(await live(), { scans: 0, monitors: 0, skips: 0 }); });

test('without --execute nothing changes; near a slot nothing is published', async () => {
  await does(4, /WOULD +old_off/, 'start'); assert.equal(await active(), 'old monitor,old scanner'); await s.clock(at(-2, 3), at(-2, 20)); await does(4, /minute 3: nothing is published/, 'start', '--execute'); assert.equal(await active(), 'old monitor,old scanner'); await s.clock(at(-2, 20)); });

test('an answer of n8n is lost after the old Scanner stopped, and the tool ends between two steps: repeating goes on, never two Scanners', async () => {
  fault = { match: `POST /api/v1/workflows/${plan.old.scanner.id}/unpublish`, times: 1 }; await does(0, /OK +old_off/, 'start', '--execute', '--until', 'old_off'); fault = null; assert.equal(await active(), '');
  fault = { match: `POST /api/v1/workflows/${plan.new.skipped.id}/publish`, times: 1, before: true }; const r = await run('start', '--execute'); fault = null; assert.equal(r.code, 1, r.out); assert.equal(await active(), 'monitor'); assert.equal(await status(), 'WARMUP');
  await does(4, /no Monitor has finished yet/, 'start', '--execute'); assert.equal(await active(), 'monitor,skipped'); assert.equal((await live()).monitors, 0); mark('prepared'); });

test('the Scanner is not published before a Monitor of the schedule has finished; a row without an execution does not count', async () => {
  await through(at(-2 + 1, 5), ['monitor']); await does(4, /SKIPPED has not finished/, 'start', '--execute'); assert.equal(await active(), 'monitor,skipped');
  await through(at(-1, 10), ['skipped']); await calm(-1); assert.deepEqual(await live(), { scans: 0, monitors: 1, skips: 1 });
  // A row that nobody executed: as if a heartbeat had been written by hand. It is removed again.
  await s.sql(DB, "insert into crypto_b5.paper_monitor_runs(run_id,until_ms,probe,targets,status,errors,started_at,finished_at,scheduled_for) select 'b4',until_ms,false,'[]','EMPTY',0,started_at+interval '1 hour',finished_at+interval '1 hour',scheduled_for+interval '1 hour' from crypto_b5.paper_monitor_runs");
  await does(1, /monitor: 0 executions in n8n/, 'start', '--execute'); await s.sql(DB, "delete from crypto_b5.paper_monitor_runs where scheduled_for=(select max(scheduled_for) from crypto_b5.paper_monitor_runs)"); assert.equal(await active(), 'monitor,skipped'); assert.equal(await status(), 'WARMUP'); });

test('a Monitor with errors or a delayed one keeps the Scanner off', async () => {
  const keep = (await s.sql(DB, 'select status,errors from crypto_b5.paper_monitor_runs'))[0]; await s.sql(DB, "update crypto_b5.paper_monitor_runs set status='OK',errors=1"); await does(1, /last Monitor ended as OK with 1 errors/, 'start', '--execute'); await s.sql(DB, 'update crypto_b5.paper_monitor_runs set status=$1,errors=$2', [keep.status, keep.errors]);
  await s.clock(at(1, 30), at(-1, 20)); const r = await run('start', '--execute', '--until', 'monitor_proven'); assert.equal(r.code, 1, r.out); assert.match(r.out, /delayed|older than one hour/); assert.equal(await active(), 'monitor,skipped'); await calm(-1); });

test('interrupted after the activation, and the old Scanner is started by hand: refused; then exactly three workflows, once', async () => {
  await does(0, /OK +activate/, 'start', '--execute', '--until', 'activate'); assert.equal(await status(), 'ACTIVE'); assert.equal(await active(), 'monitor,skipped');
  await s.on('old scanner'); await does(0, /OK +old_off/, 'start', '--execute', '--until', 'old_off'); assert.equal(await active(), 'monitor,skipped'); // stopped again before anything else
  fault = { match: `POST /api/v1/workflows/${plan.new.scanner.id}/publish`, times: 1 }; const r = await run('start', '--execute'); fault = null; assert.equal(r.code, 1, r.out); assert.equal(await active(), 'monitor,scanner,skipped'); await does(0, /exactly three workflows/, 'start', '--execute'); mark('started');
  const [p] = await s.sql('crypto_app', 'select workflows,images from crypto_app.periods where name=$1', [P]); assert.equal(p.workflows.scanner.versionId, plan.new.scanner.versionId); assert.equal(p.images.api, 'sha256:test'); assert.deepEqual(await live(), { scans: 0, monitors: 1, skips: 1 });
  await s.on('old scanner'); await does(1, /BOTH SCANNERS ARE ACTIVE/, 'start', '--execute'); await s.off('old scanner'); });

test('the first scan of the period: one execution, three TAAPI requests, one row for the slot', async () => {
  await through(at(-0, 2) - 0, ['scanner']); assert.equal(await taapi(), 3); await through(at(0, 5), ['monitor']); await through(at(0, 10), ['skipped']); await calm(0); assert.deepEqual(await live(), { scans: 1, monitors: 2, skips: 2 }); assert.equal((await s.sql('crypto_twin1', 'select count(*)::int n from crypto_b4.scan_cycles'))[0].n, 0); mark('first scan'); });

test('the first scan as ops/day.sql and ops/watch.mjs see it: this slot is clean, the money agrees, and a day that is not over is not proven', async () => {
  const f = file('day.json'), get = () => writeFileSync(f, db('psql', '-XqAt', '-d', DB, '-v', `from=${iso(START)}`, '-v', `to=${iso(START + 24 * H)}`, '-v', 'synthetic=true', '-f', 'ops/day.sql')); get(); const d = JSON.parse(readFileSync(f)); assert.deepEqual([d.plan, d.scan[0].rows.length, d.scan[0].rows[0].taapi, d.monitor[0].rows.length, d.skipped[0].rows.length, d.other_scans], [{ scan: 8, monitor: 24 }, 1, 3, 1, 1, 0], JSON.stringify(d.scan[0]));
  const { day, executions } = await import('../../ops/watch.mjs'), runs = await executions({ n8n: plan.n8n, workflows: { scan: plan.new.scanner.id, monitor: plan.new.monitor.id, skipped: plan.new.skipped.id } }, d.from, d.to);
  // F67-04 in a real n8n: the row of the scan names the execution that wrote it, and for each kind only the slots that are still to come are open.
  // The clock of the test database stands still at 8 s after the slot while that of n8n runs: an execution of two seconds ends before "its" row began.
  for (const k of ['monitor', 'skipped']) for (const x of runs[k]) x.end = iso(Date.parse(x.start) + 10_000);
  const open = (r, k) => r.checks.find((c) => c.id === `${k}.executions`).value; assert.equal(runs.scan.length, 1); assert.equal(d.scan[0].rows[0].execution, runs.scan[0].id); { const r = day(d, { executions: runs }); for (const [k, first, n] of [['scan', '16:02', 7], ['monitor', '16:05', 23], ['skipped', '16:10', 23]]) { const l = open(r, k); assert.equal(l.length, n, `${k}: ${l}`); assert.ok(l.every((x) => /: 0 executions$/.test(x) && !x.startsWith(first)), `${k}: ${l}`); } }
  { const x = structuredClone(runs); x.scan[0].id = '999999'; assert.ok(open(day(d, { executions: x }), 'scan').some((y) => /^16:02: the scan is of another execution/.test(y))); const y = structuredClone(runs); y.monitor[0].workflow = plan.new.skipped.id; assert.ok(open(day(d, { executions: y }), 'monitor').some((z) => /another workflow/.test(z))); }
  const r = day(d), by = (n) => r.checks.find((c) => c.name === n); assert.equal(by('account, positions and report agree').result, 'PASS', JSON.stringify(d.ledger)); assert.match(by('scan: missing').actual, /^18:02/); assert.equal(by('scan: finished without errors').result, 'PASS', JSON.stringify(d.scan[0])); assert.equal(by('a full day that has ended').result, 'NOT PROVEN'); });

test('the way back: a workflow that cannot be stopped, a broken routing; then the new ones are off, the database and the dump are kept, nothing old is started', async () => {
  const was = db('psql', '-XqAt', '-d', DB, '-f', 'db/tests/state.sql'); await does(0, /WOULD +rollback/, 'rollback'); assert.equal(await active(), 'monitor,scanner,skipped');
  fault = { match: `${plan.new.monitor.id}`, times: 99, before: true }; await does(1, /still active or unknown/, 'rollback', '--execute'); fault = null; assert.equal(await active(), 'monitor'); assert.equal(readFileSync(file('route'), 'utf8'), 'new'); // the Scanner is off although the Monitor could not be reached
  writeFileSync(file('routing.broken'), ''); await does(1, /ERROR ROUTING/, 'rollback', '--execute'); execFileSync('rm', [file('routing.broken')]); assert.equal(await active(), ''); const t = Date.now(); await does(0, /OPEN +decision — old workflows active: 0/, 'rollback', '--execute'); times.rollback = Date.now() - t;
  assert.equal(await active(), ''); assert.equal(readFileSync(file('route'), 'utf8'), 'old'); assert.equal(await status(), 'ACTIVE'); assert.equal(db('psql', '-XqAt', '-d', DB, '-f', 'db/tests/state.sql'), was, 'the rollback changed a row');
  // The dump is whole: it is decrypted, restored and compared.
  assert.match(db('sh', '-c', `set -e; d=$(ls -d /tmp/keep/rollback-* | tail -1); cd "$d"; sha256sum --quiet -c SHA256SUMS; age -d -i /tmp/key ${DB}.dump.age > /tmp/d; createdb -T template0 -O crypto_owner b8_kept; pg_restore --exit-on-error -d b8_kept /tmp/d; psql -XqAt -d b8_kept -f /repo/db/tests/state.sql | md5sum; psql -XqAt -d ${DB} -f /repo/db/tests/state.sql | md5sum`), /^(\w{32})  -\n\1  -$/);
  await does(1, /new Dashboard does not answer/, 'start', '--execute'); assert.equal(await active(), ''); });

test('after the way back a new period needs a written decision; the stopped one stays readable and closed', async () => {
  assert.throws(() => db('db/period.sh', 'create', 'test_2028_03', iso(START + 48 * H), iso(START + 15 * 24 * H), iso(START + 19 * 24 * H)), /periods_tstzrange_excl/); assert.throws(() => db('db/period.sh', 'abort', P), /DECISION_REQUIRED/);
  db('db/period.sh', 'abort', P, '--decision', 'Rehearsal: stopped after the simulated failure.'); db('db/period.sh', 'create', 'test_2028_03', iso(START + 48 * H), iso(START + 15 * 24 * H), iso(START + 19 * 24 * H)); assert.equal(await status(), 'ABORTED'); assert.equal((await live()).scans, 1);
  assert.equal((await s.sql('crypto_test_2028_03', 'select balance::text b from crypto_b5.paper_config'))[0].b, '1000'); assert.equal((await s.inner('GET', 'period')).status, 409);
  const j = readFileSync(file('journal'), 'utf8').trim().split('\n').map((l) => JSON.parse(l)); assert.ok(j.some((x) => x.step === 'scanner_on') && j.some((x) => x.step === 'decision')); assert.ok(!/localhost|http|synthetic|Bearer/.test(readFileSync(file('journal'), 'utf8')));
  const m = (a, b) => `${((times[b] - (a ? times[a] : began)) / 1000).toFixed(0)} s`; console.log(`REHEARSAL server ${m(null, 'server')}, period ${m('server', 'period')}, prepared ${m('period', 'prepared')}, started ${m('prepared', 'started')}, first scan ${m('started', 'first scan')}, rollback ${(times.rollback / 1000).toFixed(1)} s, all ${((Date.now() - began) / 1000).toFixed(0)} s (moved clock)`); });
