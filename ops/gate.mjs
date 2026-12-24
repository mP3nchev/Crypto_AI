// The decision GO or NO-GO for one stage (TECHNICAL_SPEC 11.3). Reads files only; asks no server and changes nothing.
//   node ops/gate.mjs <stage> <directory with the inputs> [--evidence <matrix.json>] [--json] [--now <UTC time>]
//   node ops/gate.mjs permit <stage> <decision.json> <approval.txt> [key=value …]      may this action begin now, for exactly these values
// Stages, in the order of the plan: prepare (M7-03, before the database is created), switch (M7-05), start (M7-04), finish (end of the 14 days, before Phase 8).
// prepare, switch and start ask for what has to be true before the action, also of the earlier stages. finish asks for the decisions that were in force
// when each action was done, and for what is true now; a report that was fresh before the start is not asked to be fresh again.
// GO needs every condition. Missing, unreadable, too old, contradictory or synthetic is NO-GO. Exit: 0 GO, 1 NO-GO, 2 wrong call.
// --now is a test clock. Its result is marked synthetic, and `permit` never accepts a synthetic decision.
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { dirname, join } from 'node:path';
import { validate } from './evidence.mjs';
import { PREPARED, slots } from './prepare.mjs';
import { approvalLine, DATES, differs, fingerprint, FLOWS, identity, incomplete, KEYS, SERVICES } from './release.mjs';
import { fault, time } from './report.mjs';
import { dayConflict, dayRules, observationConflict, observationRules, resourceRules, resourcesConflict } from './watch.mjs';
const H = 3_600_000, root = new URL('..', import.meta.url).pathname, OLD = ['old scanner', 'old monitor'], INPUTS = ['export', 'archive', 'audit', 'backup', 'release', 'prepared', 'resources', 'recovery', 'visual', 'workflows', 'history', 'day', 'observation']; export const STAGES = ['prepare', 'switch', 'start', 'finish'], VALID = 24;
const ACTIONS = ['create', 'switch', 'restore', 'warmup', 'activate', 'cancel', 'drain', 'close', 'archive', 'abort'];
const hash = (x) => /^[0-9a-f]{64}$/.test(x ?? ''), sha = (x) => createHash('sha256').update(x).digest('hex');
export function decide(stage, input, evidence, now = Date.now(), { clock = false } = {}) {
  // `before`: true only before the action, so finish does not ask for it again.
  const list = [], level = STAGES.indexOf(stage), i = input, add = (from, id, name, need, good, { before = false } = {}) => { if (STAGES.indexOf(from) > level || (before && stage === 'finish')) return; let why = ''; try { why = need?.() || ''; if (!why && good) { const r = good(); why = r === true ? '' : typeof r === 'string' && r ? r : 'the condition is not met'; } } catch { why = 'the input is not complete'; } list.push({ id, stage: from, name, result: why ? 'NO-GO' : 'GO', why }); };
  // An input counts when it is there, of this kind, real, not from the future and not older than allowed.
  const has = (k, hours = Infinity) => () => { const x = i[k]; if (x === undefined) return `${k}.json is missing`; if (x === null || typeof x !== 'object' || x.kind !== k) return `${k}.json is not readable`; if (x.synthetic !== false) return `${k}.json is synthetic`; const t = time(x.at); if (!(t <= now + 60_000)) return `${k}.json has no valid time`; if (now - t > hours * H) return `${k}.json is older than ${hours} h`; return ''; };
  const later = (a, b) => time(i[a].at) >= time(i[b].confirmed_at ?? i[b].at), mine = () => identity(i.release), key = () => fingerprint(mine()), before = { before: true };
  // A report proves something only with all of its checks and good values, for a stretch of time that has ended before it was written.
  const report = (x, rules, hours) => { const f = fault(x, rules); if (f) return f; const a = time(x.from), b = time(x.to); return !(a < b) || b > time(x.at) + 60_000 ? 'its times are not valid' : b - a < hours * H ? `it covers ${((b - a) / H).toFixed(1)} of ${hours} h` : ''; };
  const stack = (x) => x.project !== i.release.project ? 'of another stack' : SERVICES.some((k) => !x.images?.[k] || x.images[k] !== i.release.images[k]) ? 'measured with other images' : '';

  // F67R-05: the line of ops/recover.sh names what the register inside the set asked for and what is on the server afterwards. The register and the archive
  // of TECH3 are always asked for, the archive as the final export (F67R2-02): the set is younger than its check, and its register names the same sha256; the new period in a set that is younger than its preparation.
  const recovered = (x) => { const m = /^OK recovered set=(\d{4})(\d\d)(\d\d)T(\d\d)(\d\d)(\d\d)Z databases=(\d+) archive=[0-9a-f]{64} required=([a-z0-9_,]+) restored=([a-z0-9_,]+) archived=([a-z0-9_,:]+)$/.exec(x.recovered ?? ''); if (!m) return 'the line of recover.sh with the required and the restored databases is missing';
    const set = time(`${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:${m[6]}Z`), need = m[8].split(','), have = m[9].split(','), always = ['crypto_app', `crypto_${i.export.period}`, ...(set > time(i.prepared?.at) ? [`crypto_${i.release.period.name}`] : [])];
    if (!(set <= time(x.at))) return 'the set is younger than the recovery'; if (!(set >= time(i.export.at) && set >= time(i.archive.at))) return 'the set is older than the final archive of TECH3'; if (new Set(need).size !== need.length || new Set(have).size !== have.length || have.length !== Number(m[7])) return 'its databases do not agree with their number';
    const unknown = always.filter((k) => !need.includes(k)), lost = need.filter((k) => !have.includes(k)); return unknown.length ? `the register of the set does not name ${unknown.join()}` : lost.length ? `not restored: ${lost.join()}` : !hash(i.export.sums) || m[10].split(',').filter((k) => k.startsWith(`crypto_${i.export.period}:`)).join() !== `crypto_${i.export.period}:${i.export.sums}` ? 'its archive of TECH3 is not the final export' : ''; };

  add('prepare', 'evidence', 'evidence T1 to T10', () => evidence?.result === 'PASS' ? '' : evidence ? [`${evidence.bad.length} contradictions or failures, ${evidence.open.length} not proven`, ...evidence.bad, ...evidence.open].join('; ') : 'no matrix');
  add('prepare', 'export', 'final export of TECH3', has('export'), () => i.export.period === 'tech3_2026_12' && time(i.export.at) >= Date.parse('2027-01-20T16:15:00Z') && hash(i.export.sums) && i.export.facts.main_drained === true && i.export.facts.skipped_drained === true);
  add('prepare', 'positions', 'no open or unresolved position, or a written decision about exactly these', has('export'), () => { const f = i.export.facts, left = [...['main', 'skipped'].flatMap((p) => ['AMBIGUOUS', 'OPEN', 'PENDING', 'QUEUED'].map((s) => [`${p}.${s}`, f[p][s]])), ...['skip_waiting', 'gaps', 'paused', 'unfinished'].map((k) => [k, f[k]])]; if (left.some(([, n]) => !Number.isInteger(n) || n < 0)) return false; const t = left.filter(([, n]) => n).map(([k, n]) => `${k}=${n}`); return t.length ? t.every((x) => i.export.left.split(' ').includes(x)) && i.export.left.split(' ').length === t.length && i.export.decision?.length >= 20 : i.export.left === ''; });
  add('prepare', 'copies', 'the archive in two places', has('export'), () => i.export.copies === 2 && time(i.export.confirmed_at) >= time(i.export.at));
  add('prepare', 'archive', 'the archive restored, its reports are the same', has('archive'), () => i.archive.result === 'PASS' && i.archive.period === i.export.period && i.archive.archive_sha === i.export.sums && later('archive', 'export') && i.archive.reports > 0);
  add('prepare', 'audit', 'audit A3 accepted, after the restore', has('audit'), () => i.audit.audit === 'A3' && i.audit.result === 'ACCEPTED' && i.audit.archive_sha === i.archive.archive_sha && later('audit', 'archive') && /^[0-9a-f]{40}$/.test(i.audit.revision ?? '') && Array.isArray(i.audit.conditions ?? []) && !i.audit.conditions?.length);
  add('prepare', 'release', 'the release is described completely', has('release'), () => { const x = mine(), bad = incomplete(x); return bad.length ? `no ${bad.join()}` : /^[0-9a-f]{40}$/.test(x.git_sha) && /^[0-9a-f]{32}$/.test(x.config_hash) && SERVICES.every((k) => /@sha256:[0-9a-f]{64}$/.test(x[`image_${k}`])) && x.environment === 'operational'; });
  add('prepare', 'revision', 'the audit is of the revision of this release', has('audit'), () => i.audit.revision === i.release.git_sha || 'audited and released revision differ');
  add('prepare', 'approval', 'dates of the new period and this exact release approved in writing', has('release'), () => { const p = i.release.period; if (i.release.test === true || /^test/.test(p.name)) return 'a test period'; if (!DATES.every((k, n) => time(p[k]) > (n ? time(p[DATES[n - 1]]) : time(i.export.at)))) return false; return i.release.approval === approvalLine(i.release) || 'the approval is for other dates or another release'; });
  add('prepare', 'backup', 'off-site backup restored by the owner', has('backup', 72), () => /^OK restored set=\w+ from=offsite tables=[1-9]\d* match=yes$/.test(i.backup.restore ?? '') && i.backup.guard === 'OK ready class=real', before);

  add('switch', 'prepared', 'the environment is prepared', has('prepared', 24), () => i.prepared.period !== i.release.period.name ? 'of another period' : fault(i.prepared, PREPARED) || (() => { const p = i.release.period, n = slots(time(p.starts_at), time(p.scan_end)), v = i.prepared.checks.find((c) => c.id === 'slots').value; return v[0] === n.scan && v[1] === n.monitor || 'its slots do not fit the dates of the release'; })(), before);
  add('switch', 'measured', 'the prepared revision, configuration and images are the approved ones', has('prepared', 24), () => { const m = i.prepared.measured, want = KEYS.filter((k) => !k.startsWith('workflow_')), bad = want.filter((k) => !m?.[k] || m[k] !== mine()[k]); return bad.length ? `another ${bad.join()}` : true; }, before);
  add('switch', 'resources', '72 hours of resources', has('resources', 14 * 24), () => report(i.resources, resourceRules(72), 72) || stack(i.resources) || resourcesConflict(i.resources) || (now - time(i.resources.to) > 14 * 24 * H ? 'measured too long ago' : true), before);
  add('switch', 'recovery', 'recovery of the application within two hours, with every database', has('recovery'), () => i.recovery.result === 'PASS' && i.recovery.application_seconds > 0 && i.recovery.application_seconds <= 7200 && i.recovery.from === 'offsite' ? recovered(i.recovery) || true : false);
  add('switch', 'visual', 'the Dashboard approved by the owner', has('visual'), () => i.visual.result === 'APPROVED');

  const flows = () => i.workflows.period !== i.release.period.name ? 'of another period' : FLOWS.some((k) => !i.workflows.versions?.[k] || i.workflows.versions[k] !== i.release.workflows[k]) ? 'another version' : [...OLD, ...FLOWS].some((k) => typeof i.workflows.active?.[k] !== 'boolean') ? 'the state of a workflow is not known' : '';
  add('start', 'workflows', 'the workflows: approved versions, the new Scanner off, never two', has('workflows', 1), () => flows() || (!i.workflows.active.scanner && ['PLANNED', 'WARMUP'].includes(i.workflows.status)), before);
  add('start', 'dashboard', 'the new Dashboard answers', has('workflows', 1), () => i.workflows.dashboard === 'OK');
  add('start', 'ahead', 'the start is still ahead', has('release'), () => time(i.release.period.starts_at) > now, before);

  // What was decided then. Each action names the file of its decision by sha256; the file has to be a GO of this stage, for this release, in force at that moment.
  const done = (...what) => i.history.actions.filter((a) => what.includes(a.action)), then = (a, s) => { const d = i.decisions?.[a?.decision]; if (!a) return 'the action is not recorded'; const t = time(a.at); if (!(t <= now)) return `${a.action}: no valid time`; if (!d) return `${a.action}: the file of its decision is missing`;
    const why = refused(d, s, t); return why || d.synthetic !== clock ? `${a.action}: ${why || 'the decision is simulated'}` : d.release_sha !== key() ? `${a.action}: decided for another release` : ''; };
  const first = (l) => l.sort((a, b) => time(a.at) - time(b.at))[0], last = (l) => l.sort((a, b) => time(a.at) - time(b.at)).at(-1), past = () => has('history', 1)() || (i.history.period !== i.release.period.name ? 'history.json is of another period' : '');
  add('finish', 'then.prepare', 'the period was created under a valid decision', past, () => then(first(done('create')), 'prepare') || true); add('finish', 'then.switch', 'the address was switched under a valid decision', past, () => then(last(done('switch')), 'switch') || true);
  add('finish', 'then.start', 'warmup and activation under a valid decision', past, () => then(last(done('warmup')), 'start') || then(last(done('activate')), 'start') || true);
  // F67R-02: also at the times that the owner approved. The register has the same limits; a history outside of them is not its history.
  add('finish', 'then.order', 'in the order and at the times of the plan, and nothing was undone', past, () => {
    const p = i.release.period, at = (a) => time(a?.at), t = [first(done('create')), last(done('switch')), last(done('warmup')), last(done('activate'))].map(at), drained = done('drain'), odd = i.history.actions.find((a) => !ACTIONS.includes(a.action) || !(at(a) <= time(i.history.at) + 60_000)); if (odd) return `${odd.action}: unknown, or later than the history itself`;
    if (!t.every((x, n) => x > 0 && (!n || x >= t[n - 1])) || done('create').length !== 1 || done('activate').length !== 1) return 'not in the order of the plan'; if (done('restore', 'cancel', 'abort').some((a) => !(at(a) < t[a.action === 'restore' ? 1 : 2]))) return 'something was undone';
    for (const a of done('warmup', 'activate')) { if (!(at(a) >= time(p.warmup_from))) return `${a.action} before the approved warmup`; if (!(at(a) < time(p.starts_at) + (a.action === 'activate' ? 120_000 : 0))) return `${a.action} after the approved start`; }
    if (done('drain', 'close', 'archive').some((a) => !(at(a) >= time(p.scan_end)))) return 'ended before the approved last scan'; return (drained.length > 0) === (i.workflows.status !== 'ACTIVE') || 'the history and the status of the period differ'; });
  add('finish', 'now', 'three workflows of the approved versions, the old ones off, the period runs', has('workflows', 1), () => flows() || (OLD.every((k) => !i.workflows.active[k]) && (i.workflows.status === 'ACTIVE' ? FLOWS.every((k) => i.workflows.active[k]) : ['DRAINING', 'CLOSED', 'ARCHIVED'].includes(i.workflows.status))));
  const ours = (x) => x.period !== i.release.period.name ? 'of another period' : [['scan', 'scanner'], ['monitor', 'monitor'], ['skipped', 'skipped']].some(([a, b]) => !x.workflows?.[a] || x.workflows[a] !== i.workflows.ids?.[b]) ? 'of other workflows' : '';
  add('finish', 'day', 'the first 24 hours', has('day'), () => report(i.day, dayRules(i.day.from), 24) || ours(i.day) || dayConflict(i.day, time(i.day.at)) || (time(i.day.from) === time(i.release.period.starts_at) || 'not the first day'));
  // F67R2-01: no day without observation from the start on. The 14 days begin with the period, or where the report of the first 24 hours ends.
  add('finish', 'observation', '14 days', has('observation', 48), () => { const o = i.observation, n = (time(o.to) - time(o.from)) / (24 * H); if (!Number.isInteger(n) || n < 14 || n !== o.days) return `${n} days`; const f = report(o, observationRules(o.from, n), 14 * 24) || ours(o) || stack(o) || observationConflict(o); if (f) return f; const late = time(o.from) - time(i.release.period.starts_at); if (late < 0) return 'it begins before the period'; if (late !== 0 && late !== 24 * H) return 'it begins neither at the start nor directly after the first 24 hours'; if (now - time(o.to) > 48 * H) return 'it ended too long ago';
    if (o.daily?.length !== n) return 'the reports of the days are missing'; for (const [k, d] of o.daily.entries()) { const w = fault(d, dayRules(d.from)) || dayConflict(d, time(o.at)) || ours(d) || (time(d.from) === time(o.from) + k * 24 * H && d.synthetic === false ? '' : 'another day'); if (w) return `day ${k + 1}: ${w}`; } return true; });
  const names = Object.keys(input).filter((k) => !INPUTS.includes(k) && k !== 'decisions'); if (names.length) list.push({ id: 'unknown', stage: 'prepare', name: 'only known inputs', result: 'NO-GO', why: names.join() });
  const no = list.filter((x) => x.result !== 'GO'); let release = null, release_sha = null; try { release = mine(); release_sha = key(); } catch { /* a condition says so */ }
  return { kind: 'gate', stage, decision: no.length ? 'NO-GO' : 'GO', at: new Date(now).toISOString(), expires_at: new Date(now + VALID * H).toISOString(), synthetic: clock, environment: release?.environment ?? null, period: release?.period ?? null, release, release_sha, go: list.length - no.length, all: list.length, conditions: list };
}
// F67R-04: the conditions of each stage, id and stage, in their order. The database tools (db/period_lib.sh) read the same file, so both ask for the same ones.
// When this program asks for others than the file, nothing is decided and nothing is permitted.
const named = (list) => JSON.stringify(list.map((c) => [c?.id, c?.stage])), asked = JSON.parse(readFileSync(join(root, 'db/gate_conditions.json'), 'utf8'));
for (const s of STAGES) if (JSON.stringify(asked[s]) !== named(decide(s, {}, undefined, 0).conditions)) throw Error(`db/gate_conditions.json differs from ops/gate.mjs: ${s}`);
// Why this file is not a GO of the stage at the moment `t`.
export function refused(d, stage, t) {
  if (d?.kind !== 'gate' || d.stage !== stage) return `no decision for ${stage}`; if (d.decision !== 'GO' || !Array.isArray(d.conditions) || d.conditions.some((c) => c?.result !== 'GO')) return 'the decision is not GO'; if (named(d.conditions) !== JSON.stringify(asked[stage])) return 'the decision does not have the conditions of its stage'; if (d.go !== d.conditions.length || d.all !== d.conditions.length) return 'the decision is not GO';
  try { if (fingerprint(d.release) !== d.release_sha || d.period !== d.release.period || d.environment !== d.release.environment || !/^[0-9a-f]{32}$/.test(d.release.config_hash)) return 'the decision contradicts itself'; } catch { return 'the decision names no complete release'; }
  const a = time(d.at), b = time(d.expires_at); if (!(b - a > 0 && b - a <= VALID * H)) return 'the decision has no valid times'; return t < a ? 'the decision is from the future' : t > b ? 'the decision has expired' : '';
}
export const approval = (stage, d) => `APPROVED ${stage.toUpperCase()} ${d.period} ${d.release_sha}`;
// Before an action: the decision, the line of the owner about exactly this release, and the values that the action will use or has measured.
export function permit(stage, file, approvals, actual = {}, now = Date.now()) {
  let d, raw; try { raw = readFileSync(file, 'utf8'); d = JSON.parse(raw); } catch { return { ok: false, why: `no decision for ${stage}` }; } const no = (why) => ({ ok: false, why });
  const why = refused(d, stage, now); if (why) return no(why); if (d.synthetic !== false) return no('the decision is simulated'); if (d.environment !== 'operational') return no('the decision is for another environment');
  const bad = differs(d.release, actual); if (bad.length) return no(`the decision is for another ${bad.join()}`); let lines = []; try { lines = readFileSync(approvals, 'utf8').replaceAll('\r', '').split('\n'); } catch { /* refused below */ }
  return lines.includes(approval(stage, d)) ? { ok: true, sha: sha(raw), release: d.release } : no(`the written approval of the owner is missing: ${approval(stage, d)}`);
}
// gate-*.json are the decisions of the earlier stages; every one is kept and found by its sha256.
export function load(dir) {
  const r = {}, read = (f) => { try { return JSON.parse(readFileSync(f, 'utf8')); } catch { return null; } }; for (const k of INPUTS) { const f = join(dir, `${k}.json`); if (existsSync(f)) r[k] = read(f); }
  const files = existsSync(dir) ? readdirSync(dir).filter((f) => /^gate-.*\.json$/.test(f)) : []; if (files.length) r.decisions = Object.fromEntries(files.map((f) => [sha(readFileSync(join(dir, f), 'utf8')), read(join(dir, f))])); return r;
}
if (process.argv[1]?.endsWith('gate.mjs')) {
  const [stage, dir, ...rest] = process.argv.slice(2);
  if (stage === 'permit') { const [file, approvals, ...values] = rest; if (!['prepare', 'switch', 'start'].includes(dir) || !approvals || values.some((v) => !KEYS.includes(v.split('=')[0]))) { console.error('usage: gate.mjs permit prepare|switch|start <decision.json> <approval.txt> [key=value …]'); process.exit(2); } const p = permit(dir, file, approvals, Object.fromEntries(values.map((v) => [v.slice(0, v.indexOf('=')), v.slice(v.indexOf('=') + 1)]))); if (p.ok) console.log(p.sha); else { console.error(`REFUSED ${p.why}`); process.exitCode = 1; } }
  else {
    const opt = (n) => { const k = rest.indexOf(n); return k < 0 ? undefined : rest[k + 1] ?? ''; }, file = opt('--evidence') ?? join(root, 'docs/vps-migration/evidence/matrix.json'), clock = opt('--now') !== undefined, now = clock ? time(opt('--now')) : Date.now(); if (!STAGES.includes(stage) || !dir || !(now > 0)) { console.error(`usage: gate.mjs ${STAGES.join('|')} <directory> [--evidence <matrix.json>] [--json] [--now <UTC time>]`); process.exit(2); }
    let e; try { e = validate(JSON.parse(readFileSync(file, 'utf8')), { dir: dirname(file) }); } catch { e = undefined; }
    const r = decide(stage, load(dir), e, now, { clock }); process.exitCode = r.decision === 'GO' ? 0 : 1; if (rest.includes('--json')) console.log(JSON.stringify(r)); else { for (const x of r.conditions) console.log(`${x.result.padEnd(6)} ${x.stage.padEnd(8)} ${x.name}${x.why ? `: ${x.why}` : ''}`); console.log(`\n${r.decision} for ${stage}: ${r.go} of ${r.all} conditions${clock ? ' (TEST CLOCK: a simulation, permits nothing)' : ''}`); if (r.decision === 'GO' && stage !== 'finish') console.log(`The owner approves with the line: ${approval(stage, r)}`); }
  }
}
