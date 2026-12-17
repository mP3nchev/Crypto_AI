import { describe, it, expect } from 'vitest';
import { reportParams } from '../src/lib/api';
import { fmt, pct } from '../src/lib/reports';
describe('Batch 7', () => {
  it('one run and URL state', () => {
    const f = reportParams(
      new URLSearchParams('run=r1&run=r2&v=FIX&from=2026-03-29&asset=BTCUSDT&dir=SHORT&tz=UTC&group=band'),
    );
    expect(f).toMatchObject({
      p_run: 'r1',
      p_version: 'FIX',
      p_from: '2026-03-29',
      p_symbol: 'BTCUSDT',
      p_direction: 'SHORT',
      p_tz: 'UTC',
      p_group: 'band',
    });
  });
  it('null vs zero', () => {
    expect(fmt(null)).toBe('N/A');
    expect(pct(null)).toBe('N/A');
    expect(fmt(0)).not.toBe('N/A');
  });
  it('safe defaults', () => {
    expect(reportParams(new URLSearchParams('page=-5&tz=bad'))).toMatchObject({
      p_page: 0,
      p_run: 'b4',
      p_tz: 'Europe/Sofia',
    });
  });
});
