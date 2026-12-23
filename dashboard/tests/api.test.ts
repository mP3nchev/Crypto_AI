import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { ApiError, choosePeriod, explain, isLive, login, logout, readSession, report, reportUrl, SESSION_EXPIRED_EVENT, skipped, type Period } from '../src/lib/api';

const period = (name: string, status: string): Period => ({ name, status, starts_at: '', scan_end: '', drain_end: '' });
const expired = vi.fn();
const answer = (status: number, body: string | null, headers = {}) => vi.fn().mockImplementation(async () => new Response(body, { status, headers }));
const failure = async (p: Promise<unknown>) => p.then(() => { throw Error('no error'); }, (e: ApiError) => e);
beforeEach(() => { const w = new EventTarget(); w.addEventListener(SESSION_EXPIRED_EVENT, expired); vi.stubGlobal('window', w); });
afterEach(() => { vi.unstubAllGlobals(); expired.mockReset(); });

describe('periods', () => {
  const list = [period('b', 'ARCHIVED'), period('live', 'ACTIVE'), period('a', 'ARCHIVED')];
  it('takes the one of the URL, else the live one, else the newest', () => {
    expect(choosePeriod(list, 'a')?.name).toBe('a');
    expect(choosePeriod(list, null)?.name).toBe('live');
    expect(choosePeriod([list[0], list[2]], null)?.name).toBe('b');
    expect(choosePeriod([], null)).toBeUndefined();
  });
  it('does not put another period in the place of an unknown one', () => expect(choosePeriod(list, 'x')).toBeUndefined());
  it('knows which ones still change', () => expect(['WARMUP', 'ACTIVE', 'DRAINING', 'CLOSED', 'ARCHIVED'].map((s) => isLive(period('p', s)))).toEqual([true, true, true, false, false]));
  it('names the period in every request', async () => {
    const f = answer(200, '{}'); vi.stubGlobal('fetch', f); await skipped('a & b'); await report('old', new URLSearchParams('asset=BTCUSDT&page=-1&tz=x&period=other'));
    expect(f.mock.calls.map((c) => c[0])).toEqual(['/api/skipped?period=a+%26+b', '/api/report?period=old&p_run=b4&p_symbol=BTCUSDT&p_tz=Europe%2FSofia&p_group=symbol&p_page=0']);
    expect(reportUrl('old', new URLSearchParams('page=2'))).toContain('p_page=2');
  });
});

describe('answers', () => {
  it('sends the login as JSON and the logout without a body', async () => {
    const f = answer(204, null); vi.stubGlobal('fetch', f); await login('u', 'p'); await logout();
    expect(f.mock.calls.map(([path, o]) => [path, o.method, o.body])).toEqual([['/api/login', 'POST', '{"username":"u","password":"p"}'], ['/api/logout', 'POST', undefined]]);
  });
  it('tells about the end of the session once it is known, but not at the first question', async () => {
    vi.stubGlobal('fetch', answer(401, '{"code":"UNAUTHORIZED"}'));
    await failure(readSession()); expect(expired).not.toHaveBeenCalled(); await failure(skipped('a')); expect(expired).toHaveBeenCalledOnce();
  });
  it('a wrong password is not an expired session', async () => {
    vi.stubGlobal('fetch', answer(401, '{"code":"WRONG_LOGIN"}')); const e = await failure(login('u', 'p')); expect(expired).not.toHaveBeenCalled(); expect(explain(e)).toMatch(/^Неуспешен вход/);
  });
  it('a page of a proxy and no answer at all are errors', async () => {
    vi.stubGlobal('fetch', answer(200, '<html>')); expect((await failure(skipped('a'))).status).toBe(502);
    vi.stubGlobal('fetch', answer(503, 'Bad')); expect((await failure(skipped('a'))).status).toBe(503);
    vi.stubGlobal('fetch', vi.fn().mockRejectedValue(new TypeError())); expect(explain(await failure(skipped('a')))).toMatch(/^Няма връзка/);
  });
  it('429 says how long', async () => { vi.stubGlobal('fetch', answer(429, '{"code":"TOO_MANY_ATTEMPTS"}', { 'retry-after': '61' })); expect(explain(await failure(login('u', 'p')))).toContain('след 2 мин.'); });
  it('never shows the text of an unknown error', () => { expect(explain(new Error('secret'))).toBe('Възникна грешка в сървъра. Опитайте отново.'); expect(explain(new ApiError(403, 'WRONG_ORIGIN'))).toMatch(/отказан/); });
});
