// The calls of n8n over HTTP against the same calls made directly in a twin database: same text, same errors, same rows at the end.
// Then every row and column of the repeat contract (TECHNICAL_SPEC 3.3.1): status and final state.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { bearer, closeSql, n8n, send, sleep, sql, start, type Answer, type Server } from './common.ts';

let api: Server;
before(async () => { api = await start(); });
after(async () => { await api.stop(); await closeSql(); });
const L = 'crypto_live1';
const at = (t: string | Date) => sql(L, 'update tclock.t set ts=$1', [t]);
const state = async (db = L) => (await sql(db, 'select t.state() s')).map((r) => r.s as string);
const same = async (name: string, before: string[], except: string[] = []) => {
  const now = await state(), changed = now.filter((x, i) => x !== before[i]).map((x) => x.split(' ')[0]);
  assert.deepEqual(changed.filter((x) => !except.includes(x)), [], name);
};
type Rec = { at: Date; step: string; route: string; body: string; r: string | null; sqlstate0: string | null; message: string | null };
const check = (x: Rec, a: Answer) => {
  if (x.sqlstate0) { assert.equal(a.status, x.sqlstate0 === 'P0001' || x.sqlstate0.startsWith('22') ? 400 : 500, `${x.step} ${a.text}`); assert.deepEqual(JSON.parse(a.text), { code: x.sqlstate0, message: x.message }); }
  else { assert.equal(a.status, 200, `${x.step} ${a.text}`); assert.equal(a.text, x.r, x.step); }
};
// Sends the call to the end and throws the answer away, as when the connection breaks after the commit.
const lost = async (route: string, body: string) => { await n8n(api, route, body); };

test('two days of Scanner, Monitor and SKIPPED: every answer is the same text and every table has the same rows', async () => {
  const calls = await sql('crypto_twin1', 'select at,step,route,body,r,sqlstate0,message from t.rec order by n') as Rec[];
  for (const x of calls) { await at(x.at); check(x, await n8n(api, x.route, x.body)); }
  const steps = new Set(calls.map((x) => x.step));
  for (const s of ['start', 'start again', 'start by another', 'select wrong', 'select', 'batch 0', 'batch 0 again', 'done', 'stage', 'stage again', 'receipts', 'confirm', 'confirm again', 'confirm changed', 'start after end', 'monitor', 'ingest', 'ingest again', 'evaluate', 'evaluate again', 'skip begin', 'skip finish']) assert.ok(steps.has(s), s);
  assert.ok(calls.length > 500, `${calls.length}`); assert.ok(calls.some((x) => x.sqlstate0), 'some calls fail');
  assert.deepEqual(await state(), await state('crypto_twin1'));
  const [f] = await sql(L, "select (select count(*)::int from crypto_b5.paper_positions where status='CLOSED') closed,(select count(*)::int from crypto_skip.paper_positions where status='CLOSED') skip");
  assert.ok(f.closed > 0 && f.skip > 0, JSON.stringify(f));
});

// New slots after the recorded days. The bodies are recorded ones with every time moved to the new slot.
const control = async (body: object) => { const a = await n8n(api, 'control', JSON.stringify({ p: body })); return { ...a, j: JSON.parse(a.text) }; };
const rowsOf = async (table: string) => +(await sql(L, `select count(*) n from ${table}`))[0].n;
const LEASE = 'crypto_b7.slot_leases', NOTED = [LEASE, 'crypto_b4.conflicts', 'crypto_b2.conflicts'];
const bodies = async (T: number) => {
  const [first] = await sql('crypto_twin1', "select at from t.rec where step='stage' order by n limit 1");
  const from = Math.floor(first.at.getTime() / 7200_000) * 7200_000, out: Record<string, any> = {};
  for (const x of await sql('crypto_twin1', "select distinct on (step) step,body from t.rec where at=$1 and route='control' order by step,n", [first.at])) out[x.step] = JSON.parse(x.body.replace(/\b1\d{12}\b/g, (n: string) => `${+n - from + T}`)).p;
  return out;
};
const monitorTargets = (slot: number) => ({ op: 'paper_get_monitor_targets', b7_schedule: true, slot_ms: slot });
const page = async (job: string, seq: number, target: object | null) => {
  const rows = target ? (await sql(L, 'select t.rows0($1::jsonb)::text rows', [JSON.stringify(target)]))[0].rows : '[]';
  return `{"p":{"op":"paper_ingest_candles","job":"${job}","seq":${seq},"rows":${rows}}}`;
};
const monitor = async (time: string) => {
  const slot = Date.parse(time); await at(new Date(slot + 8000));
  const g = (await control(monitorTargets(slot))).j; assert.ok(g.job && !g.skip, JSON.stringify(g));
  for (const [i, t] of g.targets.entries()) { const a = await n8n(api, 'control', await page(g.job, i, t)); assert.equal(a.status, 200, a.text); }
  const e = (await control({ op: 'paper_evaluate_positions', job: g.job })).j; assert.ok(['OK', 'EMPTY'].includes(e.status), JSON.stringify(e));
};
// Everything up to "done", and the body of stage with the hashes of this cycle.
const upToDone = async (T: number) => {
  const b = await bodies(T);
  for (const step of ['select', 'batch 0', 'batch 1']) { const a = await control(b[step]); assert.equal(a.status, 200, a.text); }
  const done = (await control({ ...b.start, op: 'done' })).j, hashes = Object.fromEntries(done.rows.map((r: any) => [r.symbol, r.input_hash]));
  return { b, done, body: { ...b.stage, signals: b.stage.signals.map((x: any) => ({ ...x, cycle_timestamp: new Date(T).toISOString(), score_snapshot: { ...x.score_snapshot, source_hash: hashes[x.symbol] } })) } };
};

test('contract: Monitor (targets, ingest, evaluate)', async () => {
  const slot = Date.parse('2026-12-19T13:05:00Z'); await at(new Date(slot + 8000));
  await lost('control', JSON.stringify({ p: monitorTargets(slot) }));
  let s = await state(); const g = (await control(monitorTargets(slot))).j;
  assert.equal(g.status, 'DUPLICATE_SLOT'); assert.equal(g.skip, true); assert.ok(g.job); await same('no second job', s);
  const wrong = await control(monitorTargets(slot + 3600_000)); assert.equal(wrong.status, 400); assert.equal(wrong.j.message, 'OUTSIDE_MONITOR_SLOT'); await same('wrong slot', s);
  const [{ targets }] = await sql(L, 'select targets from crypto_b5.paper_monitor_runs where id=$1', [g.job]); assert.ok(targets.length > 1);
  const k = targets.findIndex((x: any) => x.kind === 'trade'), first = await page(g.job, k, targets[k]);
  await lost('control', first); s = await state();
  const r = await n8n(api, 'control', first); assert.equal(r.status, 200); assert.equal((await n8n(api, 'control', first)).text, r.text); await same('a repeated page', s);
  for (const [name, body, code] of [['another page with the same number', await page(g.job, k, null), 'DIFFERENT_RETRY'], ['an unknown page', await page(g.job, 999, null), 'INVALID_PAGE']]) {
    const a = await n8n(api, 'control', body); assert.equal(a.status, 400, `${name} ${a.text}`); assert.equal(JSON.parse(a.text).message, code); await same(name, s); }
  const evaluate = { op: 'paper_evaluate_positions', job: g.job };
  await lost('control', JSON.stringify({ p: evaluate })); s = await state();
  const e = await control(evaluate); assert.equal(e.j.status, 'INCOMPLETE', 'a missing page is not passed over'); assert.equal((await control(evaluate)).text, e.text); await same('no second evaluation', s);
  const closed = await n8n(api, 'control', await page(g.job, k + 1, targets[k + 1])); assert.equal(closed.status, 400); assert.equal(JSON.parse(closed.text).message, 'CLOSED_JOB'); await same('a closed job', s);
});

test('contract: SKIPPED (begin, finish)', async () => {
  const begin = async (hour: string, minute = '10:00') => JSON.parse((await n8n(api, 'skip/begin', JSON.stringify({ scheduled_for: `2026-12-19T${hour}:${minute}Z` }))).text);
  await at('2026-12-19T13:10:05Z');
  assert.equal((await begin('13', '00:00')).status, 'OUTSIDE_SLOT');
  const abandoned = await begin('13'); assert.equal(abandoned.status, 'PLANNED'); assert.ok(abandoned.targets.length > 0);
  let s = await state(); assert.deepEqual(await begin('13'), { job: abandoned.job, status: 'IN_PROGRESS' }); await same('one job', s);
  // The next hour closes an abandoned job and starts from the same minute.
  await at('2026-12-19T14:10:05Z'); const g = await begin('14'); assert.equal(g.status, 'PLANNED');
  assert.equal((await sql(L, 'select status from crypto_skip.paper_monitor_runs where id=$1', [abandoned.job]))[0].status, 'FAILED');
  assert.deepEqual(g.targets.map((x: any) => [x.symbol, x.kind, x.lo]).slice(0, 3), abandoned.targets.map((x: any) => [x.symbol, x.kind, x.lo]).slice(0, 3));
  s = await state(); const unknown = await n8n(api, 'skip/finish', `{"job":"${g.job}","pages":[{"seq":99,"status":200,"body":"[]"}]}`); assert.equal(unknown.status, 400); assert.equal(JSON.parse(unknown.text).message, 'INVALID_PAGE'); await same('a page that was not asked for', s);
  const none = `{"job":"${g.job}","pages":[]}`;
  await lost('skip/finish', none); s = await state();
  const r = await n8n(api, 'skip/finish', none); assert.equal(JSON.parse(r.text).status, 'PARTIAL', 'missing pages are not passed over'); await same('a repeated finish', s);
  const [{ pages }] = await sql(L, "select t.pages($1::jsonb,'good')::text pages", [JSON.stringify(g.targets)]);
  assert.equal((await n8n(api, 'skip/finish', `{"job":"${g.job}","pages":${pages}}`)).text, r.text, 'a finished job is not compared'); await same('other pages after the end', s);
  assert.equal((await begin('14')).status, 'DUPLICATE_SLOT'); await same('a finished slot', s);
});

test('interrupted before the commit: nothing is written, and the same call then succeeds', async () => {
  await at('2026-12-19T15:10:05Z');
  const g = JSON.parse((await n8n(api, 'skip/begin', '{"scheduled_for":"2026-12-19T15:10:00Z"}')).text);
  assert.ok(g.targets.length > 0);
  const [{ pages }] = await sql(L, "select t.pages($1::jsonb,'good')::text pages", [JSON.stringify(g.targets)]); const body = `{"job":"${g.job}","pages":${pages}}`;
  const s = await state();
  // The row of the job is held, so the call waits inside its transaction.
  const held = async (during: () => Promise<void>) => {
    const pgm = (await import('pg')).default, c = new pgm.Client({ host: '127.0.0.1', port: +process.env.TEST_DB_PORT!, user: 'postgres', password: 'x', database: L }); await c.connect();
    await c.query('begin'); await c.query('select 1 from crypto_skip.paper_monitor_runs where id=$1 for update', [g.job]);
    await during(); await c.query('rollback'); await c.end();
  };
  const waiting = async () => { for (let i = 0; i < 200; i++) { const [x] = await sql('postgres', "select min(pid)::int pid from pg_stat_activity where usename='crypto_api' and wait_event_type='Lock'"); if (x.pid) return x.pid as number; await sleep(25); } throw Error('not waiting'); };
  // 1. The database ends the connection.
  await held(async () => {
    const call = n8n(api, 'skip/finish', body); await sql('postgres', 'select pg_terminate_backend($1)', [await waiting()]);
    const a = await call; assert.equal(a.status, 503); assert.equal(JSON.parse(a.text).message, 'terminating connection due to administrator command');
  });
  await same('a cut connection', s);
  // 2. The API is killed. The statement may still finish in the database; the repeat gives one result either way.
  await held(async () => { const call = n8n(api, 'skip/finish', body).catch(() => null); await waiting(); await api.stop('SIGKILL'); assert.equal(await call, null); });
  api = await start();
  let a: Answer; do { a = await n8n(api, 'skip/finish', body); } while (JSON.parse(a.text).status === 'LOCKED' && await sleep(100) === undefined);
  assert.equal(a.status, 200); assert.equal(JSON.parse(a.text).status, 'OK'); assert.equal((await n8n(api, 'skip/finish', body)).text, a.text);
  assert.equal(+(await sql(L, "select count(*) n from crypto_skip.paper_monitor_runs where scheduled_for='2026-12-19T15:10Z'"))[0].n, 1);
});

// F45-01. In CI one of 208 finishes of an unknown job answered 200. The same thing here on purpose, with the lock held and without it.
test('one lock for begin and finish: LOCKED only while another call works, nothing is written, and afterwards the call gets its own answer', async () => {
  const pgm = (await import('pg')).default, client = async () => { const c = new pgm.Client({ host: '127.0.0.1', port: +process.env.TEST_DB_PORT!, user: 'postgres', password: 'x', database: L }); await c.connect(); return c; };
  const LOCKED = '{"status": "LOCKED"}', unknown = '{"job":"00000000-0000-4000-8000-0000000000ff","pages":[]}', slot = (h: string) => JSON.stringify({ scheduled_for: `2026-12-19T${h}:10:00Z` });
  const finish = (body: string) => n8n(api, 'skip/finish', body), begin = (h: string) => n8n(api, 'skip/begin', slot(h));
  const refused = (a: Answer) => { assert.equal(a.status, 400, a.text); assert.equal(JSON.parse(a.text).message, 'UNKNOWN_JOB'); }, locked = (a: Answer) => { assert.equal(a.status, 200); assert.equal(a.text, LOCKED); };
  let s = await state(); for (let i = 0; i < 20; i++) refused(await finish(unknown)); await same('unknown job, no other call', s);
  // 1. The lock itself.
  await at('2026-12-19T16:10:05Z'); const c = await client(); await c.query('begin'); await c.query('select pg_advisory_xact_lock(810,1)');
  locked(await finish(unknown)); locked(await begin('16')); await same('while the lock is held', s); await c.query('rollback'); refused(await finish(unknown)); await same('after it', s);
  // 2. A begin that has not ended: made in another session and not committed.
  await c.query('begin'); const [{ g: held }] = (await c.query("select api.skip_begin('2026-12-19T16:10:00Z') g")).rows; assert.equal(held.status, 'PLANNED');
  locked(await finish(unknown)); locked(await begin('16')); await same('while a begin works', s); await c.query('rollback'); refused(await finish(unknown)); await same('the begin was given up', s);
  // 3. A valid finish that works, and a begin at the same time. The row of the job is held, so the finish waits inside its transaction with the lock.
  const g = JSON.parse((await begin('16')).text); assert.equal(g.status, 'PLANNED'); s = await state();
  const [{ pages }] = await sql(L, "select t.pages($1::jsonb,'good')::text pages", [JSON.stringify(g.targets)]), body = `{"job":"${g.job}","pages":${pages}}`;
  await c.query('begin'); await c.query('select 1 from crypto_skip.paper_monitor_runs where id=$1 for update', [g.job]); const working = finish(body);
  for (let i = 0; ; i++) { const [x] = await sql('postgres', "select count(*)::int n from pg_stat_activity where usename='crypto_api' and wait_event_type='Lock'"); if (x.n) break; assert.ok(i < 200, 'the finish does not wait'); await sleep(25); }
  locked(await begin('16')); await same('while a finish works', s); await c.query('rollback'); await c.end();
  const done = await working; assert.match(JSON.parse(done.text).status, /^(OK|EMPTY)$/, done.text); s = await state(); assert.equal((await finish(body)).text, done.text); assert.equal(JSON.parse((await begin('16')).text).status, 'DUPLICATE_SLOT'); refused(await finish(unknown)); await same('after the end', s);
});

test('contract: Scanner (start, select, batch, done, stage, receipts, confirm)', async () => {
  await monitor('2026-12-19T18:05:00Z');
  const missed = Date.parse('2026-12-19T18:00:00Z'); await at(new Date(missed + 48 * 60_000));
  let n = await rowsOf('crypto_b4.scan_cycles');
  assert.equal((await control((await bodies(missed)).start)).j.status, 'MISSED'); assert.equal(await rowsOf('crypto_b4.scan_cycles'), n, 'no cycle');
  await monitor('2026-12-19T19:05:00Z');
  const T = Date.parse('2026-12-19T20:00:00Z'), key = `b4:USDM:2h:${T}`, b = await bodies(T);
  await at(new Date(T + 119_000)); assert.equal((await control(b.start)).j.status, 'OUTSIDE_SLOT'); await at(new Date(T + 140_000));
  await lost('control', JSON.stringify({ p: b.start })); let s = await state();
  const again = (await control(b.start)).j; assert.notEqual(again.skip, true, JSON.stringify(again)); await same('one cycle', s, [LEASE]);
  assert.equal((await control({ ...b.start, b7_owner: 'other' })).j.status, 'SKIPPED_LOCKED'); await same('another owner', s, [LEASE, 'crypto_b7.calls']);

  await lost('control', JSON.stringify({ p: b.select })); s = await state();
  const chosen = await control(b.select); assert.equal((await control(b.select)).text, chosen.text); await same('the same selection', s, [LEASE]);
  assert.equal((await control({ ...b.select, selection: b.select.selection.map((x: object) => ({ ...x, quote_volume: 1 })) })).j.status, 'CONFLICT'); await same('another selection is only noted', s, NOTED);
  const universe = await control({ ...b.select, selection: [{ ...b.select.selection[0], symbol: 'XRPUSDT' }] }); assert.equal(universe.status, 400); assert.equal(universe.j.message, 'TECH_UNIVERSE'); await same('another symbol', s, NOTED);

  const batch = b['batch 0']; await lost('control', JSON.stringify({ p: batch })); s = await state();
  const b0 = (await control(batch)).j; assert.deepEqual((await control({ ...batch, requests: 99, retries: 3 })).j.candidates, b0.candidates, 'the count of requests is not input'); await same('the same batch', s, [LEASE]);
  const other = structuredClone(batch); other.items[0].input.row.sma_20 = 101;
  assert.equal((await control(other)).j.status, 'CONFLICT'); await same('another input is only noted', s, NOTED);

  const { done, body } = await upToDone(T); s = await state();
  assert.deepEqual((await control({ ...b.start, op: 'done' })).j, done); assert.equal(done.rows.length, 3); await same('done only reads', s, [LEASE]);
  assert.equal((await n8n(api, 'receipts', `b4:USDM:2h:${T + 7200_000}`)).text, '{"signals": []}', 'an unknown cycle');

  n = await rowsOf('crypto_b4.telegram_signals'); const count = body.signals.length; assert.ok(count > 0);
  await lost('control', JSON.stringify({ p: body })); s = await state();
  assert.equal((await control(body)).j.status, 'STAGED'); assert.equal(await rowsOf('crypto_b4.telegram_signals'), n + count, 'no second signal'); await same('the same stage', s, [LEASE]);
  const receipts = await n8n(api, 'receipts', key); assert.equal(JSON.parse(receipts.text).signals.length, count); assert.equal((await n8n(api, 'receipts', key)).text, receipts.text); await same('receipts only read', s, [LEASE]);

  const confirm = { ...body, op: 'confirm', verified: true };
  await lost('control', JSON.stringify({ p: confirm })); s = await state();
  const c = await control(confirm); assert.equal(c.status, 200); assert.notEqual(c.j.status, 'FAILED', c.text); assert.equal((await control(confirm)).text, c.text); await same('one confirmation', s);
  const changed = (await control({ ...confirm, decisions: [] })).j; assert.equal(changed.status, 'FAILED'); assert.equal(changed.reason, 'CONFLICT'); await same('a changed confirmation after the end', s);
  const end = (await control(b.start)).j; assert.equal(end.closed, true, 'the closed report, no new cycle'); assert.equal(end.report.scan_cycle_id, key); assert.equal(end.report.finished_at, c.j.finished_at); await same('a start after the end', s, [LEASE]);
});

test('contract: stage with another input fails the whole cycle, without a second signal', async () => {
  await monitor('2026-12-19T20:05:00Z'); await monitor('2026-12-19T21:05:00Z');
  const T = Date.parse('2026-12-19T22:00:00Z'), key = `b4:USDM:2h:${T}`; await at(new Date(T + 140_000));
  assert.notEqual((await control((await bodies(T)).start)).j.skip, true);
  const { body } = await upToDone(T); assert.equal((await control(body)).j.status, 'STAGED');
  const issued = await rowsOf('crypto_b4.issued'), positions = await rowsOf('crypto_b5.paper_positions');
  const other = structuredClone(body); other.signals[0].total_score += 1;
  const a = await control(other); assert.match(a.text, /CONFLICT/);
  assert.equal((await sql(L, 'select status from crypto_b4.scan_cycles where scan_cycle_id=$1', [key]))[0].status, 'FAILED');
  assert.equal(await rowsOf('crypto_b4.issued'), issued); assert.equal(await rowsOf('crypto_b5.paper_positions'), positions);
});

// The cells of the table that no other test reaches.
test('contract: a wrong key, a busy portfolio, an old job, and another input for a symbol that is still waiting', async () => {
  let s = await state(); const id = await n8n(api, 'receipts', 'b4:USDM:2h:x'); assert.equal(id.status, 400); assert.equal(JSON.parse(id.text).message, 'BAD_ID'); await same('a wrong key', s);
  const slot = Date.parse('2026-12-19T22:05:00Z'); await at(new Date(slot + 8000)); const g = (await control(monitorTargets(slot))).j; assert.ok(g.job && !g.skip, JSON.stringify(g));
  for (const [i, t] of g.targets.entries()) assert.equal((await n8n(api, 'control', await page(g.job, i, t))).status, 200);
  const evaluate = { op: 'paper_evaluate_positions', job: g.job }, pgm = (await import('pg')).default, c = new pgm.Client({ host: '127.0.0.1', port: +process.env.TEST_DB_PORT!, user: 'postgres', password: 'x', database: L }); await c.connect();
  const [{ run_id }] = await sql(L, 'select run_id from crypto_b5.paper_monitor_runs where id=$1', [g.job]); s = await state();
  await c.query('begin'); await c.query("select pg_advisory_xact_lock(hashtextextended('b5:'||$1,0))", [run_id]); const busy = await control(evaluate); assert.equal(busy.status, 200); assert.equal(busy.j.status, 'SKIPPED_LOCKED', busy.text); await same('a busy portfolio', s, ['crypto_b5.paper_monitor_runs']); await c.query('rollback'); await c.end();
  const after = (await control(evaluate)).text; assert.equal((await control(evaluate)).text, after, 'the recorded result');
  const next = slot + 3600_000; await at(new Date(next + 8000)); const old = (await control(monitorTargets(next))).j; assert.ok(old.job && !old.skip, JSON.stringify(old)); await at(new Date(next + 4 * 3600_000)); s = await state();
  const stale = await control({ ...evaluate, job: old.job }); assert.equal(stale.j.status, 'STALE_JOB'); await same('an old job is only closed', s, ['crypto_b5.paper_monitor_runs']); s = await state(); assert.equal((await control({ ...evaluate, job: old.job })).text, stale.text); await same('and closed once', s);
  await monitor('2026-12-20T07:05:00Z'); const T = Date.parse('2026-12-20T08:00:00Z'), b = await bodies(T); await at(new Date(T + 140_000)); await control(b.start); assert.equal((await control(b.select)).status, 200);
  const bad = structuredClone(b['batch 0']), item = bad.items[0], frame = Object.keys(item.input.short)[0]!, bar = structuredClone(item.input.short[frame][0]); bar[4] = `${+bar[4] + 1}`; item.input.short[frame].push(bar);
  const x = (await control(bad)).j; assert.equal(x.candidates[item.symbol].status, 'INVALID_DATA', JSON.stringify(x)); assert.equal(x.candidates[item.symbol].reason, 'CONFLICT_CANDLE'); s = await state();
  assert.equal((await control(b['batch 0'])).j.candidates[item.symbol].reason, 'CONFLICT_CANDLE', 'the good input does not bring it back'); await same('only noted', s, NOTED); assert.equal(+(await sql(L, 'select count(*) n from crypto_b4.scan_results where scan_cycle_id=$1 and symbol=$2', [`b4:USDM:2h:${T}`, item.symbol]))[0].n, 0);
});

// T8 for every operation that writes. A deferred trigger holds the transaction at its very end, when all the work is done; then the connection is cut.
test('interrupted at the commit, every operation: an error for the caller, no row, and the same call once more does the work', async () => {
  const tables = "select format('%I.%I',schemaname,tablename) t from pg_tables where schemaname in ('crypto_b2','crypto_b4','crypto_b5','crypto_b7','crypto_skip')", names = (await sql(L, tables)).map((r) => r.t as string);
  await sql(L, "create function t.hold() returns trigger language plpgsql as 'begin perform pg_advisory_xact_lock_shared(777,1);return null;end'");
  for (const t of names) await sql(L, `create constraint trigger hold after insert or update or delete on ${t} deferrable initially deferred for each row execute function t.hold()`);
  const pgm = (await import('pg')).default, c = new pgm.Client({ host: '127.0.0.1', port: +process.env.TEST_DB_PORT!, user: 'postgres', password: 'x', database: L }); await c.connect(); const cut: string[] = [];
  const broken = async (name: string, route: string, body: string) => {
    const s = await state(); await c.query('select pg_advisory_lock(777,1)'); let early = ''; const call = n8n(api, route, body); void call.then((a) => { early = `${a.status} ${a.text.slice(0, 300)}`; }); let pid = 0;
    for (let i = 0; !pid; i++) { const [x] = await sql('postgres', "select a.pid from pg_stat_activity a join pg_locks k on k.pid=a.pid where a.usename='crypto_api' and k.locktype='advisory' and k.classid=777 and not k.granted"); if (x) pid = x.pid; else { assert.ok(i < 200 && !early, `NOT PROVEN: ${name} does not reach its commit ${early}`); await sleep(20); } }
    await sql('postgres', 'select pg_terminate_backend($1)', [pid]); const a = await call; assert.ok(a.status >= 500, `${name}: ${a.status} ${a.text}`); await same(`${name}: nothing was written`, s); await c.query('select pg_advisory_unlock(777,1)');
    const b = await n8n(api, route, body); assert.equal(b.status, 200, `${name}: ${b.text}`); assert.notDeepEqual(await state(), s, `${name}: the second call works`); cut.push(name); return JSON.parse(b.text); };
  const op = (name: string, body: object) => broken(name, 'control', JSON.stringify({ p: body }));
  try {
    await monitor('2026-12-20T09:05:00Z');
    const T = Date.parse('2026-12-20T10:00:00Z'), b = await bodies(T); await sql(L, 'update crypto_b5.paper_config set paused=null'); await at(new Date(T + 140_000));
    assert.notEqual((await op('start', b.start)).skip, true); assert.equal((await op('select', b.select)).selection.length, 3); for (const k of ['batch 0', 'batch 1']) assert.ok(!Object.values((await op(k, b[k])).candidates).some((x: any) => x.status === 'INVALID_DATA'));
    const done = (await control({ ...b.start, op: 'done' })).j, hashes = Object.fromEntries(done.rows.map((r: any) => [r.symbol, r.input_hash])), body = { ...b.stage, signals: b.stage.signals.map((x: any) => ({ ...x, cycle_timestamp: new Date(T).toISOString(), score_snapshot: { ...x.score_snapshot, source_hash: hashes[x.symbol] } })) };
    const n = await rowsOf('crypto_b4.telegram_signals'); assert.equal((await op('stage', body)).status, 'STAGED'); assert.equal(await rowsOf('crypto_b4.telegram_signals'), n + body.signals.length, 'no second signal');
    const r = await op('confirm', { ...body, op: 'confirm', verified: true }); assert.notEqual(r.status, 'FAILED', JSON.stringify(r));
    const slot = Date.parse('2026-12-20T11:05:00Z'); await at(new Date(slot + 8000)); const g = await op('targets', monitorTargets(slot)); assert.ok(g.job && !g.skip && g.targets.length > 1, JSON.stringify(g));
    await broken('ingest', 'control', await page(g.job, 0, g.targets[0])); for (const [i, t] of g.targets.entries()) if (i) assert.equal((await n8n(api, 'control', await page(g.job, i, t))).status, 200);
    const e = await op('evaluate', { op: 'paper_evaluate_positions', job: g.job }); assert.ok(['OK', 'EMPTY'].includes(e.status), JSON.stringify(e));
    await at('2026-12-20T11:10:05Z'); const k = await broken('begin', 'skip/begin', '{"scheduled_for":"2026-12-20T11:10:00Z"}'); assert.equal(k.status, 'PLANNED');
    const [{ pages }] = await sql(L, "select t.pages($1::jsonb,'good')::text pages", [JSON.stringify(k.targets)]); assert.match((await broken('finish', 'skip/finish', `{"job":"${k.job}","pages":${pages}}`)).status, /^(OK|EMPTY)$/);
    assert.deepEqual(cut, ['start', 'select', 'batch 0', 'batch 1', 'stage', 'confirm', 'targets', 'ingest', 'evaluate', 'begin', 'finish']);
  } finally { await c.end(); for (const t of names) await sql(L, `drop trigger hold on ${t}`); await sql(L, 'drop function t.hold()'); }
});

test('numbers go through as text', async () => {
  // A copy of the wrapper that returns its input, in the throwaway database only.
  const [{ d }] = await sql(L, "select pg_get_functiondef('api.control(jsonb)'::regprocedure) d");
  await sql(L, "create or replace function api.control(body jsonb) returns jsonb language sql security definer set search_path='' as 'select body'");
  const body = '{"p": [1.10, 0.000000000000000001, 123456789012345678901234567890, 9007199254740993, -0.0, 1e3, "1.10", "ё 😀"]}';
  const a = await n8n(api, 'control', body); assert.equal(a.text, '{"p": [1.10, 0.000000000000000001, 123456789012345678901234567890, 9007199254740993, 0.0, 1000, "1.10", "ё 😀"]}');
  assert.equal(a.text, (await sql(L, 'select $1::jsonb::text t', [body]))[0].t); assert.match(a.headers['content-type']!, /^application\/json/);
  for (const [bad, status] of [['{"p":', 400], ['', 400], ['{"p":"\\u0000"}', 400]] as const) assert.equal((await n8n(api, 'control', bad)).status, status, bad);
  assert.equal((await n8n(api, 'control', Buffer.from([0x22, 0xff, 0x22]))).status, 400, 'not UTF-8');
  await sql(L, d);
  assert.equal((await send(api.inside, 'POST', '/internal/v1/control', 'x', { ...bearer, 'content-type': 'text/plain' })).status, 415);
});
