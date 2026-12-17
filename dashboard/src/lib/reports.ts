export type Value = number | null;
export interface Stats {
  label: string | null;
  signals: number;
  qualified: number;
  excluded: number;
  activated: number;
  activation: Value;
  refusals: number;
  gaps: number;
  trades: number;
  wins: number;
  losses: number;
  neutral: number;
  win_rate: Value;
  pf: Value;
  expectancy: Value;
  expectancy_r: Value;
  total_r: Value;
  net: Value;
  gross: Value;
  fees: Value;
  funding: Value;
}
export interface Signal {
  signal_id: string;
  symbol: string;
  version: string;
  timeframe: string;
  status: string;
  reason: string | null;
  direction: string;
  score: Value;
  regime: string;
  cycle: string;
  structure: string;
  volatility: string;
  data_status: string;
  available_at: string;
  entry_expires_at: string;
  model_entry_ms: Value;
  closed_ms: Value;
  entry_lo: Value;
  entry_hi: Value;
  e: number;
  sl: number;
  tp1: number;
  tp2: number;
  tp3: number;
  allocations: string[];
  x: Value;
  qty: Value;
  remaining: Value;
  gross: Value;
  fees: Value;
  funding_usd: Value;
  pnl: Value;
  net_r: Value;
  book_review: boolean | null;
}
export interface Report {
  run: string;
  runs: string[];
  versions: string[];
  symbols: string[];
  stats: Stats;
  states: Record<string, number>;
  groups: Stats[];
  portfolio: {
    balance: number;
    equity: Value;
    free: Value;
    max_drawdown: Value;
    margin: Value;
    cursor_ms: Value;
  };
  curve: { as_of: number; balance: number; equity: number; dd: number }[];
  times: { kind: string; resolution: string; n: number; mean: number; median: number }[];
  health: {
    last_ok: string | null;
    last_processed: Value;
    paused: string | null;
    delayed: boolean;
    gaps: number;
    unresolved: number;
    missed_31d: number;
    credential_expires: string | null;
    configured_starts: number;
  };
  jobs: {
    kind: string;
    due: string;
    status: string;
    seconds: Value;
    requests: Value;
    retries: Value;
    errors: Value;
  }[];
  daily: {
    day: string;
    net: Value;
    gross: Value;
    fees: Value;
    funding: Value;
    closed_net: Value;
    trades: Value;
  }[];
  positions: Signal[];
  count: number;
  detail:
    | (Signal & {
        events: {
          event_key: string;
          at_ms: number;
          net: Value;
          fees: Value;
          detail: { quantity?: number; price?: number; fill?: number; reason?: string };
        }[];
      })
    | null;
}
export const groups: Record<string, string> = {
  symbol: 'Актив',
  direction: 'Посока',
  version: 'Версия',
  tier: 'Tier',
  timeframe: 'Период на сигнала',
  band: 'Score',
  regime: 'Режим',
  cycle: 'BTC · 30 дни',
  structure: 'Структура',
  volatility: 'Волатилност',
};
export const fmt = (v: Value | undefined, d = 2) =>
  v == null ? 'N/A' : v.toLocaleString('bg-BG', { minimumFractionDigits: d, maximumFractionDigits: d });
export const pct = (v: Value) => (v == null ? 'N/A' : fmt(v) + '%');
export const tone = (v: Value) => (v == null || v === 0 ? '' : v > 0 ? 'plus' : 'minus');
export const stamp = (v: Value | string, tz: string) =>
  v == null
    ? 'N/A'
    : new Intl.DateTimeFormat('bg-BG', { timeZone: tz, dateStyle: 'short', timeStyle: 'medium' }).format(
        new Date(v),
      );
