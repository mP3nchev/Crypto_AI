// node n8n/tools/export.mjs <live-export.json> <scanner|monitor>
// Writes the sanitised full archive and the base that future working copies start from.
import { writeFileSync } from 'node:fs';
import { read, sanitize, reachable, subset, findSecrets } from './lib.mjs';
const [src, kind] = process.argv.slice(2);
if (!src || !['scanner', 'monitor'].includes(kind)) throw Error('usage: export.mjs <live.json> <scanner|monitor>');
const raw = read(src), full = sanitize(raw), secrets = findSecrets(full);
if (secrets.length) throw Error('SECRET_LIKE_VALUE ' + secrets.join(','));
const root = new URL('..', import.meta.url).pathname, save = (f, v) => writeFileSync(root + f, JSON.stringify(v, null, 1) + '\n');
const base = subset(full, reachable(full));
save(`archive/${kind}.full.json`, { versionId: (raw.workflow ?? raw).activeVersionId, ...full });
save(`base/${kind}.json`, base);
console.log(kind, 'archive', full.nodes.length, 'base', base.nodes.length);
