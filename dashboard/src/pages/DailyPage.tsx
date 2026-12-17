import { useReport } from '../components/Layout';
import { fmt, pct, tone, stamp, type Report } from '../lib/reports';
import { useSearchParams } from 'react-router-dom';
import { reportParams } from '../lib/api';
function Curve({ rows, tz }: { rows: Report['curve']; tz: string }) {
  const vals = rows.flatMap((r) => [r.balance, r.equity]);
  if (!rows.length) return <p className="empty">Няма почасови снимки за периода.</p>;
  const min = vals.reduce((a, b) => Math.min(a, b)),
    max = vals.reduce((a, b) => Math.max(a, b));
  function path(k: 'balance' | 'equity') {
    return rows
      .map(
        (r, i) =>
          (i ? 'L' : 'M') +
          (20 + (740 * i) / Math.max(1, rows.length - 1)) +
          ',' +
          (max === min ? 85 : 155 - ((r[k] - min) / (max - min)) * 135),
      )
      .join(' ');
  }
  return (
    <>
      <svg role="img" aria-label="Капитал и баланс" viewBox="0 0 780 180">
        {[20, 65, 110, 155].map((y) => (
          <path key={y} d={'M20 ' + y + 'h740'} stroke="#293749" />
        ))}
        <path d={path('balance')} fill="none" stroke="#609cff" strokeDasharray="7 5" strokeWidth="3" />
        <path d={path('equity')} fill="none" stroke="#40dfb1" strokeWidth="2.5" />
        {rows.length === 1 && <circle cx="20" cy="85" r="4" fill="#40dfb1" />}
      </svg>
      <div className="labelrow">
        <span>{stamp(rows[0].as_of, tz)}</span>
        <span>
          {fmt(min)} — {fmt(max)} USDT
        </span>
        <span>{stamp(rows[rows.length - 1].as_of, tz)}</span>
      </div>
    </>
  );
}
export function DailyPage() {
  const d = useReport(),
    s = d.stats,
    p = d.portfolio,
    tz = reportParams(useSearchParams()[0]).p_tz;
  const top = [
    ['Капитал', fmt(p.equity)],
    ['Баланс', fmt(p.balance)],
    ['Свободни средства', fmt(p.free)],
    ['Макс. спад', pct(p.cursor_ms == null || p.max_drawdown == null ? null : 100 * p.max_drawdown)],
  ];
  const trade = [
    ['Затворени', s.trades],
    ['Печеливши', s.wins],
    ['Губещи', s.losses],
    ['Неутрални', s.neutral],
    ['Win Rate', pct(s.win_rate)],
    ['Profit Factor', fmt(s.pf)],
    ['Бруто', fmt(s.gross)],
    ['Такси', fmt(s.fees)],
    ['Funding', fmt(s.funding)],
    ['Нетно', fmt(s.net)],
    ['Средно USDT', fmt(s.expectancy, 4)],
    ['Средно R', fmt(s.expectancy_r, 3)],
  ];
  return (
    <>
      <p>Капиталът и спадът са за цялата симулация {d.run}. Периодът ограничава графиката.</p>
      <div className="metrics">
        {top.map(([k, v]) => (
          <section key={k}>
            <small>{k}</small>
            <strong>{v}</strong>
          </section>
        ))}
      </div>
      <div className="panels">
        <section>
          <div className="labelrow">
            <h2>Почасова оценка</h2>
            <span>
              <b className="plus">Капитал</b> · <b className="blue">Баланс</b>
            </span>
          </div>
          <Curve rows={d.curve} tz={tz} />
        </section>
        <section>
          <h2>Издадени сигнали · {s.signals}</h2>
          <div className="labelrow">
            <span>
              Активация · {s.activated} от {s.qualified}
            </span>
            <b className="plus">{pct(s.activation)}</b>
          </div>
          <p>Изключени от изчислението · {s.excluded}</p>
          <div className="states">
            {Object.entries(d.states).map(([k, v]) => (
              <div key={k}>
                {k}
                <b>{v}</b>
              </div>
            ))}
          </div>
        </section>
      </div>
      <h2>Сделки по дата на затваряне</h2>
      <div className="metrics compact">
        {trade.map(([k, v]) => (
          <section key={k}>
            <small>{k}</small>
            <strong className={k === 'Нетно' ? tone(s.net) : ''}>{v}</strong>
          </section>
        ))}
      </div>
      <p>
        Процентът на активация включва само ясни сигнали с приключил срок за вход. Печалба и загуба се отчитат
        извън ±0,01 USDT.
      </p>
    </>
  );
}
