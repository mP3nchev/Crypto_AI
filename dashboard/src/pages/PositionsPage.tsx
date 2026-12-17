import { useSearchParams } from 'react-router-dom';
import { useReport } from '../components/Layout';
import { fmt, stamp, tone } from '../lib/reports';
import { reportParams } from '../lib/api';
export function PositionsPage() {
  const { positions, count } = useReport();
  const [sp, set] = useSearchParams();
  const { p_page: page, p_tz: tz } = reportParams(sp);
  function change(k: string, v: string) {
    const q = new URLSearchParams(sp);
    q.set(k, v);
    set(q);
  }
  return (
    <section>
      <h2>Позиции · {count}</h2>
      <p>Издадени или затворени през периода. Отворете актив за оригиналните нива и хронологията.</p>
      <div className="scroll">
        <table>
          <thead>
            <tr>
              {['Актив', 'Издаване', 'Посока', 'Статус', 'Score', 'Вход', 'Остатък', 'Нетно', 'R'].map(
                (k) => (
                  <th key={k}>{k}</th>
                ),
              )}
            </tr>
          </thead>
          <tbody>
            {positions.map((p) => (
              <tr key={p.signal_id}>
                <td>
                  <button className="blue" onClick={() => change('id', p.signal_id)}>
                    {p.symbol} · {p.timeframe}
                  </button>
                </td>
                <td>{stamp(p.available_at, tz)}</td>
                <td>{p.direction}</td>
                <td>
                  {p.status} {p.data_status === 'DATA_GAP' ? '⚠' : ''}
                </td>
                <td>{fmt(p.score)}</td>
                <td>{fmt(p.x, 5)}</td>
                <td>{fmt(p.remaining, 5)}</td>
                <td className={tone(p.pnl)}>{fmt(p.pnl)}</td>
                <td>{fmt(p.net_r, 3)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {!positions.length && <p className="empty">Няма позиции за избраните филтри.</p>}
      <div className="labelrow">
        <button disabled={page === 0} onClick={() => change('page', String(page - 1))}>
          Назад
        </button>
        <span>Страница {page + 1}</span>
        <button disabled={count <= (page + 1) * 50} onClick={() => change('page', String(page + 1))}>
          Напред
        </button>
      </div>
    </section>
  );
}
