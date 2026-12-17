import type { PostgrestError } from '@supabase/supabase-js';
import { requireClient } from './supabase';
import type { Report } from './reports';
export const SESSION_EXPIRED_EVENT = 'paper:session-expired';

export class ApiError extends Error {
  constructor(
    message: string,
    public code?: string,
    public isAuth = false,
  ) {
    super(message);
  }
}

function fail(error: PostgrestError | { message: string; code?: string }): never {
  const code = error.code ?? '';
  const msg = error.message ?? 'Unknown error';
  const isAuth = code === 'PGRST301' || code === 'PGRST302' || /jwt|expired|not authenticated/i.test(msg);
  if (isAuth) window.dispatchEvent(new Event(SESSION_EXPIRED_EVENT));
  throw new ApiError(msg, code, isAuth);
}

async function rpc<T>(fn: string, params: Record<string, unknown> = {}): Promise<T> {
  const { data, error } = await requireClient().rpc(fn, params);
  if (error) fail(error);
  return data as T;
}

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
export function report(sp: URLSearchParams) {
  return rpc<Report>('crypto_b7_report', reportParams(sp));
}
