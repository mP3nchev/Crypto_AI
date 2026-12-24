// Two roles, at most five connections each: one to the register and four to the periods, however many periods are asked for. Text goes in and text comes out: no number is ever parsed here.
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

// At most `limit` connections, whatever their database. A connection counts from its opening until PostgreSQL has closed it, so a place
// is never given to a second one while the first still exists. (A pool for each database cannot promise that.)
type Waiting = { database: string; take: (client?: pg.Client) => void };
class Connections {
  private open = 0;
  private idle: { database: string; client: pg.Client; timer: NodeJS.Timeout }[] = [];
  private waiting: Waiting[] = []; // first come, first served
  private lost = new WeakSet<pg.Client>();
  private closing = false;
  private c: pg.ClientConfig;
  private limit: number;
  constructor(c: pg.ClientConfig, limit: number) { this.c = c; this.limit = limit; }

  async take(database: string): Promise<pg.Client> {
    const same = this.idle.findLastIndex((x) => x.database === database);
    if (same >= 0) return this.wake(same);
    if (this.open < this.limit) this.open++;
    else if (this.idle.length) await this.end(this.wake(0)); // the longest unused one leaves its place
    else {
      const client = await new Promise<pg.Client | undefined>((take, fail) => {
        const w: Waiting = { database, take: (x) => { clearTimeout(timer); take(x); } };
        const timer = setTimeout(() => { this.waiting.splice(this.waiting.indexOf(w), 1); fail(Error('NO_FREE_CONNECTION')); }, 5000);
        this.waiting.push(w);
      });
      if (client) return client;
    }
    const client = new pg.Client({ ...this.c, database });
    client.on('error', () => { // broken while unused, or while a statement runs
      this.lost.add(client);
      const i = this.idle.findIndex((x) => x.client === client);
      if (i >= 0) { this.wake(i); void this.end(client).then(() => this.leave()); }
    });
    try { await client.connect(); return client; } catch (e) { await this.end(client); this.leave(); throw e; }
  }
  give(database: string, client: pg.Client, broken: boolean) {
    if (!broken && !this.lost.has(client) && !this.closing) {
      if (this.waiting[0]?.database === database) return this.waiting.shift()!.take(client);
      if (!this.waiting.length) {
        const timer = setTimeout(() => { this.wake(this.idle.findIndex((x) => x.client === client)); void this.end(client).then(() => this.leave()); }, 60_000).unref();
        this.idle.push({ database, client, timer }); return;
      }
    }
    void this.end(client).then(() => this.leave());
  }
  private wake(i: number): pg.Client { const [x] = this.idle.splice(i, 1); clearTimeout(x.timer); return x.client; }
  private leave() { const next = this.waiting.shift(); if (next) next.take(); else this.open--; }
  // Resolves when the server has closed its side; after two seconds without an answer the socket is dropped.
  private async end(client: pg.Client) {
    const timer = setTimeout(() => (client as unknown as { connection: { stream: { destroy(): void } } }).connection.stream.destroy(), 2000);
    try { await client.end(); } catch { /* it was never open */ } finally { clearTimeout(timer); }
  }
  async close() { this.closing = true; await Promise.all(this.idle.splice(0).map(({ client, timer }) => { clearTimeout(timer); return this.end(client); })); }
}

export class Database {
  private app: Connections;
  private periods: Connections;
  private appDatabase: string;

  constructor(c: { host: string; port: number; user: string; password: string; appDatabase: string }) {
    const at = { host: c.host, port: c.port, user: c.user, password: c.password, connectionTimeoutMillis: 5000, keepAlive: true, application_name: 'crypto-ai-api' };
    this.appDatabase = c.appDatabase; this.app = new Connections(at, 1); this.periods = new Connections(at, 4);
  }

  register(sql: string, params: unknown[] = []): Promise<string | null> { return this.run(this.app, this.appDatabase, sql, params); }
  period(database: string, sql: string, params: unknown[] = []): Promise<string | null> { return this.run(this.periods, database, sql, params); }

  // The first column of the first row. Every query casts it to text.
  private async run(from: Connections, database: string, sql: string, params: unknown[]): Promise<string | null> {
    let client: pg.Client | undefined, broken = false;
    try {
      client = await from.take(database);
      const r = await client.query({ text: sql, values: params, rowMode: 'array', query_timeout: 57_000 } as pg.QueryArrayConfig);
      return (r.rows[0]?.[0] as string | null | undefined) ?? null;
    } catch (e) {
      const reply = replyFor(e);
      broken = reply.status === 503; // closed, not used again
      // PostgreSQL sends the error first and gives up the locks of the transaction after it. Only the next answer proves that it is over.
      if (client && !broken) await client.query('').catch(() => { broken = true; });
      throw new DbError(reply);
    } finally { if (client) from.give(database, client, broken); }
  }

  async close() { await Promise.all([this.app.close(), this.periods.close()]); }
}
