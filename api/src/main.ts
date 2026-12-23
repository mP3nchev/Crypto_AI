import { loadConfig } from './config.ts';
import { Database } from './db.ts';
import { internalApp } from './internal.ts';
import { publicApp } from './reports.ts';

const log = (line: object) => console.log(JSON.stringify(line));
try {
  const c = loadConfig();
  const at = { host: c.dbHost, port: c.dbPort, appDatabase: c.appDatabase };
  // n8n works with one period at a time; a visitor may compare two.
  const write = new Database({ ...at, user: 'crypto_api', password: c.apiPassword }, 1);
  const read = new Database({ ...at, user: 'crypto_report', password: c.reportPassword }, 2);
  const inside = internalApp(c, write, log), outside = publicApp(c, read, log);
  await inside.listen({ port: c.internalPort, host: '0.0.0.0' });
  await outside.listen({ port: c.publicPort, host: '0.0.0.0' });
  log({ t: new Date().toISOString(), started: true });
  const stop = async () => { await Promise.allSettled([inside.close(), outside.close()]); await Promise.allSettled([write.close(), read.close()]); process.exit(0); };
  process.once('SIGTERM', stop); process.once('SIGINT', stop);
} catch (e) { // before the first request, for example a missing secret
  console.error(`ERROR ${(e as Error).message}`); process.exit(1);
}
