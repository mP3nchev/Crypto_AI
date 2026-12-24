// Repeatable checks of the workflow archive. Exit code is non-zero on any unexpected difference.
//   node n8n/tools/check.mjs                                 archive, base, history in Git and negative tests
//   node n8n/tools/check.mjs live <export.json> <kind>       a fresh live export against the archive
//   node n8n/tools/check.mjs work <candidate.json> <kind>    a working copy against the base; kind: monitor, scanner or skipped
//   node n8n/tools/check.mjs export <export.json> <kind> <api url> [active]   what n8n gives back against the approved copy, field by field
import { readFileSync } from 'node:fs';
import { build, smoke, API, BUDGET, CREDENTIAL } from './build.mjs';
import { read, sanitize, reachable, references, subset, compare, findSecrets, text, PLACEHOLDER, strict } from './lib.mjs';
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
// What has to be in n8n: the file in n8n/work with the address of the API.
export const approved = (kind, api) => { if (!/^https?:\/\/[a-z0-9.-]+(:\d+)?$/.test(api ?? '')) throw Error('the address of the API is missing'); return JSON.parse((kind === 'smoke' ? JSON.stringify(smoke()) : readFileSync(`${root}n8n/work/${kind}.json`, 'utf8')).replaceAll(API, api)); };
const [mode, file, kind, api, state] = process.argv.slice(2);
if (mode === 'live') {
  const d = compare(read(`${root}n8n/archive/${kind}.full.json`), sanitize(read(file)));
  ok(`live ${kind} equals the archive`, d.length === 0, show(d));
} else if (mode === 'work') {
  for (const [name, good, info] of working(kind, sanitize(read(file)))) ok(`${kind}: ${name}`, good, info);
} else if (mode === 'export') {
  const d = strict(approved(kind, api), read(file), { active: state === 'active' });
  ok(`${kind}: the export is the approved workflow`, d.length === 0, d.slice(0, 20).join('; '));
} else if (mode) { console.error(`unknown mode ${mode}`); process.exit(2);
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
if (!mode) {
  // The strict check of an export. What n8n adds is put in by hand here; n8n/test/export.test.mjs does the same with a real n8n.
  const URL0 = 'http://api.test:8081';
  for (const k of ['monitor', 'scanner', 'skipped', 'smoke']) {
    const good = approved(k, URL0), made = { ...structuredClone(good), active: false, isArchived: false, id: 'a', versionId: 'b', createdAt: 'c', pinData: null, staticData: null, tags: [], shared: [] };
    made.nodes.forEach((n, i) => { n.id = `${i}`; if (n.type.endsWith('.wait')) n.webhookId = `${i}`; for (const c of Object.values(n.credentials ?? {})) c.id = 'z'; });
    ok(`export ${k}: a clean one passes`, strict(good, made).length === 0, strict(good, made).join()); ok(`export ${k}: detects another API address`, strict(approved(k, 'http://other.test:8081'), made).join() === 'Config: parameters');
    const node = (w, f) => w.nodes.find(f), bad = (name, f) => { const w = structuredClone(made); f(w); ok(`export ${k}: detects ${name}`, strict(good, w).length > 0); }, http = (n) => n.credentials?.httpHeaderAuth?.name === CREDENTIAL && n.parameters.jsonBody, code = (n) => n.parameters.jsCode;
    // Every code node, one after another, replaced with code that does nothing. The audit did it with B2 Mode, B5 Mode and SK Requests.
    const blind = made.nodes.filter(code).filter((n) => { const w = structuredClone(made); node(w, (x) => x.name === n.name).parameters.jsCode = 'return [];'; return strict(good, w).join() !== `${n.name}: parameters`; }); ok(`export ${k}: detects "return [];" in each code node`, blind.length === 0 && made.nodes.some(code), blind.map((n) => n.name).join());
    const lines = Object.entries(made.connections).flatMap(([a, o]) => o.main.flatMap((l, i) => (l ?? []).map((_, j) => [a, i, j]))), kept = lines.filter(([a, i, j]) => { const w = structuredClone(made); w.connections[a].main[i].splice(j, 1); return !strict(good, w).length; }); ok(`export ${k}: detects each missing connection`, lines.length > 0 && kept.length === 0, kept.join());
    bad('another connection', (w) => { Object.values(w.connections)[0].main[0][0].node = w.nodes.at(-1).name; }); bad('two outputs exchanged', (w) => { Object.values(w.connections).find((c) => c.main.length > 1).main.reverse(); });
    bad('another path of the API', (w) => { node(w, http).parameters.url += 'x'; }); bad('another request body', (w) => { node(w, http).parameters.jsonBody += ' '; }); bad('another method', (w) => { node(w, http).parameters.method = 'PUT'; }); bad('another timeout', (w) => { node(w, http).parameters.options.timeout = 1; });
    bad('another credential', (w) => { node(w, http).credentials.httpHeaderAuth.name = 'TAAPI v2'; }); bad('another type of credential', (w) => { const n = node(w, http); n.credentials = { httpCustomAuth: n.credentials.httpHeaderAuth }; }); bad('a credential that was not chosen', (w) => { delete node(w, http).credentials.httpHeaderAuth.id; });
    bad('another schedule', (w) => { node(w, (n) => n.type.endsWith('.scheduleTrigger')).parameters.rule.interval[0].expression = '6 * * * *'; }); bad('another time zone', (w) => { w.settings.timezone = 'Europe/Sofia'; }); bad('an error workflow', (w) => { w.settings.errorWorkflow = 'x'; });
    bad('a repeat of a request', (w) => { const n = node(w, http); n.retryOnFail = !n.retryOnFail; }); bad('a switched off node', (w) => { node(w, code).disabled = true; }); bad('other error handling', (w) => { node(w, code).onError = 'continueRegularOutput'; });
    bad('one more node', (w) => { w.nodes.push({ name: 'x', type: 't', parameters: {} }); }); bad('a missing node', (w) => { w.nodes.pop(); }); bad('a published workflow', (w) => { w.active = true; }); bad('pinned data', (w) => { w.pinData = { x: [{}] }; }); bad('a field that nobody knows', (w) => { w.nodes[0].extra = 1; });
  }
  // The copy for M4-07 is the Scanner with these changes and no others.
  const a = read(`${root}n8n/work/scanner.json`), b = smoke(), d = compare(a, b).map((x) => [x.kind, x.node, x.field].filter(Boolean).join(' ')).sort();
  ok('smoke: only the budget is added', text(d) === text(['ADDED Smoke Budget', 'ADDED Smoke Stop', 'CHANGED B1 HTTP POST TAAPI BULK parameters', 'CHANGED B2 TAAPI parameters', 'CHANGED B7 Scan UTC disabled', 'CONNECTION B1 HTTP POST TAAPI BULK wait', 'CONNECTION B1 Separation of Requests', 'CONNECTION B2 Expand TAAPI', 'CONNECTION Smoke Budget', 'CONNECTION Smoke Stop']), d.join('; '));
  const into = (name) => Object.entries(b.connections).filter(([, o]) => o.main.flat().some((e) => e?.node === name)).map(([k]) => k).join(), calls = b.nodes.filter((n) => /taapi\.io/.test(n.parameters.url ?? '')).map((n) => n.name);
  ok('smoke: every request to TAAPI has a guard in front of it', text(calls.map((n) => [n, into(n)])) === text([['B1 HTTP POST TAAPI BULK', 'Smoke Stop'], ['B2 TAAPI', 'Smoke Budget']]), calls.join());
  const run = new Function('$runIndex', '$', '$input', b.nodes.find((n) => n.name === 'Smoke Budget').parameters.jsCode), rounds = (...sizes) => { let sent = 0; try { sizes.forEach((n, i) => { sent += run(i, () => ({ all: (_, r) => Array(sizes[r]).fill({}) }), { all: () => Array(n).fill({}) }).length; }); return `${sent}`; } catch (e) { return `${sent} ${e.message.split(' ')[0]}`; } };
  ok('smoke: never more than three', BUDGET === 3 && text([rounds(2, 1), rounds(2, 2), rounds(1, 1, 1, 1), rounds(4), rounds(2, 1, 1), rounds(3)]) === text(['3', '2 SMOKE_BUDGET', '3 SMOKE_BUDGET', '0 SMOKE_BUDGET', '3 SMOKE_BUDGET', '3']), rounds(2, 2));
}
console.log(`${passed} passed, ${failed} failed`);
process.exit(failed || !passed ? 1 : 0);
