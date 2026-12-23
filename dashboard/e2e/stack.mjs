// The Dashboard image, the API image and PostgreSQL 17 with synthetic data, and in front of them what Traefik does on the server:
// one HTTPS address, /api to the API, everything else to the Dashboard. The network has no way out.
import { execFileSync } from 'node:child_process';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { randomBytes, scryptSync } from 'node:crypto';
import http from 'node:http';
import https from 'node:https';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
const root = new URL('../..', import.meta.url).pathname, need = (name, ...from) => { for (const f of from) try { return createRequire(f)(name); } catch { /* the next place */ } throw Error(`${name} is not installed`); };
const pg = need('pg', `${root}api/package.json`); export const { chromium, devices } = need('playwright', `${root}dashboard/e2e/x`, '/opt/node22/lib/node_modules/x');
const id = `ui${process.pid}`, dir = mkdtempSync(join(tmpdir(), 'ui-test-')); export const names = { db: `${id}-db`, api: `${id}-api`, web: `${id}-web` }, ORIGIN = 'https://crypto.example', LOGIN = { username: 'owner', password: 'synthetic password 1' };
export const docker = (...a) => execFileSync('docker', a, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim(), sleep = (ms) => new Promise((ok) => setTimeout(ok, ms));
const ip = (c) => docker('inspect', c, '-f', '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}');
export async function until(what, f, s = 60) { const end = Date.now() + s * 1000; let last; while (Date.now() < end) { try { const r = await f(); if (r) return r; } catch (e) { last = e; } await sleep(150); } throw Error(`${what}: ${last ?? 'no'}`); }
let front, browser, pool; const visitor = { address: '203.0.113.1' }; let seen = [];
export const from = (address) => { visitor.address = address; }, requests = () => { const x = seen; seen = []; return x; };
export const sql = async (db, text, params) => { const c = new pg.Client({ host: ip(names.db), user: 'postgres', password: 'x', database: db }); await c.connect(); try { return (await c.query(text, params)).rows; } finally { await c.end(); } };
// The address of the server and the browser that knows it, in front of any API and Dashboard container.
export async function facade(api, web, dir) {
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', 'key.pem', '-out', 'cert.pem', '-days', '2', '-subj', '/CN=crypto.example', '-addext', 'subjectAltName=DNS:crypto.example'], { cwd: dir, stdio: 'pipe' });
  const target = { api: ip(api), web: ip(web) };
  front = https.createServer({ key: readFileSync(join(dir, 'key.pem')), cert: readFileSync(join(dir, 'cert.pem')) }, (req, res) => {
    const api = req.url.startsWith('/api/'); if (api) seen.push(`${req.method} ${req.url}`);
    const q = http.request({ host: api ? target.api : target.web, port: 8080, method: req.method, path: req.url, headers: { ...req.headers, 'x-forwarded-for': visitor.address }, timeout: 5_000 }, (r) => { res.writeHead(r.statusCode, r.headers); r.pipe(res); });
    q.on('timeout', () => q.destroy(Error('timeout'))).on('error', () => { if (!res.headersSent) res.writeHead(502, { 'content-type': 'text/plain' }); res.end('Bad Gateway'); }); req.pipe(q); });
  await new Promise((ok) => front.listen(0, '127.0.0.1', ok));
  await until('API', async () => (await fetch(`http://${target.api}:8081/healthz`)).ok); await until('Dashboard', async () => (await fetch(`http://${target.web}:8080/`)).ok);
  browser = await chromium.launch({ env: Object.fromEntries(Object.entries(process.env).filter(([k]) => !/_proxy$/i.test(k))), args: ['--no-proxy-server', `--host-resolver-rules=MAP crypto.example:443 127.0.0.1:${front.address().port}`] });
}
export async function close() { await browser?.close(); front?.close(); front?.closeAllConnections(); }
export async function up() {
  const file = (n, t) => { writeFileSync(join(dir, n), t); chmodSync(join(dir, n), 0o644); }; chmodSync(dir, 0o755); mkdirSync(join(dir, 's')); chmodSync(join(dir, 's'), 0o755); const salt = randomBytes(16);
  for (const [n, t] of Object.entries({ token: randomBytes(24).toString('hex'), api: 'api-password-api-password-api-password', report: 'report-password-report-password-report-p', login: `${LOGIN.username}:scrypt:16384:8:5:${salt.toString('base64')}:${scryptSync(LOGIN.password, salt, 32, { N: 16384, r: 8, p: 5 }).toString('base64')}\n` })) file(`s/${n}`, t);
  docker('network', 'create', '--internal', id); const gateway = docker('network', 'inspect', id, '-f', '{{(index .IPAM.Config 0).Gateway}}');
  docker('run', '-d', '--name', names.db, '--network', id, '--network-alias', 'db', '-v', `${root}:/repo:ro`, '-w', '/repo', ...Object.entries({ THROWAWAY: 'yes', PGHOST: '127.0.0.1', PGUSER: 'postgres', POSTGRES_PASSWORD: 'x', PGPASSWORD: 'x', POSTGRES_INITDB_ARGS: '--locale-provider=icu --icu-locale=en-US --locale=C.UTF-8 --encoding=UTF8' }).flatMap(([k, v]) => ['-e', `${k}=${v}`]), '--entrypoint', 'docker-entrypoint.sh', 'crypto-ai-backup:dev', 'postgres', '-c', 'timezone=UTC', '-c', 'fsync=off', '-c', 'listen_addresses=*');
  await until('PostgreSQL', () => docker('exec', names.db, 'psql', '-XqAtc', 'select 1') === '1'); docker('exec', names.db, 'bash', 'dashboard/e2e/setup.sh');
  docker('run', '-d', '--name', names.api, '--network', id, '--memory', '192m', '-v', `${dir}/s:/s:ro`, ...Object.entries({ DB_HOST: 'db', DB_PORT: 5432, TOKEN_FILE: '/s/token', API_PASSWORD_FILE: '/s/api', REPORT_PASSWORD_FILE: '/s/report', LOGIN_FILE: '/s/login', PUBLIC_ORIGIN: ORIGIN, TRUSTED_PROXY: gateway, BACKUP_STATUS_FILE: '/s/none', INTERNAL_PORT: 8081, PUBLIC_PORT: 8080 }).flatMap(([k, v]) => ['-e', `${k}=${v}`]), 'crypto-ai-api:dev');
  docker('run', '-d', '--name', names.web, '--network', id, '--memory', '128m', '--read-only', '--tmpfs', '/tmp:mode=1777,size=16m', '--cap-drop', 'ALL', '--security-opt', 'no-new-privileges', 'crypto-ai-dashboard:dev');
  await facade(names.api, names.web, dir);
}
export async function down() { await close(); for (const c of Object.values(names)) try { docker('rm', '-fv', c); } catch { /* not started */ } try { docker('network', 'rm', id); } catch { /* not made */ } rmSync(dir, { recursive: true, force: true }); }
export const web = () => `http://${ip(names.web)}:8080`;
export const VIEW = { desktop: { viewport: { width: 1440, height: 900 } }, mobile: (({ defaultBrowserType: _, ...d }) => d)(devices['iPhone 13']) };
// A page that also notes what must never happen: an error in the console, a request to another address, a broken Content-Security-Policy.
export async function open(view = 'desktop', path = '/') {
  const context = await browser.newContext({ ...VIEW[view], ignoreHTTPSErrors: true, locale: 'bg-BG', timezoneId: 'America/New_York' }), page = await context.newPage(), bad = [];
  page.setDefaultTimeout(15_000); page.on('pageerror', (e) => bad.push(`error ${e}`)); page.on('console', (m) => { if (m.type() === 'error' && !/Failed to load resource/.test(m.text())) bad.push(m.text()); }); page.on('request', (r) => { if (!r.url().startsWith(`${ORIGIN}/`) && !r.url().startsWith('data:')) bad.push(`request ${r.url()}`); });
  await page.goto(ORIGIN + path); return { context, page, bad };
}
export async function login(page, password = LOGIN.password) { await page.getByLabel('Потребител').fill(LOGIN.username); await page.getByLabel('Парола').fill(password); await page.getByRole('button', { name: 'Вход' }).click(); }
export async function signedIn(view, path) { const x = await open(view, path); await login(x.page); await x.page.getByRole('button', { name: 'Изход' }).waitFor(); return x; }
// The label holds its select, so its text also has the options.
export const field = (page, name) => page.locator('label').filter({ hasText: new RegExp(`^${name}`) }).locator('select,input');
