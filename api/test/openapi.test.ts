// F3-04: every status that openapi.yaml lists is produced here, and no answer is outside of it (common.ts checks each one).
import assert from 'node:assert/strict';
import http from 'node:http';
import net from 'node:net';
import { after, before, test } from 'node:test';
import { announce, bearer, closeSql, docker, n8n, ORIGIN, PASSWORD, send, sql, start, type Server } from './common.ts';
import { differs, observed, spec } from './openapi.ts';

let api: Server, cookie = '';
before(async () => { api = await start(); cookie = (await login()).headers['set-cookie']![0].split(';')[0]; });
after(async () => { await api.stop(); await closeSql(); });
const login = (password = PASSWORD, from = '10.0.0.1') => send(api.outside, 'POST', '/api/login', JSON.stringify({ username: 'owner', password }), { origin: ORIGIN, 'x-forwarded-for': from });
const POSTS = ['control', 'skip/begin', 'skip/finish'] as const, GETS = ['receipts?cycle_key=b4:USDM:2h:1797588000000', 'period'], REPORTS = ['/api/report', '/api/skipped'];
const inside = (r: string, headers = bearer as Record<string, string>) => send(api.inside, 'GET', `/internal/v1/${r}`, undefined, headers);
const outside = (path: string, c = cookie) => send(api.outside, 'GET', path, undefined, c ? { cookie: c } : {});
const logout = (headers: Record<string, string> = {}, body?: string) => send(api.outside, 'POST', '/api/logout', body, { origin: ORIGIN, cookie, ...headers });
const good = { control: '{"p":{"op":"paper_probe_b6"}}', 'skip/begin': '{"scheduled_for":"2026-12-18T10:10:00Z"}', 'skip/finish': '{"job":"x","pages":[]}' };
const all = async (status: number, calls: Promise<{ status: number; text: string }>[]) => { for (const [i, a] of (await Promise.all(calls)).entries()) assert.equal(a.status, status, `call ${i}: ${a.text}`); };
const everywhere = () => [...POSTS.map((r) => n8n(api, r, good[r])), ...GETS.map((r) => inside(r)), ...['/api/session', '/api/periods', ...REPORTS].map((p) => outside(p)), login(), logout()];

test('the comparison notices a missing status, an extra or a missing field, a wrong type and a missing header', () => {
  const error = '{"code":"A","message":"b"}', json = { 'content-type': 'application/json' };
  const is = (n: number, m: string, u: string, status: number, text: string, headers: object = json) => assert.equal(differs(m, u, { status, text, headers: headers as any }).length, n, `${u} ${status} ${text}`);
  is(0, 'GET', '/api/report?x=1', 400, error); is(1, 'GET', '/api/report', 418, error); is(1, 'GET', '/api/report', 400, '{"code":"A"}'); is(1, 'GET', '/api/report', 400, '{"code":1,"message":"b"}');
  is(1, 'GET', '/api/report', 400, '{"code":"A","message":"b","detail":"SQL"}'); is(1, 'GET', '/api/report', 400, 'x'); is(1, 'GET', '/api/report', 400, error, {}); is(1, 'POST', '/api/login', 429, error); is(1, 'GET', '/api/other', 200, '{}'); is(0, 'GET', '/api/other', 404, error);
  observed.clear();
});
test('200, 204, 400, 401, 403, 404', async () => {
  await sql('crypto_live1', "update tclock.t set ts='2026-12-18T10:10:05Z'");
  const begin = await n8n(api, 'skip/begin', good['skip/begin']); assert.equal(begin.status, 200);
  await all(200, [n8n(api, 'control', JSON.stringify({ p: { op: 'paper_get_monitor_targets', b7_schedule: true, slot_ms: Date.parse('2026-12-18T10:05:00Z') } })), n8n(api, 'skip/finish', JSON.stringify({ job: JSON.parse(begin.text).job, pages: [] })), ...GETS.map((r) => inside(r)), ...['/api/session', '/api/periods', ...REPORTS].map((p) => outside(p)), send(api.inside, 'GET', '/healthz')]);
  await all(400, [...POSTS.map((r) => n8n(api, r, '{')), inside('receipts'), outside('/api/periods?x=1'), ...REPORTS.map((p) => outside(`${p}?x=1`)), send(api.outside, 'POST', '/api/login', '{}', { origin: ORIGIN }), logout({}, '{')]);
  await all(401, [...POSTS.map((r) => send(api.inside, 'POST', `/internal/v1/${r}`, '{}')), ...GETS.map((r) => inside(r, {})), ...['/api/session', '/api/periods', ...REPORTS].map((p) => outside(p, '')), login('wrong wrong wrong', '10.0.0.2'), logout({ cookie: '' })]);
  await all(403, [send(api.outside, 'POST', '/api/login', '{}'), logout({ origin: 'https://evil.example' })]);
  await all(404, [...REPORTS.map((p) => outside(`${p}?period=none`)), outside('/api/other'), inside('other')]);
  const gone = (await login()).headers['set-cookie']![0].split(';')[0]; await all(204, [logout({ cookie: gone })]);
});
test('403 and 500 of the database, 409 without a period', async () => {
  const F = ['control(jsonb)', 'receipts(text)', 'period()', 'skip_begin(timestamptz)', 'skip_finish(jsonb)'];
  for (const f of F) await sql('crypto_live1', `revoke execute on function api.${f} from crypto_api`);
  await all(403, [...POSTS.map((r) => n8n(api, r, good[r])), ...GETS.map((r) => inside(r))]);
  for (const f of F) await sql('crypto_live1', `grant execute on function api.${f} to crypto_api`);
  // The wrapper of each route fails with an error that has no status of its own.
  const swap = async (db: string, names: string[], broken: boolean) => { for (const n of names) await sql(db, broken ? `alter function ${n} rename to ${n.split('.')[1].split('(')[0]}_kept` : `alter function ${n.replace('(', '_kept(')} rename to ${n.split('.')[1].split('(')[0]}`); };
  const E = [...F, 'report(text,text,text,text,date,date,text,text,integer,text)', 'skip_report()'].map((f) => `api.${f}`), A = ['crypto_app.session_open(bytea,bytea)', 'crypto_app.session_read(bytea,bytea)', 'crypto_app.list()'];
  await swap('crypto_live1', E, true); await all(500, [...POSTS.map((r) => n8n(api, r, good[r])), ...GETS.map((r) => inside(r)), ...REPORTS.map((p) => outside(p))]); await swap('crypto_live1', E, false);
  await swap('crypto_app', [A[2]], true); await all(500, [outside('/api/periods')]); await swap('crypto_app', [A[2]], false);
  await swap('crypto_app', A.slice(0, 2), true); await all(500, [login(), logout(), outside('/api/session')]); await swap('crypto_app', A.slice(0, 2), false);
  for (const p of REPORTS) assert.doesNotMatch((await outside(`${p}?p_group=wrong`)).text, /select|function|relation/i);
  await sql('crypto_app', "update crypto_app.periods set status='CLOSED' where name='live1'");
  await all(409, [...POSTS.map((r) => n8n(api, r, good[r])), ...GETS.map((r) => inside(r))]);
  await sql('crypto_app', "update crypto_app.periods set status='ACTIVE' where name='live1'");
});
test('411, 413, 415, 429, and what is answered before a route is found: 400, 431', async () => {
  const chunked = (r: string) => new Promise<number>((ok, fail) => { const q = http.request({ host: '127.0.0.1', port: api.inside, method: 'POST', path: `/internal/v1/${r}`, agent: false, headers: { ...bearer, 'content-type': 'application/json', 'transfer-encoding': 'chunked' } }, (res) => { let text = ''; res.on('data', (d) => { text += d; }).on('end', () => { assert.deepEqual(differs('POST', `/internal/v1/${r}`, { status: res.statusCode!, text, headers: res.headers }), []); ok(res.statusCode!); }); }); q.on('error', fail); q.end('{}'); });
  for (const r of POSTS) assert.equal(await chunked(r), 411);
  await all(413, [...POSTS.map((r) => announce(api.inside, `/internal/v1/${r}`, (r === 'skip/finish' ? 8 : 2) * 2 ** 20 + 1, bearer)), ...['login', 'logout'].map((r) => announce(api.outside, `/api/${r}`, 4097, { origin: ORIGIN, cookie }))]);
  await all(415, [...POSTS.map((r) => send(api.inside, 'POST', `/internal/v1/${r}`, 'x', { ...bearer, 'content-type': 'text/plain' })), send(api.outside, 'POST', '/api/login', 'x', { origin: ORIGIN, 'content-type': 'text/plain' }), logout({ 'content-type': 'text/plain' }, 'x')]);
  for (let i = 0; i < 5; i++) await login('wrong wrong wrong', '10.0.0.3'); await all(429, [login(PASSWORD, '10.0.0.3')]);
  const raw = (text: string) => new Promise<string>((ok) => { let out = ''; const s = net.connect(api.outside, '127.0.0.1', () => s.write(text)); s.on('data', (d) => { out += d; }).on('close', () => ok(out)).on('error', () => undefined); });
  assert.match(await raw('no http\r\n\r\n'), /^HTTP\/1\.1 400 [^]*\r\n\r\n\{"code":"BAD_REQUEST","message":"BAD_REQUEST"\}$/);
  assert.match(await raw(`GET / HTTP/1.1\r\nx: ${'y'.repeat(20_000)}\r\n\r\n`), /^HTTP\/1\.1 431 [^]*\{"code":"HEADERS_TOO_LARGE","message":"HEADERS_TOO_LARGE"\}$/);
});
test('503 on every route while the database is away; then every status of openapi.yaml was seen', async () => {
  docker('stop', '-t', '5', process.env.TEST_CONTAINER!);
  await all(503, [...everywhere(), send(api.inside, 'GET', '/healthz')]);
  docker('start', process.env.TEST_CONTAINER!);
  const described = Object.entries<any>(spec.paths).flatMap(([path, methods]) => Object.entries<any>(methods).flatMap(([m, r]) => Object.keys(r.responses).map((s) => `${m.toUpperCase()} ${path} ${s}`)));
  const seen = new Set([...observed].flatMap(([r, set]) => [...set].map((s) => `${r} ${s}`)));
  assert.deepEqual(described.filter((x) => !seen.has(x)), [], 'described and never seen'); assert.ok(described.length > 70, `${described.length}`);
});
