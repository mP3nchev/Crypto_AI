// One user. The file holds one line, written by tools/hash-password.mjs: <username>:scrypt:16384:8:5:<salt>:<hash>
import { createHash, scrypt, timingSafeEqual } from 'node:crypto';

export type Login = { username: string; salt: Buffer; hash: Buffer; fingerprint: Buffer };
export const sha256 = (v: string | Buffer) => createHash('sha256').update(v).digest();

export function parseLogin(line: string): Login {
  const m = /^([A-Za-z0-9._@-]{1,100}):scrypt:16384:8:5:([A-Za-z0-9+/]{22}==):([A-Za-z0-9+/]{43}=)$/.exec(line);
  if (!m) throw Error('SECRET_INVALID LOGIN_FILE');
  // The fingerprint ties a session to this username and password: after a change every older session is refused.
  return { username: m[1], salt: Buffer.from(m[2], 'base64'), hash: Buffer.from(m[3], 'base64'), fingerprint: sha256(line) };
}

// One at a time: 16 MB and one core for each. The number of waiting calls is bounded by the limit of attempts.
let queue: Promise<unknown> = Promise.resolve();
export function verify(login: Login, username: string, password: string): Promise<boolean> {
  const run = queue.then(() => new Promise<boolean>((ok, fail) => {
    scrypt(password.normalize('NFKC'), login.salt, 32, { N: 16384, r: 8, p: 5 }, (e, key) => {
      if (e) return fail(e);
      // Both are always computed, so a wrong name takes as long as a wrong password.
      const name = timingSafeEqual(sha256(username), sha256(login.username)), pass = timingSafeEqual(key, login.hash);
      ok(name && pass);
    });
  }));
  queue = run.catch(() => undefined);
  return run;
}
