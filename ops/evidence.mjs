// M6-09: is the evidence for T1 to T10 complete and does it agree with itself.
//   node ops/evidence.mjs [docs/vps-migration/evidence/matrix.json] [--git]      --git also checks that every revision exists and holds the files of its command
// Exit: 0 every criterion is PASS on real data, 1 something is missing, failed or contradicts itself, 3 consistent, but something is NOT PROVEN or BLOCKED.
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { dirname, join } from 'node:path';
const root = new URL('..', import.meta.url).pathname;
// TECHNICAL_SPEC 11.2: the kinds of evidence of each test. H and R need the archive of the real period, T10 needs three real nights.
export const REQUIRED = { T1: ['H'], T2: ['R'], T2b: ['H', 'C'], T3: ['R'], T4: ['R'], T5: ['R'], T5b: ['C'], T6: ['H'], T7: ['C'], T8: ['C'], T9: ['C'], T10: ['R', 'LIVE'] };
const STATES = ['PASS', 'FAIL', 'BLOCKED', 'NOT PROVEN'], FIELDS = ['id', 'criterion', 'kind', 'command', 'sha', 'fixture', 'expected', 'actual', 'data', 'method', 'status', 'outstanding'];
const isDay = (x) => typeof x === 'string' && /^\d{4}-\d\d-\d\d$/.test(x) && Number.isFinite(Date.parse(x)) && new Date(x).toISOString().startsWith(x);
export function validate(m, { git = false, base = root, dir = '' } = {}) {
  const bad = [], open = [], list = Array.isArray(m?.criteria) ? m.criteria : [], seen = new Set(); if (!list.length) bad.push('the matrix is empty');
  for (const c of list) {
    const id = `${c.id} ${c.kind}`, no = (t) => bad.push(`${id}: ${t}`); if (seen.has(id)) no('twice in the matrix'); seen.add(id); for (const f of FIELDS) if (typeof c[f] !== 'string' || (f !== 'outstanding' && !c[f].trim())) no(`no ${f}`);
    if (!(c.id in REQUIRED) || !REQUIRED[c.id].includes(c.kind)) no('not a criterion of the specification'); if (!STATES.includes(c.status) || !STATES.includes(c.method)) no(`unknown status ${c.status}`); if (!['synthetic', 'real', 'none'].includes(c.data)) no(`unknown data ${c.data}`); if (!/^[0-9a-f]{40}$/.test(c.sha ?? '')) no('not a full revision');
    // C is proven by a synthetic scenario. H, R and LIVE are not: there the method may pass, the criterion may not.
    if (c.status === 'PASS') { if (c.method !== 'PASS') no('PASS although the method is not'); if (c.kind !== 'C' && c.data !== 'real') no('PASS without real data'); if (c.outstanding) no('PASS with something outstanding'); if (c.kind !== 'C' && !c.result) no('PASS without a result file'); if (c.kind === 'LIVE' && !(Array.isArray(c.nights) && c.nights.length >= 3 && new Set(c.nights).size === c.nights.length && c.nights.every(isDay))) no('fewer than three different nights'); } else if (!c.outstanding) no('nothing says what is outstanding');
    if (c.method === 'FAIL' || c.status === 'FAIL') no('FAIL'); else if (c.status !== 'PASS') open.push(`${id}: ${c.status}, ${c.outstanding}`);
    const files = (c.command ?? '').match(/[\w./-]+\.(sh|mjs|ts|sql)\b/g) ?? []; if (!files.length) no('the command names no file'); for (const f of files) if (!existsSync(join(base, f))) no(`no file ${f}`);
    if (c.result) { const f = join(dir, c.result.file ?? ''); if (!existsSync(f)) no(`no result ${c.result.file}`); else { const t = readFileSync(f); if (createHash('sha256').update(t).digest('hex') !== c.result.sha256) no('the result file was changed'); else { let r; try { r = JSON.parse(t); } catch { r = {}; } const x = r.tests?.[c.id]?.[c.kind]; if (r.result !== 'PASS' || x !== c.method) no(`the result file says ${x ?? r.result}`); if (c.data === 'real' && r.data !== 'archive') no('the result file is synthetic'); if (c.kind === 'LIVE' && [...(r.nights ?? [])].join() !== [...(c.nights ?? [])].join()) no('the result file is about other nights'); } } }
    if (git && /^[0-9a-f]{40}$/.test(c.sha ?? '')) for (const f of files) try { execFileSync('git', ['cat-file', '-e', `${c.sha}:${f}`], { cwd: base, stdio: 'ignore' }); } catch { no(`${f} is not in ${c.sha.slice(0, 7)}`); }
  }
  for (const [t, kinds] of Object.entries(REQUIRED)) for (const k of kinds) if (!seen.has(`${t} ${k}`)) bad.push(`${t} ${k}: missing`);
  return { result: bad.length ? 'FAIL' : open.length ? 'NOT PROVEN' : 'PASS', bad, open, passed: list.length - open.length - new Set(bad.map((x) => x.split(':')[0])).size, all: list.length };
}
if (process.argv[1]?.endsWith('evidence.mjs')) {
  const file = process.argv.slice(2).find((x) => !x.startsWith('--')) ?? join(root, 'docs/vps-migration/evidence/matrix.json'); let r;
  try { r = validate(JSON.parse(readFileSync(file, 'utf8')), { git: process.argv.includes('--git'), dir: dirname(file) }); } catch (e) { r = { result: 'FAIL', bad: [`the matrix: ${e.message.split('\n')[0]}`], open: [], passed: 0, all: 0 }; }
  for (const x of r.bad) console.log(`BAD   ${x}`); for (const x of r.open) console.log(`OPEN  ${x}`); console.log(`${r.result}: ${r.passed} of ${r.all} criteria`); process.exitCode = { PASS: 0, FAIL: 1 }[r.result] ?? 3;
}
