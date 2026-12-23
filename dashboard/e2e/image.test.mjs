// M5-03: the image itself.
import assert from 'node:assert/strict';
import { after, before, test } from 'node:test';
import { docker, down, names, open, up, web } from './stack.mjs';
before(up); after(down);
test('headers, the pages, and no page in the place of the API', async () => {
  for (const path of ['/', '/positions', '/skipped?period=x']) { const r = await fetch(web() + path); assert.equal(r.status, 200); assert.match(await r.text(), /<div id="root">/); const csp = r.headers.get('content-security-policy'); assert.match(csp, /default-src 'self'; connect-src 'self'; /); assert.doesNotMatch(csp, /https?:|\*/); assert.deepEqual(['x-frame-options', 'x-content-type-options', 'referrer-policy', 'x-robots-tag', 'cache-control', 'server'].map((h) => r.headers.get(h)), ['DENY', 'nosniff', 'no-referrer', 'noindex, nofollow', 'no-store', 'nginx']); }
  for (const path of ['/api/report', '/api/', '/internal/v1/control', '/assets/none.js']) assert.equal((await fetch(web() + path)).status, 404, path); });
test('no address, key or library of Supabase, no source map, no root, a read-only system', () => {
  assert.equal(docker('exec', names.web, 'sh', '-c', "grep -rliE 'supabase|sb_publishable|VITE_|netlify|vercel' /usr/share/nginx/html /etc/nginx/conf.d || true"), ''); assert.equal(docker('exec', names.web, 'sh', '-c', "find /usr/share/nginx/html -name '*.map'"), ''); assert.notEqual(docker('exec', names.web, 'id', '-u'), '0'); assert.throws(() => docker('exec', names.web, 'touch', '/usr/share/nginx/html/x')); });
test('the login page keeps the Content-Security-Policy, fonts and styles included', async () => { const { context, page, bad } = await open(); await page.getByRole('button', { name: 'Вход' }).waitFor(); assert.ok(await page.evaluate(() => document.fonts.ready.then(() => [...document.fonts].some((f) => f.status === 'loaded')))); assert.deepEqual(bad, []); await context.close(); });
