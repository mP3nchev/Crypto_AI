// The isolated stack: PostgreSQL 17, the API image, the mock and n8n, on a network without a way out. Everything is removed at the end.
import { execFileSync } from 'node:child_process';
import { chmodSync, cpSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync, renameSync } from 'node:fs';
import { randomBytes, scryptSync } from 'node:crypto';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createRequire } from 'node:module';
import { smoke, API, CREDENTIAL } from '../tools/build.mjs';
import { read, PLACEHOLDER } from '../tools/lib.mjs';
const root = new URL('../..', import.meta.url).pathname, pg = createRequire(root + 'api/package.json')('pg');
export const N8N = 'n8nio/n8n:3.4.4@sha256:239af82b5092901ccf086942e1312a535faf6e329053ba653dad310eba119d19'; // the version of the server
const id = `wf${process.pid}`, dir = mkdtempSync(join(tmpdir(), 'n8n-test-')), secret = () => randomBytes(24).toString('hex');
export const sleep = (ms) => new Promise((ok) => setTimeout(ok, ms));
export const docker = (...a) => execFileSync('docker', a, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], maxBuffer: 1 << 28 }).trim();
const IP = (c) => docker('inspect', c, '-f', '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}');
export const names = { db: `${id}-db`, api: `${id}-api`, mock: `${id}-mock`, n8n: `${id}-n8n` }, ORIGIN = 'https://crypto.example', LOGIN = { username: 'owner', password: 'synthetic password 1' };
export const place = dir, token = secret(), START = Date.parse('2026-12-17T13:00:00Z'); // from here the clock only goes forward: the loops of n8n would wait for the old time
export function down() { for (const c of Object.values(names)) try { docker('rm', '-fv', c); } catch { /* not started */ } try { docker('network', 'rm', id); } catch { /* not made */ } rmSync(dir, { recursive: true, force: true }); }
const until = async (what, f, s = 90) => { const end = Date.now() + s * 1000; let last; while (Date.now() < end) { try { const r = await f(); if (r) return r; } catch (e) { last = e; } await sleep(200); } throw Error(`${what}: ${last ?? 'no answer'}`); };

export async function up(...setup) { // setup: another script for the databases than api/test/setup.sh, and the databases whose clock moves
  const [script = ['api/test/setup.sh', 'load'], databases = ['crypto_live1', 'crypto_twin1']] = setup;
  for (const d of ['clock', 'tls', 'secrets', 'test']) mkdirSync(join(dir, d));
  chmodSync(dir, 0o755); const file = (n, t) => { writeFileSync(join(dir, n), t); chmodSync(join(dir, n), 0o644); };
  file('clock/offset', `${START - Date.now()}`); for (const f of ['clock.cjs', 'mock.cjs']) { cpSync(`${root}n8n/test/${f}`, join(dir, 'test', f)); chmodSync(join(dir, 'test', f), 0o644); }
  const ssl = (...a) => execFileSync('openssl', a, { cwd: join(dir, 'tls'), stdio: 'pipe' });
  ssl('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'ca.key', '-out', 'ca.pem', '-days', '3650', '-subj', '/CN=Synthetic test CA');
  file('tls/ext', 'subjectAltName=DNS:fapi.binance.com,DNS:v2.taapi.io\n');
  ssl('req', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'key.pem', '-out', 'csr', '-subj', '/CN=mock'); ssl('x509', '-req', '-in', 'csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-CAcreateserial', '-out', 'cert.pem', '-extfile', 'ext');
  for (const f of ['key.pem', 'cert.pem', 'ca.pem']) chmodSync(join(dir, 'tls', f), 0o644);
  const salt = randomBytes(16);
  for (const [n, t] of Object.entries({ token, api: 'api-password-api-password-api-password', report: 'report-password-report-password-report-p', login: `${LOGIN.username}:scrypt:16384:8:5:${salt.toString('base64')}:${scryptSync(LOGIN.password, salt, 32, { N: 16384, r: 8, p: 5 }).toString('base64')}\n` })) file(`secrets/${n}`, t);
  docker('network', 'create', '--internal', id);
  docker('run', '-d', '--name', names.db, '--network', id, '--network-alias', 'db', '-v', `${root}:/repo:ro`, '-w', '/repo', '-e', 'THROWAWAY=yes', '-e', 'PGHOST=127.0.0.1', '-e', 'PGUSER=postgres', '-e', 'POSTGRES_PASSWORD=x', '-e', 'PGPASSWORD=x',
    '-e', 'POSTGRES_INITDB_ARGS=--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8', '--entrypoint', 'docker-entrypoint.sh', 'crypto-ai-backup:dev', 'postgres', '-c', 'timezone=UTC', '-c', 'fsync=off', '-c', 'listen_addresses=*');
  await until('PostgreSQL', () => docker('exec', names.db, 'psql', '-XqAtc', 'select 1') === '1');
  docker('exec', names.db, 'bash', ...script);
  docker('run', '-d', '--name', names.mock, '--network', id, ...['fapi.binance.com', 'v2.taapi.io', 'old.test', 'gate'].flatMap((a) => ['--network-alias', a]), '-v', `${dir}/clock:/clock:ro`, '-v', `${dir}/tls:/tls:ro`, '-v', `${dir}/test:/test:ro`, 'crypto-ai-api:dev', 'node', '/test/mock.cjs');
  docker('run', '-d', '--name', names.api, '--network', id, '--network-alias', 'api', '--memory', '192m', '-v', `${dir}/secrets:/s:ro`, ...Object.entries({ DB_HOST: 'db', DB_PORT: 5432, TOKEN_FILE: '/s/token', API_PASSWORD_FILE: '/s/api', REPORT_PASSWORD_FILE: '/s/report', LOGIN_FILE: '/s/login', PUBLIC_ORIGIN: ORIGIN, TRUSTED_PROXY: '127.0.0.1', BACKUP_STATUS_FILE: '/s/none', INTERNAL_PORT: 8081, PUBLIC_PORT: 8080 }).flatMap(([k, v]) => ['-e', `${k}=${v}`]), 'crypto-ai-api:dev');
  docker('run', '-d', '--name', names.n8n, '--network', id, '-v', `${dir}/clock:/clock:ro`, '-v', `${dir}/tls:/tls:ro`, '-v', `${dir}/test:/test:ro`, ...Object.entries({ NODE_OPTIONS: '--require /test/clock.cjs', NODE_EXTRA_CA_CERTS: '/tls/ca.pem', N8N_LISTEN_ADDRESS: '0.0.0.0', N8N_DIAGNOSTICS_ENABLED: false, N8N_VERSION_NOTIFICATIONS_ENABLED: false, N8N_TEMPLATES_ENABLED: false, N8N_PERSONALIZATION_ENABLED: false, N8N_SECURE_COOKIE: false, N8N_SCHEDULER_EXECUTOR_INTERVAL: 1, N8N_SCHEDULER_MATERIALIZATION_INTERVAL: 2, GENERIC_TIMEZONE: 'Europe/Sofia' }).flatMap(([k, v]) => ['-e', `${k}=${v}`]), N8N);
  const s = new Stack(); s.databases = databases; await s.ready(); await until('mock', async () => (await fetch(`${s.mock}/log`)).ok); await until('API', async () => (await fetch(`http://${IP(names.api)}:8081/healthz`)).ok);
  await s.login(); return s;
}
// n8n stores the data of an execution as one flat list in which strings of digits point to other entries.
const flat = (text) => { const list = JSON.parse(text), done = new Map(); const at = (i) => { if (done.has(i)) return done.get(i); const v = list[i]; if (v === null || typeof v !== 'object') { done.set(i, v); return v; } const o = Array.isArray(v) ? [] : {}; done.set(i, o); for (const [k, x] of Object.entries(v)) o[k] = typeof x === 'string' ? at(+x) : x; return o; }; return at(0); };

// F45-03. What the scheduler did for one workflow and one slot: exactly one execution, of this workflow, started by its schedule, for this minute in UTC.
// Returns what is wrong; nothing when all is well. `runs` are all executions that were not there before.
export function judge({ workflow, trigger, slot }, runs) {
  const bad = []; if (runs.length !== 1) bad.push(`${runs.length} executions`);
  for (const r of runs) {
    if (r.workflowId !== workflow) bad.push(`${r.id} is of workflow ${r.workflowId}`); if (r.mode !== 'trigger') bad.push(`${r.id} was started by ${r.mode}`);
    if (r.node !== trigger) bad.push(`${r.id} began at ${r.node}`); if (Date.parse(r.timestamp) !== slot || !/(Z|\+00:00)$/.test(r.timestamp ?? '')) bad.push(`${r.id} is for ${r.timestamp}, not for ${new Date(slot).toISOString()}`);
  }
  return bad;
}
const LEAD = 90_000; // less than the distance between any two slots of one workflow
export class Stack {
  n8n = `http://${IP(names.n8n)}:5678`; mock = `http://${IP(names.mock)}:8090`; public = `http://${IP(names.api)}:8080`; inside = `http://${IP(names.api)}:8081`;
  cookie = ''; ids = {}; credential = {}; seen = {}; open = {}; pools = new Map(); last = {};
  async rest(method, path, body) {
    const r = await fetch(`${this.n8n}/rest${path}`, { method, headers: { 'content-type': 'application/json', cookie: this.cookie }, body: body && JSON.stringify(body) }), t = await r.text(); if (r.headers.getSetCookie().length) this.cookie = r.headers.getSetCookie()[0].split(';')[0];
    if (r.status === 401 && path !== '/login') { await this.rest('POST', '/login', { emailOrLdapLoginId: 'owner@test.invalid', password: 'Synthetic-Password-1' }); return this.rest(method, path, body); } // the clock went over the end of the session
    if (!r.ok) throw Error(`n8n ${method} ${path} ${r.status}: ${t.slice(0, 500)}`); return JSON.parse(t).data;
  }
  async ready() { this.n8n = `http://${IP(names.n8n)}:5678`; await until('n8n', async () => (await fetch(`${this.n8n}/healthz/readiness`)).ok && (await (await fetch(`${this.n8n}/rest/settings`)).json()).data); }
  inner(method, path, body) { return fetch(`${this.inside}/internal/v1/${path}`, { method, headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' }, body: body && JSON.stringify(body) }); }
  async login() {
    await this.rest('POST', '/owner/setup', { email: 'owner@test.invalid', firstName: 'T', lastName: 'T', password: 'Synthetic-Password-1' });
    const add = async (name, type, data) => { this.credential[name] = { type, id: (await this.rest('POST', '/credentials', { name, type, data })).id }; };
    await add(CREDENTIAL, 'httpHeaderAuth', { name: 'Authorization', value: `Bearer ${token}` }); await add('TAAPI v2', 'httpHeaderAuth', { name: 'Authorization', value: 'synthetic' }); await add('Crypto B2 RPC', 'httpCustomAuth', { json: '{"headers":{"x-b2-token":"synthetic"}}' });
  }
  // The file as it is, with the address of the gate or of the old RPC, and the ids of the credentials in this n8n.
  async add(kind, old = false, key = old ? `old ${kind}` : kind, change = () => {}) {
    const w = JSON.parse(JSON.stringify(old ? read(`${root}n8n/base/${kind}.json`) : kind === 'smoke' ? smoke() : read(`${root}n8n/work/${kind}.json`)).replaceAll(API, 'http://gate:8081').replaceAll(PLACEHOLDER, 'http://old.test:8081'));
    w.nodes.forEach((n, i) => { n.id = `00000000-0000-4000-8000-${String(i).padStart(12, '0')}`; for (const [t, c] of Object.entries(n.credentials ?? {})) { const k = this.credential[c.name]; if (k?.type !== t) throw Error(`credential ${c.name}`); c.id = k.id; } });
    const name = change(w) ?? key; const r = await this.rest('POST', '/workflows', { ...w, name, active: false }); this.ids[key] = { id: r.id, versionId: r.versionId, trigger: w.nodes.find((n) => n.type.endsWith('.scheduleTrigger')).name }; this.seen[key] = new Set(); return r;
  }
  async sql(database, text, params = []) { let p = this.pools.get(database); if (!p) { p = new pg.Pool({ host: IP(names.db), user: 'postgres', password: 'x', database, max: 2 }); p.on('error', () => {}); this.pools.set(database, p); } return (await p.query(text, params)).rows; }
  // The clock file is replaced in one step. Written in place it is empty for a moment; whoever read it then saw the real date, and the scheduler of
  // n8n, which plans its next look by the clock, slept until that date: no execution, no error. `torn` does that on purpose.
  async torn() { const f = join(dir, 'clock/offset'), was = readFileSync(f); writeFileSync(f, ''); await sleep(3000); writeFileSync(`${f}.new`, was); renameSync(`${f}.new`, f); await sleep(120); }
  async clock(ms, wall = ms) { const f = join(dir, 'clock/offset'); writeFileSync(`${f}.new`, `${wall - Date.now()}`); renameSync(`${f}.new`, f); for (const d of this.databases) await this.sql(d, 'update tclock.t set ts=$1', [new Date(ms).toISOString()]); await sleep(120); }
  async faults(list = []) { await fetch(`${this.mock}/faults`, { method: 'POST', body: JSON.stringify(list) }); }
  async log() { return (await fetch(`${this.mock}/log`)).json(); }
  async executions(kind) { return (await this.rest('GET', `/executions?limit=20&filter=${encodeURIComponent(JSON.stringify({ workflowId: this.ids[kind].id }))}`)).results; }
  on(kind) { const { id: w, versionId } = this.ids[kind]; return this.rest('POST', `/workflows/${w}/activate`, { versionId }); }
  off(kind) { return this.rest('POST', `/workflows/${this.ids[kind].id}/deactivate`, {}); }
  // The real schedule: the workflows are published a minute and a half before `at`, then the clock goes to three
  // seconds before it, and the scheduler of n8n starts them.
  // `db` is the time of the database during the run, `during` runs between the start and the end, `slow` is a pause before each publishing.
  // Every execution is accounted for: `seen` has the known ones, and a new one that no call of fire asked for is an error at the next call and at the end.
  async stray() {
    for (const [k, seen] of Object.entries(this.seen)) {
      const more = (await this.executions(k)).filter((x) => !seen.has(x.id) && x.mode !== 'manual'), slot = this.open[k]; for (const x of more) seen.add(x.id); delete this.open[k];
      if (more.length > (slot === undefined ? 0 : 1)) throw Error(`${k}: executions that nobody asked for: ${JSON.stringify(more.map((x) => [x.id, x.mode, x.status, x.startedAt]))}`); // after a killed n8n its one execution is found here
    }
  }
  async fire(kinds, at, { db = at + 8000, faults = [], wait = 60, during, slow = 0 } = {}) {
    const list = [kinds].flat(), ended = (e) => e.stoppedAt && !['running', 'waiting', 'new'].includes(e.status); await this.faults(faults); await this.stray(); await this.clock(db, at - LEAD); const began = Date.now(); for (const k of list) this.open[k] = at;
    try {
      await Promise.all(list.map(async (k, i) => { await sleep(slow * (i + 1)); await this.on(k); })); if (Date.now() - began > LEAD - 5000) throw Error('publishing took longer than the time before the slot'); await this.clock(db, at - 3000);
      if (during) await during();
      const out = await Promise.all(list.map(async (k) => { const fresh = async () => (await this.executions(k)).filter((e) => !this.seen[k].has(e.id));
        await until(`${k} at ${new Date(at).toISOString()}`, async () => { const f = await fresh(); return f.length > 0 && f.every(ended); }, wait).catch(async (e) => { throw Error(`${e.message}; its executions: ${JSON.stringify((await fresh().catch(() => [])).map((x) => [x.id, x.mode, x.status, x.startedAt]))}`); });
        const runs = await fresh(), results = await Promise.all(runs.map((x) => this.result(x.id))), { id: workflow, trigger } = this.ids[k]; for (const x of runs) this.seen[k].add(x.id); delete this.open[k];
        const bad = judge({ workflow, trigger, slot: at }, runs.map((x, i) => ({ id: x.id, workflowId: x.workflowId, mode: x.mode, node: results[i].first, timestamp: results[i].trigger?.timestamp }))); if (bad.length) throw Error(`${k}: ${bad.join('; ')}`);
        return results[0]; }));
      return Array.isArray(kinds) ? out : out[0];
    } finally { for (const k of list) await this.off(k); }
  }
  async result(id) {
    const x = await this.rest('GET', `/executions/${id}`), d = flat(x.data).resultData, run = d.runData ?? {};
    const items = (n) => (run[n]?.at(-1)?.data?.main ?? []).flat().filter(Boolean).map((i) => i.json);
    return { id, mode: x.mode, status: x.status, error: d.error?.message ?? null, failed: d.error?.node?.name ?? null, last: d.lastNodeExecuted, ran: Object.keys(run), first: Object.keys(run)[0], out: items, trigger: Object.keys(run)[0] && items(Object.keys(run)[0])[0] };
  }
  async state(db) { return (await this.sql(db, 'select t.state() s')).map((r) => r.s); }
  // The tables that are not equal in the new and in the old database. The number of the execution of n8n (the owner) is left out.
  async differ(...ignore) {
    const [a, b] = [await this.state('crypto_live1'), await this.state('crypto_twin1')]; if (!a.length || a.length !== b.length) throw Error('NOT PROVEN');
    const list = a.map((x, i) => [x, b[i]]).filter(([x, y]) => x !== y).map(([x]) => x.split(' ')[0]).filter((x) => !['crypto_b7.slot_leases', 'crypto_b7.calls', ...ignore].includes(x));
    for (const [t, q] of [['slot_leases', "select to_jsonb(x)-'owner_id' v from crypto_b7.slot_leases x"], ['calls', "select to_jsonb(x)-'owner_id' v from crypto_b7.calls x"]]) { const [x, y] = await Promise.all(['crypto_live1', 'crypto_twin1'].map((d) => this.sql(d, `select coalesce(jsonb_agg(v order by v),'[]') v from (${q}) z`))); if (JSON.stringify(x) !== JSON.stringify(y) && !ignore.includes(`crypto_b7.${t}`)) list.push(`crypto_b7.${t}`); }
    return list;
  }
  async end() { let e; try { await this.stray(); } catch (x) { e = x; } for (const p of this.pools.values()) await p.end(); if (e) throw e; }
}
