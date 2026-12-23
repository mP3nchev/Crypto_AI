// F3-01: one skip/finish at a time, also when callers leave. F3-02: five connections for each role in all, counted by PostgreSQL itself.
import assert from 'node:assert/strict';
import http from 'node:http';
import { after, before, test } from 'node:test';
import pg from 'pg';
import { bearer, closeSql, n8n, ORIGIN, PASSWORD, send, sleep, sql, start, type Answer, type Server } from './common.ts';

const L = 'crypto_live1';
let api: Server;
before(async () => {
  // The wrapper writes down who began and who ended, and waits as long as the job asks. The real one stays behind it.
  await sql(L, `create extension dblink schema public; create table t.turn(n bigint generated always as identity,job text,step text);
    grant usage on schema t to public;
    alter function api.skip_finish(jsonb) rename to skip_finish_real;`);
  await sql(L, `create function api.skip_finish(body jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
    begin
      if not pg_try_advisory_xact_lock(4711) then raise exception 'OVERLAP';end if;
      perform public.dblink_exec('host=127.0.0.1 password=x dbname='||current_database()||' user=postgres','insert into t.turn(job,step) values('||quote_literal(body->>'job')||',''begin'')');
      if body ? 'wait' then perform pg_advisory_xact_lock((body->>'wait')::int);end if;
      if body ? 'fail' then raise exception 'REFUSED';end if;
      perform public.dblink_exec('host=127.0.0.1 password=x dbname='||current_database()||' user=postgres','insert into t.turn(job,step) values('||quote_literal(body->>'job')||',''end'')');
      if body ? 'real' then return api.skip_finish_real(body-'real');end if;
      return jsonb_build_object('status','OK','job',body->>'job');
    end$$`);
  await sql(L, 'grant execute on function api.skip_finish(jsonb) to crypto_api');
  api = await start();
});
after(async () => { await api.stop(); await closeSql(); });
const turns = async () => (await sql(L, 'select job,step from t.turn order by n')).map((r) => `${r.job} ${r.step}`);
const until = async (what: string, f: () => Promise<boolean>) => { for (let i = 0; !await f(); i++) { assert.ok(i < 200, what); await sleep(25); } };
const finish = (body: object) => n8n(api, 'skip/finish', JSON.stringify(body));
// A caller that can leave. `part` sends the headers and only the beginning of the body.
const caller = (body: object, part = false) => {
  const text = JSON.stringify(body);
  const req = http.request({ host: '127.0.0.1', port: api.inside, method: 'POST', path: '/internal/v1/skip/finish', agent: false, headers: { ...bearer, 'content-type': 'application/json', 'content-length': `${Buffer.byteLength(text)}` } });
  req.on('error', () => undefined); req.on('response', (r) => r.resume());
  if (part) req.write(text.slice(0, 5)); else req.end(text);
  return req;
};
// Holds the statement of a job in the database until it is told to go on.
const hold = async (key: number) => { const c = new pg.Client({ host: '127.0.0.1', port: +process.env.TEST_DB_PORT!, user: 'postgres', password: 'x', database: L }); await c.connect(); await c.query('select pg_advisory_lock($1)', [key]); return () => c.end(); };

test('F3-01: B leaves the queue: C still waits for A', async () => {
  const free = await hold(1), a = finish({ job: 'A1', wait: 1 });
  await until('A works', async () => (await turns()).includes('A1 begin'));
  const b = caller({ job: 'B1' }); await sleep(100); const c = finish({ job: 'C1' }); await sleep(100);
  b.destroy(); await sleep(400);
  assert.deepEqual(await turns(), ['A1 begin'], 'nobody passes A');
  await free(); assert.equal((await a).status, 200); assert.equal((await c).status, 200);
  assert.deepEqual(await turns(), ['A1 begin', 'A1 end', 'C1 begin', 'C1 end'], 'B gave up only its own turn and was never sent to the database');
});
test('F3-01: A leaves while its statement runs: the next one waits for the end of the statement', async () => {
  await sql(L, 'truncate t.turn');
  const free = await hold(2), a = caller({ job: 'A2', wait: 2 });
  await until('A works', async () => (await turns()).includes('A2 begin'));
  const b = finish({ job: 'B2' }), c = finish({ job: 'C2' }); await sleep(100); a.destroy(); await sleep(400);
  assert.deepEqual(await turns(), ['A2 begin']);
  await free(); assert.deepEqual([(await b).status, (await c).status], [200, 200]);
  assert.deepEqual(await turns(), ['A2 begin', 'A2 end', 'B2 begin', 'B2 end', 'C2 begin', 'C2 end']);
});
test('F3-01: a broken body, a refused statement, a wrong length and a caller that leaves in the middle of a body do not block the queue', async () => {
  await sql(L, 'truncate t.turn');
  const free = await hold(3), first = finish({ job: 'A3', wait: 3 });
  await until('A works', async () => (await turns()).includes('A3 begin'));
  const half = caller({ job: 'H3', pages: [] }, true); await sleep(50);
  const rest = [n8n(api, 'skip/finish', '{"job":'), finish({ job: 'F3', fail: 1 }), send(api.inside, 'POST', '/internal/v1/skip/finish', 'x', { ...bearer, 'content-type': 'text/plain' }), finish({ job: 'Z3' })];
  await sleep(100); await free(); assert.equal((await first).status, 200); await sleep(100); half.destroy();
  assert.deepEqual((await Promise.all(rest)).map((x: Answer) => x.status), [400, 400, 415, 200]);
  assert.deepEqual(await turns(), ['A3 begin', 'A3 end', 'F3 begin', 'Z3 begin', 'Z3 end'], 'F3 was refused by the database, the others never reached it');
});
test('F3-01: thirty callers, every third leaves at a random moment: never two at once, and the last one is answered', async () => {
  await sql(L, 'truncate t.turn');
  const all = Array.from({ length: 30 }, (_, i) => { if (i % 3) return finish({ job: `R${i}` }); const x = caller({ job: `R${i}` }); setTimeout(() => x.destroy(), i * 7); return null; });
  for (const a of await Promise.all(all)) if (a) assert.equal(a.status, 200, a.text); // OVERLAP would be a 400
  const t = await turns(); for (let i = 0; i < t.length; i += 2) assert.equal(t[i].replace('begin', 'end'), t[i + 1]);
  assert.equal((await finish({ job: 'last' })).status, 200);
});
test('F3-01: a real job whose caller left is finished once; the repeated call gives the recorded result', async () => {
  await sql(L, 'truncate t.turn'); await sql(L, "update tclock.t set ts='2026-12-18T10:10:05Z'");
  const job = JSON.parse((await n8n(api, 'skip/begin', '{"scheduled_for":"2026-12-18T10:10:00Z"}')).text); assert.equal(job.status, 'PLANNED');
  const free = await hold(4), body = { job: job.job, pages: [], real: 1 }, a = caller({ ...body, wait: 4 });
  await until('A works', async () => (await turns()).length === 1); a.destroy(); await free();
  const again = await finish(body), state = await sql(L, 'select t.state() s'), third = await finish(body);
  assert.equal(again.status, 200); assert.equal(third.text, again.text); assert.deepEqual(await sql(L, 'select t.state() s'), state);
  assert.equal((await sql(L, 'select count(*)::int n from crypto_skip.paper_monitor_runs where status is not null and finished_at is not null'))[0].n, 1);
});

test('F3-02: four periods at once with slow reports: at most five connections for a role at every moment, right answers, nobody stuck', async () => {
  const names = ['live1', 'old1', 'old2', 'old3'];
  for (const n of names) await sql(`crypto_${n}`, `begin read write; create or replace function api.skip_report() returns jsonb language plpgsql security definer set search_path='' as $$begin perform pg_sleep(0.15);return jsonb_build_object('database',current_database());end$$; commit`);
  const cookie = (await send(api.outside, 'POST', '/api/login', JSON.stringify({ username: 'owner', password: PASSWORD }), { origin: ORIGIN })).headers['set-cookie']![0].split(';')[0];
  let over = false, highest: Record<string, number> = {}, looks = 0;
  const watch = (async () => { while (!over) { looks++; for (const r of await sql('postgres', "select usename u,count(*)::int n from pg_stat_activity where usename in ('crypto_api','crypto_report') group by 1")) highest[r.u] = Math.max(highest[r.u] ?? 0, r.n); } })();
  const ask = async (i: number) => { const n = names[i % 4], a = await send(api.outside, 'GET', `/api/skipped?period=${n}`, undefined, { cookie }); if (a.status === 200) assert.equal(JSON.parse(a.text).database, `crypto_${n}`, 'the right period'); return a.status; };
  const seen: number[] = [];
  for (let round = 0; round < 6; round++) seen.push(...await Promise.all(Array.from({ length: 16 }, (_, i) => ask(i + round))));
  // More than can be served in five seconds: a clear refusal, and then everything works again.
  await sql('crypto_old1', `begin read write; create or replace function api.skip_report() returns jsonb language plpgsql security definer set search_path='' as $$begin perform pg_sleep(6);return jsonb_build_object('database',current_database());end$$; commit`);
  const slow = Array.from({ length: 4 }, () => ask(1)); await sleep(300); const refused = await ask(2); assert.equal(refused, 503); assert.deepEqual(await Promise.all(slow), [200, 200, 200, 200]);
  // The server ends connections that are in use and unused ones: their places come back.
  for (let i = 0; i < 3; i++) { const x = [ask(2), ask(3)]; await sleep(60); await sql('postgres', "select pg_terminate_backend(pid) from pg_stat_activity where usename='crypto_report'"); await Promise.all(x); }
  const back = await Promise.all(Array.from({ length: 12 }, (_, i) => ask(i % 4 === 1 ? 2 : i))); over = true; await watch;
  console.log(`looked ${looks} times, highest`, highest);
  assert.ok(seen.every((s) => s === 200), `${seen}`); assert.ok(back.every((s) => s === 200), `${back}`);
  assert.ok(looks > 200); assert.equal(highest.crypto_report, 5, 'the limit was reached and never passed'); assert.ok((highest.crypto_api ?? 0) <= 5);
});
