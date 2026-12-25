// Loaded before n8n and the mock: the clock of the test. The file holds the difference to the real time in milliseconds.
// Code nodes see the time in steps of 30 seconds, so that two runs of the same slot write the same received_at.
const fs = require('fs'), vm = require('vm'), Real = Date, real = Real.now.bind(Real);
let offset = 0, read = 0;
const now = () => { const n = real(); if (n - read > 50) { read = n; try { const t = fs.readFileSync('/clock/offset', 'utf8'); if (t) offset = Number(t); } catch { /* keeps the last one */ } } return n + offset; };
const make = (f) => class Date extends Real { constructor(...a) { if (a.length) super(...a); else super(f()); } static now() { return f(); } };
globalThis.Date = make(now);
exports.now = now;
const Steps = make(() => Math.floor(now() / 30000) * 30000), create = vm.createContext;
vm.createContext = (o = {}, ...a) => { const c = create(o, ...a); c.Date = Steps; return c; };
// n8n keeps its schedules in its database and asks SQLite for the time. The same clock there; the scheduler itself is not changed.
const Module = require('module'), load = Module._load; let patched = false;
Module._load = function (name, ...rest) {
  const m = load.call(this, name, ...rest);
  if (name === 'sqlite3' && !patched) {
    patched = true; const P = m.Database.prototype, at = (s) => typeof s === 'string' && /'now'/i.test(s) ? s.replace(/'now'/gi, `'${new Real(now()).toISOString().replace('T', ' ').slice(0, 23)}'`) : s;
    for (const f of ['run', 'all', 'get', 'each', 'exec', 'prepare']) { const was = P[f]; P[f] = function (s, ...a) { return was.call(this, at(s), ...a); }; }
  }
  return m;
};
// The code nodes run in a second process that n8n starts without NODE_OPTIONS.
const children = require('child_process'), spawn = children.spawn;
children.spawn = (file, args, ...rest) => spawn(file, Array.isArray(args) && args.some((a) => /task-runner/.test(a)) ? ['--require', '/test/clock.cjs', ...args] : args, ...rest);
