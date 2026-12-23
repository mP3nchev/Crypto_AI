// Repeatable checks of the workflow archive. Exit code is non-zero on any unexpected difference.
//   node n8n/tools/check.mjs                                 archive, base, history in Git and negative tests
//   node n8n/tools/check.mjs live <export.json> <kind>       a fresh live export against the archive
//   node n8n/tools/check.mjs work <candidate.json> <kind>    a working copy against the base (Phase 4)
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
  if (/supabase/i.test(s.replaceAll('Crypto B2 RPC', 'supabase'))) out.push('SUPABASE_ADDRESS_OR_CREDENTIAL');
  if (/20\d\d-\d\d-\d\dT16:00:00Z/.test(s)) out.push('FIXED_END_DATE');
  return out;
};
const [mode, file, kind] = process.argv.slice(2);
if (mode === 'live') {
  const d = compare(read(`${root}n8n/archive/${kind}.full.json`), sanitize(read(file)));
  ok(`live ${kind} equals the archive`, d.length === 0, show(d));
} else if (mode === 'work') {
  const w = sanitize(read(file)), d = disallowed(kind, read(`${root}n8n/base/${kind}.json`), w);
  ok(`${kind}: only allowed changes`, d.length === 0, show(d));
  ok(`${kind}: every node is reachable from a trigger`, reachable(w).size === w.nodes.length);
  ok(`${kind}: no Supabase address, old credential or fixed date`, external(w).length === 0, external(w).join());
  ok(`${kind}: no secret-like value`, findSecrets(w).length === 0, findSecrets(w).join());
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
}
console.log(`${passed} passed, ${failed} failed`);
process.exit(failed || !passed ? 1 : 0);
