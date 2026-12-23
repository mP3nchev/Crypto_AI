// Names come from the environment, secrets only from files. A missing or malformed value stops the start with its name, never its content.
import { readFileSync } from 'node:fs';
import { parseLogin, type Login } from './password.ts';

export type Config = {
  dbHost: string; dbPort: number; appDatabase: string;
  apiPassword: string; reportPassword: string; token: string; login: Login;
  origin: string; trustedProxy: string; backupStatus: string;
  publicPort: number; internalPort: number;
};

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const value = (name: string, fallback?: string) => {
    const v = env[name] || fallback;
    if (!v) throw Error(`CONFIG_MISSING ${name}`);
    return v;
  };
  const secret = (name: string, min: number) => {
    const path = value(name);
    let v: string;
    try { v = readFileSync(path, 'utf8').trim(); } catch { throw Error(`SECRET_MISSING ${name}`); }
    if (v.length < min) throw Error(`SECRET_TOO_SHORT ${name}`);
    return v;
  };
  const port = (name: string, fallback: string) => {
    const v = value(name, fallback);
    if (!/^\d{1,5}$/.test(v)) throw Error(`CONFIG_INVALID ${name}`);
    return +v;
  };
  const origin = value('PUBLIC_ORIGIN');
  if (!/^https:\/\/[a-z0-9.-]+$/.test(origin)) throw Error('CONFIG_INVALID PUBLIC_ORIGIN');
  return {
    dbHost: value('DB_HOST'), dbPort: port('DB_PORT', '5432'), appDatabase: value('APP_DATABASE', 'crypto_app'),
    apiPassword: secret('API_PASSWORD_FILE', 32), reportPassword: secret('REPORT_PASSWORD_FILE', 32), token: secret('TOKEN_FILE', 32),
    login: parseLogin(secret('LOGIN_FILE', 1)),
    origin, trustedProxy: env.TRUSTED_PROXY || defaultGateway(), backupStatus: env.BACKUP_STATUS_FILE || '',
    publicPort: port('PUBLIC_PORT', '8080'), internalPort: port('INTERNAL_PORT', '8081'),
  };
}

// Traefik runs in the network of the host, so its requests come from the gateway of the "edge" network. Port 8080 is not published,
// and the other containers of the network have addresses of their own.
export function defaultGateway(file = '/proc/net/route'): string {
  let routes = '';
  try { routes = readFileSync(file, 'utf8'); } catch { /* not Linux */ }
  const gateway = routes.split('\n').map((l) => l.split('\t')).find((f) => f[1] === '00000000' && f[2])?.[2];
  return gateway ? gateway.match(/../g)!.reverse().map((x) => parseInt(x, 16)).join('.') : 'none';
}
