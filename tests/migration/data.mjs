// The Node side of tests/migration/run.sh: the inputs of the synthetic history, the questions for the reports, and the comparison.
import { createHash } from 'node:crypto';
import { existsSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { text } from '../../n8n/tools/lib.mjs';
import { decimal, exact } from '../../ops/report.mjs';
import { controlled, load, marketOf, pathHash, reasons, run, scoring, synthetic } from './score.mjs';
const [mode, a1, a2, a3] = process.argv.slice(2), stdin = () => readFileSync(0, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l)), sql = (x) => `convert_from(decode('${Buffer.from(JSON.stringify(x)).toString('hex')}','hex'),'UTF8')::jsonb`;
const sha = (x) => createHash('sha256').update(x).digest('hex');
// What has to be proven, and by which kind of evidence. H: the recorded state. R: an exact repetition with recorded inputs. C: a controlled case.
const NEEDED = { T1: ['H'], T2: ['H', 'R', 'C'], T2b: ['H', 'C'], T3: ['H', 'R', 'C'], T4: ['H', 'R', 'C'], T5: ['H', 'R', 'C'], T6: ['H', 'R', 'C'] };
// What no archive can prove (REPLAY_MATRIX.md); stated in every summary.
const LIMITS = ['T2b: the minutes of B4 Freshness and the moment of the decision were not recorded, so the freshness check is C only', 'T5b: the raw answers of Binance for SKIPPED were kept for a part of the hours; C only, db/tests/equal.sh', 'the 72 hour timeout did not happen in TECH3 up to 23.12.2026; C only'];
function finish(out, data, results, extra) {
  const tests = Object.fromEntries(Object.entries(NEEDED).map(([t, kinds]) => [t, Object.fromEntries(kinds.map((k) => { const r = results.filter((x) => x.test === t && x.evidence === k); return [k, r.some((x) => x.result === 'FAIL') ? 'FAIL' : r.length && r.every((x) => x.result === 'PASS' && x.n > 0) ? 'PASS' : 'NOT PROVEN']; }))]));
  const all = Object.values(tests).flatMap((x) => Object.values(x)), result = results.some((x) => x.result === 'FAIL') ? 'FAIL' : all.every((x) => x === 'PASS') ? 'PASS' : 'NOT PROVEN';
  const summary = { result, data, scope: data === 'archive' ? 'the given archive' : 'VERIFIED IN ISOLATION with synthetic data; the real period stays NOT PROVEN', tests, checks: results, limits: LIMITS, ...extra };
  writeFileSync(join(out, 'summary.json'), `${JSON.stringify(summary, null, 1)}\n`); for (const r of results) console.log(`${r.result.padEnd(10)} ${r.test.padEnd(3)} ${r.evidence}  ${r.name}${r.n === undefined ? '' : ` [${r.n}]`}${r.note ? ` — ${r.note}` : ''}`);
  console.log(`\n${Object.entries(tests).map(([t, k]) => `${t}: ${Object.entries(k).map(([e, r]) => `${e} ${r}`).join(', ')}`).join('\n')}\nRESULT ${result} (${data})`); process.exitCode = { PASS: 0, FAIL: 1, 'NOT PROVEN': 3 }[result];
}
if (mode === 'not-proven') finish(a1, 'none', [], { reason: a2 });
else if (mode === 'rows') { console.log('begin;'); stdin().forEach((b, i) => b.rows.forEach((r) => console.log(`update crypto_b4.scan_results set input_snapshot=jsonb_set(input_snapshot,'{row}',(input_snapshot->'row')||${sql(synthetic(r, i * 3 + r.rank_position))}) where id=${Number(r.id)};`))); console.log('commit;'); }
else if (mode === 'decisions') { const old = load('base'); console.log('begin;'); for (const b of stdin()) for (const d of run(old, b, marketOf(b), b.T + 185_000).decisions) console.log(`update crypto_b4.scan_results set decision_snapshot=${sql(d)} where scan_cycle_id=${`'b4:USDM:2h:${Number(b.T)}'`} and symbol='${d.symbol.replace(/[^A-Z0-9]/g, '')}';`); console.log('commit;'); }
else if (mode === 'questions') {
  const [q] = stdin(), day = (i) => q.days.at(i), id = q.ids, out = [];
  for (const tz of ['UTC', 'Europe/Sofia']) { for (const g of ['symbol', 'version', 'direction', 'tier', 'timeframe', 'band', 'regime', 'cycle', 'structure', 'volatility']) out.push([null, null, null, null, null, tz, g, 0, null]);
    for (const s of q.symbols) for (const d of ['LONG', 'SHORT']) out.push(['FIX', s, d, null, null, tz, 'symbol', 0, null]); out.push([null, null, null, day(0), day(0), tz, 'cycle', 0, null], [null, null, null, day(1), null, tz, 'band', 0, null], [null, null, 'SHORT', null, day(-2), tz, 'regime', 0, null], [null, 'NONEUSDT', null, null, null, tz, 'symbol', 0, null], [null, null, null, '2020-01-01', '2020-01-02', tz, 'symbol', 0, null]); }
  for (let p = 0; p <= q.pages + 1; p++) out.push([null, null, null, null, null, 'UTC', 'symbol', p, null]); for (const i of id) out.push([null, null, null, null, null, 'Europe/Sofia', 'symbol', 0, i]);
  out.push([null, null, null, null, null, 'Asia/Tokyo', 'symbol', 0, null], [null, null, null, null, null, 'UTC', 'wrong', 0, null], [null, null, null, day(1), day(0), 'UTC', 'symbol', 0, null], [null, null, null, null, null, 'UTC', 'symbol', -1, null]);
  for (const x of out) console.log(JSON.stringify(['b4', ...x])); console.log(JSON.stringify(['none', null, null, null, null, null, 'UTC', 'symbol', 0, null]));
} else if (mode === 'compare') {
  const w = a1, out = a2, results = [], lines = (f) => { const p = join(w, 'out', f); return existsSync(p) ? readFileSync(p, 'utf8').split('\n').filter(Boolean) : []; };
  // Names of fields may be printed, values not: with a real archive they are private.
  const fields = (x, y) => { try { const a = JSON.parse(x.slice(x.indexOf('{'))), b = JSON.parse(y.slice(y.indexOf('{'))); return [...new Set([...Object.keys(a), ...Object.keys(b)])].filter((k) => text(a[k] ?? null) !== text(b[k] ?? null)).join(','); } catch { return 'text'; } };
  const add = (test, evidence, name, ok, n, note) => results.push({ test, evidence, name, result: n === 0 ? 'NOT PROVEN' : ok ? 'PASS' : 'FAIL', n, ...(note && !ok ? { note } : {}) });
  const equal = (test, evidence, name, x, y) => { const bad = []; for (let i = 0; i < Math.max(x.length, y.length); i++) if (x[i] !== y[i]) bad.push(`line ${i + 1}: ${x[i] && y[i] ? fields(x[i], y[i]) : 'missing'}`); add(test, evidence, name, bad.length === 0, Math.min(x.length, y.length), `${bad.length} different, ${bad.slice(0, 3).join('; ')}`); };
  const differs = (test, name, x, y) => add(test, 'C', name, x.length > 0 && text(x) !== text(y), x.length, 'the change was not noticed');
  add('T1', 'H', 'the restored objects, rows and register are those of the archive (db/restore_period.sh)', true, lines('history').length ? 1 : 0);

  // T2, T2b
  const [old, now] = [load('base'), load('work')], cases = controlled([old, now]), scored = cases.filter((c) => !c.later), late = cases.filter((c) => c.later), names = (l) => l.map((c) => c.name).slice(0, 5).join('; ');
  add('T2', 'R', 'the nodes and their connections from the read of the cycle to the packet are the same', pathHash(old) === pathHash(now), 1);
  for (const [t, l] of [['T2', scored], ['T2b', late]]) { add(t, 'C', 'controlled cases, LONG and SHORT: old and new give the same text', l.every((c) => c.same), l.length, names(l.filter((c) => !c.same))); add(t, 'C', 'and each gives the status or the reason of refusal that it was made for', l.every((c) => c.hit), new Set(l.map((c) => c.want)).size, names(l.filter((c) => !c.hit))); }
  const changed = structuredClone(now), n0 = changed.nodes.find((n) => n.name === 'HARD FILTERS ENFORCER').parameters; n0.jsCode = n0.jsCode.replace('a>=25?70', 'a>=25?99'); const c0 = controlled([old, changed]); add('T2', 'C', 'a changed limit in one node is noticed', c0.some((c) => !c.same) && pathHash(changed) !== pathHash(old), 1);
  const cycles = lines('cycles.b8_test_1'), cycles2 = lines('cycles.b8_test_2'); equal('T2', 'R', 'the inputs of every scan, read with the old and the new function', cycles, cycles2);
  const seen = { rows: 0, LONG: 0, SHORT: 0, REJECTED: 0 }; let sameRun = 0, bad = [], badLate = [], books = 0;
  for (const l of cycles) { const { body, decisions } = JSON.parse(l), m = marketOf(body, decisions), [x, y] = [old, now].map((f) => run(f, body, m, body.T + 185_000)); if (text(x) === text(y)) sameRun++;
    for (const d of y.decisions) { const h = decisions?.find((z) => z?.symbol === d.symbol); if (!h) { bad.push('no recorded decision'); continue; } seen.rows++; for (const k of ['LONG', 'SHORT']) if (h.signal_direction === k) seen[k]++; if (h.status === 'REJECTED') seen.REJECTED++;
      if (text(scoring(d)) !== text(scoring(h))) bad.push(Object.keys(d).filter((k) => text(scoring(d)[k] ?? null) !== text(scoring(h)[k] ?? null)).join(','));
      if (h.book?.bidPrice != null) { books++; const pre = (z) => reasons(z).filter((r) => !/FRESHNESS|ALREADY_REACHED/.test(r)); if (text(pre(d)) !== text(pre(h))) badLate.push(d.symbol); } } }
  add('T2', 'R', 'every recorded scan again: old and new give the same text', sameRun === cycles.length, cycles.length); for (const k of ['LONG', 'SHORT', 'REJECTED']) add('T2', 'H', `recorded decisions compared: ${k}`, true, seen[k]); // an absent category is NOT PROVEN
  add('T2', 'H', 'every scoring field of the recorded decisions', bad.length === 0, seen.rows, `${bad.length} different: ${[...new Set(bad)].slice(0, 5)}`);
  add('T2b', 'H', 'the recorded refusals, without those that depend on the unrecorded minutes', badLate.length === 0, books, `${badLate.length} different`);

  // T3 to T5
  const parts = { T3: /^(position|event) /, T4: /^(equity|account) /, T5: /^skip / }, get = (f, r) => lines(f).filter((l) => r.test(l));
  for (const [t, r] of Object.entries(parts)) { const h = get('history', r), o = get('old', r), n = get('new', r); equal(t, 'R', 'the recorded inputs through the old and the new engine: every column', o, n); equal(t, 'H', 'and the result is the recorded history', h, n); equal(t, 'R', 'the new engine once more', n, get('again', r)); differs(t, 'slippage of 0.051 % instead of 0.05 % is noticed', n, get('changed', r)); }
  const facts = {}; for (const l of [...get('new', /^position /), ...get('new', /^skip position /)]) { const p = JSON.parse(l.slice(l.indexOf('{'))), k = `${l.startsWith('skip') ? 'SKIPPED ' : ''}${p.side > 0 ? 'LONG' : 'SHORT'} ${p.reason ?? p.status}`; facts[k] = (facts[k] ?? 0) + 1; }
  const so = lines('scenario.old'), sn = lines('scenario.new'), wants = lines('scenario.new.want').map((l) => JSON.parse(l)); equal('T3', 'C', 'controlled positions, old and new: every column', so.filter((l) => parts.T3.test(l)), sn.filter((l) => parts.T3.test(l))); equal('T4', 'C', 'controlled accounts, old and new: balance and equity', so.filter((l) => parts.T4.test(l)), sn.filter((l) => parts.T4.test(l)));
  const missed = wants.filter((x) => !x.got.split(/[,+]/).includes(x.want)), money = wants.filter((x) => x.pnl !== null); add('T3', 'C', `each scenario ended as it was made to (${[...new Set(wants.map((x) => x.want))].join(', ')})`, missed.length === 0, wants.length, missed.map((x) => `${x.run}: ${x.got}`).join('; ')); add('T3', 'C', 'profit and loss calculated by hand', money.every((x) => decimal(x.sum) !== null && decimal(x.sum) === decimal(x.pnl)), money.length, money.filter((x) => decimal(x.sum) === null || decimal(x.sum) !== decimal(x.pnl)).map((x) => x.run).join());

  // T6
  const canon = (l) => l.map((x) => { if (!x.startsWith('{')) return x; const j = exact(x); if (j.health) delete j.health.credential_expires; return text(j); }), ro = canon(lines('report.old')), rn = canon(lines('report.new')), good = rn.filter((x) => x.startsWith('{'));
  equal('T6', 'R', 'the reports of the old RPC and of the new wrapper: filters, two time zones, pages, details, SKIPPED', ro, rn); add('T6', 'C', 'wrong questions get the same refusal', rn.length - good.length >= 5 && rn.every((x, i) => x === ro[i]), rn.length - good.length);
  const eo = canon(lines('empty.old')), en = canon(lines('empty.new')); equal('T6', 'C', 'the same questions to an empty period', eo, en); const st = readdirSync(join(w, 'out')).filter((f) => f.startsWith('state.')).map((f) => lines(f)); add('T6', 'H', 'the archived period answers like the one before the archive', st.length === 2 && text(st[0]) === text(st[1]), st.length === 2 && st[0].length ? 1 : 0);
  const asked = readFileSync(join(w, 'reports.args'), 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l)), pick = (tz) => JSON.parse(rn[asked.findIndex((q) => q[6] === tz && q[7] === 'symbol' && q[1] === null && q[4] === null)]).daily;
  add('T6', 'C', 'the two time zones put money on different days', text(pick('UTC')) !== text(pick('Europe/Sofia')), pick('UTC').length);
  for (let i = 1; i <= 6; i++) differs('T6', `deliberate difference ${i} is noticed`, rn, canon(lines(`bad.${i}`)));
  const inputs = Object.fromEntries(readdirSync(join(w, 'set')).sort().map((f) => [f, sha(readFileSync(join(w, 'set', f)))])), result = sha(['new', 'scenario.new', 'report.new', 'empty.new', 'cycles.b8_test_2'].map((f) => sha(lines(f).join('\n'))).join());
  finish(out, a3, results, { inputs: a3 === 'archive' ? inputs : { note: 'age encrypts with new random bytes each time; compare "result_sha256"', ...inputs }, result_sha256: result, contents: facts, decisions: seen, reports: rn.length });
} else { console.error('unknown mode'); process.exitCode = 2; }
