// What a report of ops/ has to hold. The program that writes a report and ops/gate.mjs that reads it use the same rules, so a result cannot differ from its values.
// A rule is `id: (value) => boolean`. A report is complete when it has every id of its rules once and no other.
export const summary = (checks) => checks.some((x) => x.result === 'FAIL') ? 'FAIL' : checks.length && checks.every((x) => x.result === 'PASS') ? 'PASS' : 'NOT PROVEN';
const good = (rule, value) => { try { return rule(value) === true; } catch { return false; } };
// `value` null or undefined: it was not measured. `open`: a part of it was not.
export const judge = (rules, id, name, value, { actual = value, open = false } = {}) => ({ id, name, value: value ?? null, actual: String(actual ?? 'no value'), result: value == null ? 'NOT PROVEN' : !good(rules[id], value) ? 'FAIL' : open ? 'NOT PROVEN' : 'PASS' });
// Only a named error of a source outside this system is explained, and only for the checks of `EXPLAINABLE`: what the source answered and how long it took.
// A missing, second, foreign, late or unplanned execution and money have no explanation (audit F67-04).
export const EXPLAINABLE = /^(scan|monitor|skipped)\.(clean|duration|success)$/;
const explains = (id, value, e) => EXPLAINABLE.test(id) && Array.isArray(value) && value.length > 0 && ['Binance', 'TAAPI', 'network'].includes(e?.source) && typeof e.reason === 'string' && e.reason.trim().length >= 10 && Array.isArray(e.slots) && [...e.slots].sort().join() === [...value].sort().join();
export const explained = (check, e) => check.result === 'FAIL' && explains(check.id, check.value, e) ? { ...check, result: 'PASS', explained: { source: e.source, slots: e.slots, reason: e.reason } } : check;
// Why the report does not prove its own summary; empty when it does.
export function fault(x, rules) {
  const list = Array.isArray(x?.checks) ? x.checks : [], ids = list.map((c) => c?.id), want = Object.keys(rules);
  const twice = ids.filter((k, i) => ids.indexOf(k) !== i), missing = want.filter((k) => !ids.includes(k)), other = ids.filter((k) => !want.includes(k));
  if (twice.length || missing.length || other.length) return [twice.length && `twice: ${[...new Set(twice)]}`, missing.length && `missing: ${missing}`, other.length && `unknown: ${other}`].filter(Boolean).join('; ');
  for (const c of list) { if (c.result !== 'PASS') return `${c.id} is ${c.result}`; if (!good(rules[c.id], c.value) && !explains(c.id, c.value, c.explained)) return `${c.id} is PASS, its value is not`; }
  return x.result === 'PASS' ? '' : `the summary is ${x.result}`;
}
// Money is compared as the text that PostgreSQL gave: a JavaScript number has already lost digits. 1000.00 and 1000 are the same amount.
export function decimal(x) { const m = typeof x === 'string' ? /^(-?)0*(\d+)(?:\.(\d*?)0*)?$/.exec(x) : null; if (!m) return null; const v = m[2] + (m[3] ? `.${m[3]}` : ''); return m[1] && v !== '0' ? `-${v}` : v; }
export const time = (x) => typeof x === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d(:\d\d(\.\d+)?)?(Z|\+00:00)$/.test(x) ? Date.parse(x) : NaN;
// A line of JSON with every number as exact text, so that two reports differ when one digit differs, and 1.50 equals 1.5.
export const exact = (line) => JSON.parse(line.replace(/("(?:[^"\\]|\\.)*")|(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)/g, (m, text, n) => text ?? JSON.stringify(`#${decimal(n) ?? n}`)));
