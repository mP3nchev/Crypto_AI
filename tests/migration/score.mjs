// T2 and T2b (TECHNICAL_SPEC 11.2): the scoring and the decision of the Scanner. The code of the nodes is taken from the workflow files and run as it
// is, from the read of the cycle to the packet of the decisions, with the same inputs for the old and for the new file. Nothing is calculated here.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { text } from '../../n8n/tools/lib.mjs';
const alasql = createRequire(import.meta.url)('alasql'), root = new URL('../../', import.meta.url).pathname;
export const load = (dir) => JSON.parse(readFileSync(`${root}n8n/${dir}/scanner.json`, 'utf8'));
const quiet = { log() {}, warn() {}, error() {}, info() {} }, HEAD = ['ASSET TIER CALCULATOR', 'ATR Volatility Analyzer2'], FAN = ['Adaptive Weights Calculator1', 'MOMENTUM SCORE CALCULATOR', 'Volatility Score Calculator1', 'TREND SCORE CALCULATOR', 'VOLUME SCORE CALCULATOR'],
  RISK = ['VOLUME PENALTY APPLICATOR', 'TP-SL CALCULATOR', 'RISK-REWARD FILTER', 'RISK-REWARD SCORE OUTPUT', 'Technical Level Identifier', 'Entry Zone Validator', 'HARD FILTERS ENFORCER'];
export const PATH = ['B2 Read cycle', 'B2 Restore', ...HEAD, 'ADX Market Condition Detector1', ...FAN, 'Merge', 'Price Action Score Calculator', 'SCORE AGGREGATOR', 'B3 Select version', ...RISK, 'B4 Freshness', 'B4 Book', 'SIGNAL RANKING & TOP 5 SELECTION', 'SIGNAL LOGGER', 'B2 Decisions', 'B4 Packet'];
// The parts of the file on this path. Two files with the same ones calculate the same.
export const pathHash = (w) => createHash('sha256').update(text(PATH.map((name) => { const n = w.nodes.find((x) => x.name === name); if (!n) throw Error(`NOT PROVEN: no node ${name}`); return [name, n.type, n.typeVersion, n.parameters, w.connections[name] ?? null]; }))).digest('hex');
const compiled = new Map();
// `body` is the answer of the operation "done". `market(symbol)` gives {bars, book}, the answers of Binance at `now`.
export function run(w, body, market, now) {
  const done = new Map(), node = (name) => w.nodes.find((n) => n.name === name);
  class Clock extends Date { constructor(...a) { if (a.length) super(...a); else super(now); } static now() { return now; } }
  const $ = (name) => ({ isExecuted: done.has(name), all: () => done.get(name), first: () => done.get(name)[0], itemMatching: (i) => done.get(name)[i] });
  const code = (name, input) => { const src = node(name).parameters.jsCode; if (!compiled.has(src)) compiled.set(src, new Function('$input', '$', 'console', 'Date', src));
    const out = compiled.get(src)({ all: () => input, first: () => input[0] }, $, quiet, Clock).map((x) => structuredClone(x)); done.set(name, out); return out; };
  done.set('B2 Mode', [{ json: { batch: 'B4', scheduled: true } }]); done.set('B2 Done', [{ json: { T: body.T, scan_cycle_id: body.scan_cycle_id, metrics: { requests: 0 } } }]); done.set('B2 Context', [{ json: { T: body.T } }]);
  const ready = code('B2 Restore', code('B2 Read cycle', [{ json: { statusCode: 200, body: structuredClone(body) } }]));
  if (ready[0].json.symbol) {
    const a = HEAD.reduce((x, name) => code(name, x), ready), adx = code('ADX Market Condition Detector1', a), branches = FAN.map((name) => code(name, name === FAN[0] ? adx : a).map((x) => x.json));
    const merged = alasql(node('Merge').parameters.query.replace(/\b(FROM|JOIN) input(\d)\b/g, '$1 ? AS input$2'), branches).map((json) => ({ json })); done.set('Merge', merged);
    const scored = code('B3 Select version', code('SCORE AGGREGATOR', code('Price Action Score Calculator', merged)));
    if (!scored[0].json.b2_empty) {
      const hard = RISK.reduce((x, name) => code(name, x), scored), m = hard.map(({ json: x }) => market(x.symbol));
      done.set('B4 Freshness', m.map((x) => ({ json: x.bars ? { statusCode: 200, body: x.bars } : { statusCode: 503 } }))); done.set('B4 Book', m.map((x) => ({ json: x.book ? { statusCode: 200, body: x.book } : { statusCode: 503 } })));
      code('SIGNAL LOGGER', code('SIGNAL RANKING & TOP 5 SELECTION', done.get('B4 Book')));
    }
  }
  return code('B4 Packet', code('B2 Decisions', [{ json: {} }]))[0].json;
}
// The part of a decision that does not depend on the minute of the decision (T2). The rest is T2b.
const LATER = ['quality', 'book', 'final_rank', 'status', 'stage', 'reason'];
export const scoring = (d) => { const { ...x } = d; for (const k of LATER) delete x[k]; if (x.checks) { x.checks = { ...x.checks }; delete x.checks.freshness; } return x; };
export const reasons = (d) => [d.reason].flat().filter(Boolean);

const M = 60_000, T0 = Date.UTC(2026, 11, 17, 16);
// One row that gives LONG and its mirror that gives SHORT; every other case is one of them with a change.
const base = (side, symbol, rank, T = T0) => { const s = side === 'LONG' ? 1 : -1, p = 100; return { T, symbol, scan_cycle_id: `b4:USDM:2h:${T}`, cycle_timestamp: new Date(T).toISOString(), market: 'USDM', tier: 1, symbol_id: rank, rank_position: rank, data_status: 'VALID', input_hash: 'a'.repeat(64), history: { count: 1000 },
  adx_2h: 32, close_price: p, open_price: p - s * 0.4, high_price: p + 0.5, low_price: p - 0.5, latest_1m_price: p, ema_20_1h: p - s, ema_20_2h: p - s * 1.5, ema_50_2h: p - s * 3, ema_200_2h: p - s * 6, vwap_1h: p - s * 0.8, atr_1h: 1.25, median_volume_1h: 1000, cs_volume: 1500, rsi_2h: 50 + s * 10, rsi_1h: 50 + s * 8, stochrsi_k_1h: 50 + s * 12,
  willr_2h: -50 + s * 20, mfi_2h: 50 + s * 10, obv_1h: s * 33, macd_value_2h: s * 0.6, macd_signal_2h: s * 0.3, macd_histogram_2h: s * 0.3, macd_histogram_1h: s * 0.03, macd_value_1h: s * 0.06, macd_signal_1h: s * 0.03, candle_volume: 1500, bbw_1h: 1.5, bbw_verified: true, tickSize: '0.01', stepSize: '0.001', minQty: '0.001', minNotional: '5',
  structure: { highs: [p + 20], lows: [p - 20] } }; };
const NOW = T0 + 185_000, bars = (p = 100, T = T0, at = NOW) => Array.from({ length: Math.floor((at - T) / M) + 1 }, (_, i) => [T + i * M, `${p}`, `${p + 0.05}`, `${p - 0.05}`, `${p}`]), book = (symbol, p = 100, at = NOW) => ({ symbol, bidPrice: `${p}`, askPrice: `${p + 0.01}`, bidQty: '100', askQty: '100', time: at });
const S = 'BTCUSDT', POSITIVE = ['adx_2h', 'close_price', 'open_price', 'high_price', 'low_price', 'latest_1m_price', 'ema_20_1h', 'ema_20_2h', 'ema_50_2h', 'ema_200_2h', 'vwap_1h', 'atr_1h', 'median_volume_1h', 'cs_volume'], NUMERIC = ['rsi_2h', 'rsi_1h', 'stochrsi_k_1h', 'willr_2h', 'mfi_2h', 'obv_1h', 'macd_value_2h', 'macd_signal_2h', 'macd_histogram_2h', 'macd_histogram_1h', 'candle_volume', 'bbw_1h'];
const edge = (f) => (s, r) => f(r, s === 'LONG' ? 1 : -1);
// [name, the status and reason that have to come out, change of the row, change of the market]
export const CASES = [
  ['selected', 'SELECTED', null], ['wide spread is only marked for review', 'SELECTED', null, (m) => { m.book.askPrice = '101'; }], ['no book', 'SELECTED', null, (m) => { m.book = null; }],
  ...POSITIVE.flatMap((k) => [[`${k} missing`, `INVALID_${k}`, (s, r) => { r[k] = null; }], [`${k} is 0`, `INVALID_${k}`, (s, r) => { r[k] = 0; }]]), ...NUMERIC.map((k) => [`${k} missing`, `INVALID_${k}`, (s, r) => { r[k] = null; }]),
  ['no input hash', 'INVALID_INPUT_HASH', (s, r) => { r.input_hash = ''; }], ['another tier', 'INVALID_IDENTITY', (s, r) => { r.tier = 2; }], ['rank 6', 'INVALID_IDENTITY', (s, r) => { r.rank_position = 6; }], ['invalid data status', 'INVALID_IDENTITY', (s, r) => { r.data_status = 'STALE'; }], ['short history', 'INSUFFICIENT_HISTORY', (s, r) => { r.history.count = 199; }],
  ['RSI over 100', 'RANGE', (s, r) => { r.rsi_2h = 101; }], ['Williams above 0', 'RANGE', (s, r) => { r.willr_2h = 1; }], ['high under the close', 'RANGE', (s, r) => { r.high_price = 99.5; }], ['BBW does not agree', 'BBW_MISMATCH', (s, r) => { r.bbw_verified = false; }],
  ['volume under 0.3 of the median', 'VOLUME_RATIO_BELOW_0.3', (s, r) => { r.candle_volume = 299; }], ['volume under 0.5', 'volume_ratio', (s, r) => { r.candle_volume = 400; }],
  ['no direction', 'NEUTRAL', edge((r) => { Object.assign(r, { ema_20_1h: 100, ema_20_2h: 100, ema_50_2h: 100, ema_200_2h: 100, vwap_1h: 100, macd_value_2h: 0, macd_signal_2h: 0, macd_histogram_2h: 0, macd_histogram_1h: 0, rsi_2h: 50, rsi_1h: 50, stochrsi_k_1h: 50, willr_2h: -50, mfi_2h: 50, open_price: 100, obv_1h: 0 }); })],
  ['no tick size', 'MISSING_MARKET_INPUT', (s, r) => { r.tickSize = 0; }], ['the last minute moved away', 'PRICE_CONFLICT', (s, r) => { r.latest_1m_price = 100.05; }], ['a price between two ticks', 'ENTRY_OFF_GRID', (s, r) => { r.close_price = r.latest_1m_price = 100.003; }], ['a tick bigger than the distance', 'GRID_COLLISION', (s, r) => { r.tickSize = 100; }], ['a price that is not a safe number', 'UNSAFE_PRICE', (s, r) => { r.tickSize = 1e-15; }],
  ['the zone is wider than allowed', 'entry_validation', (s, r) => { r.atr_1h = 7; }], ['the costs eat the profit', 'net_rr', (s, r) => { r.atr_1h = 0.1; }], ['the score is under the floor', 'score_floor', (s, r) => { r.adx_2h = 16; r.rsi_2h = s === 'LONG' ? 79 : 21; r.mfi_2h = s === 'LONG' ? 88 : 12; r.stochrsi_k_1h = s === 'LONG' ? 97 : 3; r.willr_2h = s === 'LONG' ? -2 : -98; }],
  ['no minutes from Binance', 'MISSING_FRESHNESS', null, (m) => { m.bars = null; }], ['a minute is missing', 'MISSING_FRESHNESS', null, (m) => { m.bars.splice(1, 1); }], ['the stop was reached', 'SL_ALREADY_REACHED', null, (m, s) => { m.bars[1][s === 'LONG' ? 3 : 2] = s === 'LONG' ? '90' : '110'; }], ['the first target was reached', 'TP1_ALREADY_REACHED', null, (m, s) => { m.bars[1][s === 'LONG' ? 2 : 3] = s === 'LONG' ? '110' : '90'; }],
];
// Runs one case with both files. Also a cycle of five symbols for the ranking.
export function controlled(files) {
  const out = [], one = (rows, market) => files.map((w) => run(w, { T: T0, scan_cycle_id: `b4:USDM:2h:${T0}`, rows }, market, NOW));
  for (const side of ['LONG', 'SHORT']) for (const [name, want, change, move] of CASES) {
    const row = base(side, S, 1), m = { bars: bars(), book: book(S) }; change?.(side, row); move?.(m, side); const [a, b] = one([row], () => m), d = a.decisions[0];
    out.push({ name: `${side}: ${name}`, side, want, status: d.status, got: d.status === 'SELECTED' ? 'SELECTED' : reasons(d).join('+'), direction: d.signal_direction ?? null, signals: a.signals.length, later: /minutes|minute is|reached|book|spread/.test(name), hit: want === 'SELECTED' ? d.status === want : d.status !== 'SELECTED' && reasons(d).includes(want), same: text(a) === text(b), output: a });
  }
  const five = ['ETHUSDT', 'BTCUSDT', 'SOLUSDT', 'XRPUSDT', 'BNBUSDT'].map((symbol, i) => ({ ...base(i % 2 ? 'SHORT' : 'LONG', symbol, i + 1), adx_2h: 32 + i }));
  const [a, b] = one(five, (symbol) => ({ bars: bars(), book: book(symbol) })), ranks = a.signals.map((x) => x.final_rank);
  out.push({ name: 'five symbols: the ranking', want: 'SELECTED', status: 'SELECTED', got: 'SELECTED', signals: a.signals.length, hit: text(ranks) === text([1, 2, 3, 4, 5]), same: text(a) === text(b), output: a });
  return out;
}
// Rows for the synthetic archive: like the base rows with other numbers in each cycle. No random generator: the same rows every time.
export function synthetic(row, k) {
  const wave = (n, a) => Math.sin(k * (0.37 + n * 0.11) + n) * a, side = wave(1, 1) >= 0 ? 'LONG' : 'SHORT', x = base(side, row.symbol, row.rank_position, row.T), f = row.close_price / 100, tick = row.close_price > 1000 ? 0.1 : 0.001, grid = (v) => Number((Math.round(v / tick) * tick).toPrecision(12));
  for (const n of ['open_price', 'high_price', 'low_price', 'ema_20_1h', 'ema_20_2h', 'ema_50_2h', 'ema_200_2h', 'vwap_1h']) x[n] = grid(x[n] * f); x.close_price = x.latest_1m_price = grid(row.close_price); x.high_price = Math.max(x.high_price, x.close_price, x.open_price); x.low_price = Math.min(x.low_price, x.close_price, x.open_price);
  x.structure = { highs: [grid(120 * f)], lows: [grid(80 * f)] };
  Object.assign(x, { tickSize: tick, atr_1h: (1.25 + wave(2, 0.6)) * f, adx_2h: 27 + wave(3, 13), rsi_2h: x.rsi_2h + wave(4, 9), rsi_1h: x.rsi_1h + wave(5, 9), mfi_2h: x.mfi_2h + wave(6, 15), candle_volume: 900 + wave(7, 850), macd_histogram_1h: x.macd_histogram_1h + wave(8, 0.04), bbw_1h: 1.6 + wave(9, 1) });
  const { input_hash, history, ...rest } = x; return { ...rest, history, scan_cycle_id: row.scan_cycle_id, symbol_id: row.symbol_id }; // input_hash comes from the database
}
export const marketOf = (body, decisions) => (symbol) => { const row = body.rows.find((r) => r.symbol === symbol), at = body.T + 185_000, d = decisions?.find((x) => x.symbol === symbol)?.book; return { bars: [0, 1, 2, 3].map((i) => [body.T + i * M, `${row.close_price}`, `${row.close_price}`, `${row.close_price}`, `${row.close_price}`]), book: d?.bidPrice != null ? { ...d, symbol } : { ...book(symbol, row.close_price, at), askPrice: `${row.close_price * 1.0001}` } }; };
