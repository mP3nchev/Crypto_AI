// F45-05, T7. The calls of finished work once more. Each answer is compared with what TECHNICAL_SPEC 3.3.1 promises for that operation after the end:
// the HTTP status, the business status and the content, which comes from the answer recorded the first time. Unchanged rows alone prove nothing:
// a server that only refuses does not change them either.
import http from 'node:http';
import { text } from '../tools/lib.mjs';
export const OPS = ['start', 'select', 'batch', 'done', 'stage', 'receipts', 'confirm', 'paper_get_monitor_targets', 'paper_ingest_candles', 'paper_evaluate_positions', 'skip/begin', 'skip/finish'];
export const op = (c) => c.url.includes('/skip/') ? c.url.replace('/internal/v1/', '') : c.url.includes('/receipts') ? 'receipts' : JSON.parse(c.body).p.op;
const LOCKED = text({ status: 'LOCKED' });
// What the repeated call has to answer, as JSON. `calls` are all recorded calls, so that a call of a scan finds the end of its scan.
function promised(c, calls) {
  const was = JSON.parse(c.answer), name = op(c), cycle = c.body && JSON.parse(c.body).p?.scan_cycle_id;
  const closed = () => { const end = calls.find((x) => op(x) === 'confirm' && JSON.parse(x.body).p.scan_cycle_id === cycle); if (!end) throw Error(`NOT PROVEN: the scan ${cycle} has no end`); return JSON.parse(end.answer); };
  switch (name) {
    case 'start': { const report = closed(); return (a) => a.closed === true && a.skip !== true && a.report?.scan_cycle_id === cycle && Object.entries(a.report).every(([k, v]) => text(report[k]) === text(v)); } // the closed report, no new scan
    case 'select': case 'batch': case 'done': case 'stage': case 'confirm': { const report = closed(); if (name !== 'confirm') delete report.paper_positions; return (a) => a.scan_cycle_id === cycle && !!a.finished_at && text(a) === text(report); } // the closed cycle; only confirm adds the number of positions
    case 'paper_get_monitor_targets': return (a) => text(a) === text({ job: was.job, skip: true, status: 'DUPLICATE_SLOT' });
    case 'paper_ingest_candles': { const { gap, ...receipt } = was; return (a) => text(a) === text(receipt); } // the receipt; "gap" belongs to the first call only
    case 'skip/begin': return (a) => a.status === 'DUPLICATE_SLOT' && a.job === was.job && ['OK', 'EMPTY', 'PARTIAL'].includes(a.job_status);
    case 'receipts': case 'paper_evaluate_positions': case 'skip/finish': return (a) => text(a) === text(was);
    default: throw Error(`no promise for ${name}`);
  }
}
// Sends every call `rounds` times, all of a round at once. begin and finish of SKIPPED share one lock: LOCKED is allowed to them during a round
// and the same call has to give its own answer when it is alone.
export async function replay(send, calls, rounds = 3) {
  const bad = [], seen = {}, want = calls.map((c) => promised(c, calls)), good = calls.filter((c) => c.status !== 200); if (!calls.length || good.length) throw Error('NOT PROVEN: no calls, or a recorded one that failed');
  const judge = (c, i, r, alone) => {
    const name = op(c); let a; try { a = JSON.parse(r.text); } catch { a = null; }
    if (r.status === 200 && !alone && name.startsWith('skip/') && a && text(a) === LOCKED) return 'again';
    if (r.status !== 200 || !a || typeof a !== 'object' || !want[i](a)) bad.push(`${name}: ${r.status} ${r.text.slice(0, 160)}`); else seen[name] = (seen[name] ?? 0) + 1; };
  for (let n = 0; n < rounds; n++) {
    const list = await Promise.all(calls.map(async (c, i) => judge(c, i, await send(c), false)));
    for (const [i, x] of list.entries()) if (x === 'again') { seen.LOCKED = (seen.LOCKED ?? 0) + 1; judge(calls[i], i, await send(calls[i]), true); }
  }
  return { bad, seen };
}
// Through the gate of the mock, where a test can put an error in the place of the answer.
export const through = (gate, token) => (c) => new Promise((ok, fail) => { const u = new URL(gate), q = http.request({ host: u.hostname, port: 8081, method: c.method, path: c.url, headers: { host: 'gate', authorization: `Bearer ${token}`, ...(c.body ? { 'content-type': 'application/json', 'content-length': Buffer.byteLength(c.body) } : {}) } }, (r) => { const p = []; r.on('data', (d) => p.push(d)).on('end', () => ok({ status: r.statusCode, text: Buffer.concat(p).toString() })); }); q.on('error', fail); q.end(c.body || undefined); });
