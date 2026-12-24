// M6-08, M7-06, M7-07: what is measured on the server and how it is judged. Reads only; writes nothing but its own output.
//   node ops/watch.mjs sample <settings.json>                         one line of JSON: memory, CPU, disk, connections, restarts, OOM, health, backup
//   node ops/watch.mjs resources <samples.jsonl> --hours 72           the samples against the limits
//   node ops/watch.mjs day <day.json> [--executions <n8n.json>]       one full day of the schedule (ops/day.sql), 8 scans, 24 Monitor, 24 SKIPPED
//   node ops/watch.mjs period <directory> --days 14                   day-*.json, samples.jsonl and notes.json together: the report of the observation
//   node ops/watch.mjs executions <settings.json> <from> <to>         start, end and status of the executions in n8n, for --executions
// Exit: 0 PASS, 1 FAIL, 3 NOT PROVEN (too little data, a gap, a file is missing). Synthetic data (a "synthetic": true anywhere) is never PASS for real use:
// the result says so and ops/gate.mjs refuses it.
import { execFileSync } from 'node:child_process';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
const H = 3_600_000, M = 60_000, MB = 1024 ** 2, GB = 1024 ** 3;
// deploy/compose.yaml and TECHNICAL_SPEC 9: limits of memory, 20 connections, 10 GB for everything, 20 GB free disk, 1.5 GB free memory.
export const LIMITS = { memory: { postgres: 512, api: 192, dashboard: 128, backup: 256 }, memoryShare: 0.85, cpu: { postgres: 1, api: 0.5, dashboard: 0.25, backup: 0.5 }, cpuShare: 0.8, connections: 15, disk: 10 * GB, growth: 50 * MB, diskFree: 20 * GB, memoryFree: 1.5 * GB, backupHours: 6, sampleGap: 15 * M };
const out = (list) => { const fail = list.filter((x) => x.result === 'FAIL'), open = list.filter((x) => x.result === 'NOT PROVEN'); return { result: fail.length ? 'FAIL' : open.length ? 'NOT PROVEN' : 'PASS', checks: list }; };
const check = (name, ok, actual) => ({ name, result: ok === null ? 'NOT PROVEN' : ok ? 'PASS' : 'FAIL', actual });
const num = (x) => typeof x === 'number' && Number.isFinite(x), pct = (list, p) => [...list].sort((a, b) => a - b)[Math.min(list.length - 1, Math.floor(list.length * p))];

export function sample(s) {
  const d = (...a) => execFileSync('docker', a, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim(), size = (t) => { const m = /^([\d.]+)\s*([kKMG]i?)?B$/.exec(t); return m ? Number(m[1]) * { k: 1e3, K: 1e3, M: 1e6, G: 1e9, Ki: 1024, Mi: MB, Gi: GB }[m[2]] || Number(m[1]) : null; };
  const r = { at: new Date().toISOString(), synthetic: s.synthetic === true, containers: {} };
  for (const k of Object.keys(LIMITS.memory)) try {
    const id = d('ps', '-aq', '--filter', `label=com.docker.compose.project=${s.project}`, '--filter', `label=com.docker.compose.service=${k}`), i = JSON.parse(d('inspect', id))[0];
    const [mem, cpu] = d('stats', '--no-stream', '--format', '{{.MemUsage}}|{{.CPUPerc}}', id).split('|'); let oom = 0; try { oom = Number(/oom_kill (\d+)/.exec(d('exec', id, 'sh', '-c', 'cat /sys/fs/cgroup/memory.events 2>/dev/null || cat /sys/fs/cgroup/memory/memory.oom_control'))[1]); } catch { oom = null; }
    r.containers[k] = { id: i.Id.slice(0, 12), started: i.State.StartedAt, running: i.State.Running, health: i.State.Health?.Status ?? null, restarts: i.RestartCount, oom: i.State.OOMKilled ? Math.max(1, oom ?? 1) : oom, memory: size(mem.split(' / ')[0]), limit: i.HostConfig.Memory, cpu: parseFloat(cpu) / 100 };
  } catch (e) { r.containers[k] = { error: String(e.message).split('\n')[0].slice(0, 80) }; }
  const pg = d('ps', '-q', '--filter', `label=com.docker.compose.project=${s.project}`, '--filter', 'label=com.docker.compose.service=postgres');
  try { const [c, b] = d('exec', pg, 'psql', '-U', 'postgres', '-h', '/var/run/postgresql', '-XAt', '-F', ' ', '-c', "select (select count(*) from pg_stat_activity where backend_type='client backend'),(select sum(pg_database_size(oid)) from pg_database)").split(' ').map(Number); r.connections = c; r.database_bytes = b; } catch { r.connections = r.database_bytes = null; }
  try { const health = JSON.parse(execFileSync('curl', ['--noproxy', '*', '-s', '-m', '5', s.healthz], { encoding: 'utf8' })); r.health = { database: health.database, backup: health.backup }; } catch { r.health = null; }
  try { const b = JSON.parse(d('exec', d('ps', '-q', '--filter', `label=com.docker.compose.project=${s.project}`, '--filter', 'label=com.docker.compose.service=backup'), 'cat', '/state/status.json')); r.backup = { offsite: b.last_offsite, error: b.error }; } catch { r.backup = null; }
  const df = execFileSync('df', ['-B1', '--output=avail', s.disk ?? '/'], { encoding: 'utf8' }).split('\n')[1]; r.disk_free = Number(df); r.memory_free = Number(/MemAvailable:\s+(\d+)/.exec(readFileSync('/proc/meminfo', 'utf8'))[1]) * 1024;
  return r;
}
export function resources(list, { hours, limits = LIMITS, planned = [] }) {
  list = [...list].sort((a, b) => Date.parse(a.at) - Date.parse(b.at)); const t = list.map((x) => Date.parse(x.at)); if (!list.length || t.some((x) => !(x > 0))) return out([check('samples', null, 'none')]);
  const span = (t.at(-1) - t[0]) / H, gap = Math.max(0, ...t.slice(1).map((x, i) => x - t[i])), c = [check(`${hours} h observed`, span >= hours ? true : null, `${span.toFixed(1)} h, ${list.length} samples`), check('no hole between the samples', gap <= limits.sampleGap ? true : null, `${(gap / M).toFixed(0)} min`)];
  const all = (name, get, good, show) => { const v = list.map(get), lost = v.filter((x) => !num(x)).length, ok = v.filter(num); c.push(check(name, ok.length && !good(ok) ? false : lost ? null : true, ok.length ? `${show(ok)}${lost ? `, ${lost} samples without a value` : ''}` : 'no value')); };
  for (const k of Object.keys(limits.memory)) {
    const x = (s) => s.containers?.[k] ?? {}, first = x(list[0]);
    all(`${k}: memory`, (s) => x(s).memory, (v) => Math.max(...v) <= limits.memory[k] * MB * limits.memoryShare, (v) => `${(Math.max(...v) / MB).toFixed(0)} of ${limits.memory[k]} MB`);
    all(`${k}: processor`, (s) => x(s).cpu, (v) => pct(v, 0.95) <= limits.cpu[k] * limits.cpuShare, (v) => `95 % of the samples up to ${pct(v, 0.95).toFixed(2)} of ${limits.cpu[k]}`);
    all(`${k}: killed for memory`, (s) => x(s).oom, (v) => Math.max(...v) === 0, (v) => Math.max(...v));
    c.push(check(`${k}: limit in force`, list.every((s) => x(s).limit === undefined ? false : x(s).limit === limits.memory[k] * MB), first.limit === undefined ? 'no value' : `${first.limit / MB} MB`));
    const starts = new Set(list.map((s) => `${x(s).id} ${x(s).started} ${x(s).restarts}`)).size - 1, allowed = planned.filter((p) => p.service === k && p.reason?.length >= 10).length; c.push(check(`${k}: restarts`, starts <= allowed, `${starts}, planned ${allowed}`));
    c.push(check(`${k}: running and healthy`, list.every((s) => x(s).running === true && x(s).health === 'healthy'), `${list.filter((s) => x(s).health !== 'healthy' || !x(s).running).length} bad samples`));
  }
  all('connections', (s) => s.connections, (v) => Math.max(...v) <= limits.connections, (v) => `up to ${Math.max(...v)} of 20`); all('size of the databases', (s) => s.database_bytes, (v) => Math.max(...v) < limits.disk, (v) => `${(Math.max(...v) / MB).toFixed(0)} MB`);
  if (span >= 24) all('growth in a day', (s) => s.database_bytes, (v) => (v.at(-1) - v[0]) / span * 24 <= limits.growth, (v) => `${((v.at(-1) - v[0]) / MB / span * 24).toFixed(1)} MB`); else c.push(check('growth in a day', null, 'less than 24 h'));
  all('free disk', (s) => s.disk_free, (v) => Math.min(...v) >= limits.diskFree, (v) => `${(Math.min(...v) / GB).toFixed(1)} GB`); all('free memory', (s) => s.memory_free, (v) => Math.min(...v) >= limits.memoryFree, (v) => `${(Math.min(...v) / GB).toFixed(1)} GB`);
  c.push(check('application and database answer', list.every((s) => s.health?.database === true), `${list.filter((s) => s.health?.database !== true).length} bad samples`));
  all('age of the off-site backup, hours', (s) => num(s.backup?.offsite) && s.backup.offsite > 0 ? Date.parse(s.at) / H - s.backup.offsite / 3600 : null, (v) => Math.max(...v) <= limits.backupHours && Math.min(...v) > -0.1, (v) => Math.max(...v).toFixed(1));
  c.push(check('backup without an error', list.every((s) => s.backup && s.backup.error === ''), [...new Set(list.map((s) => s.backup?.error).filter(Boolean))].join() || 'none')); return { ...out(c), hours: Number(span.toFixed(1)), synthetic: list.some((x) => x.synthetic !== false) };
}
export function day(d, { executions, retries = 3 } = {}) {
  const c = [], good = { scan: ['COMPLETE', 'OK', 'NO_SIGNALS'], monitor: ['OK', 'EMPTY'], skipped: ['OK', 'EMPTY'] }, late = { scan: 1 * M, monitor: 1 * M, skipped: 1 * M }, slow = { scan: 10 * M, monitor: 5 * M, skipped: 5 * M };
  const whole = Date.parse(d.to) - Date.parse(d.from) === 24 * H; c.push(check('a full day that has ended', whole && Date.parse(d.now) >= Date.parse(d.to) + 15 * M ? true : null, `${d.from} to ${d.to}`), check('8 scans and 24 Monitor in the plan', d.plan?.scan === 8 && d.plan?.monitor === 24, JSON.stringify(d.plan)));
  for (const [k, want] of [['scan', 8], ['monitor', 24], ['skipped', 24]]) {
    const s = d[k] ?? [], bad = (f) => s.filter(f).map((x) => x.due.slice(11, 16)), say = (l) => l.length ? l.join(' ') : 'none'; c.push(check(`${k}: ${want} slots`, s.length === want, s.length));
    const miss = bad((x) => !x.rows.length), twice = bad((x) => x.rows.length > 1), wrong = bad((x) => x.rows.length && !x.rows.every((r) => good[k].includes(r.status) && !(r.errors > 0) && r.end)), delay = bad((x) => x.rows.some((r) => Date.parse(r.start) - Date.parse(x.due) > late[k] || Date.parse(r.start) < Date.parse(x.due) - 5000)), long = bad((x) => x.rows.some((r) => r.end && Date.parse(r.end) - Date.parse(r.start) > slow[k]));
    c.push(check(`${k}: missing`, !miss.length, say(miss)), check(`${k}: twice`, !twice.length, say(twice)), check(`${k}: finished without errors`, !wrong.length, say(wrong)), check(`${k}: started on time`, !delay.length, say(delay)), check(`${k}: not slow`, !long.length, say(long)));
    if (executions) { const e = executions[k] ?? [], n = s.map((x) => e.filter((y) => Math.abs(Date.parse(y.start) - Date.parse(x.due)) < 2 * M).length), ok = e.every((y) => y.status === 'success' && y.mode === 'trigger'); c.push(check(`${k}: one execution in n8n for each slot, no other`, n.every((x) => x === 1) && e.length === want && ok, `${e.length} executions`)); } else c.push(check(`${k}: executions in n8n`, null, 'not given'));
  }
  c.push(check('no scan outside the plan', d.other_scans === 0, d.other_scans)); const rows = (d.scan ?? []).flatMap((x) => x.rows), taapi = rows.map((r) => r.taapi), r = rows.map((x) => x.retries ?? 0);
  c.push(check('TAAPI: three requests for a scan, and separately the retries', rows.length ? taapi.every(num) && rows.every((x) => x.taapi - (x.retries ?? 0) <= 3 && (x.retries ?? 0) <= retries) : null, `${taapi.reduce((a, b) => a + (b ?? 0), 0)} requests, of them ${r.reduce((a, b) => a + b, 0)} retries`), check('no DATA_GAP', d.gaps === 0, d.gaps), check('no pause', d.paused === 0, d.paused), check('delayed=false', d.delayed === false, String(d.delayed)));
  const l = d.ledger ?? {}, a = Number(l.account); c.push(check('account, positions and report agree', num(a) && Math.abs(a - Number(l.positions)) < 1e-9 && a === Number(l.report), num(a) ? `differences ${(a - Number(l.positions)).toExponential(1)} and ${a - Number(l.report)}` : 'no value')); return { ...out(c), from: d.from, synthetic: d.synthetic !== false };
}
export function period(dir, days) {
  const read = (f) => { try { return JSON.parse(readFileSync(join(dir, f), 'utf8')); } catch { return null; } }, files = existsSync(dir) ? readdirSync(dir).filter((f) => /^day-\d{4}-\d\d-\d\d\.json$/.test(f)).sort() : [], notes = read('notes.json') ?? {}, c = [];
  const list = files.map((f) => { const d = read(f); return d ? day(d, { executions: read(f.replace('day-', 'executions-')) }) : null; }), starts = list.map((x) => Date.parse(x?.from)), row = starts.length > 0 && starts.every((x, i) => !i || x - starts[i - 1] === 24 * H);
  c.push(check(`${days} days in a row`, files.length >= days && row ? true : null, `${files.length} days${row ? '' : ', with a hole'}`));
  list.forEach((x, i) => { const why = notes.explained?.[files[i].slice(4, 14)], bad = x?.checks.filter((y) => y.result !== 'PASS') ?? []; // an explanation covers a named failure of a source, never a double or missing slot, a gap or money
    const covered = bad.filter((b) => why?.[b.name]?.length >= 10 && /finished without errors|not slow|one execution in n8n|started on time/.test(b.name)); const left = bad.filter((b) => !covered.includes(b)); c.push(check(files[i].slice(4, 14), !x ? null : left.some((b) => b.result === 'FAIL') ? false : left.length ? null : true, x ? [...left.map((b) => `${b.name}: ${b.actual}`), ...covered.map((b) => `explained: ${b.name}`)].join('; ') || 'clean' : 'unreadable')); });
  let samples = []; try { samples = readFileSync(join(dir, 'samples.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l)); } catch { /* counted below */ } const r = resources(samples, { hours: days * 24, planned: notes.restarts ?? [] }); c.push(...r.checks.map((x) => ({ ...x, name: `resources: ${x.name}` })));
  const restore = (notes.restores ?? []).filter((x) => /^OK restored .*from=offsite .*match=yes$/.test(x.result ?? '') && Date.parse(x.at) >= starts[0] && Date.parse(x.at) <= starts.at(-1) + 24 * H); c.push(check('a restore of an off-site copy in these days', restore.length ? true : null, restore.length), check('errors of the application', num(notes.api_errors) ? notes.api_errors === 0 : null, notes.api_errors ?? 'not given'));
  return { ...out(c), days: files.length, synthetic: r.synthetic !== false || list.some((x) => x?.synthetic !== false) || !files.length };
}
export async function executions(s, from, to) {
  const key = readFileSync(s.n8n.key_file, 'utf8').trim(), r = {}; for (const [k, id] of Object.entries(s.workflows)) { r[k] = []; let cursor = ''; for (;;) { const a = await fetch(`${s.n8n.url}/api/v1/executions?workflowId=${id}&limit=100${cursor}`, { headers: { 'X-N8N-API-KEY': key } }); if (!a.ok) throw Error(`n8n: ${a.status}`); const j = await a.json(); r[k].push(...j.data.filter((x) => x.startedAt >= from && x.startedAt < to).map((x) => ({ start: x.startedAt, end: x.stoppedAt, status: x.status, mode: x.mode }))); if (!j.nextCursor || j.data.at(-1)?.startedAt < from) break; cursor = `&cursor=${encodeURIComponent(j.nextCursor)}`; } } return r;
}
if (process.argv[1]?.endsWith('watch.mjs')) {
  const [mode, file, ...rest] = process.argv.slice(2), opt = (n) => { const i = rest.indexOf(n); return i < 0 ? undefined : rest[i + 1]; }, json = (f) => JSON.parse(readFileSync(f, 'utf8')); let r;
  try {
    if (mode === 'sample') console.log(JSON.stringify(sample(json(file)))); else if (mode === 'executions') console.log(JSON.stringify(await executions(json(file), new Date(rest[0]).toISOString(), new Date(rest[1]).toISOString())));
    else if (mode === 'resources' && Number(opt('--hours')) > 0) r = resources(readFileSync(file, 'utf8').trim().split('\n').map((l) => JSON.parse(l)), { hours: Number(opt('--hours')) });
    else if (mode === 'day') r = day(json(file), { executions: opt('--executions') && json(opt('--executions')) }); else if (mode === 'period' && Number(opt('--days')) > 0) r = period(file, Number(opt('--days')));
    else { console.error('usage: watch.mjs sample|resources|day|period|executions …, see the first lines of the file'); process.exit(2); }
  } catch (e) { console.error(`NOT PROVEN ${e.code ?? e.message}`); process.exit(3); }
  if (r) { if (rest.includes('--json')) console.log(JSON.stringify({ kind: { resources: 'resources', day: 'day', period: 'observation' }[mode], at: new Date().toISOString(), ...r })); else { for (const x of r.checks) if (x.result !== 'PASS' || rest.includes('--all')) console.log(`${x.result.padEnd(10)} ${x.name}: ${x.actual}`); console.log(`${r.result}${r.synthetic ? ' (SYNTHETIC: not a proof about the real system)' : ''}, ${r.checks.filter((x) => x.result === 'PASS').length} of ${r.checks.length} checks`); } process.exitCode = { PASS: 0, FAIL: 1 }[r.result] ?? 3; }
}
