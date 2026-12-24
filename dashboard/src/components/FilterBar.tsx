import { useSearchParams } from 'react-router-dom';
import { groups, type Report } from '../lib/reports';
import { reportParams } from '../lib/api';
export function FilterBar({ data }: { data?: Report }) {
  const [sp, set] = useSearchParams(),
    p = reportParams(sp);
  function change(k: string, v: string) {
    const q = new URLSearchParams(sp);
    q.delete('page');
    q.delete('id');
    q.delete('month');
    if (k === 'run') {
      q.delete('v');
      q.delete('asset');
    }
    if (v) q.set(k, v);
    else q.delete(k);
    set(q);
  }
  function list(label: string, k: string, values: string[], empty = true, def = '') {
    const v = sp.get(k) || def;
    return (
      <label>
        {label}
        <select value={v} onChange={(e) => change(k, e.target.value)}>
          {empty && <option value="">Всички</option>}
          {[...new Set([...values, v])].filter(Boolean).map((x) => (
            <option key={x} value={x}>
              {k === 'group' ? groups[x] || x : x}
            </option>
          ))}
        </select>
      </label>
    );
  }
  return (
    <div className="filters">
      {list('Симулация', 'run', data?.runs || [], false, p.p_run)}
      {list('Версия', 'v', data?.versions || [])}
      {list('Актив', 'asset', data?.symbols || [])}
      {list('Посока', 'dir', ['LONG', 'SHORT'])}
      {['from', 'to'].map((k, i) => (
        <label key={k}>
          {i ? 'До' : 'От'}
          <input type="date" value={sp.get(k) || ''} onChange={(e) => change(k, e.target.value)} />
        </label>
      ))}
      {list('Часова зона', 'tz', ['Europe/Sofia', 'UTC'], false, p.p_tz)}
      {list('Разрез', 'group', Object.keys(groups), false, p.p_group)}
      <button onClick={() => set({ run: p.p_run, ...(sp.get('period') ? { period: sp.get('period')! } : {}) })}>Изчисти</button>
    </div>
  );
}
