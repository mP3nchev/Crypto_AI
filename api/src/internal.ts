// Port 8081, for n8n. The body goes to PostgreSQL as the bytes that arrived and the answer comes back as the text that PostgreSQL wrote,
// because the engine compares receipts by the text of the numbers.
import { readFileSync } from 'node:fs';
import { timingSafeEqual } from 'node:crypto';
import type { Readable } from 'node:stream';
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import type { Config } from './config.ts';
import type { Database } from './db.ts';
import { sha256 } from './password.ts';
import { problem, server } from './server.ts';

type Live = { name: string; database: string; status: string; scanner_approved: boolean };
export const LIMIT = { control: 2 * 2 ** 20, finish: 8 * 2 ** 20 };

export function internalApp(c: Config, db: Database, log: (line: object) => void): FastifyInstance {
  const app = server('internal', { bodyLimit: LIMIT.control, sqlDetails: true, log });
  const expected = sha256('Bearer ' + c.token);
  app.addHook('onRequest', async (req) => { // before the body is read
    if (req.routeOptions.url !== '/healthz' && !timingSafeEqual(sha256(req.headers.authorization ?? ''), expected)) throw problem(401, 'UNAUTHORIZED');
  });
  app.removeAllContentTypeParsers();
  // Straight into one buffer of the announced length, so that a large body is not held twice. n8n always announces it.
  app.addContentTypeParser('application/json', async (req: FastifyRequest, stream: Readable) => {
    const length = Number(req.headers['content-length']);
    if (!Number.isSafeInteger(length)) throw problem(411, 'LENGTH_REQUIRED');
    if (length > req.routeOptions.bodyLimit) throw problem(413, 'BODY_TOO_LARGE');
    const out = Buffer.allocUnsafeSlow(length);
    let at = 0;
    for await (const chunk of stream as AsyncIterable<Buffer>) at += chunk.copy(out, at);
    if (at !== length) throw problem(400, 'BODY_INCOMPLETE');
    return out;
  });

  // On its way to PostgreSQL a body is copied three times outside the heap, and V8 does not hurry to collect what is outside the heap.
  // So after every 4 MB of bodies the finished copies are given back at once. Real traffic reaches that a few times a day.
  let used = 0;
  app.addHook('onResponse', async (req) => {
    if (Buffer.isBuffer(req.body)) { used += req.body.length; req.body = undefined; }
    if (used >= LIMIT.finish / 2) { used = 0; globalThis.gc?.(); }
  });

  // Asked for every request: n8n never names a period, and a change of period needs no restart.
  const live = async (): Promise<Live> => {
    const row = await db.register('select crypto_app.live()::text');
    if (!row) throw problem(409, 'NO_LIVE_PERIOD');
    return JSON.parse(row) as Live;
  };
  const call = async (sql: string, params: unknown[]) => (await db.period((await live()).database, sql, params)) ?? 'null';
  const body = (req: { body: unknown }) => { if (!Buffer.isBuffer(req.body) || !req.body.length) throw problem(400, 'BODY_MISSING'); return req.body; };
  const json = 'application/json; charset=utf-8';

  // A Buffer is sent in binary form, which for the type text is exactly its bytes.
  app.post('/internal/v1/control', async (req, reply) => reply.type(json).send(await call('select api.control($1::text::jsonb)::text', [body(req)])));
  app.post('/internal/v1/skip/begin', async (req, reply) => reply.type(json).send(await call("select api.skip_begin(($1::text::jsonb->>'scheduled_for')::timestamptz)::text", [body(req)])));
  // One at a time, and the next body is not even read before the end of the one before it: the engine has one lock for them,
  // and a large body is copied several times on its way to PostgreSQL. A turn ends when the caller is gone AND the statement has ended:
  // a statement goes on without its caller. Whoever leaves while waiting gives up only their own turn.
  type Turn = { gone: boolean; working: boolean; end: () => void };
  const turns = new WeakMap<FastifyRequest, Turn>();
  let last: Promise<unknown> = Promise.resolve();
  const oneByOne = async (req: FastifyRequest, reply: FastifyReply) => {
    if (req.raw.socket.destroyed) throw problem(400, 'CALLER_GONE'); // "close" has already been and would never end this turn
    const turn: Turn = { gone: false, working: false, end: () => undefined }, over = new Promise<void>((end) => { turn.end = end; }), before = last;
    turns.set(req, turn);
    last = before.then(() => over);
    reply.raw.once('close', () => { turn.gone = true; if (!turn.working) turn.end(); });
    await before;
    if (turn.gone) throw problem(400, 'CALLER_GONE');
  };
  app.post('/internal/v1/skip/finish', { bodyLimit: LIMIT.finish, onRequest: oneByOne }, async (req, reply) => {
    const turn = turns.get(req)!;
    if (turn.gone) throw problem(400, 'CALLER_GONE');
    turn.working = true;
    try { return reply.type(json).send(await call('select api.skip_finish($1::text::jsonb)::text', [body(req)])); }
    finally { turn.working = false; if (turn.gone) turn.end(); }
  });
  app.get<{ Querystring: { cycle_key?: string | string[] } }>('/internal/v1/receipts', async (req, reply) => {
    const key = req.query.cycle_key;
    if (typeof key !== 'string' || !key) throw problem(400, 'CYCLE_KEY_MISSING');
    return reply.type(json).send(await call('select api.receipts($1::text)::text', [key]));
  });
  // Names, dates and flags only, so parsing it changes nothing.
  app.get('/internal/v1/period', async () => {
    const p = await live();
    const dates = JSON.parse((await db.period(p.database, 'select api.period()::text')) ?? '{}') as Record<string, unknown>;
    if (dates.name !== p.name) throw problem(500, 'PERIOD_MISMATCH');
    return { ...dates, status: p.status, scan_allowed: dates.scan_allowed === true && p.scanner_approved };
  });
  // The state of the backup is information only: it never makes the API unhealthy.
  app.get('/healthz', async (_req, reply) => {
    let database = true;
    try { await db.register('select crypto_app.live()::text'); } catch { database = false; }
    return reply.code(database ? 200 : 503).send({ database, backup: backupState(c.backupStatus) });
  });
  return app;
}

// "<unix time> <STATE ...>", written by the backup service every few seconds.
export function backupState(file: string, now = Date.now()): string {
  try {
    const [, at, state] = /^(\d+) ([A-Z_]+)/.exec(readFileSync(file, 'utf8'))!;
    return now / 1000 - +at > 3600 ? 'UNKNOWN' : state;
  } catch { return 'UNKNOWN'; }
}
