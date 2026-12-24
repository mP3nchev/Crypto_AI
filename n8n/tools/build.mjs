// Makes the working copies in n8n/work from n8n/base: the same input always gives the same files, and CI compares them.
//   node n8n/tools/build.mjs                             write n8n/work/{monitor,scanner,skipped}.json
//   node n8n/tools/build.mjs import <kind> <api url>     print one copy with the address of the API, for the import into n8n; kind may also be smoke (M4-07)
import { mkdirSync, writeFileSync } from 'node:fs';
import { read } from './lib.mjs';
const root = new URL('../..', import.meta.url).pathname;
export const API = '__CRYPTO_API_URL__', CREDENTIAL = 'Crypto API internal';
const http = '={{ $(\'Config\').first().json.api }}/internal/v1/', auth = { authentication: 'genericCredentialType', genericAuthType: 'httpHeaderAuth' }, credentials = { httpHeaderAuth: { name: CREDENTIAL } };
const node = (name, type, typeVersion, position, parameters, more = {}) => ({ name, type: `n8n-nodes-base.${type}`, typeVersion, parameters, ...more, position });
const to = (...names) => names.map((n) => (n ? [{ node: n, type: 'main', index: 0 }] : []));
const link = (o) => Object.fromEntries(Object.entries(o).map(([k, v]) => [k, { main: to(...[v].flat()) }]));
const config = (at) => node('Config', 'code', 2, at, { jsCode: `// The address of the API on this server. The token is in the credential, never here.\nconst api='${API}';\nif(!/^https?:\\/\\/[a-z0-9.-]+(:\\d+)?$/.test(api))throw Error('CONFIG_API_ADDRESS');\nreturn [{json:{api}}];` });
const period = (at) => node('Period', 'httpRequest', 4.2, at, { url: `${http}period`, ...auth, options: { response: { response: { fullResponse: true, neverError: true, responseFormat: 'json' } }, timeout: 60000 } }, { credentials });
// Without a live period there is nothing to do; without an answer nothing may start.
const allowed = (trigger, right) => `const r=$input.first().json,p=r.body;\nif(r.statusCode===409&&p?.code==='NO_LIVE_PERIOD')return [];\nif(r.statusCode!==200||typeof p?.${right}!=='boolean')throw Error('PERIOD '+r.statusCode);\n`
  + (trigger ? `const scheduled=$('${trigger}').isExecuted;\nif(scheduled&&!p.${right})return [];\n` : `if(!p.${right})return [];\n`);
const MODE = {
  monitor: { node: 'B5 Mode', cron: 'B5 HH05 UTC', manual: 'B5 Manual', right: 'monitor_allowed', cut: `if($('B5 HH05 UTC').isExecuted && Date.now()>=Date.parse('2027-01-20T16:00:00Z'))return [];\nconst scheduled=$('B5 HH05 UTC').isExecuted;\n` },
  scanner: { node: 'B2 Mode', cron: 'B7 Scan UTC', manual: 'When clicking ‘Execute workflow’', right: 'scan_allowed', cut: `if($('B7 Scan UTC').isExecuted && Date.now()>=Date.parse('2027-01-16T16:00:00Z'))return [];\nconst scheduled=$('B7 Scan UTC').isExecuted;\n` },
};
function copy(kind, name) {
  const w = structuredClone(read(`${root}n8n/base/${kind}.json`)), m = MODE[kind], mode = w.nodes.find((n) => n.name === m.node), code = mode.parameters.jsCode, was = '$input.first().json.timestamp';
  if (!code.startsWith(m.cut) || code.split(was).length !== 2) throw Error(`${m.node} is not the known text`);
  mode.parameters.jsCode = allowed(m.cron, m.right) + code.slice(m.cut.length).replace(was, `$('${m.cron}').first().json.timestamp`);
  for (const n of w.nodes) if (n.credentials?.httpCustomAuth) {
    const url = n.parameters.url.replace(/^.*\/rpc\//, '');
    n.parameters.url = http + { crypto_b2_control: 'control', crypto_b4_receipts: 'receipts' }[url];
    n.parameters.genericAuthType = auth.genericAuthType; n.credentials = structuredClone(credentials);
  }
  const [x, y] = w.nodes.find((n) => n.name === m.cron).position;
  w.nodes.push(config([x, y - 320]), period([x + 220, y - 320]));
  Object.assign(w.connections, link({ [m.cron]: 'Config', [m.manual]: 'Config', Config: 'Period', Period: m.node }));
  return { ...w, name };
}
// SKIPPED MONITOR: what crypto_skip.start_hour and pg_net did in the old database (TECHNICAL_SPEC 7.2).
const get = (name, at) => node(name, 'httpRequest', 4.2, at, { url: '={{ $json.url }}', options: { batching: { batch: { batchSize: 5, batchInterval: 200 } }, response: { response: { fullResponse: true, neverError: true, responseFormat: 'file' } }, timeout: 15000 } }, { onError: 'continueRegularOutput' });
// No neverError here: an answer that was lost, or 503, is asked for once more. Both SQL functions give the recorded result to a repeated call.
const post = (name, route, body, at) => node(name, 'httpRequest', 4.2, at, { method: 'POST', url: http + route, ...auth, sendBody: true, specifyBody: 'json', jsonBody: `={{ JSON.stringify(${body}) }}`, options: { response: { response: { responseFormat: 'json' } }, timeout: 60000 } }, { credentials, retryOnFail: true, maxTries: 2, waitBetweenTries: 2000 });
const when = (name, expression, at) => node(name, 'if', 2.2, at, { conditions: { options: { caseSensitive: true, leftValue: '', typeValidation: 'strict', version: 2 }, conditions: [{ id: 'more', leftValue: `={{ ${expression} }}`, rightValue: 0, operator: { type: 'number', operation: 'gt' } }], combinator: 'and' }, options: {} });
// As a file: with "text" n8n 3.4.4 reads the JSON and writes it again (1.10 becomes 1.1). The database has to see the bytes of Binance.
const PAGE = `const page=async(x,i,seq)=>({seq,status:Number(x.json.statusCode)||0,body:x.binary?.data?(await this.helpers.getBinaryDataBuffer(i,'data')).toString('utf8'):''});`;
const skipped = () => ({
  name: 'Crypto AI - SKIPPED MONITOR (func)', settings: { timezone: 'UTC', executionOrder: 'v1' },
  nodes: [
    node('SK HH10 UTC', 'scheduleTrigger', 1.2, [0, 0], { rule: { interval: [{ field: 'cronExpression', expression: '10 * * * *' }] } }),
    config([220, 0]), period([440, 0]),
    node('SK Slot', 'code', 2, [660, 0], { jsCode: `${allowed('', 'monitor_allowed')}const at=Date.parse($('SK HH10 UTC').first().json.timestamp);\nif(!Number.isSafeInteger(at))throw Error('BAD_CLOCK');\nreturn [{json:{scheduled_for:new Date(Math.floor((at-600000)/3600000)*3600000+600000).toISOString()}}];` }),
    post('SK Begin', 'skip/begin', '{scheduled_for:$json.scheduled_for}', [880, 0]),
    node('SK Plan', 'code', 2, [1100, 0], { jsCode: `const r=$input.first().json;\nif(['LOCKED','IN_PROGRESS','DUPLICATE_SLOT','OUTSIDE_SLOT'].includes(r.status))return [];\nif(r.status!=='PLANNED'||!r.job||!Array.isArray(r.targets))throw Error('PLAN '+r.status);\nreturn [{json:r}];` }),
    when('SK Has pages', '$json.targets.length', [1320, 0]),
    node('SK Requests', 'code', 2, [1540, -120], { jsCode: `// seq is the position in the plan. Nothing here is sorted or grouped.\nreturn $input.first().json.targets.map((t,seq)=>{\n const path={agg:'aggTrades',funding:'fundingRate',trade:'klines',mark:'markPriceKlines'}[t.kind];\n if(!path||!/^[A-Z0-9]{1,16}USDT$/.test(t.symbol)||![t.lo,t.hi].every(Number.isSafeInteger))throw Error('CONTRACT');\n return {json:{seq,url:'https://fapi.binance.com/fapi/v1/'+path+'?symbol='+t.symbol+(['agg','funding'].includes(t.kind)?'':'&interval=1m')+'&startTime='+t.lo+'&endTime='+(t.hi-1)+'&limit=1000'}};\n});` }),
    get('SK Binance', [1760, -120]),
    node('SK Check', 'code', 2, [1980, -120], { jsCode: `// 429, 5xx and no answer are asked for once more, after at least 2 and at most 60 seconds.\n${PAGE}\nconst pages=[],again=[];let delay=0;\nfor(const [i,x] of $input.all().entries()){\n const {seq,url}=$('SK Requests').itemMatching(i).json,p=await page(x,i,seq),after=x.json.headers?.['retry-after'];\n pages.push(p);\n const pause=Math.max(2,Number(after)||Math.ceil((Date.parse(after)-Date.now())/1000)||0);\n if((p.status===429||p.status===0||p.status>=500)&&pause<=60){again.push({seq,url});delay=Math.max(delay,pause)}\n}\nreturn [{json:{pages,again,delay}}];` }),
    when('SK Retry', '$json.delay', [2200, -120]),
    node('SK Wait', 'wait', 1.1, [2420, -240], { amount: '={{ $json.delay }}', unit: 'seconds' }),
    node('SK Again', 'code', 2, [2640, -240], { jsCode: `return $input.first().json.again.map(json=>({json}));` }),
    get('SK Binance again', [2860, -240]),
    node('SK Pages', 'code', 2, [3080, 0], { jsCode: `// What Binance answered, as text. The database judges it: any other status than 200 becomes INVALID_RESPONSE there.\n${PAGE}\nconst {job}=$('SK Plan').first().json;\nif(!$('SK Binance').isExecuted)return [{json:{job,pages:[]}}];\nconst pages=$('SK Check').first().json.pages;\nif($('SK Binance again').isExecuted)for(const [i,x] of $input.all().entries()){const {seq}=$('SK Again').itemMatching(i).json;pages[seq]=await page(x,i,seq)}\nreturn [{json:{job,pages}}];` }),
    post('SK Finish', 'skip/finish', '{job:$json.job,pages:$json.pages}', [3300, 0]),
    node('SK Report', 'code', 2, [3520, 0], { jsCode: `const r=$input.first().json;\nif(!r.status||r.status==='LOCKED')throw Error('FINISH '+r.status);\nreturn [{json:{...r,simulation:true,blocked_run:['FAILED','DATA_GAP','PARTIAL','PAUSED','AMBIGUOUS','REPLAY_REQUIRED'].includes(r.status)}}];` }),
  ],
  connections: link({ 'SK HH10 UTC': 'Config', Config: 'Period', Period: 'SK Slot', 'SK Slot': 'SK Begin', 'SK Begin': 'SK Plan', 'SK Plan': 'SK Has pages', 'SK Has pages': ['SK Requests', 'SK Pages'], 'SK Requests': 'SK Binance', 'SK Binance': 'SK Check',
    'SK Check': 'SK Retry', 'SK Retry': ['SK Wait', 'SK Pages'], 'SK Wait': 'SK Again', 'SK Again': 'SK Binance again', 'SK Binance again': 'SK Pages', 'SK Pages': 'SK Finish', 'SK Finish': 'SK Report' }),
});
// M4-07 only: the Scanner for one start by hand with at most three requests to TAAPI, repeats included. Whatever would make a fourth stops the
// execution before it is sent. The schedule is switched off, so nothing but a person can start this copy, published or not. It is made when needed and is not in n8n/work.
export const BUDGET = 3;
export const smoke = () => {
  const w = copy('scanner', 'Crypto Signal System (smoke test, by hand only)'), at = (name) => w.nodes.find((n) => n.name === name), guard = 'Smoke Budget', stop = 'Smoke Stop';
  at('B7 Scan UTC').disabled = true;
  for (const [call, node0, code] of [['B2 TAAPI', guard, `// Requests of the earlier rounds of this execution, and those that would go out now.\nlet sent=0;\nfor(let i=0;i<$runIndex;i++)sent+=$('B2 Expand TAAPI').all(0,i).length;\nconst now=$input.all();\nif(sent+now.length>${BUDGET})throw Error('SMOKE_BUDGET '+sent+' sent, '+now.length+' refused');\nreturn now;`],
    ['B1 HTTP POST TAAPI BULK', stop, `throw Error('SMOKE_BUDGET the old call to TAAPI is not part of this test');`]]) {
    for (const outs of Object.values(w.connections)) for (const out of outs.main) for (const e of out ?? []) if (e.node === call) e.node = node0;
    const [x, y] = at(call).position; w.nodes.push(node(node0, 'code', 2, [x - 110, y + 160], { jsCode: code })); w.connections[node0] = { main: to(call) };
    at(call).parameters.options.redirect = { redirect: { followRedirects: false } }; delete at(call).retryOnFail; // an answer that points elsewhere would be one more request
  }
  return w;
};
// What has to be in n8n: the file in n8n/work with the address of the API.
export const approved = (kind, api) => { if (!/^https?:\/\/[a-z0-9.-]+(:\d+)?$/.test(api ?? '')) throw Error('the address of the API is missing'); return JSON.parse((kind === 'smoke' ? JSON.stringify(smoke()) : JSON.stringify(read(`${root}n8n/work/${kind}.json`))).replaceAll(API, api)); };
export const build = { monitor: () => copy('monitor', 'Crypto AI - PAPER MONITOR (func)'), scanner: () => copy('scanner', 'Crypto Signal System (func)'), skipped };
if (process.argv[1] === new URL(import.meta.url).pathname) {
  const [mode, kind, api] = process.argv.slice(2);
  if (mode === 'import') {
    const make = { ...build, smoke };
    if (!make[kind] || !/^https?:\/\/[a-z0-9.-]+(:\d+)?$/.test(api ?? '')) throw Error('build.mjs import <monitor|scanner|skipped|smoke> <http://address:port>');
    process.stdout.write(JSON.stringify(make[kind]()).replaceAll(API, api));
  } else { mkdirSync(`${root}n8n/work`, { recursive: true }); for (const [k, f] of Object.entries(build)) writeFileSync(`${root}n8n/work/${k}.json`, JSON.stringify(f(), null, 1) + '\n'); }
}
