// The largest bodies, many at once, and the memory of the process: refused ones first, then real jobs whose result is checked in the database. The recorded maximum is written here so that a change of the limit is noticed.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { after, before, test } from 'node:test';
import { LIMIT } from '../src/internal.ts';
import { closeSql, n8n, ORIGIN, PASSWORD, send, sql, start, type Server } from './common.ts';

const L = 'crypto_live1', RECORDED_PAGE = 215_266; // the longest stored page of trades in TECH3 on 2026-12-23, characters
let api: Server;
before(async () => { api = await start(); await sql(L, "update tclock.t set ts='2026-12-18T10:10:05Z'"); });
after(async () => { await api.stop(); await closeSql(); });
const memory = (field: string) => +new RegExp(`${field}:\\s+(\\d+) kB`).exec(readFileSync(`/proc/${api.process.pid}/status`, 'utf8'))![1] / 1024;
// A Binance answer with 1000 rows, written as text inside JSON, as n8n sends it.
const kline = JSON.stringify(JSON.stringify(Array.from({ length: 1000 }, (_, i) => [1798041840000 + i * 60000, '104250.10000000', '104250.20000000', '104250.00000000', '104250.10000000', '1234.56700000', 1798041899999 + i * 60000, '128700000.12345678', 12345, '617.28350000', '64350000.12345678', '0'])));
const trades = JSON.stringify(JSON.stringify(Array.from({ length: 1000 }, (_, i) => ({ a: 3123456789 + i, p: '104250.10000000', q: '1234.56700000', nq: '1234.56700000', f: 7123456789 + i, l: 7123456799 + i, T: 1798041840000 + i, m: true }))));

// F45-01. The engine has one lock for begin and finish, and only the calls of finish wait for each other in the API. So a begin and a finish that
// are really on their way at the same time may answer each other LOCKED, as agreed. It counts only when the other call was seen, it has to be
// exactly LOCKED, and the same call afterwards has to give its own answer. Any other 200 for an unknown job is a failure.
const LOCKED = '{"status": "LOCKED"}';
const verdict = (a: { status: number; text: string }, met: boolean) => a.status === 400 && JSON.parse(a.text).message === 'UNKNOWN_JOB' ? 'refused' : a.status === 200 && a.text === LOCKED && met ? 'locked' : 'wrong';
test('an answer to an unknown job is judged by its text and by what else was on its way', () => {
  assert.equal(verdict({ status: 400, text: '{"code":"P0001","message":"UNKNOWN_JOB"}' }, false), 'refused'); assert.equal(verdict({ status: 200, text: LOCKED }, true), 'locked');
  for (const [status, text, met] of [[200, LOCKED, false], [200, '{"status": "OK"}', true], [200, '{"status": "DUPLICATE_SLOT"}', true], [200, 'null', true], [400, '{"code":"P0001","message":"BAD_REQUEST"}', true], [500, '{"code":"XX000","message":"x"}', true]] as const) assert.equal(verdict({ status, text }, met), 'wrong', text);
});

test('the limits hold twice the largest body', () => {
  const pages = 9 * (kline.length + 40) + 12 * (trades.length + 40); // nine pages, and twelve windows of trades for unclear minutes
  console.log(`one page of candles ${kline.length}, of trades ${trades.length}, the largest finish ${pages}; limits ${LIMIT.control} and ${LIMIT.finish}`);
  assert.ok(LIMIT.finish > 2 * pages); assert.ok(LIMIT.control > 2 * (RECORDED_PAGE + 1000));
});

test('the largest allowed bodies without a pause, with reports and logins: right answers and RSS under 150 MB', async () => {
  const job = '00000000-0000-4000-8000-0000000000ff', page = (i: number) => `{"seq":${i},"status":200,"body":${kline}}`;
  let body = `{"job":"${job}","pages":[${Array.from({ length: 40 }, (_, i) => page(i)).join()}`; body += `]${' '.repeat(LIMIT.finish - body.length - 2)}}`;
  assert.equal(Buffer.byteLength(body), LIMIT.finish);
  const big = `{"p":{"op":"paper_ingest_candles","job":"${job}","seq":0,"rows":[${Array(LIMIT.control / 128).fill('["1.10"]').join()}]}}`, buffer = Buffer.from(body);
  const cookie = (await send(api.outside, 'POST', '/api/login', JSON.stringify({ username: 'owner', password: PASSWORD }), { origin: ORIGIN })).headers['set-cookie']![0].split(';')[0];
  const bad = new Set<string>(), seen: Record<string, number> = {}, note = (name: string, a: { status: number; text: string }) => { const k = `${name} ${a.status}${a.status < 400 ? '' : ` ${name === 'finish' ? JSON.parse(a.text).message : JSON.parse(a.text).code}`}`; seen[k] = (seen[k] ?? 0) + 1; }, until = Date.now() + 20_000, idle = memory('VmRSS');
  const loop = async (name: string, f: () => Promise<{ status: number; text: string }>) => { while (Date.now() < until) { const a = await f(); note(name, a); if (a.status === 500) bad.add(a.text); } };
  await Promise.all([
    ...Array.from({ length: 2 }, () => loop('finish', () => n8n(api, 'skip/finish', buffer))), ...Array.from({ length: 2 }, () => loop('control', () => n8n(api, 'control', big))),
    ...Array.from({ length: 6 }, (_, i) => loop('report', () => send(api.outside, 'GET', `/api/report?period=${i % 2 ? 'live1' : 'old1'}`, undefined, { cookie }))),
    loop('login', async () => { const a = await send(api.outside, 'POST', '/api/login', JSON.stringify({ username: 'owner', password: PASSWORD }), { origin: ORIGIN }); return a; }),
  ]);
  const peak = memory('VmHWM'); console.log(`idle ${idle.toFixed(0)} MB, highest ${peak.toFixed(0)} MB`, seen, ...bad);
  // The job does not exist: the body went through PostgreSQL as JSON and the engine refused it: UNKNOWN_JOB, and P0002 for a missing row.
  assert.deepEqual(Object.keys(seen).sort(), ['control 500 P0002', 'finish 400 UNKNOWN_JOB', 'login 204', 'report 200']); assert.ok(seen['finish 400 UNKNOWN_JOB'] >= 10);
  assert.ok(peak < 150, `${peak} MB`);
  const c = await sql('postgres', "select usename u,count(*)::int n from pg_stat_activity where usename in ('crypto_api','crypto_report') group by 1"); for (const x of c) assert.ok(x.n <= 5, `${x.u} ${x.n}`);
});

// F3-05. Every day of the synthetic market the Monitor and SKIPPED come back after 16-17 hours, so that each page of candles is full (1000 rows).
test('real jobs with full pages, with reports, logins and refused bodies at the same time: every job ends as it should, the state equals the same calls made directly, RSS under 150 MB', async () => {
  const T = 'crypto_twin1', H = 3600_000, both = async (text: string, params: unknown[] = []) => assert.deepEqual(await sql(L, text, params), await sql(T, text, params), text);
  // Binance writes eight decimals; the synthetic candles are shorter. The same numbers, the real length.
  const eight = (v: unknown): unknown => Array.isArray(v) ? v.map(eight) : typeof v === 'string' && /^-?\d+(\.\d+)?$/.test(v) ? Number(v).toFixed(8) : v;
  const answer = async (t: object) => JSON.parse((await sql(L, 'select t.http($1::jsonb) b', [JSON.stringify(t)]))[0].b) as unknown[];
  const direct = async (at: string, f: string, body: string) => { await sql(T, 'update tclock.t set ts=$1', [at]); return (await sql(T, `select ${f}::text r`, [body]))[0].r as string; };
  const now = async (ms: number) => sql(L, 'update tclock.t set ts=$1', [new Date(ms).toISOString()]);
  await api.stop(); api = await start(); // the highest memory of this test alone
  const cookie = (await send(api.outside, 'POST', '/api/login', JSON.stringify({ username: 'owner', password: PASSWORD }), { origin: ORIGIN })).headers['set-cookie']![0].split(';')[0];
  const seen: Record<string, number> = {}, note = (n: string) => { seen[n] = (seen[n] ?? 0) + 1; }, sizes: Record<string, number[]> = { control: [], finish: [] }, calls: { at: string; f: string; body: string; text: string }[] = [];
  // The direct calls of this test know nothing of the queue in the API and would meet the lock of the engine.
  let last: Promise<unknown> = Promise.resolve(); const alone = <R>(f: () => Promise<R>) => { const r = last.then(f); last = r.catch(() => undefined); return r; };
  const highest: Record<string, number> = {}; let over = false, looks = 0;
  const flights = { begin: { n: 0, now: 0 }, junk: { n: 0, now: 0 } }, wrong: string[] = [];
  const fly = async (name: 'begin' | 'junk', f: () => Promise<{ status: number; text: string }>) => {
    const me = flights[name], other = flights[name === 'begin' ? 'junk' : 'begin'], n = other.n, before = other.now; me.n++; me.now++;
    try { const a = await f(); return { ...a, met: before > 0 || other.n > n }; } finally { me.now--; } };
  const unknown = (junk: Buffer) => alone(async () => { for (;;) { const a = await fly('junk', () => n8n(api, 'skip/finish', junk));
    const v = verdict(a, a.met); if (v === 'refused') return note('unknown job 400 UNKNOWN_JOB');
    if (v === 'locked') { note('unknown job LOCKED by a begin'); while (flights.begin.now) await new Promise((ok) => setTimeout(ok, 1)); continue; }
    wrong.push(`${a.status} ${a.text}`); return; } });
  const idle = memory('VmRSS'), others = Promise.all([
    ...Array.from({ length: 4 }, async (_, i) => { while (!over) note(`report ${(await send(api.outside, 'GET', `/api/${i % 2 ? 'report' : 'skipped'}?period=${['live1', 'old1', 'old2', 'old3'][(i + looks) % 4]}`, undefined, { cookie })).status}`); }),
    (async () => { while (!over) note(`login ${(await send(api.outside, 'POST', '/api/login', JSON.stringify({ username: 'owner', password: PASSWORD }), { origin: ORIGIN })).status}`); })(),
    (async () => { const junk = Buffer.alloc(LIMIT.finish - 100, ' '); junk.write('{"job":"00000000-0000-4000-8000-0000000000ff","pages":[]'); junk[junk.length - 1] = 125; while (!over) await unknown(junk); })(),
    (async () => { while (!over) { looks++; for (const r of await sql('postgres', "select usename u,count(*)::int n from pg_stat_activity where usename in ('crypto_api','crypto_report') group by 1")) highest[r.u] = Math.max(highest[r.u] ?? 0, r.n); await new Promise((ok) => setTimeout(ok, 5)); } })(),
  ]);
  // One call through the API, written down for the twin.
  const call = async (route: 'control' | 'skip/begin' | 'skip/finish', at: number, body: string) => {
    let a: { status: number; text: string; met?: boolean } = route === 'skip/begin' ? await fly('begin', () => n8n(api, route, body)) : await n8n(api, route, body);
    for (let i = 0; route === 'skip/begin' && a.status === 200 && a.text === LOCKED && a.met && i < 100; i++) { note('begin LOCKED by an unknown job'); while (flights.junk.now) await new Promise((ok) => setTimeout(ok, 1)); a = await fly('begin', () => n8n(api, route, body)); }
    assert.equal(a.status, 200, `${route} ${a.text}`);
    calls.push({ at: new Date(at).toISOString(), f: route === 'control' ? 'api.control($1::text::jsonb)' : route === 'skip/finish' ? 'api.skip_finish($1::text::jsonb)' : "api.skip_begin(($1::text::jsonb->>'scheduled_for')::timestamptz)", body, text: a.text });
    return JSON.parse(a.text);
  };
  const T0 = Date.parse('2026-12-17T14:00:00Z'), began = Date.now();
  const quiet = async (h: number, scan: boolean) => { // an ordinary hour, made directly in both databases
    if (scan) { await both('update tclock.t set ts=$1', [new Date(h + 140_000).toISOString()]); await both('select t.scan()'); }
    await both('update tclock.t set ts=$1', [new Date(h + 308_000).toISOString()]); await both('select t.monitor(false)');
    await both('update tclock.t set ts=$1', [new Date(h + 605_000).toISOString()]); await alone(() => both("select rpc.skip_hour('good')")); };
  const replay = async () => { for (const c of calls.splice(0)) assert.equal(await direct(c.at, c.f, c.body), c.text, c.f); };
  await quiet(T0, false); await quiet(T0 + H, false); for (const n of [2, 4, 6]) await quiet(T0 + n * H, true);
  let jobs = 0, full = 0, days = 0;
  for (let day = 1; day <= 12 && (jobs < 6 || full < 6 || Date.now() - began < 25_000); day++) { // on a slow computer longer, never less than what is asked for below
    days++;
    const h = T0 + (day * 24 - 1) * H; // 13:00, 17 hours after the last job
    await now(h + 308_000);
    const m = await call('control', h + 308_000, JSON.stringify({ p: { op: 'paper_get_monitor_targets', b7_schedule: true, slot_ms: h + 300_000 } })); assert.ok(m.job && !m.skip, JSON.stringify(m));
    const pages = await Promise.all(m.targets.map(answer)), rows = m.targets.map((t: any, i: number) => (eight(pages[i]) as any[]).map((v) => t.kind === 'agg' ? [v.T, v.p, v.q, v.a, v.f, v.l] : t.kind === 'funding' ? [v.fundingTime, v.fundingRate, v.markPrice] : [v[0], v[1], v[2], v[3], v[4], v[5], v[7]]));
    for (const [i, r] of rows.entries()) { const body = JSON.stringify({ p: { op: 'paper_ingest_candles', job: m.job, seq: i, rows: r } }); sizes.control.push(body.length); if (r.length === 1000) full++; await call('control', h + 308_000, body); }
    const e = await call('control', h + 308_000, JSON.stringify({ p: { op: 'paper_evaluate_positions', job: m.job } })); assert.match(e.status, /^(OK|EMPTY)$/, JSON.stringify(e)); note(`monitor ${e.status}`);
    await now(h + 605_000);
    const g = await call('skip/begin', h + 605_000, JSON.stringify({ scheduled_for: new Date(h + 600_000).toISOString() })); assert.equal(g.status, 'PLANNED', JSON.stringify(g));
    const body = JSON.stringify({ job: g.job, pages: await Promise.all(g.targets.map(async (t: object, seq: number) => ({ seq, status: 200, body: JSON.stringify((await answer(t)).map((v) => Array.isArray(v) ? eight(v) : v)) }))) }); sizes.finish.push(body.length);
    const [f, again] = await Promise.all([call('skip/finish', h + 605_000, body), call('skip/finish', h + 605_000, body)]); assert.deepEqual(again, f, 'sent twice at the same moment'); assert.match(f.status, /^(OK|EMPTY)$/, JSON.stringify(f)); note(`skipped ${f.status}`);
    // What the two jobs left behind, asked in the database and not in the answer.
    const [d] = await sql(L, `select (select count(*)::int from crypto_b5.receipts where job=$1::uuid) receipts,(select finished_at is not null and errors=0 from crypto_b5.paper_monitor_runs where id=$1::uuid) monitor,
      (select finished_at is not null and errors=0 and status in ('OK','EMPTY') from crypto_skip.paper_monitor_runs where id=$2::uuid) skipped,(select count(*)::int from crypto_b5.paper_positions where status in ('QUEUED','PENDING','OPEN') and cursor_ms<$3) behind`, [m.job, g.job, h - H]);
    assert.deepEqual(d, { receipts: m.targets.length, monitor: true, skipped: true, behind: 0 }); jobs += 2;
    await replay(); for (const n of [1, 3, 5, 7]) await quiet(h + n * H, true); // four scans in a row: a symbol that is still open gives a SKIPPED signal
  }
  over = true; await others; const peak = memory('VmHWM'), max = (x: number[]) => Math.max(...x);
  assert.deepEqual((await sql(L, 'select t.state() s')), (await sql(T, 'select t.state() s')), 'the same rows as after the same calls made directly');
  const [n] = await sql(L, "select (select count(*)::int from crypto_b5.paper_positions where status='CLOSED') closed,(select count(*)::int from crypto_skip.paper_positions where status='CLOSED') skipped,(select count(*)::int from (select signal_id from crypto_b5.paper_positions group by 1 having count(*)>1) x) twice");
  console.log(`${days} days, ${jobs} jobs, ${full} full pages; largest control ${max(sizes.control)}, largest finish ${max(sizes.finish)} characters; idle ${idle.toFixed(0)} MB, highest ${peak.toFixed(0)} MB; connections`, highest, seen, n);
  assert.ok(jobs >= 6 && full >= 6, 'enough real work'); assert.ok(max(sizes.control) > 80_000 && max(sizes.finish) > 700_000); assert.ok(n.closed > 0 && n.skipped > 0); assert.equal(n.twice, 0);
  assert.ok(peak < 150, `${peak} MB`); assert.ok(looks > 100 && highest.crypto_api <= 5 && highest.crypto_report <= 5, JSON.stringify(highest));
  assert.deepEqual(wrong, [], 'an answer to an unknown job that is not agreed'); assert.ok(seen['unknown job 400 UNKNOWN_JOB'] >= 10);
  assert.deepEqual(Object.keys(seen).filter((k) => !/^(monitor|skipped) (OK|EMPTY)$|LOCKED by/.test(k)).sort(), ['login 204', 'report 200', 'unknown job 400 UNKNOWN_JOB']);
});
