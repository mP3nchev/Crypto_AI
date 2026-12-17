import { useSearchParams, Link } from 'react-router-dom';
import { useReport } from '../components/Layout';
import { isValidMonth, shiftMonth } from '../lib/calendar';
import { fmt, tone } from '../lib/reports';
export function CalendarPage() {
  const { daily } = useReport();
  const [sp, set] = useSearchParams();
  const raw = sp.get('month') || sp.get('from')?.slice(0, 7) || daily[daily.length - 1]?.day.slice(0, 7);
  const month =
    raw && isValidMonth(raw)
      ? raw
      : new Intl.DateTimeFormat('sv-SE', {
          timeZone: sp.get('tz') === 'UTC' ? 'UTC' : 'Europe/Sofia',
          year: 'numeric',
          month: '2-digit',
        }).format(new Date());
  const start = new Date(month + '-01T00:00:00Z'),
    n = new Date(shiftMonth(month, 1) + '-01T00:00:00Z');
  n.setUTCDate(0);
  function navigate(delta: number) {
    const q = new URLSearchParams(sp);
    const m = shiftMonth(month, delta),
      end = new Date(shiftMonth(m, 1) + '-01T00:00:00Z');
    end.setUTCDate(0);
    q.set('month', m);
    q.set('from', m + '-01');
    q.set('to', end.toISOString().slice(0, 10));
    set(q);
  }
  return (
    <section>
      <div className="labelrow">
        <button onClick={() => navigate(-1)}>Предходен</button>
        <h2>{month}</h2>
        <button onClick={() => navigate(1)}>Следващ</button>
      </div>
      <p>Първи ред — реализиран поток. Втори ред — нетен резултат от затворените сделки. Сумите са в USDT.</p>
      <div className="cal">
        {['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'].map((k) => (
          <small key={k}>{k}</small>
        ))}
        {Array.from({ length: n.getUTCDate() }, (_, i) => {
          const day = month + '-' + String(i + 1).padStart(2, '0'),
            v = daily.find((x) => x.day === day);
          const q = new URLSearchParams(sp);
          q.set('from', day);
          q.set('to', day);
          q.delete('month');
          q.delete('page');
          return (
            <Link
              key={day}
              to={'/?' + q.toString()}
              style={i === 0 ? { gridColumnStart: 1 + ((start.getUTCDay() + 6) % 7) } : undefined}
            >
              <small>{i + 1}</small>
              <b className={tone(v?.net ?? null)}>{fmt(v?.net)}</b>
              <span>
                {fmt(v?.closed_net)} · {v?.trades ?? '—'}
              </span>
            </Link>
          );
        })}
      </div>
    </section>
  );
}
