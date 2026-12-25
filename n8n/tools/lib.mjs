// Shared helpers for the workflow archive. No dependencies.
import { readFileSync } from 'node:fs';
export const read = f => JSON.parse(readFileSync(f, 'utf8'));
export const stable = v => Array.isArray(v) ? v.map(stable)
  : v && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map(k => [k, stable(v[k])])) : v;
export const text = v => JSON.stringify(stable(v));
export const PLACEHOLDER = '__SUPABASE_PROJECT_URL__';
const SUPABASE = /https:\/\/[a-z0-9]{20}\.supabase\.co/g;
// Everything that decides how a node runs. Position, ids and notes do not.
const RUN = ['name', 'type', 'typeVersion', 'parameters', 'credentials', 'disabled', 'onError', 'retryOnFail', 'maxTries',
  'waitBetweenTries', 'continueOnFail', 'alwaysOutputData', 'executeOnce'];
const SETTINGS = ['timezone', 'executionOrder', 'errorWorkflow', 'executionTimeout', 'saveDataErrorExecution', 'saveDataSuccessExecution',
  'saveManualExecutions', 'saveExecutionProgress', 'binaryMode', 'callerPolicy'];
export function sanitize(w) {
  w = w.workflow ?? w;
  const nodes = w.nodes.map(n => {
    const o = {};
    for (const k of RUN) if (n[k] !== undefined) o[k] = n[k];
    for (const k of ['notes', 'notesInFlow']) if (n[k] !== undefined) o[k] = n[k];
    if (n.credentials) o.credentials = Object.fromEntries(Object.entries(n.credentials).map(([k, v]) => [k, { name: v.name }]));
    o.position = n.position;
    return o;
  });
  const settings = Object.fromEntries(SETTINGS.filter(k => w.settings?.[k] !== undefined).map(k => [k, w.settings[k]]));
  return JSON.parse(JSON.stringify({ name: w.name, settings, nodes, connections: w.connections }).replace(SUPABASE, PLACEHOLDER));
}
const isTrigger = n => !n.disabled && /trigger$/i.test(n.type);
export function reachable(w) {
  const seen = new Set(), q = w.nodes.filter(isTrigger).map(n => n.name);
  while (q.length) {
    const k = q.pop();
    if (seen.has(k)) continue;
    seen.add(k);
    for (const outs of Object.values(w.connections[k] ?? {})) for (const out of outs) for (const e of out ?? []) q.push(e.node);
  }
  return seen;
}
export function subset(w, keep) {
  const connections = {};
  for (const [k, v] of Object.entries(w.connections)) if (keep.has(k)) connections[k] = v;
  return { ...w, nodes: w.nodes.filter(n => keep.has(n.name)), connections };
}
// Node references such as $('Name') that a node expects to exist.
export const references = n => [...JSON.stringify(n.parameters ?? {}).matchAll(/\$\((?:'|\\")((?:[^'"\\]|\\.)+?)(?:'|\\")\)/g)].map(m => m[1]);
export function compare(a, b) {
  const out = [], A = new Map(a.nodes.map(n => [n.name, n])), B = new Map(b.nodes.map(n => [n.name, n]));
  if (A.size !== a.nodes.length || B.size !== b.nodes.length) out.push({ kind: 'DUPLICATE_NAME', node: '*' });
  for (const k of A.keys()) if (!B.has(k)) out.push({ kind: 'REMOVED', node: k });
  for (const k of B.keys()) if (!A.has(k)) out.push({ kind: 'ADDED', node: k });
  for (const [k, x] of A) {
    const y = B.get(k);
    if (y) for (const f of RUN) if (text(x[f] ?? null) !== text(y[f] ?? null)) out.push({ kind: 'CHANGED', node: k, field: f });
  }
  for (const k of new Set([...Object.keys(a.connections), ...Object.keys(b.connections)]))
    if (text(a.connections[k] ?? {}) !== text(b.connections[k] ?? {})) out.push({ kind: 'CONNECTION', node: k });
  if (text(a.settings) !== text(b.settings)) out.push({ kind: 'SETTINGS', node: '*' });
  return out;
}
// An export of n8n against the approved file, field by field. Only what n8n itself adds is left out, by name: the numbers and dates of its database,
// the id of a node, the id of the web address of a Wait node, the id of a credential. A field that is not known here is a difference, not something to skip.
const MADE_BY_N8N = ['id', 'createdAt', 'updatedAt', 'versionId', 'activeVersionId', 'activeVersion', 'versionCounter', 'versionMetadata', 'triggerCount', 'sourceWorkflowId', 'parentFolder', 'homeProject', 'shared',
  'sharedWithProjects', 'usedCredentials', 'scopes', 'checksum', 'tags', 'meta', 'nodeGroups', 'description'];
const EMPTY = ['pinData', 'staticData']; // data that would change a run: allowed only when there is none
export function strict(approved, exported, { active = false } = {}) {
  const w = structuredClone(exported?.workflow ?? (Array.isArray(exported) && exported.length === 1 ? exported[0] : exported)), out = [], note = (where, what) => out.push(`${where}: ${what}`);
  if (!Array.isArray(w?.nodes) || typeof w.connections !== 'object') return ['*: not one workflow'];
  if (w.active !== active) note('*', `active is ${w.active}`); if (w.isArchived) note('*', 'archived');
  for (const k of EMPTY) if (w[k] != null && Object.keys(w[k]).length && !(k === 'staticData' && active)) note('*', `${k} is not empty`);
  for (const k of Object.keys(w)) if (![...MADE_BY_N8N, ...EMPTY, 'name', 'nodes', 'connections', 'settings', 'active', 'isArchived'].includes(k)) note('*', `unknown field ${k}`);
  for (const k of ['name', 'settings']) if (text(w[k] ?? null) !== text(approved[k] ?? null)) note('*', k);
  const A = new Map(approved.nodes.map((n) => [n.name, n])), B = new Map(w.nodes.map((n) => [n.name, n])); if (B.size !== w.nodes.length) note('*', 'two nodes with one name');
  for (const k of A.keys()) if (!B.has(k)) note(k, 'missing'); for (const k of B.keys()) if (!A.has(k)) note(k, 'not approved');
  for (const [k, a] of A) { const b = B.get(k); if (!b) continue;
    delete b.id; if (a.type === 'n8n-nodes-base.wait') delete b.webhookId;
    for (const [t, c] of Object.entries(b.credentials ?? {})) { if (typeof c?.id !== 'string' || !c.id) note(k, `credential ${t} is not chosen`); delete c?.id; }
    for (const f of new Set([...Object.keys(a), ...Object.keys(b)])) if (text(a[f] ?? null) !== text(b[f] ?? null)) note(k, f); }
  for (const k of new Set([...Object.keys(approved.connections), ...Object.keys(w.connections)])) if (text(approved.connections[k] ?? null) !== text(w.connections[k] ?? null)) note(k, 'connections');
  return out;
}
export function findSecrets(w) {
  const s = JSON.stringify(w), hits = [];
  for (const [k, r] of Object.entries({
    jwt: /eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{10,}/, supabaseKey: /sb_(?:secret|publishable)_[A-Za-z0-9_-]{10,}/, supabaseHost: /[a-z0-9]{20}\.supabase\.co/,
    telegramToken: /\b\d{8,10}:[A-Za-z0-9_-]{30,}/, bearer: /Bearer\s+[A-Za-z0-9._-]{20,}/, assigned: /(?:secret|api[_-]?key|token|password)\W{1,5}[A-Za-z0-9+/_-]{24,}/i,
    ip: /\b(?!127\.0\.0\.1)(?:\d{1,3}\.){3}\d{1,3}\b/, email: /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}/, credentialId: /"credentials":\{"[A-Za-z]+":\{"id"/ })) {
    const m = s.match(r); if (m) hits.push(k + ':' + m.index);
  }
  return hits;
}
