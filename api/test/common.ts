import { spawn, execFileSync, type ChildProcess } from 'node:child_process';
import { mkdtempSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { randomBytes, scryptSync } from 'node:crypto';
import pg from 'pg';
import { differs } from './openapi.ts';

pg.types.setTypeParser(20, String);
export const dir = mkdtempSync(join(tmpdir(), 'api-test-'));
export const TOKEN = 'internal-token-internal-token-internal-t', PASSWORD = 'correct horse battery', ORIGIN = 'https://crypto.example';
export const file = (name: string, text: string) => { const p = join(dir, name); writeFileSync(p, text); return p; };
export const loginLine = (user: string, password: string) => {
  const salt = randomBytes(16);
  return `${user}:scrypt:16384:8:5:${salt.toString('base64')}:${scryptSync(password, salt, 32, { N: 16384, r: 8, p: 5 }).toString('base64')}\n`;
};
export const environment = (): Record<string, string> => ({
  PATH: process.env.PATH!, DB_HOST: '127.0.0.1', DB_PORT: process.env.TEST_DB_PORT!, TOKEN_FILE: file('token', TOKEN),
  API_PASSWORD_FILE: file('api', 'api-password-api-password-api-password'), REPORT_PASSWORD_FILE: file('report', 'report-password-report-password-report-p'),
  LOGIN_FILE: file('login', loginLine('owner', PASSWORD)), PUBLIC_ORIGIN: ORIGIN, TRUSTED_PROXY: '127.0.0.1', BACKUP_STATUS_FILE: join(dir, 'backup'),
});

export type Server = { inside: number; outside: number; process: ChildProcess; out: () => string; stop: (signal?: NodeJS.Signals) => Promise<number | null> };
const free = () => new Promise<number>((ok) => { const s = http.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address() as { port: number }; s.close(() => ok(port)); }); });
export async function start(env: Record<string, string | undefined> = environment()): Promise<Server> {
  const inside = await free(), outside = await free();
  const child = spawn(process.execPath, ['--max-old-space-size=96', '--max-semi-space-size=4', '--expose-gc', join(import.meta.dirname, '../dist/main.js')], { env: { ...env, MALLOC_MMAP_THRESHOLD_: '131072' /* give large blocks back, as the C library of the image does */, INTERNAL_PORT: `${inside}`, PUBLIC_PORT: `${outside}` } });
  let out = ''; child.stdout.on('data', (d) => { out += d; }); child.stderr.on('data', (d) => { out += d; });
  let over = false; child.once('exit', () => { over = true; });
  const ended = new Promise<number | null>((ok) => child.once('exit', (code) => ok(code)));
  const early = await Promise.race([ended.then((code) => ({ code })), (async () => { while (!over && !out.includes('"started":true')) await sleep(30); if (over) return { code: await ended }; return null; })()]);
  if (early) throw Error(`exit ${early.code}: ${out.trim()}`);
  return { inside, outside, process: child, out: () => out, stop: (signal = 'SIGTERM') => { child.kill(signal); return ended; } };
}
export const sleep = (ms: number) => new Promise((ok) => setTimeout(ok, ms));

export type Answer = { status: number; text: string; headers: http.IncomingHttpHeaders };
export function send(port: number, method: string, path: string, body?: string | Buffer, headers: Record<string, string> = {}): Promise<Answer> {
  return new Promise((ok, fail) => {
    const req = http.request({ host: '127.0.0.1', port, method, path, agent: false, headers: { ...(body === undefined ? {} : { 'content-type': 'application/json', 'content-length': `${Buffer.byteLength(body)}` }), ...headers } }, (res) => {
      const parts: Buffer[] = []; res.on('data', (d) => parts.push(d)).on('end', () => {
        const a = { status: res.statusCode!, text: Buffer.concat(parts).toString(), headers: res.headers }, wrong = differs(method, path, a);
        if (wrong.length) fail(Error(`openapi.yaml: ${wrong.join('; ')}`)); else ok(a);
      }).on('error', fail);
    });
    req.on('error', fail); req.end(body);
  });
}
// Announces a body of this length and sends only its beginning: the server refuses it by the length and closes, so writing the rest would fail.
export const announce = (port: number, path: string, length: number, headers: Record<string, string>) => send(port, 'POST', path, '{"p":"xxxx', { ...headers, 'content-length': `${length}` });
export const bearer = { authorization: `Bearer ${TOKEN}` };
export const n8n = (s: Server, route: string, body: string | Buffer) => route === 'receipts'
  ? send(s.inside, 'GET', `/internal/v1/receipts?cycle_key=${encodeURIComponent(body.toString())}`, undefined, bearer) : send(s.inside, 'POST', `/internal/v1/${route}`, body, bearer);

// Superuser connections of the test itself.
const pools = new Map<string, pg.Pool>();
export async function sql(database: string, text: string, params: unknown[] = []): Promise<any[]> {
  let p = pools.get(database);
  if (!p) { p = new pg.Pool({ host: '127.0.0.1', port: +process.env.TEST_DB_PORT!, user: 'postgres', password: 'x', database, max: 2 }); p.on('error', () => undefined); pools.set(database, p); }
  return (await p.query(text, params)).rows;
}
export const closeSql = () => Promise.all([...pools.values()].map((p) => p.end()));
export const docker = (...args: string[]) => execFileSync('docker', args, { stdio: 'pipe' }).toString();
