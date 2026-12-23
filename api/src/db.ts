// Two roles, two sets of connections, at most five each. Text goes in and text comes out: no number is ever parsed here.
// Nothing is repeated here. Repeating belongs to n8n, and the SQL functions make it safe.
import pg from 'pg';

export type Reply = { status: number; code: string; message: string };
export class DbError extends Error {
  reply: Reply;
  constructor(reply: Reply) { super(reply.code); this.reply = reply; }
}
const unavailable = { status: 503, code: 'UNAVAILABLE', message: 'DATABASE_UNAVAILABLE' };

export function replyFor(e: unknown): Reply {
  const { code, message } = e as { code?: string; message: string };
  if (!(e instanceof pg.DatabaseError) || !code) return unavailable; // refused, reset, timed out, no free connection
  const status = code === '42501' ? 403 : code === 'P0001' || code.startsWith('22') ? 400
    : /^(08|53|28)|^57P|^3D/.test(code) ? 503 : 500;
  return { status, code, message };
}

export class Database {
  private app: pg.Pool;
  private periods = new Map<string, pg.Pool>();
  private open: (database: string, max: number) => pg.Pool;
  private kept: number;

  // One connection to the register and four to the periods: kept × each = 4.
  constructor(c: { host: string; port: number; user: string; password: string; appDatabase: string }, kept: 1 | 2) {
    this.kept = kept;
    this.open = (database, max) => {
      const pool = new pg.Pool({ host: c.host, port: c.port, user: c.user, password: c.password, database, max, connectionTimeoutMillis: 5000, idleTimeoutMillis: 60_000, keepAlive: true, application_name: 'crypto-ai-api' });
      pool.on('error', () => undefined); // an idle connection was closed by the server; the pool drops it and opens another when needed
      return pool;
    };
    this.app = this.open(c.appDatabase, 1);
  }

  register(sql: string, params: unknown[] = []): Promise<string | null> { return this.run(this.app, sql, params); }

  period(database: string, sql: string, params: unknown[] = []): Promise<string | null> {
    let pool = this.periods.get(database);
    if (pool) this.periods.delete(database); // the most recently used one goes last
    else {
      pool = this.open(database, 4 / this.kept);
      for (const [name, old] of this.periods) if (this.periods.size >= this.kept) { this.periods.delete(name); void old.end(); }
    }
    this.periods.set(database, pool);
    return this.run(pool, sql, params);
  }

  // The first column of the first row. Every query casts it to text.
  private async run(pool: pg.Pool, sql: string, params: unknown[]): Promise<string | null> {
    let client: pg.PoolClient | undefined;
    const lost = () => undefined;
    try {
      client = await pool.connect();
      client.on('error', lost); // the connection may break while a statement runs
      const r = await client.query({ text: sql, values: params, rowMode: 'array', query_timeout: 57_000 } as pg.QueryArrayConfig);
      client.off('error', lost).release();
      return (r.rows[0]?.[0] as string | null | undefined) ?? null;
    } catch (e) {
      const reply = replyFor(e), doubtful = reply.status === 503;
      if (!doubtful) client?.off('error', lost);
      client?.release(doubtful); // closed, not used again
      throw new DbError(reply);
    }
  }

  async close() { await Promise.allSettled([this.app, ...this.periods.values()].map((p) => p.end())); }
}
