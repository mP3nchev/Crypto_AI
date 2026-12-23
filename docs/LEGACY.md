# Остарели документи и код

Файловете остават в репото като история. Не ги ползвайте като описание на работещата система и не ги изтривайте преди края на миграцията.

| Път | Какво описва | Актуален източник |
|---|---|---|
| `Supabase Structure.md` | Старата `public` схема | `batch2`–`batch10`, `db/live/fingerprint.sql` |
| `CRYPTO_SIGNAL_SYSTEM_*`, `AUDIT_PROMPT.md`, `FULL AUDIT PROMPT`, `# CRYPTO SIGNAL SYSTEM — CHANGELOG(1).md` | Одити и планове от май 2026 | [Спецификация](vps-migration/TECHNICAL_SPEC.md) |
| `PAPER_TRADING_*` | Първият проект на paper trading, преди B5–B10 | `batch5/README.md` – `batch10/README.md` |
| `supabase/paper_trading/`, `monitor/` | Модел `public.paper_*` v1. Не е работещият engine, но тестовете му остават в CI. | `batch5`–`batch10` |
| `workflow_node_sequence.md`, `row1`–`row4` | Старите n8n nodes. `row*` се пази от `scripts/check_pipeline_regression.sh`. | `n8n/base/` |
| `dashboard/netlify.toml`, `dashboard/vercel.json` | Неизползвани платформи; премахнати в M5-03, остават в историята на Git | Контейнерът на VPS |

`batch2`–`batch10` **не** са legacy: заедно изграждат работещия SQL и CI доказва, че резултатът съвпада с него.
