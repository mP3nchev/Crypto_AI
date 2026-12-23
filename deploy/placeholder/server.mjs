// Phase 1 placeholder. No business logic: it only proves networks, secrets, limits and health checks. Replaced in Phase 3.
import http from 'node:http';
import net from 'node:net';
import { readFileSync } from 'node:fs';
import { timingSafeEqual, createHash } from 'node:crypto';
const sha = s => createHash('sha256').update(s).digest();
const token = readFileSync(process.env.TOKEN_FILE, 'utf8').trim();
if (token.length < 32) throw Error('TOKEN_TOO_SHORT');
const expected = sha('Bearer ' + token);
const send = (res, code, body) => { res.writeHead(code, { 'content-type': 'application/json', 'cache-control': 'no-store' }); res.end(JSON.stringify(body)); };
const database = () => new Promise(ok => {
  const s = net.connect({ host: process.env.DB_HOST, port: 5432, timeout: 2000 });
  const end = v => { s.destroy(); ok(v); };
  s.on('connect', () => end(true)).on('error', () => end(false)).on('timeout', () => end(false));
});
// 8080 is the only port that Traefik may ever route to.
const pub = http.createServer((req, res) => req.url === '/api/v1/health'
  ? send(res, 200, { status: 'placeholder', instance: process.env.INSTANCE }) : send(res, 404, { error: 'NOT_FOUND' }));
const internal = http.createServer(async (req, res) => {
  req.resume();
  if (req.url === '/healthz') { const db = await database(); return send(res, db ? 200 : 503, { database: db }); }
  if (!timingSafeEqual(sha(req.headers.authorization ?? ''), expected)) return send(res, 401, { error: 'UNAUTHORIZED' });
  if (req.url === '/internal/v1/ping') return send(res, 200, { pong: true });
  send(res, 404, { error: 'NOT_FOUND' });
});
pub.listen(8080); internal.listen(8081);
for (const s of ['SIGTERM', 'SIGINT']) process.on(s, () => { pub.close(); internal.close(); setTimeout(() => process.exit(0), 500); });
console.log('placeholder api listening');
