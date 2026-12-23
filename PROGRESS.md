# Crypto AI: PROGRESS

> **A1 · CHANGES REQUIRED.** [Независим одит и критерии за приемане](docs/vps-migration/AUDIT_A1.md). Ограниченото разрешение за следващата сесия е в раздел 8.

Последно обновяване: 23.12.2026 г.

## 1. Текущо състояние

| Област | Състояние |
|---|---|
| Анализ и проектиране | Завършени като чернова |
| Независим одит A1 | **CHANGES REQUIRED** · [F1-01–F1-11 и POST-01](docs/vps-migration/AUDIT_A1.md) |
| Имплементация | `NOT STARTED`, 0 от 63 задачи |
| TECH3 forward test | Работи на старата система. Край на scans: 16.01.2027 16:00 UTC. Край на drain и SKIPPED: 20.01.2027 16:00 UTC. |
| Промени по работещи системи | Няма. Анализът използва само четене. |

Документи: [TECHNICAL_SPEC.md](docs/vps-migration/TECHNICAL_SPEC.md) и [EXECUTION_PLAN.md](docs/vps-migration/EXECUTION_PLAN.md).

## 2. Изходни ревизии

| Компонент | Ревизия | Доказателство |
|---|---|---|
| База на документацията | `3d7df01b8fb1102edae4ba3df6f6f5fa0e23fb48` (`codex/b10-skipped`) | Най-новата верига от промени |
| `main` | `41f61f9` | 42 commits зад базата, без собствени commits |
| Supabase SQL | Съвпада с базата | 45 от 45 функции, колони, constraints, индекси, views и triggers |
| n8n Scanner | Live version `879e7148` | 145 активни nodes съвпадат с Git; 48 изолирани липсват в export-а |
| n8n Paper Monitor | Live version `4da57d14` | Не е сравнен програмно; задача M0-04 |
| Работещ Dashboard | `3d7df01` | Compose сваля този commit; живият HTTP отговор не е проверен |

SHA на самата документация е SHA на commit-а, предаден за одит. Той не може да бъде записан във файл от същия commit.

## 3. Проверки, направени при анализа

| Проверка | Резултат |
|---|---|
| Сборка на SQL от Git спрямо live | PASS |
| Restore на `crypto_*` без Supabase обекти, PostgreSQL 16 | PASS; остават само две препратки към `pg_net` |
| batch 8, 9 и 10 тестове, локално на PostgreSQL 16 | PASS |
| Dashboard typecheck и tests | PASS, 32 от 32. Production build не е пускан. |
| Restore на реални данни, PostgreSQL 17 x86, новият API и n8n връзката | Не са проверени; включени са в плана |

## 4. Master Task List

Възможни статуси: `NOT STARTED`, `IN PROGRESS`, `BLOCKED`, `IN REVIEW`, `DONE`. `DONE` изисква доказателство за acceptance criteria.

### Фаза 0: Inventory, консолидация и архив

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M0-01 | Повторна проверка, че Supabase, n8n и Git още съвпадат с базовата ревизия | A1 | `NOT STARTED` |
| M0-02 | Archive tags и клон `migration/vps` | M0-01 | `NOT STARTED` |
| M0-03 | Криптиран пълен архив на `crypto_ai` и `Crypto_Analyze_AI`, схема и данни | M0-01, Q2 | `NOT STARTED` |
| M0-04 | Пълен sanitised export на двата live workflow-а и програмно сравнение на monitor | M0-01 | `NOT STARTED` |
| M0-05 | Проверка на живия Dashboard и референтни отчети | M0-01 | `NOT STARTED` |
| M0-06 | Маркиране на legacy документи и нов root README | M0-02 | `NOT STARTED` |
| M0-07 | `batch9/check.sh` и `batch10/test.sql` в CI | M0-02 | `NOT STARTED` |

### Фаза 1: VPS инфраструктура

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M1-01 | Преглед на ресурси, firewall, SSH, backups и свободни имена | M0-02 | `NOT STARTED` |
| M1-02 | Установяване на n8n мрежата и възможността за заявки към вътрешен адрес | M1-01 | `NOT STARTED` |
| M1-03 | `deploy/compose.yaml`, `compose.func.yaml`, `env.example`, `RUNBOOK.md` | M1-02 | `NOT STARTED` |
| M1-04 | Hostname за func среда, Traefik labels и TLS | M1-03, M1-05, Q3 | `NOT STARTED` |
| M1-05 | CI build на `api`, `dashboard` и `backup` към GHCR | M0-02 | `NOT STARTED` |
| M1-06 | Secrets и PostgreSQL в func среда | M1-03 | `NOT STARTED` |
| M1-07 | Backup service с `age`, off-site upload, retention и отчет за последния успех | M1-06, Q1 | `NOT STARTED` |

### Фаза 2: PostgreSQL и SQL

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M2-01 | Скрипт, който сглобява `batch*`, dump-ва схемата и създава baseline | M0-01, M0-07 | `NOT STARTED` |
| M2-02 | Schema fingerprint тест върху PostgreSQL 17 x86 | M2-01 | `NOT STARTED` |
| M2-03 | Роли, права и `ops.migrations` | M2-02 | `NOT STARTED` |
| M2-04 | `api` schema с wrappers за control, receipts, report и skip report | M2-03 | `NOT STARTED` |
| M2-05 | Wrappers за SKIPPED begin, ingest и evaluate | M2-03 | `NOT STARTED` |
| M2-06 | `ops.period`, `api.period` и `db/period.sql` | M2-03 | `NOT STARTED` |
| M2-07 | Стартови настройки в чиста база | M2-06 | `NOT STARTED` |
| M2-08 | Restore на реален dump в PostgreSQL 17 и проверка на triggers | M0-03, M2-02 | `NOT STARTED` |
| M2-09 | Всички налични SQL тестове върху новия baseline в CI | M2-04 – M2-07 | `NOT STARTED` |

### Фаза 3: API и автентикация

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M3-01 | Договор и skeleton: два порта, config от files, health | M2-04 – M2-06 | `NOT STARTED` |
| M3-02 | Internal routes с raw JSON passthrough и bearer auth | M3-01 | `NOT STARTED` |
| M3-03 | Обработка на SQL грешки, timeouts и pool | M3-02 | `NOT STARTED` |
| M3-04 | Login, session, logout и rate limit | M3-01 | `NOT STARTED` |
| M3-05 | Report, skipped и periods routes | M3-04 | `NOT STARTED` |
| M3-06 | Container и сигурност | M3-01, M1-05 | `NOT STARTED` |
| M3-07 | Contract, precision и товарни тестове | M3-02 – M3-06 | `NOT STARTED` |

### Фаза 4: n8n и SKIPPED

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M4-01 | Нов credential и node `Config` с базов API адрес | M1-02, M3-02 | `NOT STARTED` |
| M4-02 | Копие на Paper Monitor | M0-04, M3-03, M4-01 | `NOT STARTED` |
| M4-03 | Копие на Scanner | M4-02 | `NOT STARTED` |
| M4-04 | Нов workflow `SKIPPED MONITOR` | M4-02 | `NOT STARTED` |
| M4-05 | Sanitised workflows и автоматичен diff | M4-02 – M4-04 | `NOT STARTED` |
| M4-06 | Тестове за прекъсване с pinned или записани данни | M4-05 | `NOT STARTED` |
| M4-07 | По избор: един жив TAAPI smoke test | M4-06, Q5 | `NOT STARTED` |

### Фаза 5: Dashboard

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M5-01 | Замяна на Supabase client, session и login | M3-01 | `NOT STARTED` |
| M5-02 | Избор на активен или архивен период | M3-05, M5-01 | `NOT STARTED` |
| M5-03 | Build, nginx, CSP и конфигурация | M5-01 | `NOT STARTED` |
| M5-04 | Регресионни и browser тестове | M5-02, M5-03 | `NOT STARTED` |

### Фаза 6: Интеграция и сравнение

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M6-01 | Replay harness от записани входове | A2, M0-03 | `NOT STARTED` |
| M6-02 | Scoring и сигнали | M6-01 | `NOT STARTED` |
| M6-03 | Портфейл, пари и SKIPPED | M6-01 | `NOT STARTED` |
| M6-04 | Отчети | M3-05, M6-01 | `NOT STARTED` |
| M6-05 | Интеграционна идемпотентност и отказ | M4-06 | `NOT STARTED` |
| M6-06 | T10: snapshot след 22:02 scan и продължение до преди 08:02 UTC | M1-06, M4-06 | `NOT STARTED` |
| M6-07 | Репетиция на пълния cutover и връщане | M5-04, M6-02 – M6-05 | `NOT STARTED` |
| M6-08 | Restore, рестарт и измерване на ресурси за 72 часа | M1-07, M6-07 | `NOT STARTED` |
| M6-09 | Пакет за A3 | M6-02 – M6-08 | `NOT STARTED` |

### Фаза 7: Cutover и наблюдение

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M7-01 | Проверка на края и финален export | Край на TECH3 drain | `NOT STARTED` |
| M7-02 | Архивна база на VPS | M6-09, M7-01 | `NOT STARTED` |
| M7-03 | Production deployment и нова база за период | A3, M7-02, Q4 | `NOT STARTED` |
| M7-04 | Unpublish на старите и publish на новите workflow-и | M7-03 | `NOT STARTED` |
| M7-05 | Превключване на `<DASHBOARD_HOST>` към новите `dashboard` и `api` | M7-03 | `NOT STARTED` |
| M7-06 | Проверка на първите 24 часа | M7-04, M7-05 | `NOT STARTED` |
| M7-07 | Наблюдение 14 дни | M7-06 | `NOT STARTED` |

### Фаза 8: Премахване на зависимости

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M8-01 | Доказване, че няма активна връзка със Supabase | A4 | `NOT STARTED` |
| M8-02 | Финален restore на двата исторически архива | A4 | `NOT STARTED` |
| M8-03 | Архивиране на старите workflow-и и стария Dashboard проект | M8-01 | `NOT STARTED` |
| M8-04 | Пауза на двата Supabase проекта за 7 дни, след това закриване | M8-01, M8-02, Q6 | `NOT STARTED` |
| M8-05 | Премахване на Supabase credential, func среда и временни тестови бази | M8-04 | `NOT STARTED` |
| M8-06 | Финална документация и merge към `main` | M8-05 | `NOT STARTED` |

## 5. Последователност и одити

A1 → фаза 0 → фази 1 и 2 паралелно → A2 → фаза 3 → фази 4 и 5 → фаза 6 → A3 → фаза 7 → A4 → фаза 8.

| Checkpoint | Кога | Обхват | Статус |
|---|---|---|---|
| A1 | Сега | Spec, план и този файл | **CHANGES REQUIRED** |
| A2 | След фаза 2 | Baseline, права, wrappers, период, restore | Не е започнат |
| A3 | След фаза 6 и M7-02, преди M7-03 | Еквивалентност, сигурност, RUNBOOK, финален TECH3 export | Не е започнат |
| A4 | След 14 дни наблюдение | Стабилност, backups, ресурси, останали зависимости | Не е започнат |

## 6. Отворени въпроси към собственика

Нито един не пречи на одит A1.

| ID | Въпрос | Нужен за | Препоръка |
|---|---|---|---|
| Q1 | Къде да се пазят off-site backups? | M1-07 | S3-compatible storage с отделен акаунт или bucket |
| Q2 | Как ще бъде подаден достъп за `pg_dump` от двата Supabase проекта? | M0-03 | Secret файл, без chat и Git |
| Q3 | Какъв hostname да има функционалната среда? | M1-04 | Отделен subdomain само за теста |
| Q4 | Дати на следващия тестов период? | M7-03 | Начало след приет cutover; отделно решение за символите |
| Q5 | Разрешава ли се еднократен TAAPI smoke test до 3 заявки? | M4-07 | По избор; не е условие за A3 |
| Q6 | Кога да се закрият двата Supabase проекта? | M8-04 | Поне 30 дни след cutover и след A4 |

## 7. Основни рискове

| ID | Риск | Контрол |
|---|---|---|
| R1 | Работа по миграцията засяга TECH3 | Отделна среда, нови workflow копия, без live промени до 20.01.2027 16:15 UTC |
| R2 | JSON парсване променя `numeric` или receipt hash | Raw passthrough и precision тестове |
| R3 | Последната минутна свещ понякога се записва непълна | Точно сравнение само със записани входове; корекция извън миграцията |
| R4 | n8n не може да достигне частен адрес | Ранна проверка M1-02 и описан резервен вариант |
| R5 | Restore с активни triggers дублира позиции | Само пълен dump и проверка M2-08 |
| R6 | Други проекти изчерпват disk или RAM | Стоп при под 20 GB disk или 1,5 GB RAM |
| R7 | Старият достъп за запис изтича на 31.01.2027 15:32 UTC | Старата система остава за четене; грешка след cutover се коригира в новата |
| R8 | Публичното репо разкрива чувствителни данни | Sanitised exports, secret scan и частни отчети |

## 8. Следваща разрешена сесия

**Решение на собственика от 23.12.2026 г.** След корекции по [A1](docs/vps-migration/AUDIT_A1.md) е разрешено започване само на фази 0 и 1 в същата сесия. Това изключение заменя изискването за предварително приет A1 само за посочения обхват. A1 остава за независим повторен преглед.

1. В `opus/vps-migration-plan` коригирайте трите документа за F1-01–F1-11 и добавете POST-01 като бъдеща задача. Отделен commit, матрица на корекциите и самопроверка преди имплементацията.
2. Започнете M0-01 от коригираната ревизия. Създайте `migration/vps` в M0-02 от същата ревизия. Работете по M0-01–07 и M1-01–07 при изпълнени зависимости и наличен достъп. Разрешена е само изолирана функционална среда. Отбелязвайте блокираните задачи и продължавайте независимите.
3. Без фаза 2, промени по live системите, платени заявки, merge към `main` или закриване на услуги. Предайте SHA на документацията и отделно ревизиите и доказателствата за фази 0 и 1.

## 9. Журнал

| Дата | Събитие |
|---|---|
| 23.12.2026 | Анализ на Git, Supabase, n8n и VPS само за четене. Създадени spec, план и PROGRESS. |
| 23.12.2026 | A1 върху `cda97b0` изисква корекции. Публикуван [одитът](docs/vps-migration/AUDIT_A1.md). Разрешен е ограничен старт след документните корекции по раздел 8. |
