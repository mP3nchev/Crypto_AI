# Crypto AI

Система за крипто сигнали и paper trading (BTC, ETH, SOL). **Само симулация: не изпраща реални ордери.**

```text
n8n (scanner, paper monitor) ──► PostgreSQL в Supabase ◄── pg_cron (SKIPPED)
                                          ▲
                                React Dashboard (само четене)
```

## Къде е какво

| Път | Съдържание |
|---|---|
| `batch2`–`batch10` | SQL, логика и тестове, от които е изградена работещата база |
| `n8n/` | Обезличен архив на работещите workflows, основа за новите копия и проверки |
| `db/live/` | Fingerprint на работещата база |
| `dashboard/` | React Dashboard |
| `deploy/` | Инфраструктура за собствения VPS (в разработка) |
| `backup/` | Архивиране и възстановяване |
| [docs/LEGACY.md](docs/LEGACY.md) | Остарели документи |

## Миграция към собствен VPS

Състояние и следваща стъпка: [PROGRESS.md](PROGRESS.md). [Спецификация](docs/vps-migration/TECHNICAL_SPEC.md) · [План](docs/vps-migration/EXECUTION_PLAN.md) · [Одит A1](docs/vps-migration/AUDIT_A1.md) · [Корекции](docs/vps-migration/A1_REMEDIATION.md)

До 20.01.2027 16:15 UTC работещият forward test не се променя.

## Проверки

Всички SQL тестове ползват еднократна PostgreSQL 17 на `127.0.0.1` и никога Supabase.

```bash
bash scripts/ci/check_live_sql.sh
```

```bash
node n8n/tools/check.mjs
```

Репозиторито е публично. Не добавяйте secrets, IP адреси, project refs или лични данни.
