import type { Report } from './reports';
import type { Shadow } from './skipped';

export const SESSION_EXPIRED_EVENT = 'paper:session-expired';

/** `status` is 0 when no answer came. `code` is the code of the API. */
export class ApiError extends Error {
  constructor(
    public status: number,
    public code: string,
    public retryAfter: number | null = null,
  ) {
    super(code);
  }
}

async function call<T>(path: string, body?: object, method = body ? 'POST' : 'GET'): Promise<T> {
  let r: Response, text: string;
  try {
    r = await fetch(path, {
      method,
      credentials: 'same-origin',
      cache: 'no-store',
      headers: body ? { 'content-type': 'application/json' } : undefined,
      body: body ? JSON.stringify(body) : undefined,
      signal: AbortSignal.timeout(65_000),
    });
    text = await r.text();
  } catch {
    throw new ApiError(0, 'UNREACHABLE');
  }
  let data: unknown;
  try {
    data = text ? JSON.parse(text) : undefined;
  } catch {
    throw new ApiError(r.ok ? 502 : r.status, 'NOT_JSON'); // the page of a proxy, not an answer of the API
  }
  if (r.ok) return data as T;
  const code = (data as { code?: string } | undefined)?.code ?? 'UNKNOWN';
  if (r.status === 401 && code === 'UNAUTHORIZED' && path !== '/api/session') window.dispatchEvent(new Event(SESSION_EXPIRED_EVENT));
  throw new ApiError(r.status, code, Number(r.headers.get('retry-after')) || null);
}

export function explain(e: unknown): string {
  const { status, code, retryAfter } = e instanceof ApiError ? e : new ApiError(500, 'UNKNOWN');
  if (code === 'WRONG_LOGIN') return 'Неуспешен вход. Проверете потребителя и паролата.';
  if (code === 'PERIOD_UNKNOWN') return 'Избраният период не съществува.';
  if (status === 0) return 'Няма връзка със сървъра. Опитайте отново.';
  if (status === 400) return 'Невалиден филтър. Проверете избора.';
  if (status === 401) return 'Сесията изтече. Влезте отново.';
  if (status === 403) return 'Достъпът е отказан от този адрес.';
  if (status === 429) return `Твърде много опити. Опитайте отново след ${Math.max(1, Math.ceil((retryAfter ?? 60) / 60))} мин.`;
  if ([502, 503, 504].includes(status)) return 'Сървърът временно не е достъпен. Опитайте отново след малко.';
  return 'Възникна грешка в сървъра. Опитайте отново.';
}

export const readSession = () => call<{ username: string; expires_at: string }>('/api/session');
export const login = (username: string, password: string) => call<void>('/api/login', { username, password });
export const logout = () => call<void>('/api/logout', undefined, 'POST');

export interface Period {
  name: string;
  status: string;
  starts_at: string;
  scan_end: string;
  drain_end: string;
}
export const periods = () => call<Period[]>('/api/periods');
/** The period of the URL, or else the live one, or else the newest one, as the API does. Undefined for an unknown name. */
export const choosePeriod = (list: Period[], name: string | null) => (name ? list.find((p) => p.name === name) : list.find(isLive) ?? list[0]);
export const isLive = (p: Period) => ['WARMUP', 'ACTIVE', 'DRAINING'].includes(p.status);

export function reportParams(sp: URLSearchParams) {
  const page = Number(sp.get('page'));
  return {
    p_run: sp.get('run') || 'b4',
    p_version: sp.get('v') || null,
    p_symbol: sp.get('asset') || null,
    p_direction: sp.get('dir') || null,
    p_from: sp.get('from') || null,
    p_to: sp.get('to') || null,
    p_tz: sp.get('tz') === 'UTC' ? 'UTC' : 'Europe/Sofia',
    p_group: sp.get('group') || 'symbol',
    p_page: Number.isSafeInteger(page) && page >= 0 ? page : 0,
    p_detail: sp.get('id') || null,
  };
}
/** The period is always named, so that the answer never depends on which one is live at that moment. */
export function reportUrl(period: string, sp: URLSearchParams) {
  const q = new URLSearchParams({ period });
  for (const [k, v] of Object.entries(reportParams(sp))) if (v !== null) q.set(k, String(v));
  return `/api/report?${q}`;
}
export const report = (period: string, sp: URLSearchParams) => call<Report>(reportUrl(period, sp));
export const skipped = (period: string) => call<{ last: string | null; rows: Shadow[] }>(`/api/skipped?${new URLSearchParams({ period })}`);
