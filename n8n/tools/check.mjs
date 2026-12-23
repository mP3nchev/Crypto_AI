// Repeatable checks of the workflow archive. Exit code is non-zero on any unexpected difference.
//   node n8n/tools/check.mjs                                 archive, base, history in Git and negative tests
//   node n8n/tools/check.mjs live <export.json> <kind>       a fresh live export against the archive
//   node n8n/tools/check.mjs work <candidate.json> <kind>    a working copy against the base; kind: monitor, scanner or skipped
import { readFileSync } from 'node:fs';
import { build, API, CREDENTIAL } from './build.mjs';
import { read, sanitize, reachable, references, subset, compare, findSecrets, text, PLACEHOLDER } from './lib.mjs';
const root = new URL('../..', import.meta.url).pathname;
const allowed = read(root + 'n8n/allowed-changes.json');
let failed = 0, passed = 0;
const ok = (name, cond, info = '') => { cond ? passed++ : failed++; console.log(cond ? 'PASS' : 'FAIL', name, cond ? '' : info); };
const show = d => JSON.stringify(d.slice(0, 8));
export function disallowed(kind, base, work) {
  const a = allowed[kind];
  return compare(base, work).filter(d => !(
    (d.kind === 'CHANGED' && a.changed[d.node]?.includes(d.field)) ||
    (d.kind === 'ADDED' && a.added.includes(d.node)) ||
    (d.kind === 'CONNECTION' && a.connections.includes(d.node))));
}
const external = w => {
  const s = JSON.stringify(w), out = [];
  if (/supabase\.(co|in)|__SUPABASE|\/rest\/v1|\/functions\/v1|\/auth\/v1|Crypto B2 RPC|crypto_b\d_\w+/i.test(s)) out.push('SUPABASE_ADDRESS_OR_CREDENTIAL');
  if (/20\d\d-\d\d-\d\dT16:00:00Z/.test(s)) out.push('FIXED_END_DATE');
  return out;
};
// The nodes that call the database may differ only in the address, the type of the credential and the credential.
const callsOnly = (kind, base, w) => Object.entries(allowed[kind].changed).filter(([, f]) => f.includes('credentials')).flatMap(([name]) => {
  const [a, b] = [base, w].map((x) => structuredClone(x.nodes.find((n) => n.name === name) ?? {})), url = b.parameters?.url, cred = b.credentials;
  for (const n of [a, b]) { delete n.parameters?.url; delete n.parameters?.genericAuthType; delete n.credentials; delete n.position; }
  return text(a) === text(b) && /^=\{\{ \$\('Config'\)\.first\(\)\.json\.api \}\}\/internal\/v1\/[a-z/]+$/.test(url) && text(cred) === text({ httpHeaderAuth: { name: CREDENTIAL } }) ? [] : [name];
});
const HOSTS = ['fapi.binance.com', 'v2.taapi.io'];
const hosts = (w) => w.nodes.filter((n) => n.type.endsWith('.httpRequest')).flatMap((n) => [...String(n.parameters.url).matchAll(/https?:\/\/([^/'"]+)/g)].map((m) => m[1])).filter((h) => !HOSTS.includes(h));
const CRON = { monitor: ['5 * * * *'], scanner: ['2 8-22/2 * * *'], skipped: ['10 * * * *'] };
const crons = (w) => w.nodes.filter((n) => n.type.endsWith('.scheduleTrigger')).flatMap((n) => n.parameters.rule.interval.map((i) => i.expression));
function working(kind, w) {
  const list = [];
  if (kind !== 'skipped') {
    const base = read(`${root}n8n/base/${kind}.json`), d = disallowed(kind, base, w), c = callsOnly(kind, base, w);
    list.push(['only allowed changes', d.length === 0, show(d)], ['the database calls differ only in address and credential', c.length === 0, c.join()]);
  }
  const names = new Set(w.nodes.map((n) => n.name)), lost = w.nodes.flatMap((n) => references(n).filter((r) => !names.has(r)));
  return [...list, ['every node is reachable from a trigger', reachable(w).size === w.nodes.length], ['no reference to a missing node', lost.length === 0, lost.join()],
    ['the schedule, in UTC', text(crons(w)) === text(CRON[kind]) && w.settings.timezone === 'UTC', crons(w).join()], ['no error workflow', !w.settings.errorWorkflow],
    ['no Supabase address, old credential or fixed date', external(w).length === 0, external(w).join()], ['no other host', hosts(w).length === 0, hosts(w).join()], ['no secret-like value', findSecrets(w).length === 0, findSecrets(w).join()]];
}
const [mode, file, kind] = process.argv.slice(2);
if (mode === 'live') {
  const d = compare(read(`${root}n8n/archive/${kind}.full.json`), sanitize(read(file)));
  ok(`live ${kind} equals the archive`, d.length === 0, show(d));
} else if (mode === 'work') {
  for (const [name, good, info] of working(kind, sanitize(read(file)))) ok(`${kind}: ${name}`, good, info);
} else {
  const expected = { scanner: [193, 145], monitor: [16, 16] };
  for (const k of ['scanner', 'monitor']) {
    const full = read(`${root}n8n/archive/${k}.full.json`), base = read(`${root}n8n/base/${k}.json`), live = reachable(full);
    ok(`${k}: node counts`, full.nodes.length === expected[k][0] && base.nodes.length === expected[k][1]);
    ok(`${k}: base is the part reachable from triggers`, text(subset(full, live).nodes) === text(base.nodes) && text(subset(full, live).connections) === text(base.connections));
    const names = new Set(base.nodes.map(n => n.name)), lost = base.nodes.flatMap(n => references(n).filter(r => !names.has(r)).map(r => n.name + '→' + r));
    ok(`${k}: base does not refer to a missing node`, lost.length === 0, lost.join('; '));
    ok(`${k}: no secret-like value`, findSecrets(full).length === 0 && findSecrets(base).length === 0, findSecrets(full).join());
    // Git history: batch 8 export plus the batch 9 patch must give the live version.
    const old = read(`${root}batch8/${k}.json`), patch = read(`${root}batch9/patch.json`)[k];
    for (const op of patch) Object.assign(old.nodes.find(n => n.name === op.name).parameters, op.parameters);
    const strip = w => ({ settings: {}, connections: w.connections, nodes: w.nodes.map(n => { const p = structuredClone(n); delete p.credentials; return p; }) });
    const h = compare(strip(old), strip(base));
    ok(`${k}: equals batch8 + batch9 patch`, h.length === 0, show(h));
    const rpc = base.nodes.filter(n => JSON.stringify(n).includes(PLACEHOLDER)).map(n => n.name).sort();
    const planned = Object.entries(allowed[k].changed).filter(([, f]) => f.includes('credentials')).map(([n]) => n).sort();
    ok(`${k}: the planned API nodes are exactly the database nodes`, text(rpc) === text(planned), rpc.join());
    // Negative tests: the comparison must notice a small change in each area.
    const mutate = f => { const w = structuredClone(base); f(w); return disallowed(k, base, w).length > 0; };
    const code = w => w.nodes.find(n => n.parameters.jsCode && !allowed[k].changed[n.name]);
    ok(`${k}: detects a changed parameter`, mutate(w => { code(w).parameters.jsCode += ' '; }));
    ok(`${k}: detects a removed node`, mutate(w => { w.nodes.splice(w.nodes.indexOf(code(w)), 1); }));
    ok(`${k}: detects a changed connection`, mutate(w => { delete w.connections[Object.keys(w.connections).find(c => !allowed[k].connections.includes(c))]; }));
    ok(`${k}: detects changed error handling`, mutate(w => { code(w).onError = 'continueRegularOutput'; }));
    ok(`${k}: detects changed settings`, mutate(w => { w.settings.timezone = 'Europe/Sofia'; }));
    ok(`${k}: detects an extra node`, mutate(w => { w.nodes.push({ name: 'x', type: 't', parameters: {} }); }));
    ok(`${k}: base is not accepted as a finished working copy`, external(base).length === 2, external(base).join());
  }
  for (const k of ['monitor', 'scanner', 'skipped']) {
    const file = `${root}n8n/work/${k}.json`, w = read(file); ok(`work ${k}: is what build.mjs makes`, readFileSync(file, 'utf8') === JSON.stringify(build[k](), null, 1) + '\n'); ok(`work ${k}: has the placeholder of the API address`, JSON.stringify(w).split(API).length === 2);
    for (const [name, good, info] of working(k, w)) ok(`work ${k}: ${name}`, good, info);
    const bad = (name, f) => { const x = structuredClone(w); f(x); ok(`work ${k}: detects ${name}`, working(k, x).some(([, good]) => !good)); }, call = (x) => x.nodes.find((n) => n.credentials?.httpHeaderAuth?.name === CREDENTIAL && n.parameters.jsonBody);
    bad('another schedule', (x) => { x.nodes.find((n) => n.type.endsWith('.scheduleTrigger')).parameters.rule.interval[0].expression = '6 * * * *'; }); bad('another time zone', (x) => { x.settings.timezone = 'Europe/Sofia'; }); bad('a call to Supabase', (x) => { call(x).parameters.url = 'https://x.supabase.co/rest/v1/rpc/a'; });
    bad('a fixed end date', (x) => { call(x).parameters.jsonBody += '2027-01-20T16:00:00Z'; }); bad('a token', (x) => { call(x).parameters.jsonBody += `Bearer ${'a1'.repeat(16)}`; }); bad('another host', (x) => { call(x).parameters.url = 'https://example.org/'; }); bad('a node without a way to it', (x) => { x.nodes.push({ name: 'x', type: 't', parameters: {} }); });
    if (k !== 'skipped') { bad('another request body', (x) => { call(x).parameters.jsonBody += ' '; }); bad('another timeout', (x) => { call(x).parameters.options.timeout = 1; }); }
  }
}
console.log(`${passed} passed, ${failed} failed`);
process.exit(failed || !passed ? 1 : 0);
