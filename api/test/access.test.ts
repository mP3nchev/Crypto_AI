// Start, both ports, login and sessions, reports, rights, and what happens when the database goes away.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { after, before, test } from 'node:test';
import pg from 'pg';
import { parse } from 'yaml';
import { Attempts, network } from '../src/auth.ts';
import { defaultGateway } from '../src/config.ts';
import { sha256 } from '../src/password.ts';
import { announce, bearer, closeSql, dir, docker, environment, file, loginLine, n8n, ORIGIN, PASSWORD, send, sleep, sql, start, TOKEN, type Server } from './common.ts';

let api: Server, visitor = 1;
const env = environment();
before(async () => { api = await start(env); });
after(async () => { await api.stop(); await closeSql(); });
const post = (path: string, body: object | undefined, headers: Record<string, string> = {}, s = api) => send(s.outside, 'POST', path, body && JSON.stringify(body), { origin: ORIGIN, 'x-forwarded-for': `10.9.0.${visitor}`, ...headers });
const get = (path: string, cookie = '', s = api) => send(s.outside, 'GET', path, undefined, cookie ? { cookie } : {});
const login = async (s = api) => { visitor++; const a = await post('/api/login', { username: 'owner', password: PASSWORD }, {}, s); assert.equal(a.status, 204, a.text); return a.headers['set-cookie']![0]; };
const pair = (cookie: string) => cookie.split(';')[0];

test('start: a missing or malformed secret stops it with its name and nothing else', async () => {
  for (const [change, message] of [
    [{ TOKEN_FILE: undefined }, 'CONFIG_MISSING TOKEN_FILE'], [{ TOKEN_FILE: join(dir, 'none') }, 'SECRET_MISSING TOKEN_FILE'], [{ TOKEN_FILE: file('short', 'short-token') }, 'SECRET_TOO_SHORT TOKEN_FILE'],
    [{ API_PASSWORD_FILE: file('empty', '') }, 'SECRET_TOO_SHORT API_PASSWORD_FILE'], [{ REPORT_PASSWORD_FILE: join(dir, 'none') }, 'SECRET_MISSING REPORT_PASSWORD_FILE'],
    [{ LOGIN_FILE: join(dir, 'none') }, 'SECRET_MISSING LOGIN_FILE'], [{ LOGIN_FILE: file('plain', 'owner:my-plain-password') }, 'SECRET_INVALID LOGIN_FILE'],
    [{ PUBLIC_ORIGIN: 'http://crypto.example' }, 'CONFIG_INVALID PUBLIC_ORIGIN'], [{ DB_HOST: '' }, 'CONFIG_MISSING DB_HOST'],
  ] as const) await assert.rejects(start({ ...env, ...change }), { message: `exit 1: ERROR ${message}` });
});

test('the two ports: 8080 has no internal route, 8081 needs the token, and both match openapi.yaml', async () => {
  const doc = parse(readFileSync(join(import.meta.dirname, '../openapi.yaml'), 'utf8')) as { paths: Record<string, Record<string, { 'x-port': number; security?: object[] }>> };
  const expected = ['POST /internal/v1/control 8081', 'GET /internal/v1/receipts 8081', 'GET /internal/v1/period 8081', 'POST /internal/v1/skip/begin 8081', 'POST /internal/v1/skip/finish 8081', 'GET /healthz 8081',
    'POST /api/login 8080', 'POST /api/logout 8080', 'GET /api/session 8080', 'GET /api/periods 8080', 'GET /api/report 8080', 'GET /api/skipped 8080'];
  const listed = Object.entries(doc.paths).flatMap(([path, o]) => Object.entries(o).map(([m, r]) => ({ method: m.toUpperCase(), path, port: r['x-port'] })));
  assert.deepEqual(listed.map((r) => `${r.method} ${r.path} ${r.port}`).sort(), expected.sort());
  for (const r of listed) {
    const right = r.port === 8081 ? api.inside : api.outside, wrong = r.port === 8081 ? api.outside : api.inside, body = r.method === 'POST' ? '{}' : undefined;
    assert.notEqual((await send(right, r.method, r.path, body, { ...bearer, origin: ORIGIN })).status, 404, r.path);
    assert.equal((await send(wrong, r.method, r.path, body, { ...bearer, origin: ORIGIN })).status, 404, `${r.path} on the other port`);
    if (r.port === 8081 && r.path !== '/healthz') for (const h of [{}, { authorization: TOKEN }, { authorization: `Bearer ${TOKEN}x` }, { authorization: 'Bearer ' }, { authorization: `bearer ${TOKEN}` }]) assert.equal((await send(right, r.method, r.path, body, h as Record<string, string>)).status, 401, r.path);
  }
  assert.equal((await send(api.inside, 'GET', '/internal/v1/other')).status, 401); assert.equal((await send(api.inside, 'GET', '/internal/v1/other', undefined, bearer)).status, 404);
  for (const path of ['/internal/v1/control', '//internal/v1/control', '/api/../internal/v1/control', '/api/%2e%2e/internal/v1/control', '/API/session']) assert.equal((await send(api.outside, 'GET', path, undefined, bearer)).status, 404, path);
});

test('internal: period, errors and limits of the body', async () => {
  const p = JSON.parse((await send(api.inside, 'GET', '/internal/v1/period', undefined, bearer)).text);
  assert.equal(p.name, 'live1'); assert.equal(p.status, 'ACTIVE'); assert.equal(p.starts_at, '2026-12-17T16:00:00+00:00'); assert.equal(typeof p.scan_allowed, 'boolean'); assert.ok(!('database' in p));
  await sql('crypto_live1', "update tclock.t set ts='2026-12-18T10:00Z'");
  const flags = async () => { const x = JSON.parse((await send(api.inside, 'GET', '/internal/v1/period', undefined, bearer)).text); return [x.status, x.scan_allowed, x.monitor_allowed]; };
  assert.deepEqual(await flags(), ['ACTIVE', true, true]);
  for (const status of ['WARMUP', 'DRAINING']) { await sql('crypto_app', 'update crypto_app.periods set status=$1 where name=$2', [status, 'live1']); assert.deepEqual(await flags(), [status, false, true], 'the Scanner is allowed only in ACTIVE'); }
  await sql('crypto_app', "update crypto_app.periods set status='CLOSED' where name='live1'");
  for (const [route, body] of [['control', '{"p":{}}'], ['receipts', 'x'], ['skip/begin', '{}'], ['skip/finish', '{}']]) { const a = await n8n(api, route, body); assert.equal(a.status, 409); assert.equal(JSON.parse(a.text).code, 'NO_LIVE_PERIOD'); }
  assert.equal((await send(api.inside, 'GET', '/internal/v1/period', undefined, bearer)).status, 409);
  await sql('crypto_app', "update crypto_app.periods set status='ACTIVE' where name='live1'");
  assert.deepEqual(JSON.parse((await n8n(api, 'control', '{"p":{"op":"nonsense"}}')).text), { code: 'P0001', message: 'B4_ONLY' });
  assert.equal((await n8n(api, 'skip/begin', '{"scheduled_for":"not a date"}')).status, 400);
  assert.equal((await announce(api.inside, '/internal/v1/control', 2 * 2 ** 20 + 1, bearer)).status, 413); assert.equal((await announce(api.inside, '/internal/v1/skip/finish', 8 * 2 ** 20 + 1, bearer)).status, 413);
  assert.equal((await send(api.inside, 'GET', '/internal/v1/receipts?cycle_key=a&cycle_key=b', undefined, bearer)).status, 400);
});

test('login: cookie flags, session, logout, and only the hash in the database', async () => {
  const cookie = await login(), token = /^__Host-crypto_session=([A-Za-z0-9_-]{43}); Path=\/; HttpOnly; Secure; SameSite=Strict; Max-Age=604800$/.exec(cookie)?.[1];
  assert.ok(token, cookie);
  const a = await get('/api/session', `other=1; ${pair(cookie)}`); assert.equal(a.status, 200); assert.equal(a.headers['cache-control'], 'no-store');
  const s = JSON.parse(a.text); assert.equal(s.username, 'owner'); const hours = (Date.parse(s.expires_at) - Date.now()) / 3600_000; assert.ok(hours > 11.9 && hours <= 12, s.expires_at);
  const rows = await sql('crypto_app', "select encode(token_hash,'hex') h,to_jsonb(s)::text t from crypto_app.sessions s"); assert.ok(rows.some((r) => r.h === sha256(token!).toString('hex'))); assert.ok(!rows.some((r) => r.t.includes(token)));
  const second = await login(); assert.notEqual(pair(second), pair(cookie)); assert.equal((await get('/api/session', pair(cookie))).status, 200, 'another device stays logged in');
  assert.equal((await post('/api/logout', undefined, { cookie: pair(cookie), origin: 'https://evil.example' })).status, 403);
  const out = await post('/api/logout', undefined, { cookie: pair(cookie) }); assert.equal(out.status, 204); assert.match(out.headers['set-cookie']![0], /^__Host-crypto_session=; .*Max-Age=0$/);
  assert.equal((await get('/api/session', pair(cookie))).status, 401); assert.equal((await post('/api/logout', undefined, { cookie: pair(cookie) })).status, 401); assert.equal((await get('/api/session', pair(second))).status, 200);
});

test('login: 12 hours without a request, 7 days in any case, and a new password ends older sessions', async () => {
  const cookie = pair(await login()), h = sha256(cookie.split('=')[1]), move = (created: string, seen: string) => sql('crypto_app', 'update crypto_app.sessions set created_at=now()-$2::interval,seen_at=now()-$3::interval where token_hash=$1', [h, created, seen]);
  const status = async () => (await get('/api/session', cookie)).status;
  await move('1 day', '11 hours 59 minutes'); assert.equal(await status(), 200); await move('1 day', '11 hours'); assert.equal(await status(), 200);
  assert.ok(+(await sql('crypto_app', 'select extract(epoch from now()-seen_at) s from crypto_app.sessions where token_hash=$1', [h]))[0].s < 5, 'a request counts as activity');
  await move('1 day', '12 hours 1 minute'); assert.equal(await status(), 401); await move('6 days 23 hours', '1 minute'); const a = await get('/api/session', cookie); assert.equal(a.status, 200); assert.ok(Date.parse(JSON.parse(a.text).expires_at) - Date.now() < 3601_000);
  await move('7 days 1 minute', '1 second'); assert.equal(await status(), 401);
  await login(); assert.equal((await sql('crypto_app', 'select 1 from crypto_app.sessions where token_hash=$1', [h])).length, 0, 'ended sessions are removed');
  const valid = pair(await login()), changed = await start({ ...env, LOGIN_FILE: file('login2', loginLine('owner', 'another long password')) });
  assert.equal((await get('/api/session', valid, changed)).status, 401); assert.equal((await get('/api/session', valid)).status, 200); await changed.stop();
});

test('login: wrong origin, wrong body, five attempts, and a forged X-Forwarded-For', async () => {
  for (const origin of ['https://evil.example', 'null', `${ORIGIN}.evil.example`, ORIGIN.replace('https', 'http')]) assert.equal((await post('/api/login', { username: 'owner', password: PASSWORD }, { origin })).status, 403, origin);
  assert.equal((await send(api.outside, 'POST', '/api/login', JSON.stringify({ username: 'owner', password: PASSWORD }))).status, 403, 'no origin');
  visitor++;
  for (const body of ['{', '[]', 'null', '{"username":"owner"}', '{"username":"owner","password":1}', `{"username":"owner","password":"${'x'.repeat(201)}"}`]) assert.equal((await send(api.outside, 'POST', '/api/login', body, { origin: ORIGIN })).status, 400, body.slice(0, 40));
  assert.equal((await send(api.outside, 'POST', '/api/login', 'x'.repeat(5000), { origin: ORIGIN })).status, 413); assert.equal((await send(api.outside, 'POST', '/api/login', 'a=b', { origin: ORIGIN, 'content-type': 'application/x-www-form-urlencoded' })).status, 415);
  const s = await start(env), from = (address: string, password = 'wrong wrong wrong', username = 'owner') => post('/api/login', { username, password }, { 'x-forwarded-for': address }, s);
  const wrong = [await from('10.1.1.1'), await from('10.1.1.1', PASSWORD, 'other')]; assert.deepEqual(wrong.map((a) => [a.status, a.text]), Array(2).fill([401, '{"code":"WRONG_LOGIN","message":"WRONG_LOGIN"}']), 'the same answer for a wrong name and a wrong password');
  const many = await Promise.all(Array.from({ length: 8 }, () => from('10.1.1.1'))); assert.equal(many.filter((a) => a.status === 401).length, 3, 'five in all, also at the same moment');
  const over = await from('10.1.1.1', PASSWORD); assert.equal(over.status, 429, 'also the right password'); assert.ok(+over.headers['retry-after']! > 800);
  assert.equal((await from('1.2.3.4, 10.1.1.1')).status, 429, 'what the client wrote before the proxy does not count'); assert.equal((await from('10.1.1.2', PASSWORD)).status, 204, 'another address');
  await s.stop();
  const direct = await start({ ...env, TRUSTED_PROXY: '10.255.255.254' }); // the request does not come from the proxy
  for (let i = 0; i < 5; i++) assert.equal((await post('/api/login', { username: 'owner', password: 'wrong wrong wrong' }, { 'x-forwarded-for': `10.2.2.${i}` }, direct)).status, 401);
  assert.equal((await post('/api/login', { username: 'owner', password: PASSWORD }, { 'x-forwarded-for': '10.2.2.9' }, direct)).status, 429); await direct.stop();
});

test('attempts: window, total, IPv6 network, gateway', () => {
  const a = new Attempts(); let t = 1e12;
  for (let i = 0; i < 5; i++) assert.equal(a.start('10.0.0.1', t).wait, 0); assert.equal(a.start('10.0.0.1', t).wait, 900); assert.equal(a.start('10.0.0.1', t + 900_000).wait, 0);
  const b = new Attempts(); for (let i = 0; i < 50; i++) assert.equal(b.start(`10.0.1.${i}`, t).wait, 0); assert.ok(b.start('10.0.2.1', t).wait > 0, 'fifty from everywhere');
  const c = new Attempts(); for (let i = 0; i < 4; i++) c.start('10.0.0.1', t); c.start('10.0.0.1', t).success!(); assert.equal(c.start('10.0.0.1', t).wait, 0);
  assert.equal(network('2001:db8:1:2:3::9'), network('2001:db8:1:2:ffff:1:2:3')); assert.notEqual(network('2001:db8:1:2::1'), network('2001:db8:1:3::1')); assert.equal(network('::ffff:10.0.0.1'), '10.0.0.1');
  assert.equal(defaultGateway(file('route', 'Iface\tDestination\tGateway\neth0\t000012AC\t00000000\neth1\t00000000\t010013AC\n')), '172.19.0.1'); assert.equal(defaultGateway(join(dir, 'none')), 'none');
});

test('reports: only with a session, only the listed parameters, live and archived periods', async () => {
  for (const path of ['/api/periods', '/api/report', '/api/skipped', '/api/session', '/api/report?period=old1']) for (const c of ['', '__Host-crypto_session=x', `__Host-crypto_session=${'A'.repeat(43)}`]) assert.equal((await get(path, c)).status, 401, path);
  const cookie = pair(await login()), g = (path: string) => get(path, cookie);
  const periods = JSON.parse((await g('/api/periods')).text); assert.deepEqual(periods.map((p: any) => [p.name, p.status]), [['live1', 'ACTIVE'], ['old1', 'ARCHIVED']]); assert.ok(!('database' in periods[0]));
  // The clock of the engine is fixed, so the answer is the text that the database gives.
  await sql('crypto_live1', "update tclock.t set ts='2026-12-18T10:00Z'");
  const direct = async (args: string) => (await sql('crypto_live1', `select api.report(${args})::text r`))[0].r;
  assert.equal((await g('/api/report')).text, await direct('')); assert.equal((await g('/api/report?period=live1&p_run=')).text, await direct(''));
  assert.equal((await g('/api/report?p_run=b4&p_version=FIX&p_symbol=BTCUSDT&p_direction=LONG&p_from=2026-12-17&p_to=2026-12-18&p_tz=UTC&p_group=cycle&p_page=0&p_detail=x')).text, await direct("'b4','FIX','BTCUSDT','LONG','2026-12-17','2026-12-18','UTC','cycle',0,'x'"));
  assert.equal((await g('/api/skipped')).text, (await sql('crypto_live1', 'select api.skip_report()::text r'))[0].r);
  for (const path of ['/api/report?period=old1', '/api/skipped?period=old1']) { const a = await g(path); assert.equal(a.status, 200, a.text); assert.match(a.headers['content-type']!, /json/); }
  for (const name of ['none', 'plan1', 'crypto_live1', '../live1']) for (const r of ['report', 'skipped']) assert.equal((await g(`/api/${r}?period=${encodeURIComponent(name)}`)).status, 404, name);
  for (const q of ['database=postgres', 'p_run=b4&p_run=b5', 'x=1', 'p_page=-1', 'p_page=a', 'p_from=yesterday-ish', 'p_group=wrong', `p_symbol=${'x'.repeat(201)}`]) { const a = await g(`/api/report?${q}`); assert.equal(a.status, 400, q); assert.deepEqual(JSON.parse(a.text), { code: 'BAD_REQUEST', message: 'BAD_REQUEST' }, 'no detail of SQL'); }
  for (const [m, path] of [['POST', '/api/report'], ['DELETE', '/api/periods'], ['PUT', '/api/skipped']]) assert.equal((await send(api.outside, m, path, '{}', { cookie, origin: ORIGIN })).status, 404);
  assert.equal((await g("/api/report?p_symbol=BTCUSDT'%3B%20drop%20table%20x--")).status < 500, true);
});

test('an archived period cannot be written with the roles of the API', async () => {
  const as = async (user: string, password: string, database: string, text: string) => { const c = new pg.Client({ host: '127.0.0.1', port: +process.env.TEST_DB_PORT!, user, password, database }); try { await c.connect(); await c.query(text); return 'done'; } catch (e) { return (e as { code: string }).code; } finally { await c.end().catch(() => undefined); } };
  const A = ['crypto_api', env.API_PASSWORD_FILE] as const, R = ['crypto_report', env.REPORT_PASSWORD_FILE] as const, pw = (f: string) => readFileSync(f, 'utf8');
  assert.equal(await as(A[0], pw(A[1]), 'crypto_old1', 'select 1'), '42501');
  for (const q of ['select api.control(null)', "select api.skip_begin(now())", 'select api.skip_finish(null)', 'delete from ops.period', 'update crypto_b5.paper_config set balance=1']) assert.equal(await as(R[0], pw(R[1]), 'crypto_old1', q), '42501', q);
  assert.equal(await as(R[0], pw(R[1]), 'crypto_old1', 'set default_transaction_read_only=off; select api.control(null)'), '42501');
  assert.equal(await as(R[0], pw(R[1]), 'crypto_app', 'select * from crypto_app.sessions'), '42501'); assert.equal(await as(A[0], pw(A[1]), 'crypto_app', "select crypto_app.session_read('','')"), '42501');
});

test('health: the backup is information only', async () => {
  const h = async () => { const a = await send(api.inside, 'GET', '/healthz'); return [a.status, JSON.parse(a.text)]; }, now = Math.floor(Date.now() / 1000);
  assert.deepEqual(await h(), [200, { database: true, backup: 'UNKNOWN' }]);
  for (const [text, state] of [[`${now} OK age=5s\n`, 'OK'], [`${now} FAILED never\n`, 'FAILED'], [`${now - 3700} OK age=5s\n`, 'UNKNOWN'], ['rubbish', 'UNKNOWN']]) { writeFileSync(env.BACKUP_STATUS_FILE, text); assert.deepEqual(await h(), [200, { database: true, backup: state }]); }
  rmSync(env.BACKUP_STATUS_FILE);
});

test('the database goes away and comes back: 503, no crash, no restart of the API', async () => {
  const cookie = pair(await login()), c = process.env.TEST_CONTAINER!, pid = api.process.pid;
  docker('stop', '-t', '10', c);
  assert.equal((await send(api.inside, 'GET', '/healthz')).status, 503);
  const a = await n8n(api, 'control', '{"p":{"op":"paper_probe_b6"}}'); assert.equal(a.status, 503); assert.deepEqual(JSON.parse(a.text), { code: 'UNAVAILABLE', message: 'DATABASE_UNAVAILABLE' });
  assert.equal((await get('/api/session', cookie)).status, 503, 'not a 401: the visitor stays logged in'); assert.equal((await post('/api/login', { username: 'owner', password: PASSWORD })).status, 503);
  docker('start', c);
  for (let i = 0; (await send(api.inside, 'GET', '/healthz')).status !== 200; i++) { assert.ok(i < 100, 'recovers'); await sleep(200); }
  assert.equal((await get('/api/session', cookie)).status, 200); assert.equal((await get('/api/report', cookie)).status, 200); assert.equal(api.process.pid, pid); assert.equal(api.process.exitCode, null);
  // Every connection is cut at once.
  await sql('postgres', "select pg_terminate_backend(pid) from pg_stat_activity where usename ~ '^crypto_'"); await sleep(100);
  assert.equal((await get('/api/report', cookie)).status, 200); assert.equal((await send(api.inside, 'GET', '/healthz')).status, 200);
});

test('a statement over its time limit is an error, and the connection is usable afterwards', async () => {
  await sql('postgres', "alter role crypto_report set statement_timeout='300ms'"); const s = await start(env), cookie = pair(await login(s));
  const [{ d }] = await sql('crypto_old1', "select pg_get_functiondef('api.skip_report()'::regprocedure) d"); await sql('crypto_old1', "set default_transaction_read_only=off").catch(() => undefined);
  const c = new pg.Client({ host: '127.0.0.1', port: +process.env.TEST_DB_PORT!, user: 'postgres', password: 'x', database: 'crypto_old1' }); await c.connect(); await c.query('set default_transaction_read_only=off');
  await c.query("create or replace function api.skip_report() returns jsonb language plpgsql stable security definer set search_path='' as 'begin perform pg_sleep(5);return null;end'");
  const a = await get('/api/skipped?period=old1', cookie, s); assert.equal(a.status, 500); assert.deepEqual(JSON.parse(a.text), { code: 'INTERNAL', message: 'INTERNAL' });
  await c.query(d); await c.end(); assert.equal((await get('/api/skipped?period=old1', cookie, s)).status, 200);
  await sql('postgres', "alter role crypto_report set statement_timeout='55s'"); await s.stop();
});

test('the log has no body, query, token, cookie, address or password', async () => {
  const cookie = await login(); await n8n(api, 'receipts', 'marker-in-query'); await n8n(api, 'control', '{"p":{"op":"marker-in-body"}}'); await get('/api/report?p_symbol=marker-in-filter', pair(cookie));
  await post('/api/login', { username: 'marker-name', password: 'marker-password' }); await sleep(50);
  const out = api.out(); assert.ok(out.split('\n').length > 50);
  for (const x of ['marker', TOKEN, PASSWORD, pair(cookie).split('=')[1], '10.9.0.', 'password-api', 'scrypt']) assert.ok(!out.includes(x), x);
  for (const line of out.trim().split('\n')) assert.ok(Object.keys(JSON.parse(line)).every((k) => ['t', 'port', 'method', 'route', 'status', 'ms', 'code', 'started'].includes(k)), line);
});

test('hash-password.mjs writes a line that logs in, and prints no secret', async () => {
  const f = join(dir, 'owner-login'), run = (input: string, target = f) => spawnSync(process.execPath, [join(import.meta.dirname, '../tools/hash-password.mjs'), target], { input, encoding: 'utf8' });
  const long = 'дълга парола 12345';
  assert.match(run('me\nshort\nshort\n').stderr, /ERROR PASSWORD/); assert.match(run(`me\n${long}\n${long}x\n`).stderr, /PASSWORDS_DIFFER/); assert.match(run(`m:e\n${long}\n${long}\n`).stderr, /ERROR USERNAME/); assert.ok(!existsSync(f));
  const r = run(`me\n${long}\n${long}\n`); assert.equal(r.status, 0, r.stderr); assert.ok(!(r.stdout + r.stderr).includes(long)); assert.ok(!(r.stdout + r.stderr).includes('scrypt:'));
  assert.match(run(`me\n${long}\n${long}\n`).stderr, /FILE_EXISTS/);
  const s = await start({ ...env, LOGIN_FILE: f }); assert.equal((await post('/api/login', { username: 'me', password: long }, { 'x-forwarded-for': '10.7.7.7' }, s)).status, 204); await s.stop();
});

test('SIGTERM ends the process cleanly', async () => { const s = await start(env); const t = Date.now(); assert.equal(await s.stop(), 0); assert.ok(Date.now() - t < 5000); });
