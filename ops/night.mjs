// T10: what the new Monitor and SKIPPED did in one night against what the old system did. See ops/night.sh.
//   node ops/night.mjs compare <directory>    facts.json, morning.json, new, old
//   node ops/night.mjs replay <directory>     moment.json, history, replayed
//   node ops/night.mjs verdict <directory> <directory> <directory>    the three nights together
// Exit: 0 PASS, 1 a difference, 3 NOT PROVEN. Prints names of fields and counts, never values.
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { isDeepStrictEqual as same } from 'node:util';
const H = 3_600_000, read = (d, f) => JSON.parse(readFileSync(join(d, f), 'utf8')), sha = (x) => createHash('sha256').update(x).digest('hex');
// Numbers stay text: JSON.parse would round them.
const parse = (l) => { const i = l.indexOf(' '); return { kind: l.slice(0, i), row: JSON.parse(l.slice(i + 1).replace(/("(?:[^"\\]|\\.)*")|(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)/g, (m, s, n) => s ?? `"${n}"`)) }; };
const rows = (d, f) => readFileSync(join(d, f), 'utf8').split('\n').filter(Boolean).map(parse);
const changed = (a, b) => [...new Set([...Object.keys(a), ...Object.keys(b)])].filter((k) => !same(a[k], b[k]));
const note = (r) => r.kind.endsWith('event') && /^(DATA_GAP:|AMBIGUOUS$)/.test(r.row.event_key);
const id = (r) => [r.kind, r.row.signal_id ?? r.row.run_id, r.row.event_key ?? r.row.as_of ?? ''].join('|');
const map = (list) => new Map(list.filter((r) => !note(r)).map((r) => [id(r), r]));

// The common cursor is the earlier of the two. Before it everything has to be equal. After it only the side that has read further may have
// more, and only as many minutes as the two Monitors were apart: that is the boundary, and each row of it is named.
export function compare(facts, morning, now, old) {
  const bad = [], open = [], boundary = [], main = 'b4', cursor = (list) => Object.fromEntries(list.filter((r) => r.kind.endsWith('account')).map((r) => [r.row.run_id, r.row.cursor_ms === null ? null : Number(r.row.cursor_ms)]));
  const cn = cursor(now), co = cursor(old), N = map(now), O = map(old), runOf = (r) => r.row.run_id ?? (r.kind.startsWith('skip') ? `skip:${r.row.signal_id}` : main), at = (r) => Number(r.row.at_ms ?? r.row.as_of);
  // A run without an open position stands still; the Monitor itself has a cursor of its own.
  const span = Math.abs(Number(facts.end_cursor.monitor) - Number(morning.cursor.monitor)), limit = (run) => Math.min(cn[run] ?? Infinity, co[run] ?? Infinity);
  if (!(span <= 10 * 60_000)) open.push(`the last Monitors are ${span / 60_000} minutes apart`);
  const further = (run, side) => (side === 'new' ? (cn[run] ?? 0) > (co[run] ?? 0) : (co[run] ?? 0) > (cn[run] ?? 0)), late = new Set();
  for (const [k, r] of [...N, ...O]) if (!(N.has(k) && O.has(k)) && r.row.at_ms !== undefined) { const side = N.has(k) ? 'new' : 'old'; if (at(r) >= limit(runOf(r)) && further(runOf(r), side)) late.add(runOf(r)).add(r.row.signal_id); }
  for (const k of new Set([...N.keys(), ...O.keys()])) {
    const a = N.get(k), b = O.get(k), r = a ?? b, run = runOf(r);
    if (a && b) { const f = changed(a.row, b.row).filter((x) => x !== 'cursor_ms'); if (!f.length) continue; if (r.row.at_ms === undefined && r.row.as_of === undefined && cn[run] !== co[run] && (late.has(r.row.signal_id) || (!r.row.signal_id && late.has(run)))) boundary.push(`${r.kind}: ${f.join(',')}`); else bad.push(`${r.kind}: ${f.join(',')}`); continue; }
    if ((r.row.at_ms !== undefined || r.row.as_of !== undefined) && at(r) >= limit(run) && further(run, a ? 'new' : 'old')) boundary.push(`${r.kind} ${r.row.event_key ?? 'hour'} only in the ${a ? 'new' : 'old'} system`); else bad.push(`${r.kind} ${r.row.event_key ?? ''} only in the ${a ? 'new' : 'old'} system`);
  }
  if (!facts.archive || !morning.archive || facts.archive === morning.archive) bad.push('the evening and the morning archive are not two archives');
  if (facts.end_scans !== facts.scans || facts.end_calls !== facts.calls) bad.push('a scan or a TAAPI call was recorded in the copy');
  if (morning.cycles !== facts.scans) bad.push('the old system has scanned again before the morning archive');
  // Nine hours, 23:05 to 07:05, each once.
  const first = Math.ceil(Number(facts.cursor.monitor) / H), hours = facts.monitor.map((m) => Math.floor(Number(m.until) / H)), want = Array.from({ length: 9 }, (_, i) => first + i);
  if (!same(hours, want)) open.push(`Monitor hours: ${hours.length} of 9`); if (new Set(hours).size !== hours.length) bad.push('two Monitors in one hour');
  if (facts.monitor.some((m) => !['OK', 'EMPTY'].includes(m.status) || m.errors !== 0)) open.push('a Monitor did not end as OK or EMPTY without errors');
  if (!same(facts.skipped.map((s) => Math.floor(Date.parse(s.at) / H)), want)) open.push(`SKIPPED hours: ${facts.skipped.length} of 9`); if (facts.skipped.some((s) => !['OK', 'EMPTY'].includes(s.status))) open.push('a SKIPPED hour did not end as OK');
  const oldHours = morning.monitor.map((x) => Math.floor(Number(x) / H)).filter((h) => h >= first); if (!same(oldHours, want)) open.push(`the old Monitor has ${oldHours.length} of 9 hours`);
  if (facts.paused) open.push('the old portfolio was paused at the start: a paused engine calculates nothing');
  if (!N.size || !O.size) open.push('no rows');
  return { result: bad.length ? 'FAIL' : open.length ? 'NOT PROVEN' : 'PASS', simulated: facts.simulated !== false, started: facts.start, active_at_start: facts.active, covers: facts.active > 0 ? 'connection, schedule and an open position' : 'connection and schedule only; the behaviour with a position needs "night.sh choose" and "replay"', compared: N.size, differences: bad, not_proven: open, boundary, cursor_minutes_apart: span / 60_000, inputs: { evening: facts.archive, morning: morning.archive } };
}
export function verdict(nights, replay) {
  const why = [], days = nights.map((n) => n.started?.slice(0, 10)); if (nights.length !== 3 || new Set(days).size !== 3) why.push('three different nights are needed'); nights.forEach((n, i) => { if (n.result !== 'PASS') why.push(`night ${i + 1}: ${n.result}`); if (n.simulated) why.push(`night ${i + 1} is simulated`); });
  if (!nights.some((n) => n.active_at_start > 0) && replay?.result !== 'PASS') why.push('no open position in any night and no replay of a chosen one');
  if (replay && nights.some((n) => Date.parse(replay.chosen) > Date.parse(n.started)) && !nights.some((n) => n.active_at_start > 0)) why.push('the moment for the replay was chosen after the first night'); return { result: nights.some((n) => n.result === 'FAIL') || replay?.result === 'FAIL' ? 'FAIL' : why.length ? 'NOT PROVEN' : 'PASS', live: nights.map((n) => n.covers), replayed: replay?.result ?? 'none', why };
}
if (process.argv[1]?.endsWith('night.mjs')) {
  const [mode, d, ...more] = process.argv.slice(2); let r;
  if (mode === 'compare') { r = ['facts.json', 'morning.json', 'new', 'old'].every((f) => existsSync(join(d, f))) ? compare(read(d, 'facts.json'), read(d, 'morning.json'), rows(d, 'new'), rows(d, 'old')) : { result: 'NOT PROVEN', not_proven: ['a file is missing'] }; r.sha256 = { new: existsSync(join(d, 'new')) && sha(readFileSync(join(d, 'new'))), old: existsSync(join(d, 'old')) && sha(readFileSync(join(d, 'old'))) }; writeFileSync(join(d, 'night.json'), `${JSON.stringify(r, null, 1)}\n`); }
  else if (mode === 'replay') { const m = read(d, 'moment.json'), a = readFileSync(join(d, 'history'), 'utf8'), b = readFileSync(join(d, 'replayed'), 'utf8'), x = a.split('\n').filter(Boolean), y = b.split('\n').filter(Boolean), n = x.filter((l, i) => l !== y[i]).length + Math.max(0, y.length - x.length); r = { result: !x.length || !(m.main + m.skipped) ? 'NOT PROVEN' : a === b ? 'PASS' : 'FAIL', chosen: m.chosen, from: m.from, to: m.to, positions: { main: m.main, skipped: m.skipped }, compared: x.length, differences: n, archive: m.archive }; writeFileSync(join(d, 'replay.json'), `${JSON.stringify(r, null, 1)}\n`); }
  else if (mode === 'verdict') { const dirs = [d, ...more]; r = verdict(dirs.map((x) => read(x, 'night.json')), dirs.map((x) => join(x, 'replay.json')).filter(existsSync).map((f) => JSON.parse(readFileSync(f)))[0]); }
  else { console.error('usage: night.mjs compare|replay|verdict <directory> …'); process.exit(2); }
  console.log(JSON.stringify(r, null, 1)); process.exitCode = { PASS: 0, FAIL: 1, 'NOT PROVEN': 3 }[r.result];
}
