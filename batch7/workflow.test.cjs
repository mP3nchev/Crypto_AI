// Offline-only. No transport, endpoints, credentials or side effects.
const assert = require('node:assert/strict');
const patch = require('./workflow.patch.json');
const find = (name, flow = 'scanner') => patch[flow].find((x) => x.nodeName === name);
assert.equal(find('Send to Telegram').disabled, true);
assert.equal(patch.scanner.find((x) => x.type === 'setWorkflowSettings').settings.timezone, 'UTC');
assert.equal(
  patch.scanner.find((x) => x.type === 'addNode').node.parameters.rule.interval[0].expression,
  '2 8-22/2 * * *',
);
const mode = new Function('$input', '$', find('B2 Mode').parameters.jsCode);
for (const day of ['2026-03-29', '2026-10-25']) {
  for (let h = 8; h <= 22; h += 2) {
    const t = Date.parse(day + 'T' + String(h).padStart(2, '0') + ':00:00Z');
    const input = { first: () => ({ json: { timestamp: new Date(t + 120000).toISOString() } }) };
    assert.equal(mode(input, () => ({ isExecuted: true }))[0].json.T, t);
    assert.equal(mode(input, () => ({ isExecuted: false }))[0].json.batch, 'PREVIEW');
  }
}
const report = new Function('$input', '$', find('B2 Report').parameters.jsCode);
const sample = {
  run_id: 'b4',
  expected_symbols: 1,
  status: 'OK',
  metrics: { confirmed: 1 },
  paper_positions: 1,
  candidates: [{ status: 'SELECTED', symbol: 'BTCUSDT' }],
};
const calls = [];
function emit(result, signal) {
  if (result.status !== 'OK' || result.paper_check !== 'MATCHED' || result.notification === 'DISABLED')
    return 'OFF';
  if (calls.includes(signal.signal_id)) return 'ALREADY_ATTEMPTED';
  for (const key of ['signal_id', 'direction', 'entry', 'sl', 'targets', 'version']) assert.ok(signal[key]);
  calls.push(signal.signal_id);
  return 'DELIVERY_UNKNOWN';
}
const run = (body) =>
  report({ first: () => ({ json: { statusCode: 200, body } }) }, () => ({ isExecuted: false }))[0].json;
const result = run(sample);
assert.equal(emit(result, {}), 'OFF');
for (const status of ['FAILED', 'NO_SIGNALS']) {
  const v = run({
    ...sample,
    status,
    expected_symbols: 0,
    paper_positions: 0,
    metrics: { confirmed: 0 },
    candidates: [],
  });
  assert.equal(v.status, status);
  assert.equal(emit(v, {}), 'OFF');
}
assert.equal(calls.length, 0);
const mock = {
  signal_id: 'test',
  direction: 'LONG',
  entry: 100,
  sl: 99,
  targets: [101, 102, 103],
  version: 'FIX',
};
const simulated = { ...result, notification: 'MOCK_ONLY' };
const before = JSON.stringify(result);
assert.equal(emit(simulated, mock), 'DELIVERY_UNKNOWN');
assert.equal(emit(simulated, mock), 'ALREADY_ATTEMPTED');
assert.equal(JSON.stringify(result), before);
console.log('PASS schedule UTC, manual preview, mock only, no duplicate attempt, report unchanged');
