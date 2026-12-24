// Made-up inputs for the tests of ops/: everything is complete and agrees, so that one change is one fault.
import { PREPARED, slots } from '../../ops/prepare.mjs';
import { REQUIRED } from '../../ops/evidence.mjs';
import { approvalLine, identity } from '../../ops/release.mjs';
import { day, LIMITS, resources } from '../../ops/watch.mjs';
import { createHash } from 'node:crypto';
export const H = 3_600_000, M = 60_000, MB = 1024 ** 2, GB = 1024 ** 3, T0 = Date.parse('2099-01-01T16:00:00Z'), iso = (t) => new Date(t).toISOString().replace('.000Z', 'Z'), date = (t) => iso(t).slice(0, 10), sha = 'a'.repeat(40), h64 = 'b'.repeat(64), copy = structuredClone, digest = (x) => createHash('sha256').update(x).digest('hex');
export const PROJECT = 'crypto-ai-prod', HOST = 'crypto.example.test', FLOW_IDS = { scanner: 'w-scan', monitor: 'w-monitor', skipped: 'w-skipped' }, WATCHED = { scan: 'w-scan', monitor: 'w-monitor', skipped: 'w-skipped' };
export const images = Object.fromEntries(['postgres', 'api', 'dashboard', 'backup'].map((k, i) => [k, `ghcr.io/x/${k}@sha256:${`${i}`.repeat(64)}`]));
export const P = { name: 'march_period', warmup_from: '2099-01-01T14:00:00Z', starts_at: '2099-01-01T16:00:00Z', scan_end: '2099-01-31T16:00:00Z', drain_end: '2099-02-04T16:00:00Z' };
export const signed = (r) => ({ ...r, approval: approvalLine(r) });
export const release = () => signed({ kind: 'release', at: '2099-01-01T00:00:00Z', synthetic: false, environment: 'operational', project: PROJECT, host: HOST, period: { ...P }, git_sha: sha, config_hash: 'c'.repeat(32), images: { ...images }, workflows: { scanner: 's1', monitor: 'm1', skipped: 'k1' } });
// Every five minutes; memory swings below the limits, the databases grow 5 MB a day, a backup every four hours.
export const series = (hours, from = T0) => Array.from({ length: hours * 12 + 1 }, (_, i) => { const t = from + i * 5 * M; return { at: iso(t), synthetic: false, project: PROJECT, connections: 6 + i % 4, database_bytes: 200 * MB + 5 * MB * (i / 288), disk_free: 60 * GB, memory_free: 5 * GB, health: { database: true, backup: 'OK' }, backup: { offsite: Math.floor(t / (4 * H)) * 4 * 3600, error: '' },
  containers: Object.fromEntries(Object.entries(LIMITS.memory).map(([k, mb]) => [k, { id: k, image: images[k], started: 's', restarts: 0, oom: 0, running: true, health: 'healthy', memory: mb * MB * (0.4 + i % 10 / 50), limit: mb * MB, cpu: 0.02 }])) }; });
export const oneDay = (from = T0) => { const row = (t, status, more) => ({ status, errors: 0, start: iso(t + 2000), end: iso(t + 20_000), ...more }), hours = Array.from({ length: 24 }, (_, i) => from + i * H); return { synthetic: false, period: P.name, from: iso(from), to: iso(from + 24 * H), now: iso(from + 24.5 * H), plan: { scan: 8, monitor: 24 }, other_scans: 0, gaps: 0, paused: 0, delayed: false, ledger: { account: '1003.21', positions: '1003.2100', report: '1003.21' }, counts: {},
  scan: hours.filter((t) => { const h = new Date(t).getUTCHours(); return h >= 8 && h % 2 === 0; }).map((t) => ({ due: iso(t + 2 * M), rows: [row(t + 2 * M, 'OK', { taapi: 3, retries: 0, execution: `scan-${t / H}` })] })), monitor: hours.map((t) => ({ due: iso(t + 5 * M), rows: [row(t + 5 * M, 'EMPTY')] })), skipped: hours.map((t) => ({ due: iso(t + 10 * M), rows: [row(t + 10 * M, 'OK')] })) }; };
// The executions in n8n that belong to the rows of a day.
export const runs = (d) => ({ from: d.from, to: d.to, workflows: { ...WATCHED }, ...Object.fromEntries(['scan', 'monitor', 'skipped'].map((k) => [k, d[k].flatMap((x) => x.rows.map((r) => ({ id: `${k}-${Math.floor(Date.parse(x.due) / H)}`, workflow: WATCHED[k], start: r.start, end: r.end, status: 'success', mode: 'trigger' })))])) });
export const env = () => ({ COMPOSE_PROJECT_NAME: PROJECT, ...Object.fromEntries(Object.entries(images).map(([k, v]) => [`IMAGE_${k.toUpperCase()}`, v])), DATA_CLASS: 'real', TEST_KEY: 'no', REQUIRE_OFFSITE: 'true', BACKUP_REMOTE: 'gdrive:crypto-ai/prod', BACKUP_DATABASES: 'crypto_app crypto_march_period', INTERNAL_BIND: '172.17.0.1:18081', PUBLIC_HOST: HOST });
export const night = (day, o = {}) => ({ result: 'PASS', simulated: false, started: `2027-01-${day}T22:40:00Z`, active_at_start: 0, inputs: { evening: digest(`evening ${day}`), morning: digest(`morning ${day}`) }, ...o });
export const matrix = () => ({ criteria: Object.entries(REQUIRED).flatMap(([id, kinds]) => kinds.map((kind) => ({ id, kind, criterion: 'x', command: 'tests/migration/run.sh', sha, fixture: 'f', expected: '0', actual: '0', data: kind === 'C' ? 'synthetic' : 'real', method: 'PASS', status: 'PASS', outstanding: '' }))) });
export const NOW = Date.parse('2099-01-01T12:00:00Z');
// The last line of ops/recover.sh.
export const recovered = (required = ['crypto_app', 'crypto_tech3_2026_12', 'crypto_test_stopped'], restored = required, n = restored.length, set = '20981228T000000Z') => `OK recovered set=${set} databases=${n} archive=${h64} required=${required.join()} restored=${restored.join()}`;
const left = { QUEUED: 0, PENDING: 0, OPEN: 0, AMBIGUOUS: 0 }, pass = { result: 'PASS' }, NUMBERS = { disk: 60 * GB, memory: 5 * GB };
const counted = () => { const n = slots(Date.parse(P.starts_at), Date.parse(P.scan_end)); return [n.scan, n.monitor, n.scan, n.monitor]; };
const measured72 = resources(series(73, NOW - 103 * H), { hours: 72 });
export const measured = (r) => Object.fromEntries(Object.entries(identity(r)).filter(([k]) => !k.startsWith('workflow_')));
// What the gate reads before the start.
export const inputs = (now = NOW) => { const at = (h) => iso(now - h * H), base = (kind, h) => ({ kind, at: at(h), synthetic: false }), r = { ...release(), at: at(48) }; return {
  export: { ...base('export', 400), period: 'tech3_2026_12', sums: h64, copies: 2, confirmed_at: at(399), left: '', decision: '', facts: { main: { ...left }, skipped: { ...left }, skip_waiting: 0, gaps: 0, paused: 0, unfinished: 0, main_drained: true, skipped_drained: true } }, archive: { ...base('archive', 390), period: 'tech3_2026_12', archive_sha: h64, reports: 8, ...pass }, audit: { ...base('audit', 200), audit: 'A3', result: 'ACCEPTED', archive_sha: h64, revision: sha },
  backup: { ...base('backup', 20), restore: 'OK restored set=20990101T000000Z from=offsite tables=61 match=yes', guard: 'OK ready class=real' }, release: r, prepared: { ...base('prepared', 5), ...pass, period: P.name, measured: measured(r), checks: Object.keys(PREPARED).map((id) => ({ id, name: id, value: id === 'slots' ? counted() : NUMBERS[id] ?? true, ...pass })) }, resources: { ...base('resources', 30), ...copy(measured72) },
  recovery: { ...base('recovery', 100), ...pass, from: 'offsite', application_seconds: 900, recovered: recovered() }, visual: { ...base('visual', 100), result: 'APPROVED' }, workflows: workflows(now) }; };
export const workflows = (now, status = 'PLANNED', on = ['old scanner', 'old monitor']) => ({ kind: 'workflows', at: iso(now - 0.2 * H), synthetic: false, period: P.name, status, dashboard: 'OK', ids: { ...FLOW_IDS }, versions: { scanner: 's1', monitor: 'm1', skipped: 'k1' }, active: Object.fromEntries(['old scanner', 'old monitor', 'scanner', 'monitor', 'skipped'].map((k) => [k, on.includes(k)])) });
export const report = (kind, t, x) => ({ kind, at: iso(t), ...x });
export const firstDay = (d = oneDay()) => day(d, { executions: runs(d) });
