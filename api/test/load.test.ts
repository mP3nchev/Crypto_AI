// The largest bodies, many at once, and the memory of the process. The recorded maximum is written here so that a change of the limit is noticed.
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
  const bad = new Set<string>(), seen: Record<string, number> = {}, note = (name: string, status: number) => { seen[`${name} ${status}`] = (seen[`${name} ${status}`] ?? 0) + 1; }, until = Date.now() + 20_000, idle = memory('VmRSS');
  const loop = async (name: string, f: () => Promise<{ status: number; text: string }>) => { while (Date.now() < until) { const a = await f(); note(name, a.status); if (a.status === 500) bad.add(a.text); } };
  await Promise.all([
    ...Array.from({ length: 2 }, () => loop('finish', () => n8n(api, 'skip/finish', buffer))), ...Array.from({ length: 2 }, () => loop('control', () => n8n(api, 'control', big))),
    ...Array.from({ length: 6 }, (_, i) => loop('report', () => send(api.outside, 'GET', `/api/report?period=${i % 2 ? 'live1' : 'old1'}`, undefined, { cookie }))),
    loop('login', async () => { const a = await send(api.outside, 'POST', '/api/login', JSON.stringify({ username: 'owner', password: PASSWORD }), { origin: ORIGIN }); return a; }),
  ]);
  const peak = memory('VmHWM'); console.log(`idle ${idle.toFixed(0)} MB, highest ${peak.toFixed(0)} MB`, seen, ...bad);
  // The job does not exist: the body went through PostgreSQL as JSON and the engine refused it: UNKNOWN_JOB, and P0002 for a missing row.
  assert.deepEqual(Object.keys(seen).sort(), ['control 500', 'finish 400', 'login 204', 'report 200']); assert.ok(seen['finish 400'] >= 10);
  assert.ok(peak < 150, `${peak} MB`);
  const c = await sql('postgres', "select usename u,count(*)::int n from pg_stat_activity where usename in ('crypto_api','crypto_report') group by 1"); for (const x of c) assert.ok(x.n <= 5, `${x.u} ${x.n}`);
});
