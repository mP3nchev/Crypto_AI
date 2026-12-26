// M6-08, M7-06, M7-07: what is measured on the server and how it is judged. Reads only; writes nothing but its own output.
//   node ops/watch.mjs sample <settings.json>                         one line of JSON: memory, CPU, disk, connections, restarts, OOM, health, backup
//   node ops/watch.mjs resources <samples.jsonl> --hours 72           the samples against the limits
//   node ops/watch.mjs day <day.json> --executions <n8n.json> [--notes <notes.json>]   one full day of the schedule (ops/day.sql), 8 scans, 24 Monitor, 24 SKIPPED
//   node ops/watch.mjs period <directory> --days 14                   day-*.json, samples.jsonl and notes.json together: the report of the observation
//   node ops/watch.mjs executions <settings.json> <from> <to>         start, end and status of the executions in n8n, for --executions
// Exit: 0 PASS, 1 FAIL, 3 NOT PROVEN (too little data, a gap, a file is missing). Synthetic data (a "synthetic": true anywhere) is never PASS for real use:
// the result says so and ops/gate.mjs refuses it.
import { execFileSync } from 'node:child_process';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { decimal, explained, judge, summary, time } from './report.mjs';
const H = 3_600_000, M = 60_000, MB = 1024 ** 2, GB = 1024 ** 3;
// deploy/compose.yaml and TECHNICAL_SPEC 9: limits of memory, 20 connections, 10 GB for everything, 20 GB free disk, 1.5 GB free memory.
export const LIMITS = { memory: { postgres: 512, api: 192, dashboard: 128, backup: 256 }, memoryShare: 0.85, cpu: { postgres: 1, api: 0.5, dashboard: 0.25, backup: 0.5 }, cpuShare: 0.8, connections: 15, disk: 10 * GB, growth: 50 * MB, diskFree: 20 * GB, memoryFree: 1.5 * GB, backupHours: 6, sampleGap: 15 * M };
const num = (x) => typeof x === 'number' && Number.isFinite(x), pct = (list, p) => [...list].sort((a, b) => a - b)[Math.min(list.length - 1, Math.floor(list.length * p))];

export function sample(s) {
  const d = (...a) => execFileSync('docker', a, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim(), size = (t) => { const m = /^([\d.]+)\s*([kKMG]i?)?B$/.exec(t); return m ? Number(m[1]) * { k: 1e3, K: 1e3, M: 1e6, G: 1e9, Ki: 1024, Mi: MB, Gi: GB }[m[2]] || Number(m[1]) : null; };
  const r = { at: new Date().toISOString(), synthetic: s.synthetic === true, project: s.project, containers: {} };
  for (const k of Object.keys(LIMITS.memory)) try {
    const id = d('ps', '-aq', '--filter', `label=com.docker.compose.project=${s.project}`, '--filter', `label=com.docker.compose.service=${k}`), i = JSON.parse(d('inspect', id))[0];
    const [mem, cpu] = d('stats', '--no-stream', '--format', '{{.MemUsage}}|{{.CPUPerc}}', id).split('|'); let oom = 0; try { oom = Number(/oom_kill (\d+)/.exec(d('exec', id, 'sh', '-c', 'cat /sys/fs/cgroup/memory.events 2>/dev/null || cat /sys/fs/cgroup/memory/memory.oom_control'))[1]); } catch { oom = null; }
    r.containers[k] = { id: i.Id.slice(0, 12), image: i.Config.Image, started: i.State.StartedAt, running: i.State.Running, health: i.State.Health?.Status ?? null, restarts: i.RestartCount, oom: i.State.OOMKilled ? Math.max(1, oom ?? 1) : oom, memory: size(mem.split(' / ')[0]), limit: i.HostConfig.Memory, cpu: parseFloat(cpu) / 100 };
  } catch (e) { r.containers[k] = { error: String(e.message).split('\n')[0].slice(0, 80) }; }
  const pg = d('ps', '-q', '--filter', `label=com.docker.compose.project=${s.project}`, '--filter', 'label=com.docker.compose.service=postgres');
  try { const [c, b] = d('exec', pg, 'psql', '-U', 'postgres', '-h', '/var/run/postgresql', '-XAt', '-F', ' ', '-c', "select (select count(*) from pg_stat_activity where backend_type='client backend'),(select sum(pg_database_size(oid)) from pg_database)").split(' ').map(Number); r.connections = c; r.database_bytes = b; } catch { r.connections = r.database_bytes = null; }
  try { const health = JSON.parse(execFileSync('curl', ['--noproxy', '*', '-s', '-m', '5', s.healthz], { encoding: 'utf8' })); r.health = { database: health.database, backup: health.backup }; } catch { r.health = null; }
  try { const b = JSON.parse(d('exec', d('ps', '-q', '--filter', `label=com.docker.compose.project=${s.project}`, '--filter', 'label=com.docker.compose.service=backup'), 'cat', '/state/status.json')); r.backup = { offsite: b.last_offsite, error: b.error }; } catch { r.backup = null; }
  const df = execFileSync('df', ['-B1', '--output=avail', s.disk ?? '/'], { encoding: 'utf8' }).split('\n')[1]; r.disk_free = Number(df); r.memory_free = Number(/MemAvailable:\s+(\d+)/.exec(readFileSync('/proc/meminfo', 'utf8'))[1]) * 1024;
  return r;
}
// The rules of the three reports: id → what a good value is. ops/gate.mjs reads the reports with the same ones.
const none = (v) => Array.isArray(v) && v.length === 0, whole = (n) => Number.isInteger(n) && n >= 0, upTo = (max) => (v) => num(v) && v >= 0 && v <= max;
export const resourceRules = (hours, limits = LIMITS) => ({ hours: (v) => num(v) && v >= hours, gap: upTo(limits.sampleGap / M), source: (v) => Array.isArray(v) && v.length === 1 && typeof v[0] === 'string' && v[0] !== '',
  ...Object.fromEntries(Object.keys(limits.memory).flatMap((k) => [[`${k}.memory`, upTo(limits.memory[k] * MB * limits.memoryShare)], [`${k}.cpu`, upTo(limits.cpu[k] * limits.cpuShare)], [`${k}.oom`, (v) => v === 0], [`${k}.limit`, (v) => v === limits.memory[k] * MB], [`${k}.restarts`, (v) => v.length === 2 && v.every(whole) && v[0] <= v[1]], [`${k}.healthy`, (v) => v === 0], [`${k}.image`, (v) => Array.isArray(v) && v.length === 1 && typeof v[0] === 'string' && v[0] !== '']])),
  connections: upTo(limits.connections), database_bytes: upTo(limits.disk), growth: (v) => num(v) && v <= limits.growth, disk_free: (v) => num(v) && v >= limits.diskFree, memory_free: (v) => num(v) && v >= limits.memoryFree, answers: (v) => v === 0, backup_age: (v) => num(v) && v <= limits.backupHours && v > -0.1, backup_error: none });
const KINDS = { scan: 8, monitor: 24, skipped: 24 };
// F67R-03: the slots of the schedule come from the start of the day, not from the report: the Scanner at minute 02 of the even hours 08 to 22 UTC, the Monitor
// at 05 and SKIPPED at 10 of every hour. The same plan as in ops.slots and in the triggers of the workflows.
const MINUTE = { scan: 2, monitor: 5, skipped: 10 };
export const planned = (k, from) => time(from) % H === 0 ? Array.from({ length: 24 }, (_, i) => time(from) + i * H).filter((t) => k !== 'scan' || (new Date(t).getUTCHours() >= 8 && new Date(t).getUTCHours() % 2 === 0)).map((t) => new Date(t + MINUTE[k] * M).toISOString()) : [];
export const dayRules = (from) => ({ window: (v) => v[0] === 24 && v[1] >= 0.25, plan: (v) => v[0] === 8 && v[1] === 24,
  ...Object.fromEntries(Object.entries(KINDS).flatMap(([k, want]) => [[`${k}.slots`, (v) => v.length === want && v.join() === planned(k, from).join()], ...['missing', 'twice', 'clean', 'on_time', 'duration', 'executions', 'success'].map((x) => [`${k}.${x}`, none])])),
  other_scans: (v) => v === 0, taapi: (v) => v.length === KINDS.scan && v.every(([all, again]) => whole(all) && whole(again) && again <= 3 && all - again <= 3 && all >= again), gaps: (v) => v === 0, paused: (v) => v === 0, delayed: (v) => v === false, ledger: (v) => v.length === 3 && v.every((x) => decimal(x) !== null && decimal(x) === decimal(v[0])) });
// from: the start of the first day; the days are counted from it, so a hole or a day of another period has another id.
export const observationRules = (from, days) => ({ days: (v) => v === days, one: (v) => v.length === 1, cover: (v) => v.length === 2 && v.every((x) => num(x) && x <= LIMITS.sampleGap / M), ...Object.fromEntries(Array.from({ length: days }, (_, i) => [`day.${new Date(time(from) + i * 24 * H).toISOString()}`, (v) => v === 'PASS'])),
  ...Object.fromEntries(Object.entries(resourceRules(days * 24)).map(([k, f]) => [`resources.${k}`, f])), restore: (v) => Number.isInteger(v) && v >= 1, api_errors: (v) => v === 0 });

// F67R-01, F67R-02: what a report says at its head has to be what its checks measured. Asked by ops/gate.mjs after `fault`; empty when they agree.
const value = (x, id) => x.checks.find((c) => c.id === id)?.value, only = (v, want) => Array.isArray(v) && v.length === 1 && v[0] === want && want != null, near = (a, b) => Math.abs(a - b) < 0.001;
const measuredOn = (x, at = '') => !only(value(x, `${at}source`), x.project) ? 'its samples are of another stack than it says' : Object.keys(LIMITS.memory).some((k) => !only(value(x, `${at}${k}.image`), x.images?.[k])) ? 'its samples are of other images than it says' : '';
export const resourcesConflict = (x) => measuredOn(x) || (near(value(x, 'hours'), (time(x.to) - time(x.from)) / H) && x.hours === Number(value(x, 'hours').toFixed(1)) ? '' : 'its hours do not fit its times');
// `written`: when the report was made. The window holds how long after the end of the day the database was read.
export const dayConflict = (x, written) => time(x.to) - time(x.from) !== 24 * H ? 'not exactly 24 hours' : time(x.to) + value(x, 'window')[1] * H <= written + M ? '' : 'it was read after the report was written';
export function observationConflict(x) {
  const span = (time(x.to) - time(x.from)) / H, lag = value(x, 'cover');
  return measuredOn(x, 'resources.') || (!only(value(x, 'one'), JSON.stringify([x.period, x.workflows])) ? 'its days are of another period or of other workflows than it says' : !near(value(x, 'resources.hours'), span - (lag[0] + lag[1]) / 60) ? 'its hours do not fit its times' : time(x.to) - lag[1] * M > time(x.at) + M ? 'its samples are later than the report' : '');
}

export function resources(list, { hours, limits = LIMITS, planned = [] }) {
  list = [...list].sort((a, b) => time(a.at) - time(b.at)); const t = list.map((x) => time(x.at)), rules = resourceRules(hours, limits), c = []; if (!list.length || t.some((x) => !(x > 0))) return { result: 'NOT PROVEN', checks: [judge(rules, 'hours', `${hours} h observed`, null, { actual: 'no samples' })] };
  const add = (...a) => c.push(judge(rules, ...a)), span = (t.at(-1) - t[0]) / H, gap = Math.max(0, ...t.slice(1).map((x, i) => x - t[i])) / M, open = (id, name, good, value, actual) => c.push({ ...judge(rules, id, name, value, { actual }), ...(!good && { result: 'NOT PROVEN' }) });
  open('hours', `${hours} h observed`, span >= hours, span, `${span.toFixed(1)} h, ${list.length} samples`); open('gap', 'no hole between the samples', gap <= limits.sampleGap / M, gap, `${gap.toFixed(0)} min`); const from = [...new Set(list.map((s) => s.project ?? ''))]; add('source', 'all samples are of one stack', from.includes('') ? null : from, { actual: from.join() || 'not given' });
  const all = (id, name, get, value, show) => { const v = list.map(get), lost = v.filter((x) => !num(x)).length, ok = v.filter(num), r = ok.length ? value(ok) : null; add(id, name, r, { open: lost > 0, actual: ok.length ? `${show(r)}${lost ? `, ${lost} samples without a value` : ''}` : 'no value' }); }, max = (v) => Math.max(...v), min = (v) => Math.min(...v), bad = (id, name, f) => { const n = list.filter((s) => !f(s)).length; add(id, name, n, { actual: `${n} bad samples` }); };
  for (const k of Object.keys(limits.memory)) {
    const x = (s) => s.containers?.[k] ?? {}, each = (f) => [...new Set(list.map((s) => f(x(s))))];
    all(`${k}.memory`, `${k}: memory`, (s) => x(s).memory, max, (v) => `${(v / MB).toFixed(0)} of ${limits.memory[k]} MB`); all(`${k}.cpu`, `${k}: processor`, (s) => x(s).cpu, (v) => pct(v, 0.95), (v) => `95 % of the samples up to ${v.toFixed(2)} of ${limits.cpu[k]}`); all(`${k}.oom`, `${k}: killed for memory`, (s) => x(s).oom, max, (v) => v);
    const l = each((y) => y.limit); add(`${k}.limit`, `${k}: limit in force`, l.length === 1 ? l[0] : l.map((y) => y ?? 'none'), { actual: l.map((y) => num(y) ? `${y / MB} MB` : 'no value').join() });
    const starts = each((y) => `${y.id} ${y.started} ${y.restarts}`).length - 1, allowed = planned.filter((p) => p.service === k && p.reason?.length >= 10).length; add(`${k}.restarts`, `${k}: restarts`, [starts, allowed], { actual: `${starts}, planned ${allowed}` });
    bad(`${k}.healthy`, `${k}: running and healthy`, (s) => x(s).running === true && x(s).health === 'healthy'); const im = each((y) => y.image ?? ''); add(`${k}.image`, `${k}: one image`, im.includes('') ? null : im, { actual: `${im.length} images` });
  }
  all('connections', 'connections', (s) => s.connections, max, (v) => `up to ${v} of 20`); all('database_bytes', 'size of the databases', (s) => s.database_bytes, max, (v) => `${(v / MB).toFixed(0)} MB`);
  if (span >= 24) all('growth', 'growth in a day', (s) => s.database_bytes, (v) => (v.at(-1) - v[0]) / span * 24, (v) => `${(v / MB).toFixed(1)} MB`); else add('growth', 'growth in a day', null, { actual: 'less than 24 h' });
  all('disk_free', 'free disk', (s) => s.disk_free, min, (v) => `${(v / GB).toFixed(1)} GB`); all('memory_free', 'free memory', (s) => s.memory_free, min, (v) => `${(v / GB).toFixed(1)} GB`); bad('answers', 'application and database answer', (s) => s.health?.database === true);
  all('backup_age', 'age of the off-site backup, hours', (s) => num(s.backup?.offsite) && s.backup.offsite > 0 ? time(s.at) / H - s.backup.offsite / 3600 : null, (v) => min(v) <= -0.1 ? min(v) : max(v), (v) => v.toFixed(1));
  const errors = [...new Set(list.map((s) => s.backup ? s.backup.error : 'no value').filter((x) => x !== ''))].map(String); add('backup_error', 'backup without an error', errors, { actual: errors.join() || 'none' });
  return { result: summary(c), checks: c, hours: Number(span.toFixed(1)), from: list[0].at, to: list.at(-1).at, project: from.length === 1 ? from[0] : null, images: Object.fromEntries(Object.keys(limits.memory).map((k) => [k, list.at(-1).containers?.[k]?.image ?? null])), synthetic: list.some((x) => x.synthetic !== false) };
}
// F67-04: each slot has one row in the database and one execution in n8n: started by the schedule, of the workflow of this kind, in the minutes of the slot.
// Every other execution is a problem. Returns the problems and the slots whose execution did not end as success.
function match(k, slots, e, d) {
  const list = Array.isArray(e?.[k]) ? e[k] : null, flow = e?.workflows?.[k], at = (x) => x.due.slice(11, 16), bad = []; if (!list) return null;
  if (typeof flow !== 'string' || !flow) bad.push('no id of the workflow'); if (time(e.from) !== time(d.from) || time(e.to) !== time(d.to)) bad.push('executions of another window');
  const ids = Object.keys(KINDS).flatMap((x) => (e[x] ?? []).map((y) => y.id)), used = new Set(), failed = [];
  for (const s of slots) { const due = time(s.due), mine = list.filter((y) => time(y.start) >= due - 5000 && time(y.start) < due + 2 * M); mine.forEach((y) => used.add(y)); if (mine.length !== 1) { bad.push(`${at(s)}: ${mine.length} executions`); continue; }
    const [y] = mine, row = s.rows.length === 1 ? s.rows[0] : null; if (y.status !== 'success') failed.push(at(s)); if (!row) continue; // a missing or second row has a check of its own
    if (k === 'scan') { if (typeof row.execution !== 'string' || row.execution !== y.id) bad.push(`${at(s)}: the scan is of another execution`); } else if (!(time(row.start) >= time(y.start) - 5000 && time(row.start) <= time(y.end) + 5000)) bad.push(`${at(s)}: the row is of another execution`); }
  for (const y of list) { const name = `execution ${y.id ?? 'without id'}`; if (typeof y.id !== 'string' || !y.id || ids.filter((x) => x === y.id).length !== 1) bad.push(`${name}: no id of its own`); if (y.workflow !== flow) bad.push(`${name}: another workflow`); if (y.mode !== 'trigger') bad.push(`${name}: not started by the schedule`); if (!used.has(y)) bad.push(`${name}: outside the schedule`); }
  return { bad, failed };
}
export function day(d, { executions, notes = {} } = {}) {
  const rules = dayRules(d.from), c = [], add = (...a) => c.push(explained(judge(rules, ...a), notes[a[0]])), good = { scan: ['COMPLETE', 'OK', 'NO_SIGNALS'], monitor: ['OK', 'EMPTY'], skipped: ['OK', 'EMPTY'] }, slow = { scan: 10 * M, monitor: 5 * M, skipped: 5 * M };
  const span = [(time(d.to) - time(d.from)) / H, (time(d.now) - time(d.to)) / H]; c.push({ ...judge(rules, 'window', 'a full day that has ended', span, { actual: `${d.from} to ${d.to}` }), ...(!rules.window(span) && { result: 'NOT PROVEN' }) }); add('plan', '8 scans and 24 Monitor in the plan', d.plan ? [d.plan.scan, d.plan.monitor] : null, { actual: JSON.stringify(d.plan) });
  for (const k of Object.keys(KINDS)) {
    const s = d[k] ?? [], list = (id, name, f) => { const v = s.filter(f).map((x) => x.due.slice(11, 16)); add(`${k}.${id}`, `${k}: ${name}`, v, { actual: v.join(' ') || 'none' }); }; const due = s.map((x) => time(x.due) > 0 ? new Date(time(x.due)).toISOString() : String(x.due)).sort(), want = planned(k, d.from), odd = [...due.filter((x, i) => !want.includes(x) || due.indexOf(x) !== i), ...want.filter((x) => !due.includes(x)).map((x) => `no ${x}`)];
    add(`${k}.slots`, `${k}: ${KINDS[k]} slots, at the minutes of the schedule`, due, { actual: `${due.length} slots${odd.length ? `, not as planned: ${odd.slice(0, 5).join(' ')}` : ''}` });
    list('missing', 'missing', (x) => !x.rows.length); list('twice', 'twice', (x) => x.rows.length > 1); list('clean', 'finished without errors', (x) => x.rows.length && !x.rows.every((r) => good[k].includes(r.status) && !(r.errors > 0) && r.end)); list('on_time', 'started on time', (x) => x.rows.some((r) => !(time(r.start) - time(x.due) <= 1 * M && time(r.start) >= time(x.due) - 5000))); list('duration', 'not slow', (x) => x.rows.some((r) => r.end && time(r.end) - time(r.start) > slow[k]));
    const e = match(k, s, executions, d); add(`${k}.executions`, `${k}: one execution in n8n for each slot, no other`, e?.bad ?? null, { actual: e ? e.bad.slice(0, 5).join('; ') || `${executions[k].length} executions` : 'not given' }); add(`${k}.success`, `${k}: the executions ended as success`, e?.failed ?? null, { actual: e ? e.failed.join(' ') || 'all' : 'not given' });
  }
  add('other_scans', 'no scan outside the plan', d.other_scans); const calls = (d.scan ?? []).flatMap((x) => x.rows).map((r) => [r.taapi, r.retries ?? 0]), sum = (i) => calls.reduce((a, x) => a + (x[i] ?? 0), 0);
  add('taapi', 'TAAPI: three requests for a scan, and separately the retries', calls.length ? calls : null, { actual: `${sum(0)} requests, of them ${sum(1)} retries` }); add('gaps', 'no DATA_GAP', d.gaps); add('paused', 'no pause', d.paused); add('delayed', 'delayed=false', d.delayed);
  const l = d.ledger ?? {}, money = [l.account, l.positions, l.report]; c.push({ ...judge(rules, 'ledger', 'account, positions and report agree', money, { actual: money.every((x) => decimal(x) !== null) ? rules.ledger(money) ? 'the same amount' : 'different amounts' : 'an amount is missing or is not exact text' }) });
  return { result: summary(c), checks: c, from: d.from, to: d.to, period: d.period, workflows: executions?.workflows ?? null, synthetic: d.synthetic !== false };
}
export function period(dir, days) {
  const read = (f) => { try { return JSON.parse(readFileSync(join(dir, f), 'utf8')); } catch { return null; } }, files = existsSync(dir) ? readdirSync(dir).filter((f) => /^day-\d{4}-\d\d-\d\d\.json$/.test(f)).sort() : [], notes = read('notes.json') ?? {}, c = [];
  const list = files.map((f) => { const d = read(f); return d ? day(d, { executions: read(f.replace('day-', 'executions-')) ?? undefined, notes: notes.explained?.[f.slice(4, 14)] }) : null; }), starts = list.map((x) => time(x?.from)), row = starts.length > 0 && starts.every((x, i) => x > 0 && (!i || x - starts[i - 1] === 24 * H));
  const from = list[0]?.from ?? '', to = list.at(-1)?.to ?? '', n = Math.max(days, files.length), rules = observationRules(starts[0] > 0 ? from : '2000-01-01T00:00:00Z', n), add = (...a) => c.push(judge(rules, ...a));
  add('days', `${days} days in a row`, files.length >= days && row ? files.length : null, { actual: `${files.length} days${row ? '' : ', with a hole'}` }); const who = [...new Set(list.map((x) => JSON.stringify([x?.period, x?.workflows])))]; add('one', 'one period and the same workflows', who.length && list.every((x) => x?.period && x.workflows) ? who : null, { actual: who.length });
  list.forEach((x, i) => { const id = `day.${x && starts[i] > 0 ? new Date(starts[i]).toISOString() : files[i]}`, left = x?.checks.filter((y) => y.result !== 'PASS') ?? [], ok = x?.checks.filter((y) => y.explained) ?? []; c.push({ id, name: files[i].slice(4, 14), value: x?.result ?? null, result: x?.result ?? 'NOT PROVEN', actual: x ? [...left.map((b) => `${b.name}: ${b.actual}`), ...ok.map((b) => `explained: ${b.name}`)].join('; ') || 'clean' : 'unreadable' }); });
  let samples = []; try { samples = readFileSync(join(dir, 'samples.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l)); } catch { /* counted below */ } const r = resources(samples, { hours: n * 24, planned: notes.restarts ?? [] }); c.push(...r.checks.map((x) => ({ ...x, id: `resources.${x.id}`, name: `resources: ${x.name}` })));
  const lag = r.from && row ? [(time(r.from) - starts[0]) / M, (time(to) - time(r.to)) / M] : null; c.push({ ...judge(rules, 'cover', 'the samples cover these days', lag, { actual: lag ? `${lag.map((x) => Math.max(0, x).toFixed(0)).join(' and ')} min without samples at the ends` : 'no samples' }), ...(!(lag && rules.cover(lag)) && { result: 'NOT PROVEN' }) });
  const restore = (notes.restores ?? []).filter((x) => /^OK restored .*from=offsite .*match=yes$/.test(x.result ?? '') && time(x.at) >= starts[0] && time(x.at) <= starts.at(-1) + 24 * H).length; add('restore', 'a restore of an off-site copy in these days', restore || null, { actual: restore }); add('api_errors', 'errors of the application', num(notes.api_errors) ? notes.api_errors : null, { actual: notes.api_errors ?? 'not given' });
  return { result: summary(c), checks: c, days: files.length, from, to, period: list[0]?.period, workflows: list[0]?.workflows ?? null, project: r.project ?? null, images: r.images ?? null, daily: list, synthetic: r.synthetic !== false || list.some((x) => x?.synthetic !== false) || !files.length };
}
export async function executions(s, from, to) {
  const key = readFileSync(s.n8n.key_file, 'utf8').trim(), r = { from, to, workflows: s.workflows }; for (const k of Object.keys(KINDS)) { const id = s.workflows[k]; r[k] = []; let cursor = ''; for (;;) { const a = await fetch(`${s.n8n.url}/api/v1/executions?workflowId=${id}&limit=100${cursor}`, { headers: { 'X-N8N-API-KEY': key } }); if (!a.ok) throw Error(`n8n: ${a.status}`); const j = await a.json(); r[k].push(...j.data.filter((x) => x.startedAt >= from && x.startedAt < to).map((x) => ({ id: String(x.id), workflow: x.workflowId, start: x.startedAt, end: x.stoppedAt, status: x.status, mode: x.mode }))); if (!j.nextCursor || j.data.at(-1)?.startedAt < from) break; cursor = `&cursor=${encodeURIComponent(j.nextCursor)}`; } } return r;
}
if (process.argv[1]?.endsWith('watch.mjs')) {
  const [mode, file, ...rest] = process.argv.slice(2), opt = (n) => { const i = rest.indexOf(n); return i < 0 ? undefined : rest[i + 1]; }, json = (f) => JSON.parse(readFileSync(f, 'utf8')); let r;
  try {
    if (mode === 'sample') console.log(JSON.stringify(sample(json(file)))); else if (mode === 'executions') console.log(JSON.stringify(await executions(json(file), new Date(rest[0]).toISOString(), new Date(rest[1]).toISOString())));
    else if (mode === 'resources' && Number(opt('--hours')) > 0) r = resources(readFileSync(file, 'utf8').trim().split('\n').map((l) => JSON.parse(l)), { hours: Number(opt('--hours')) });
    else if (mode === 'day') { const d = json(file); r = day(d, { executions: opt('--executions') && json(opt('--executions')), notes: opt('--notes') && json(opt('--notes')).explained?.[String(d.from).slice(0, 10)] }); } else if (mode === 'period' && Number(opt('--days')) > 0) r = period(file, Number(opt('--days')));
    else { console.error('usage: watch.mjs sample|resources|day|period|executions …, see the first lines of the file'); process.exit(2); }
  } catch (e) { console.error(`NOT PROVEN ${e.code ?? e.message}`); process.exit(3); }
  if (r) { if (rest.includes('--json')) console.log(JSON.stringify({ kind: { resources: 'resources', day: 'day', period: 'observation' }[mode], at: new Date().toISOString(), ...r })); else { for (const x of r.checks) if (x.result !== 'PASS' || rest.includes('--all')) console.log(`${x.result.padEnd(10)} ${x.name}: ${x.actual}`); console.log(`${r.result}${r.synthetic ? ' (SYNTHETIC: not a proof about the real system)' : ''}, ${r.checks.filter((x) => x.result === 'PASS').length} of ${r.checks.length} checks`); } process.exitCode = { PASS: 0, FAIL: 1 }[r.result] ?? 3; }
}
