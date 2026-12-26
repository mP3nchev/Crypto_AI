// Stands for everything that n8n talks to: Binance and TAAPI over HTTPS, the RPC of the old database, and a gate in front of the new API.
// The network has no way out, so a request to anything else fails. Faults are set by the test through port 8090:
// status/text/headers answer in its place, hang never answers, cut leaves one row out, drop does the work and loses the answer,
// delay holds the request back before the work.
const { now } = require('/test/clock.cjs');
const fs = require('fs'), http = require('http'), https = require('https'), { Pool } = require('/app/node_modules/pg');
const db = new Pool({ host: 'db', user: 'postgres', password: 'x', database: 'crypto_twin1', max: 4 }); db.on('error', () => {});
const one = async (q, p) => (await db.query(q, p)).rows[0].v;
let faults = [], log = [];
const W = { '1m': 60000, '15m': 900000, '1h': 3600000, '2h': 7200000 };
const steps = () => Math.floor(now() / 30000) * 30000;
const bars = async (s, w, from, to) => JSON.parse(await one(`select coalesce(json_agg(json_build_array(m,o::text,(greatest(o,c)*1.0004)::text,(least(o,c)*0.9996)::text,c::text,'8.40',m+$2::bigint-1,(8.4*c)::text,4,'0','0','0') order by m),'[]')::text v from (select m,t.price($1,m-60000) o,t.price($1,m+$2::bigint-60000) c from generate_series($3::bigint,$4::bigint-1,$2::bigint) m) x`, [s, w, from, to]));
const SYMBOLS = [['BTCUSDT', '0.01', 5], ['ETHUSDT', '0.01', 3], ['SOLUSDT', '0.001', 1]];
async function binance(u) {
  const q = Object.fromEntries(u.searchParams), route = u.pathname.replace('/fapi/v1/', ''), target = (kind) => one('select t.http($1::jsonb) v', [JSON.stringify({ symbol: q.symbol, kind, lo: +q.startTime, hi: +q.endTime + 1 })]);
  if (route === 'time') return { serverTime: steps() };
  if (route === 'exchangeInfo') return { symbols: SYMBOLS.map(([symbol, tick]) => ({ symbol, contractType: 'PERPETUAL', status: 'TRADING', quoteAsset: 'USDT', onboardDate: 1569398400000, filters: [{ filterType: 'PRICE_FILTER', tickSize: tick }, { filterType: 'LOT_SIZE', stepSize: '0.001', minQty: '0.001' }, { filterType: 'MIN_NOTIONAL', notional: '5' }] })) };
  if (route === 'ticker/24hr') { const all = SYMBOLS.map(([symbol, , n]) => ({ symbol, quoteVolume: `${n}000000000.5`, closeTime: steps() - 1000 })); return q.symbol ? all.find((x) => x.symbol === q.symbol) : all; }
  if (route === 'ticker/bookTicker') { const p = Number(await one('select t.price($1,$2)::text v', [q.symbol, Math.floor(steps() / 60000) * 60000])); return { symbol: q.symbol, bidPrice: `${p}`, askPrice: `${+(p * 1.00001).toFixed(3)}`, bidQty: '500', askQty: '500', time: steps() }; }
  if (route === 'aggTrades') return target('agg');
  if (route === 'fundingRate') return target('funding');
  if (route === 'markPriceKlines') return target('mark');
  if (route === 'klines' && q.startTime && q.endTime) return target('trade');
  if (route === 'klines' && q.startTime) return bars(q.symbol, W[q.interval], +q.startTime, Math.floor(steps() / 60000) * 60000 + 60000);
  if (route === 'klines') { const w = W[q.interval], end = Math.floor((+q.endTime + 1) / w) * w; return bars(q.symbol, w, end - w * +q.limit, end); }
}
async function taapi(body) {
  const out = {};
  for (const c of body.constructs) {
    const w = W[c.timeframe], p = Number(await one('select t.price($1,$2)::text v', [c.symbol, Math.floor(now() / w) * w - 60000])), up = Math.floor(now() / 7200000) % 2 ? 1 : -1;
    const v = { rsi: { value: 50 + 9 * up }, macd: { valueMACD: p / 900 * up, valueMACDSignal: p / 1400 * up, valueMACDHist: p / 2500 * up }, vwap: { value: p * (1 - 0.002 * up) }, obv: { value: 90 * up }, atr: { value: p / 60 }, bbw: { value: 4.2 }, ema20: { value: p * (1 - 0.003 * up) }, ema50: { value: p * (1 - 0.006 * up) }, stochrsi: { valueFastK: 50 + 20 * up, valueFastD: 50 + 15 * up }, willr: { value: -40 } };
    out[c.id] = Object.fromEntries(c.indicators.map((i) => [i.id, { ...v[i.id], timestamp: (Math.floor(now() / w) * w - i.backtrack * w) / 1000 }]));
  }
  return out;
}
// The API itself. "drop" lets the call finish and then closes the connection without an answer.
const gate = (req, body, fault) => new Promise((ok, fail) => {
  const q = http.request({ host: 'api', port: 8081, method: req.method, path: req.url, headers: { ...req.headers, host: 'api' } }, (r) => { const p = []; r.on('data', (d) => p.push(d)).on('end', () => ok(fault?.drop ? null : { status: r.statusCode, body: Buffer.concat(p), type: r.headers['content-type'] })); }); q.on('error', fail); q.end(body); });
const serve = async (req, res) => {
  const parts = []; for await (const d of req) parts.push(d); const body = Buffer.concat(parts), host = req.headers.host.split(':')[0], u = new URL(req.url, `http://${host}`), path = `${host}${req.url}`;
  const fault = faults.find((f) => f.times > 0 && new RegExp(f.match).test(path + (f.body ? ` ${body}` : ''))); if (fault) fault.times--;
  const line = { host, method: req.method, url: req.url, at: Date.now(), auth: req.headers.authorization ? 'yes' : undefined, body: host === 'fapi.binance.com' ? undefined : body.toString().slice(0, 3e6), fault: fault ? { ...fault, times: undefined } : undefined }; log.push(line);
  const send = (status, text, headers = {}) => { line.status = status; res.writeHead(status, { 'content-type': 'application/json', ...headers }); res.end(text); };
  try {
    if (fault?.delay) await new Promise((ok) => setTimeout(ok, fault.delay));
    if (fault?.hang) return void setTimeout(() => req.socket.destroy(), fault.hang);
    if (fault?.status || fault?.text !== undefined) return send(fault.status ?? 200, fault.text ?? '{"code":-1,"msg":"synthetic"}', fault.headers);
    if (host === 'gate') { const a = await gate(req, body, fault); if (!a) { line.status = 'dropped'; return req.socket.destroy(); } line.answer = a.body.toString().slice(0, 3e6); return send(a.status, a.body, { 'content-type': a.type }); }
    if (host === 'old.test') {
      const call = u.pathname.split('/').pop();
      try { const lost = (t) => { if (fault?.drop) { line.status = 'dropped'; return req.socket.destroy(); } send(200, t); }; return lost(call === 'crypto_b2_control' ? await one("select rpc.control(($1::jsonb)->'p')::text v", [body.toString()]) : await one('select rpc.receipts($1)::text v', [u.searchParams.get('cycle_key')])); } catch (e) { return send(400, JSON.stringify({ code: e.code, message: e.message })); }
    }
    const out = host === 'v2.taapi.io' ? await taapi(JSON.parse(body)) : host === 'fapi.binance.com' ? await binance(u) : undefined;
    if (out === undefined) return send(404, '{}'); if (fault?.cut) return send(200, JSON.stringify((typeof out === 'string' ? JSON.parse(out) : out).toSpliced(3, 1))); send(200, typeof out === 'string' ? out : JSON.stringify(out));
  } catch (e) { send(599, JSON.stringify({ message: String(e) })); }
};
https.createServer({ key: fs.readFileSync('/tls/key.pem'), cert: fs.readFileSync('/tls/cert.pem') }, serve).listen(443, '0.0.0.0');
http.createServer(serve).listen(8081, '0.0.0.0');
http.createServer(async (req, res) => {
  const p = []; for await (const d of req) p.push(d);
  if (req.url === '/faults') { faults = JSON.parse(Buffer.concat(p)); log = []; res.end('{}'); } else res.end(JSON.stringify(log));
}).listen(8090, '0.0.0.0', () => console.log('mock ready'));
