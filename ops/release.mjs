// F67-01: what exactly is audited, approved, prepared and executed. One flat list; its fingerprint stands in the approval of the owner and in every decision.
//   node ops/release.mjs <release.json>      prints the line of the approval; it approves nothing itself
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
export const DATES = ['warmup_from', 'starts_at', 'scan_end', 'drain_end'], SERVICES = ['postgres', 'api', 'dashboard', 'backup'], FLOWS = ['scanner', 'monitor', 'skipped'];
// db/period_lib.sh calculates the same fingerprint in SQL: the same keys in the same order.
export const KEYS = ['environment', 'project', 'host', 'period', ...DATES, 'git_sha', 'config_hash', ...SERVICES.map((k) => `image_${k}`), ...FLOWS.map((k) => `workflow_${k}`)];
export const identity = (r) => ({ environment: r?.environment, project: r?.project, host: r?.host, period: r?.period?.name, ...Object.fromEntries(DATES.map((k) => [k, r?.period?.[k]])), git_sha: r?.git_sha, config_hash: r?.config_hash, ...Object.fromEntries(SERVICES.map((k) => [`image_${k}`, r?.images?.[k]])), ...Object.fromEntries(FLOWS.map((k) => [`workflow_${k}`, r?.workflows?.[k]])) });
export const incomplete = (i) => KEYS.filter((k) => typeof i?.[k] !== 'string' || !i[k] || /\s/.test(i[k]));
export const fingerprint = (i) => { const bad = incomplete(i); if (bad.length) throw Error(`the release has no ${bad.join()}`); return createHash('sha256').update(KEYS.map((k) => `${k}=${i[k]}`).join('\n')).digest('hex'); };
export const differs = (want, have) => Object.keys(have).filter((k) => want?.[k] !== have[k]);
export const approvalLine = (r) => { const i = identity(r); return `APPROVED PERIOD ${i.period} ${DATES.map((k) => i[k]).join(' ')} RELEASE ${fingerprint(i)}`; };
// The revision of the files that are used here; null when one of them was changed.
export const checkout = () => { const git = (...a) => execFileSync('git', a, { cwd: new URL('..', import.meta.url).pathname, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim(); try { return git('status', '--porcelain', '--', 'api', 'backup', 'dashboard', 'db', 'deploy', 'n8n', 'ops') === '' ? git('rev-parse', 'HEAD') : null; } catch { return null; } };
// The images that really run, as docker names them; without --no-trunc it leaves the digest out.
export const running = (project) => Object.fromEntries(SERVICES.map((k) => { let v = ''; try { v = execFileSync('docker', ['ps', '--no-trunc', '--filter', `label=com.docker.compose.project=${project}`, '--filter', `label=com.docker.compose.service=${k}`, '--filter', 'health=healthy', '--format', '{{.Image}}'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] }).trim(); } catch { /* empty: not running */ } return [`image_${k}`, v]; }));
if (process.argv[1]?.endsWith('release.mjs') && process.argv[2] === '--checkout') console.log(checkout() ?? 'changed'); else if (process.argv[1]?.endsWith('release.mjs')) { try { console.log(approvalLine(JSON.parse(readFileSync(process.argv[2], 'utf8')))); } catch (e) { console.error(`REFUSED ${e.message.split('\n')[0]}`); process.exitCode = 1; } }
