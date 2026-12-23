// Port 8080, for the Dashboard: login, the list of periods and the two reports. Nothing here can write to a period:
// crypto_report has no right on api.control or api.skip_*.
import type { FastifyInstance, FastifyRequest } from 'fastify';
import { auth } from './auth.ts';
import type { Config } from './config.ts';
import type { Database } from './db.ts';
import { problem, server } from './server.ts';

type Period = { name: string; database: string; status: string };
const FILTERS = ['p_run', 'p_version', 'p_symbol', 'p_direction', 'p_from', 'p_to', 'p_tz', 'p_group', 'p_page', 'p_detail'] as const;
const REPORT = `select api.report(coalesce($1,'b4'),$2,$3,$4,$5::date,$6::date,coalesce($7,'Europe/Sofia'),coalesce($8,'symbol'),coalesce($9::integer,0),$10)::text`;

export function publicApp(c: Config, db: Database, log: (line: object) => void): FastifyInstance {
  const app = server('public', { bodyLimit: 4096, trustedProxy: c.trustedProxy, sqlDetails: false, log });
  app.removeContentTypeParser('text/plain'); // JSON only; anything else is 415
  app.addHook('onRequest', async (req) => {
    if (req.method !== 'GET' && req.method !== 'HEAD' && req.headers.origin !== c.origin) throw problem(403, 'WRONG_ORIGIN');
  });
  const session = auth(app, c, db);
  const periods = async () => JSON.parse((await db.register('select crypto_app.list()::text')) ?? '[]') as Period[];

  // Only the listed names, each at most once. An empty value is the same as none.
  const query = (req: FastifyRequest, allowed: readonly string[]) => {
    const out: Record<string, string | null> = {};
    for (const [name, v] of Object.entries(req.query as Record<string, unknown>)) {
      if (!allowed.includes(name) || typeof v !== 'string' || v.length > 200) throw problem(400, 'BAD_REQUEST');
      out[name] = v || null;
    }
    return out;
  };
  // Without a name: the live period, or the latest one when none is live. The database comes from the register, never from the visitor.
  const choose = async (name: string | null | undefined) => {
    const all = await periods();
    const p = name ? all.find((x) => x.name === name) : all.find((x) => ['WARMUP', 'ACTIVE', 'DRAINING'].includes(x.status)) ?? all[0];
    if (!p) throw problem(404, 'PERIOD_UNKNOWN');
    return p.database;
  };

  app.get('/api/periods', async (req) => { await session(req); query(req, []); return (await periods()).map(({ database: _, ...p }) => p); });
  app.get('/api/report', async (req, reply) => {
    await session(req);
    const q = query(req, ['period', ...FILTERS]);
    if (q.p_page && !/^\d{1,6}$/.test(q.p_page)) throw problem(400, 'BAD_REQUEST');
    return reply.type('application/json; charset=utf-8').send(await db.period(await choose(q.period), REPORT, FILTERS.map((f) => q[f] ?? null)));
  });
  app.get('/api/skipped', async (req, reply) => {
    await session(req);
    return reply.type('application/json; charset=utf-8').send(await db.period(await choose(query(req, ['period']).period), 'select api.skip_report()::text'));
  });
  return app;
}
