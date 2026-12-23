// Login of the one user: a random token in a cookie, its sha256 in crypto_app.sessions.
import { randomBytes } from 'node:crypto';
import { isIPv6 } from 'node:net';
import type { FastifyInstance, FastifyRequest } from 'fastify';
import type { Config } from './config.ts';
import type { Database } from './db.ts';
import { sha256, verify } from './password.ts';
import { problem } from './server.ts';

export const COOKIE = '__Host-crypto_session';
const FLAGS = 'Path=/; HttpOnly; Secure; SameSite=Strict';
const WINDOW = 15 * 60_000, PER_ADDRESS = 5, TOTAL = 50;

// Failed attempts, in memory: there is one process, and a visitor cannot restart it. An attempt counts from its start, so that many
// at the same moment do not pass; a success takes it back.
export class Attempts {
  private list: { key: string; at: number }[] = [];
  start(address: string, now = Date.now()) {
    this.list = this.list.filter((x) => now - x.at < WINDOW);
    const key = network(address), same = this.list.filter((x) => x.key === key);
    const over = same.length >= PER_ADDRESS ? same : this.list.length >= TOTAL ? this.list : null;
    if (over) return { wait: Math.ceil((over[0].at + WINDOW - now) / 1000) };
    const entry = { key, at: now };
    this.list.push(entry);
    return { wait: 0, undo: () => { this.list = this.list.filter((x) => x !== entry); }, success: () => { this.list = this.list.filter((x) => x.key !== key); } };
  }
}
// One customer has a whole /64 of IPv6 addresses.
export function network(address: string): string {
  if (!isIPv6(address) || address.startsWith('::ffff:')) return address.replace('::ffff:', '');
  const [head, tail] = address.split('::'), left = head ? head.split(':') : [], right = tail ? tail.split(':') : [];
  return [...left, ...Array<string>(Math.max(0, 8 - left.length - right.length)).fill('0'), ...right].slice(0, 4).map((x) => parseInt(x, 16).toString(16)).join(':');
}

const cookieToken = (req: FastifyRequest) => new RegExp(`(?:^|; *)${COOKIE}=([A-Za-z0-9_-]{43})(?:;|$)`).exec(req.headers.cookie ?? '')?.[1];

export function auth(app: FastifyInstance, c: Config, db: Database) {
  const attempts = new Attempts();
  // The time at which the session ends, or a 401. Reading it also counts as activity.
  const session = async (req: FastifyRequest): Promise<string> => {
    const token = cookieToken(req);
    const until = token && await db.register('select crypto_app.session_read($1,$2)::text', [sha256(token), c.login.fingerprint]);
    if (!until) throw problem(401, 'UNAUTHORIZED');
    return until;
  };

  app.post<{ Body: { username?: unknown; password?: unknown } | null }>('/api/login', async (req, reply) => {
    const { username, password } = req.body ?? {};
    if (typeof username !== 'string' || typeof password !== 'string' || username.length > 200 || password.length > 200) throw problem(400, 'BAD_REQUEST');
    const attempt = attempts.start(req.ip);
    if (!attempt.undo) { reply.header('retry-after', attempt.wait); throw problem(429, 'TOO_MANY_ATTEMPTS'); }
    if (!await verify(c.login, username, password)) throw problem(401, 'WRONG_LOGIN');
    const token = randomBytes(32).toString('base64url'), old = cookieToken(req);
    try {
      await db.register('select crypto_app.session_open($1,$2)::text', [sha256(token), c.login.fingerprint]);
      if (old) await db.register('select crypto_app.session_close($1)::text', [sha256(old)]);
    } catch (e) { attempt.undo(); throw e; } // the password was right; the database was not there
    attempt.success();
    return reply.header('set-cookie', `${COOKIE}=${token}; ${FLAGS}; Max-Age=604800`).code(204).send();
  });
  app.post('/api/logout', async (req, reply) => {
    await session(req);
    await db.register('select crypto_app.session_close($1)::text', [sha256(cookieToken(req)!)]);
    return reply.header('set-cookie', `${COOKIE}=; ${FLAGS}; Max-Age=0`).code(204).send();
  });
  app.get('/api/session', async (req) => ({ expires_at: await session(req), username: c.login.username }));
  return session;
}
