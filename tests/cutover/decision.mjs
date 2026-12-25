// A decision of one stage as ops/gate.mjs would write it, for tests on throwaway servers: what the gate itself asks is tested in checks.test.mjs.
//   node tests/cutover/decision.mjs <stage> <release.json> <directory>      writes gate-<stage>.json and adds the line of the owner to approvals.txt
import { appendFileSync, readFileSync, writeFileSync } from 'node:fs';
import { approval, decide } from '../../ops/gate.mjs';
import { fingerprint, identity } from '../../ops/release.mjs';
export function decision(stage, r, now = Date.now(), change = {}) {
  const release = identity(r), conditions = decide(stage, {}, undefined, now).conditions.map((c) => ({ ...c, result: 'GO', why: '' }));
  return { kind: 'gate', stage, decision: 'GO', at: new Date(now - 60_000).toISOString(), expires_at: new Date(now + 23 * 3_600_000).toISOString(), synthetic: false, environment: release.environment, period: release.period, release, release_sha: fingerprint(release), go: conditions.length, all: conditions.length, conditions, ...change };
}
if (process.argv[1]?.endsWith('decision.mjs')) { const [stage, file, dir] = process.argv.slice(2), d = decision(stage, JSON.parse(readFileSync(file, 'utf8'))); writeFileSync(`${dir}/gate-${stage}.json`, JSON.stringify(d)); appendFileSync(`${dir}/approvals.txt`, `${approval(stage, d)}\n`); }
