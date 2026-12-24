// M7-04 and the way back: the order in which the workflows of the old and of the new system are published and stopped.
//   node ops/cutover.mjs check    <plan.json> [--json]                 reads only: who is active, versions, period, Dashboard
//   node ops/cutover.mjs start    <plan.json> [--until <step>] [--execute]
//   node ops/cutover.mjs rollback <plan.json> [--execute]              the way out after a failure: needs no decision, starts nothing old
//   node ops/cutover.mjs history  <plan.json> --json                   what was done, when and under which decision, for ops/gate.mjs finish
// Without --execute nothing is changed and the next step is printed. The same command is repeated after WAIT or after an interruption:
// what was done is read from n8n and from the register, never from the journal.
// Exit: 0 done, 1 refused or failed, 4 WAIT (not an error: repeat later). Prints ids of workflows, never names, addresses or keys.
import { execFileSync } from 'node:child_process';
import { appendFileSync, readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { approved } from '../n8n/tools/build.mjs';
import { permit } from './gate.mjs';
import { checkout, DATES, differs, FLOWS, running, SERVICES } from './release.mjs';
import { strict, text } from '../n8n/tools/lib.mjs';
export const STEPS = ['allowed', 'dashboard', 'workflows', 'old_off', 'warmup', 'prepare_on', 'monitor_proven', 'activate', 'record', 'scanner_on', 'verify'];
const KINDS = FLOWS, MARK = /taapi\.io|fapi\.binance\.com|\/internal\/v1\/|crypto_b2_control|crypto_b4_receipts|crypto_skip/, H = 3_600_000, M = 60_000;
class Refused extends Error {} class Wait extends Error {}
const no = (why) => { throw new Refused(why); }, wait = (why) => { throw new Wait(why); };

export class Cutover {
  constructor(plan, { execute = false, log = console.log } = {}) {
    this.p = plan; this.execute = execute; this.print = log;
    for (const k of ['environment', 'period', 'journal']) if (typeof plan[k] !== 'string' || !plan[k]) no(`the plan has no ${k}`);
    if (!/^[a-z][a-z0-9_]{2,40}$/.test(plan.period)) no('the name of the period'); if (!['isolated', 'operational'].includes(plan.environment)) no('the environment is isolated or operational');
    const all = [...KINDS.map((k) => plan.new?.[k]), plan.old?.scanner, plan.old?.monitor]; if (all.some((x) => !x?.id || !x?.versionId)) no('the plan needs the id and the version of five workflows');
    if (new Set(all.map((x) => x.id)).size !== 5) no('one workflow is named twice in the plan');
    this.key = readFileSync(plan.n8n.key_file, 'utf8').trim(); this.token = readFileSync(plan.api.token_file, 'utf8').trim();
  }
  say(step, result, detail) { this.print(`${result.padEnd(8)} ${step}${detail ? ` — ${detail}` : ''}`); if (this.execute) appendFileSync(this.p.journal, `${JSON.stringify({ at: new Date().toISOString(), environment: this.p.environment, period: this.p.period, step, result, detail })}\n`); }
  async n8n(method, path, body) {
    const r = await fetch(`${this.p.n8n.url}/api/v1${path}`, { method, headers: { 'X-N8N-API-KEY': this.key, 'content-type': 'application/json' }, body: body && JSON.stringify(body), signal: AbortSignal.timeout(20_000) });
    if (!r.ok) no(`n8n ${method} ${path.split('?')[0]}: ${r.status}`); return r.json();
  }
  get(x) { return this.n8n('GET', `/workflows/${x.id}`); }
  sql(db, q) { const [c, ...a] = this.p.run.psql; return execFileSync(c, [...a, '-XqAt', '-v', 'ON_ERROR_STOP=1', '-d', db, '-c', q], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim(); }
  call(name, ...more) { const [c, ...a] = this.p.run[name]; try { return execFileSync(c, [...a, ...more], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim(); } catch (e) { no(`${name} ${more[0]}: ${`${e.stderr ?? ''}`.split('\n').filter((l) => /^(ERROR|REFUSED|FAIL)/.test(l)).join('; ') || `exit ${e.status}`}`); } }
  status() { return this.sql('crypto_app', `select coalesce((select status from crypto_app.periods where name='${this.p.period}'),'NONE')`); }
  // The configuration in the database of the period now, with the fingerprint that db/period.sh uses.
  config() { return this.sql(`crypto_${this.p.period}`, readFileSync(new URL('../db/config_hash.sql', import.meta.url), 'utf8')); }
  facts() { return JSON.parse(this.sql(`crypto_${this.p.period}`, `select jsonb_build_object('now',(extract(epoch from (api.period()->>'now')::timestamptz)*1000)::bigint,'warmup',(select extract(epoch from warmup_from)::bigint*1000 from ops.period),'start',(select extract(epoch from starts_at)::bigint*1000 from ops.period),
    'monitor',(select coalesce(jsonb_agg(jsonb_build_object('slot',extract(epoch from scheduled_for)::bigint*1000,'status',status,'errors',errors,'done',finished_at is not null) order by scheduled_for),'[]') from (select * from crypto_b5.paper_monitor_runs where not probe order by started_at desc limit 48) x),
    'skipped',(select coalesce(jsonb_agg(jsonb_build_object('slot',extract(epoch from scheduled_for)::bigint*1000,'status',status,'done',finished_at is not null) order by scheduled_for),'[]') from (select * from crypto_skip.paper_monitor_runs order by started_at desc limit 48) x),
    'delayed',(select delayed from crypto_b7.paper_health_v where run_id='b4'),'scans',(select count(*) from crypto_b4.scan_cycles))`)); }
  // Workflows are changed only when none of the three schedules is near.
  calm() { const m = Math.floor(this.facts().now / M) % 60; if (m < 15 || m > 57) wait(`minute ${m}: nothing is published between minutes 58 and 15`); }
  async publish(kind) { const x = this.p.new[kind]; if (kind === 'scanner' && (await this.get(this.p.old.scanner)).active) no('the old Scanner is active'); await this.n8n('POST', `/workflows/${x.id}/publish`, { versionId: x.versionId }); const w = await this.get(x); if (!w.active || w.activeVersionId !== x.versionId) no(`${kind}: another version is published`); }
  async stop(x) { try { await this.n8n('POST', `/workflows/${x.id}/unpublish`); } catch (e) { if ((await this.get(x)).active) throw e; } if ((await this.get(x)).active) no(`workflow ${x.id} is still active`); } // a lost answer is checked, not trusted
  async active() { const out = []; let cursor = ''; do { const r = await this.n8n('GET', `/workflows?active=true&limit=100${cursor}`); out.push(...r.data); cursor = r.nextCursor ? `&cursor=${encodeURIComponent(r.nextCursor)}` : ''; } while (cursor); return out; }

  // Every workflow of the plan is the approved one, and no other active workflow touches this system.
  async workflows() {
    const old = [this.p.old.scanner, this.p.old.monitor], ids = new Set([...old, ...KINDS.map((k) => this.p.new[k])].map((x) => x.id)), state = {};
    for (const [k, x] of Object.entries(this.p.old)) { const w = await this.get(x); if (w.versionId !== x.versionId && w.activeVersionId !== x.versionId) no(`old ${k}: another version`); state[`old ${k}`] = !!w.active; }
    for (const k of KINDS) { const x = this.p.new[k], w = await this.get(x); if (w.versionId !== x.versionId) no(`${k}: another version`); if (w.active && w.activeVersionId !== x.versionId) no(`${k}: another version is published`);
      const d = strict(approved(k, this.p.api.workflow_url), w, { active: !!w.active }); if (d.length) no(`${k} differs from the approved workflow: ${d.slice(0, 5).join('; ')}`); state[k] = !!w.active; }
    const foreign = (await this.active()).filter((w) => !ids.has(w.id) && MARK.test(JSON.stringify(w.nodes))); if (foreign.length) no(`other active workflows use this system: ${foreign.map((w) => w.id).join(', ')}`);
    if (state['old scanner'] && state.scanner) no('BOTH SCANNERS ARE ACTIVE: stop them by hand and find out why'); return state;
  }
  async dashboard() {
    const { origin, check } = this.p.public; if (!/^https:\/\//.test(origin)) no('the Dashboard has no HTTPS address'); if (check) this.call('dashboard');
    else { const page = await fetch(`${origin}/`, { redirect: 'manual' }), s = await fetch(`${origin}/api/session`), i = await fetch(`${origin}/internal/v1/period`, { headers: { authorization: `Bearer ${this.token}` } }); if (page.status !== 200 || !(await page.text()).includes('id="root"')) no('the new Dashboard does not answer'); if (s.status !== 401) no('the API does not answer behind the Dashboard'); if (/warmup_from|NO_LIVE_PERIOD/.test(await i.text())) no('the internal API is public'); }
  }
  allowed() {
    const kind = this.sql('crypto_app', 'select kind from crypto_app.environment'); if (kind !== this.p.environment) no(`this server is ${kind || 'not declared'}, the plan is for ${this.p.environment}`);
    if (kind === 'isolated') return; // local simulations
    // F67-01, F67-07: the decision and the approval are about this plan, this register and the images that run now.
    const row = JSON.parse(this.sql('crypto_app', `select coalesce((select to_jsonb(p) from crypto_app.periods p where name='${this.p.period}'),'{}')`)), at = (x) => new Date(Date.parse(x) || 0).toISOString().replace('.000Z', 'Z'); let host = ''; try { host = new URL(this.p.public.origin).hostname; } catch { /* refused as another host */ }
    const actual = { environment: kind, project: this.p.project, host, period: this.p.period, ...Object.fromEntries(DATES.map((k) => [k, at(row[k])])), git_sha: row.git_sha, config_hash: row.config_hash, ...Object.fromEntries(SERVICES.map((k) => [`image_${k}`, this.p.images?.[k]])), ...Object.fromEntries(KINDS.map((k) => [`workflow_${k}`, this.p.new[k].versionId])) };
    const g = permit('start', this.p.gate, this.p.approval, actual); if (!g.ok) no(g.why); const other = differs(g.release, { git_sha: checkout(), config_hash: this.config(), ...running(this.p.project) }); if (other.length) no(`what is here is not what was approved: ${other.join()}`); this.approved = g.release.config_hash;
  }
  // A slot counts only when the database has its row and n8n has its execution, started by the schedule.
  async proven() {
    const f = this.facts(), last = f.monitor.at(-1); if (f.scans) no('there is a scan before the activation');
    const runs = async (k) => (await this.n8n('GET', `/executions?workflowId=${this.p.new[k].id}&limit=100`)).data;
    if (!last?.done) wait('no Monitor has finished yet; the next one is at minute 05'); if (!['OK', 'EMPTY'].includes(last.status) || last.errors !== 0) no(`the last Monitor ended as ${last.status} with ${last.errors} errors`);
    if (f.delayed !== false) no('the Monitor is delayed');
    const s = f.skipped.at(-1); if (!s?.done) wait('SKIPPED has not finished yet; the next one is at minute 10'); if (!['OK', 'EMPTY'].includes(s.status)) no(`the last SKIPPED ended as ${s.status}`);
    for (const [k, row, minute] of [['monitor', last, 5], ['skipped', s, 10]]) { if (row.slot === null || Math.floor(row.slot / M) % 60 !== minute || row.slot < f.warmup) no(`${k}: the row has no slot of the schedule`); const e = (await runs(k)).filter((x) => { const d = Date.parse(x.startedAt) - row.slot; return d > -5_000 && d < 5 * M; }); if (e.length !== 1 || e[0].mode !== 'trigger' || e[0].status !== 'success') no(`${k}: ${e.length} executions in n8n for the slot of the row`); }
    if (f.now - last.slot > 70 * M) no('the last Monitor is older than one hour');
  }
  // F67-03: the log of the register and the journal of ops/routing.sh. Each action carries the sha256 of the decision that allowed it.
  history() {
    const names = { PLANNED: 'cancel', WARMUP: 'warmup', ACTIVE: 'activate', DRAINING: 'drain', CLOSED: 'close', ARCHIVED: 'archive', ABORTED: 'abort' }, sha = (t) => /^decision ([0-9a-f]{64})$/.exec(t ?? '')?.[1] ?? null;
    const log = JSON.parse(this.sql('crypto_app', `select coalesce(jsonb_agg(jsonb_build_object('at',to_char(at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'),'from',from_status,'to',to_status,'note',note) order by id),'[]') from crypto_app.period_log where name='${this.p.period}'`)).map((x) => ({ action: x.from === null && x.to === 'PLANNED' ? 'create' : names[x.to] ?? x.to, at: x.at, decision: sha(x.note) }));
    let lines = []; try { lines = readFileSync(this.p.journal, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l)); } catch (e) { if (e.code !== 'ENOENT') no('the journal is not readable'); }
    return { kind: 'history', at: new Date().toISOString(), synthetic: this.p.environment !== 'operational', period: this.p.period, actions: [...log, ...lines.filter((x) => ['switch', 'restore'].includes(x.action)).map((x) => ({ action: x.action, at: x.at, decision: x.decision ?? null }))] };
  }
  hashes() { return Object.fromEntries(KINDS.map((k) => [k, { ...this.p.new[k], sha256: createHash('sha256').update(text(approved(k, 'http://api.example:8081'))).digest('hex') }])); }

  async start(until = 'verify') {
    if (!STEPS.includes(until)) no(`unknown step; one of ${STEPS.join(' ')}`); let state, status;
    const act = async (step, done, change, what) => { if (done) return this.say(step, 'DONE', 'nothing to change'); if (!this.execute) { this.say(step, 'WOULD', what); wait(`dry run: stopped before ${step}`); } await change(); this.say(step, 'OK', what); };
    for (const step of STEPS) {
      if (['allowed', 'dashboard'].includes(step)) { await this[step](); this.say(step, 'OK'); }
      if (step === 'workflows') { state = await this.workflows(); status = this.status(); if (!['PLANNED', 'WARMUP', 'ACTIVE'].includes(status)) no(`the period is ${status}`); if (state.scanner && status !== 'ACTIVE') no('the new Scanner is active before its period: rollback'); this.say(step, 'OK', `period ${status}`); }
      if (step === 'old_off') await act(step, !state['old scanner'] && !state['old monitor'], async () => { this.calm(); for (const k of ['scanner', 'monitor']) await this.stop(this.p.old[k]); }, 'the old Scanner, then the old Monitor, are unpublished');
      if (step === 'warmup') await act(step, status !== 'PLANNED', async () => { this.call('period', 'warmup', this.p.period); status = this.status(); }, 'PLANNED → WARMUP');
      if (step === 'prepare_on') await act(step, state.monitor && state.skipped, async () => { this.calm(); for (const k of ['monitor', 'skipped']) if (!state[k]) await this.publish(k); }, 'the new Monitor and SKIPPED are published');
      if (step === 'monitor_proven') { if (status === 'ACTIVE') this.say(step, 'DONE', 'the period is active'); else { await this.proven(); this.say(step, 'OK'); } }
      if (step === 'activate') await act(step, status === 'ACTIVE', async () => { this.call('period', 'activate', this.p.period); status = this.status(); if (status !== 'ACTIVE') no(`the period is ${status}`); }, 'WARMUP → ACTIVE');
      if (step === 'record') { const h = JSON.stringify(this.hashes()), i = JSON.stringify(this.p.images ?? {}), same = this.sql('crypto_app', `select workflows='${h}'::jsonb and images='${i}'::jsonb from crypto_app.periods where name='${this.p.period}'`) === 't'; await act(step, same, async () => { this.sql('crypto_app', `update crypto_app.periods set workflows='${h}',images='${i}' where name='${this.p.period}' and status='ACTIVE'`); }, 'versions of the workflows and images in the register'); }
      if (step === 'scanner_on') await act(step, state.scanner, async () => { this.calm(); state = await this.workflows(); if (state['old scanner'] || state['old monitor']) no('an old workflow is active again'); if (!state.monitor || !state.skipped) no('the Monitor or SKIPPED was stopped'); if (this.facts().delayed !== false) no('the Monitor is delayed'); if (this.status() !== 'ACTIVE') no('the period is not ACTIVE'); if (this.approved && this.config() !== this.approved) no('the configuration was changed after the check'); await this.publish('scanner'); }, 'the new Scanner is published');
      if (step === 'verify') { const s = await this.workflows(), on = Object.entries(s).filter(([, a]) => a).map(([k]) => k).sort().join(); if (on !== 'monitor,scanner,skipped') no(`active: ${on || 'none'}`); this.say(step, 'OK', 'exactly three workflows are active'); }
      if (step === until) return;
    }
  }
  // 1 stop the new workflows, 2 keep and dump the new database, 3 the old Dashboard, 4 the evidence stays, 5 the owner decides. Nothing old is started.
  async rollback() {
    const kind = this.sql('crypto_app', 'select kind from crypto_app.environment'); if (kind !== this.p.environment) no(`this server is ${kind || 'not declared'}, the plan is for ${this.p.environment}`);
    const list = KINDS.map((k) => this.p.new[k]); if (!this.execute) { for (const w of ['unpublish the new Scanner, Monitor and SKIPPED', 'dump of the new database; it is not deleted', 'the old Dashboard gets the address again', 'nothing old is published; the owner decides about the period']) this.say('rollback', 'WOULD', w); return; }
    const failed = []; for (const x of list) try { await this.stop(x); } catch (e) { failed.push(`${x.id}: ${e.message}`); } // one failure does not leave the others running
    if (failed.length) no(`still active or unknown, repeat or stop by hand: ${failed.join('; ')}`); this.say('new_off', 'OK', 'Scanner, Monitor and SKIPPED are unpublished');
    for (let i = 0; ; i++) { const run = (await Promise.all(list.map((x) => this.n8n('GET', `/executions?workflowId=${x.id}&status=running&limit=10`)))).flatMap((r) => r.data); if (!run.length) break; if (i > 90) wait('an execution is still running'); await new Promise((ok) => setTimeout(ok, 1000)); }
    const status = this.status(); let left = status; if (status === 'WARMUP' && this.facts().scans === 0) { this.call('period', 'cancel', this.p.period); left = this.status(); } this.say('period', 'OK', `${status} → ${left}; the database stays`);
    if (!['NONE'].includes(status)) this.say('dump', 'OK', this.call('dump', this.p.period).split('\n').at(-1));
    this.call('routing', 'restore', '--execute'); this.say('routing', 'OK', 'the old Dashboard has the address');
    const old = await Promise.all([this.p.old.scanner, this.p.old.monitor].map(async (x) => (await this.get(x)).active)); this.say('decision', 'OPEN', `old workflows active: ${old.filter(Boolean).length}. ${left === 'ACTIVE' ? 'The period can only be ended with "period.sh abort" and a written decision.' : 'A new start is a new decision of the owner.'}`);
  }
}
if (process.argv[1]?.endsWith('cutover.mjs')) {
  const [mode, file, ...rest] = process.argv.slice(2), at = rest.indexOf('--until');
  try {
    if (!['check', 'start', 'rollback', 'history'].includes(mode) || !file || rest.some((x, i) => !['--execute', '--until', '--json'].includes(x) && i !== at + 1)) no('usage: cutover.mjs check|start|rollback|history <plan.json> [--until <step>] [--execute]');
    const c = new Cutover(JSON.parse(readFileSync(file, 'utf8')), { execute: rest.includes('--execute') && ['start', 'rollback'].includes(mode) });
    if (mode === 'rollback') await c.rollback(); else if (mode === 'history') console.log(JSON.stringify(c.history())); else if (mode === 'start') await c.start(at < 0 ? undefined : rest[at + 1]);
    else { const json = rest.includes('--json'); if (json) c.print = () => {}; const workflows = await c.workflows(), period = c.status(); c.say('period', 'IS', period); for (const [k, v] of Object.entries(workflows)) c.say(k, 'IS', v ? 'active' : 'not active'); await c.dashboard(); c.say('dashboard', 'OK');
      if (json) console.log(JSON.stringify({ kind: 'workflows', at: new Date().toISOString(), synthetic: c.p.environment !== 'operational', period: c.p.period, status: period, dashboard: 'OK', active: workflows, ids: Object.fromEntries(Object.entries(c.p.new).map(([k, x]) => [k, x.id])), versions: Object.fromEntries(Object.entries(c.p.new).map(([k, x]) => [k, x.versionId])) })); }
  } catch (e) { console.log(`${e instanceof Wait ? 'WAIT' : 'REFUSED'}  ${e instanceof Wait || e instanceof Refused ? e.message : `${e.name}: ${e.cause?.code ?? e.message.split('\n')[0]}`}`); process.exitCode = e instanceof Wait ? 4 : 1; }
}
