#!/usr/bin/env node
// Run by the owner on their own computer:   node hash-password.mjs <file>
// Asks for the name and the password, prints neither, and writes the line that the API reads. Needs nothing but Node.
import { randomBytes, scryptSync } from 'node:crypto';
import { writeFileSync } from 'node:fs';
import { createInterface } from 'node:readline';
import { Writable } from 'node:stream';

const file = process.argv[2];
if (!file) { console.error('usage: hash-password.mjs <file>'); process.exit(2); }
const stop = (m) => { console.error(`ERROR ${m}`); process.exit(1); };
let quiet = false;
const output = new Writable({ write(chunk, _e, done) { if (!quiet) process.stderr.write(chunk); done(); } });
const lines = createInterface({ input: process.stdin, output, terminal: process.stdin.isTTY });
const waiting = [], ready = [];
lines.on('line', (l) => (waiting.length ? waiting.shift()(l) : ready.push(l)));
lines.on('close', () => { while (waiting.length) waiting.shift()(''); });
const ask = async (text, hidden) => {
  process.stderr.write(text); quiet = hidden;
  const v = ready.length ? ready.shift() : await new Promise((ok) => waiting.push(ok));
  quiet = false; if (hidden) process.stderr.write('\n');
  return v;
};
const username = (await ask('Username: ', false)).trim();
if (!/^[A-Za-z0-9._@-]{1,100}$/.test(username)) stop('USERNAME: letters, digits and . _ @ - only');
const password = await ask('Password (not shown): ', true);
if (password.length < 14 || password.length > 200) stop('PASSWORD: 14 to 200 characters');
if (password !== await ask('Again: ', true)) stop('PASSWORDS_DIFFER');
lines.close();
const salt = randomBytes(16), hash = scryptSync(password.normalize('NFKC'), salt, 32, { N: 16384, r: 8, p: 5 });
try { writeFileSync(file, `${username}:scrypt:16384:8:5:${salt.toString('base64')}:${hash.toString('base64')}\n`, { mode: 0o600, flag: 'wx' }); }
catch (e) { stop(e.code === 'EEXIST' ? 'FILE_EXISTS: nothing was changed' : e.code); }
console.error(`OK ${file}`);
