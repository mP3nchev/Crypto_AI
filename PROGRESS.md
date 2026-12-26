# Crypto AI: PROGRESS

> **ЧАКА ПОВТОРЕН ОДИТ.** Корекциите F67-01–08 и остатъчните F67R-01–05 и F67R2-01–02 са `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md) · [одит](docs/vps-migration/AUDIT_PHASE_6_7.md). Реален cutover остава `NO-GO`. Без merge и deployment.
>
> **Решение на собственика, 24.12.2026:** TECH3 е прекратен предсрочно, стратегията се сменя след миграцията. Старият Scanner е спрян в n8n. Условията, свързани с 20.01.2027, отпадат. Нов ред: [кратък план](docs/vps-migration/SHORT_PLAN.md).

Последно обновяване: 24.12.2026 г.

## 1. Текущо състояние

| Област | Състояние |
|---|---|
| Анализ и проектиране | Коригирани след A1 |
| Независим одит A1 | Приети са [документните корекции](docs/vps-migration/A1_REMEDIATION.md). POST-01 остава след TECH3. |
| Независим одит A2 | [Първи одит](docs/vps-migration/AUDIT_A2.md) · [Повторен преглед](docs/vps-migration/AUDIT_PHASE_3.md). F2-01–03 и F2-05 са приети в изолирания обхват. F2-04 е приета технически чрез F3-03. Остават реален M2-08 и окончателен преглед. |
| Одит на Етапи 4–5 | [PR #33](docs/vps-migration/AUDIT_PHASE_4_5.md). F3-01–04 са приети. F3-05 е приета технически чрез F45-01. Dashboard е приет в изолация. Визуалното одобрение и реалната интеграция остават отворени. |
| [Одит на Етапи 6 и 7](docs/vps-migration/AUDIT_PHASE_6_7.md) | F45-01–05 са приети технически. F67-01–08 и остатъчните F67R-01–05 и F67R2-01–02 от повторните одити са коригирани в изолация и чакат преглед: [отчет](docs/vps-migration/PHASE_6_7_REMEDIATION.md). Матрица 5/14, реални условия за старт 0/18. |
| Имплементация | Фази 0 и 1: 11 `DONE`, 3 `PARTIAL`. Фаза 2: 8 `IN REVIEW`, 1 `BLOCKED`. Фаза 3: 7 `IN REVIEW`. Фаза 4: 6 `IN REVIEW`, 1 `BLOCKED`. Фаза 5: 4 `IN REVIEW`. Фаза 6: 7 `IN REVIEW`, 2 `BLOCKED`. Фаза 7: 7 `BLOCKED`, инструментите чакат повторен одит. Общо 11 от 63 завършени. [Прегледът е извършен. Остават корекции и оперативни проверки.](docs/vps-migration/AUDIT_PHASE_0_1.md) [Отчет](docs/vps-migration/NIGHT_SESSION_01.md) |
| Функционална среда | `crypto-ai-func` работи на VPS с PostgreSQL 17 и временни заместители на API и Dashboard. Публичният адрес показва само временната страница. Няма реални данни. Off-site backup работи от 24.12, 13:21 UTC: [отчет](docs/vps-migration/OPERATIONAL_CLOSURE_REPORT.md). |
| TECH3 forward test | Прекратен на 24.12.2026 по решение на собственика. Без отворени позиции. Старият Monitor и базата остават до проверен финален архив. |
| Промени по работещи системи | Няма. Новата среда е отделен Docker проект. |

Документи: [TECHNICAL_SPEC.md](docs/vps-migration/TECHNICAL_SPEC.md) и [EXECUTION_PLAN.md](docs/vps-migration/EXECUTION_PLAN.md).

## 2. Изходни ревизии

| Компонент | Ревизия | Доказателство |
|---|---|---|
| База на документацията | `3d7df01b8fb1102edae4ba3df6f6f5fa0e23fb48` (`codex/b10-skipped`) | Най-новата верига от промени |
| `main` | `41f61f9` | 42 commits зад базата, без собствени commits |
| Supabase SQL | Съвпада с базата | 45 от 45 функции, колони, constraints, индекси, views и triggers |
| n8n Scanner | Live version `879e7148` | Пълният архив от 193 nodes е в Git и съвпада с live; основата за новите копия е със 145 |
| n8n Paper Monitor | Live version `4da57d14` | 16 от 16 nodes съвпадат; проверката е повторима |
| Работещ Dashboard | `3d7df01` | Живият отговор е HTTP 200; нов build от този commit дава същия JS bundle |

SHA на самата документация е SHA на commit-а, предаден за одит. Той не може да бъде записан във файл от същия commit.

## 3. Проверки, направени при анализа

| Проверка | Резултат |
|---|---|
| Сборка на SQL от Git спрямо live | PASS |
| Restore на `crypto_*` без Supabase обекти, PostgreSQL 16 | PASS; остават само две препратки към `pg_net` |
| batch 8 и 9 тестове, локално на PostgreSQL 16 | PASS |
| batch 10 тест | Първият резултат се опираше на код на изход, който не отразява провален assert. Повторен строг тест на PostgreSQL 17: PASS. |
| Първи scan в чиста база и частичен SKIPPED запис, PostgreSQL 17 | Двата риска от A1 са възпроизведени; виж матрицата на корекциите |
| Dashboard typecheck и tests | PASS, 32 от 32. Production build не е пускан. |
| PostgreSQL 17 x86 и връзката от n8n към вътрешен адрес | PASS на VPS |
| Restore на реални данни и новият API | Не са проверени; включени са в плана |

## 4. Master Task List

Възможни статуси: `NOT STARTED`, `IN PROGRESS`, `BLOCKED`, `IN REVIEW`, `DONE`. `DONE` изисква доказателство за acceptance criteria.

### Фаза 0: Inventory, консолидация и архив

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M0-01 | Повторна проверка, че Supabase, n8n и Git още съвпадат с базовата ревизия | Разрешение от собственика | `DONE` |
| M0-02 | Archive tags и клон `migration/vps` | M0-01 | `DONE` |
| M0-03 | Source Archive за двата проекта и Portable Migration Archive за `crypto_ai` (spec 3.6) | M0-01, Q2 | `IN REVIEW`: архивите от 25.12 са в Google Drive, restore с частния ключ `match=yes`. [Отчет](docs/vps-migration/OPERATIONAL_CLOSURE_REPORT.md#9-финален-архив-25122026) |
| M0-04 | Пълен обезличен архив на двата live workflow-а, основа за новите копия и повторим diff | M0-01 | `DONE` |
| M0-05 | Матрица на replay входовете, проверка на живия Dashboard и референтни отчети | M0-01; отчети: вход от собственика | `PARTIAL`: собственикът сравни двата Dashboard-а на 26.12 и потвърди, че съвпадат; записани отчети няма. Преди това: матрицата е готова, има 14 контролни стойности; отчетите чакат вход от собственика. [Отчет](docs/vps-migration/OPERATIONAL_CLOSURE_REPORT.md) |
| M0-06 | Маркиране на legacy документи и нов root README | M0-02 | `DONE` |
| M0-07 | `batch9/check.sh` и `batch10/test.sql` в CI | M0-02 | `DONE` |

### Фаза 1: VPS инфраструктура

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M1-01 | Преглед на ресурси, firewall, SSH, backups и свободни имена | M0-02 | `DONE` |
| M1-02 | Установяване на вътрешен път от n8n към API | M1-01 | `DONE` |
| M1-03 | `deploy/compose.yaml`, `env.example`, `RUNBOOK.md` | M1-01 | `DONE` |
| M1-04 | Hostname за func среда, Traefik labels и TLS | M1-03, M1-05, Q3 | `DONE` |
| M1-05 | CI build на `api`, `dashboard` и `backup` към GHCR | M0-02 | `DONE` |
| M1-06 | Secrets и PostgreSQL в func среда | M1-03, M1-05 | `DONE` |
| M1-07 | Backup service: `age`, off-site upload, retention, status файл и restore | M1-06, Q1 | `IN REVIEW`: off-site копието работи, два автоматични прозореца минаха (24.12, 15:20 и 18:20 UTC); на 26.12 собственикът възстанови трите бази от автоматично копие в Google Drive без разлики (`ops/owner_backup_check.sh`). [Отчет](docs/vps-migration/OPERATIONAL_CLOSURE_REPORT.md) |

### Фаза 2: PostgreSQL и SQL

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M2-01 | Скрипт, който сглобява `batch*`, dump-ва схемата и създава baseline | M0-01, M0-07 | `IN REVIEW`: изпълнена, чака A2 |
| M2-02 | Schema fingerprint тест върху PostgreSQL 17 x86 | M2-01 | `IN REVIEW`: изпълнена, чака A2 |
| M2-03 | Роли, права и `ops.migrations` | M2-02 | `IN REVIEW`: изпълнена, чака A2 |
| M2-04 | `api` schema с wrappers за control, receipts, report и skip report | M2-03 | `IN REVIEW`: изпълнена, чака A2 |
| M2-05 | Планиране с `api.skip_begin`, атомарен запис и оценяване в `api.skip_finish` | M2-03 | `IN REVIEW`: изпълнена, чака A2 |
| M2-06 | `crypto_app.periods`, `ops.period`, `api.period`, `db/period.sql` и `db/period.sh` | M2-03 | `IN REVIEW`: изпълнена, чака A2 |
| M2-07 | Начално състояние и първи scan в чиста база | M2-06 | `IN REVIEW`: изпълнена, чака A2 |
| M2-08 | Restore на реалния преносим архив в PostgreSQL 17 | M0-03, M2-04 | `IN REVIEW`: реалният преносим архив е възстановен, 44 таблици, `match=yes`. [Отчет](docs/vps-migration/OPERATIONAL_CLOSURE_REPORT.md#9-финален-архив-25122026) |
| M2-09 | Адаптирани SQL тестове върху новия baseline в CI | M2-04, M2-05, M2-06, M2-07 | `IN REVIEW`: изпълнена, чака A2 |

### Фаза 3: API и автентикация

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M3-01 | Договор и skeleton: два порта, config от files, health | M2-04, M2-05, M2-06 | `IN REVIEW` |
| M3-02 | Internal routes с raw JSON passthrough и bearer auth | M3-01 | `IN REVIEW` |
| M3-03 | Обработка на SQL грешки, timeouts, pool и `/healthz` | M3-02, M1-07 (синтетични статуси за изолирания тест, реалното доказателство остава отворено) | `IN REVIEW` |
| M3-04 | Login, session, logout и rate limit | M3-01 | `IN REVIEW` |
| M3-05 | Report, skipped и periods routes | M3-04 | `IN REVIEW` |
| M3-06 | Container и сигурност | M3-01, M1-05 | `IN REVIEW` |
| M3-07 | Contract, precision и товарни тестове | M3-02, M3-03, M3-04, M3-05, M3-06 | `IN REVIEW` |

### Фаза 4: n8n и SKIPPED

[Отчет](docs/vps-migration/PHASE_4_REPORT.md)

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M4-01 | Нов credential и node `Config` с базов API адрес | M1-02, M3-02 | `IN REVIEW` |
| M4-02 | Копие на Paper Monitor | M0-04, M3-03, M4-01 | `IN REVIEW` |
| M4-03 | Копие на Scanner от `n8n/base` | M4-02 | `IN REVIEW` |
| M4-04 | Нов workflow `SKIPPED MONITOR` | M4-02 | `IN REVIEW` |
| M4-05 | Sanitised workflows и автоматичен diff | M4-02, M4-03, M4-04 | `IN REVIEW` |
| M4-06 | Тестове за прекъсване със записани или синтетични данни | M4-05 | `IN REVIEW` |
| M4-07 | По избор: един жив TAAPI smoke test | M4-06, Q5 | `BLOCKED`: процедурата и симулацията са готови; реалната заявка чака разрешение |

### Фаза 5: Dashboard

[Отчет](docs/vps-migration/PHASE_5_REPORT.md)

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M5-01 | Замяна на Supabase client, session и login | M3-01 | `IN REVIEW` |
| M5-02 | Избор на период от `/api/periods` | M3-05, M5-01 | `IN REVIEW` |
| M5-03 | Build, nginx, CSP и конфигурация | M5-01 | `IN REVIEW` |
| M5-04 | Регресионни и browser тестове | M5-02, M5-03 | `IN REVIEW` |

### Фаза 6: Интеграция и сравнение

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M6-01 | Replay harness от записани входове | A2, M0-03 | `IN REVIEW`: синтетични данни; чака финалния архив. [доказателства](docs/vps-migration/PHASE_6_REPORT.md) |
| M6-02 | Scoring и решения | M6-01 | `IN REVIEW`: синтетични данни; чака финалния архив. [доказателства](docs/vps-migration/PHASE_6_REPORT.md) |
| M6-03 | Портфейл, пари и SKIPPED | M6-01 | `IN REVIEW`: синтетични данни; чака финалния архив. [доказателства](docs/vps-migration/PHASE_6_REPORT.md) |
| M6-04 | Отчети | M3-05, M6-01 | `IN REVIEW`: синтетични данни; чака финалния архив и M0-05. [доказателства](docs/vps-migration/PHASE_6_REPORT.md) |
| M6-05 | Интеграционна идемпотентност и отказ | M4-06 | `IN REVIEW`. [доказателства](docs/vps-migration/PHASE_6_REPORT.md) |
| M6-06 | T10: snapshot след 22:02 scan и продължение до преди 08:02 UTC | M0-03, M1-06, M4-06 | `BLOCKED`: процедурата е проверена в изолация; трите истински нощи са `NOT PROVEN`. [доказателства](docs/vps-migration/PHASE_6_REPORT.md) |
| M6-07 | Репетиция на пълния cutover и връщане | M4-06, M5-04 | `IN REVIEW`: репетицията е в изолация. [доказателства](docs/vps-migration/PHASE_6_REPORT.md) |
| M6-08 | Disaster recovery, рестарт и ресурси за 72 часа | M1-07, M5-04 | `BLOCKED`: възстановяването е проверено в изолация; 72 часа и истинско копие са `NOT PROVEN`. [доказателства](docs/vps-migration/PHASE_6_REPORT.md) |
| M6-09 | Пакет за A3 | M6-02, M6-03, M6-04, M6-05, M6-06, M6-07, M6-08 | `IN REVIEW`: 5 от 14 критерия са `PASS`, 9 са `NOT PROVEN`; A3 не е приет. [доказателства](docs/vps-migration/PHASE_6_REPORT.md) |

### Фаза 7: Cutover и наблюдение

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M7-01 | Проверка на края и финален export | Край на TECH3 drain, M0-03 | `BLOCKED`: край на drain, M0-03. Инструментът е проверен в изолация: [доказателства](docs/vps-migration/PHASE_7_REPORT.md) |
| M7-02 | Архивна база на VPS от преносимия архив | M6-09, M7-01 | `BLOCKED`: M7-01. Инструментът е проверен в изолация: [доказателства](docs/vps-migration/PHASE_7_REPORT.md) |
| M7-03 | Production deployment и нова база за период | A3, M7-02, Q4 | `BLOCKED`: A3, M7-02, Q4. Инструментът е проверен в изолация: [доказателства](docs/vps-migration/PHASE_7_REPORT.md) |
| M7-04 | Старт: unpublish на старите workflow-и, подготвителен Monitor и SKIPPED, после Scanner | M7-05 | `BLOCKED`: M7-05. Инструментът е проверен в изолация: [доказателства](docs/vps-migration/PHASE_7_REPORT.md) |
| M7-05 | Превключване на `<DASHBOARD_HOST>` към новите `dashboard` и `api` | M7-03 | `BLOCKED`: M7-03 и визуално одобрение. Инструментът е проверен в изолация: [доказателства](docs/vps-migration/PHASE_7_REPORT.md) |
| M7-06 | Проверка на първите 24 часа | M7-04 | `BLOCKED`: M7-04. Инструментът е проверен в изолация: [доказателства](docs/vps-migration/PHASE_7_REPORT.md) |
| M7-07 | Наблюдение 14 дни | M7-06 | `BLOCKED`: M7-06. Инструментът е проверен в изолация: [доказателства](docs/vps-migration/PHASE_7_REPORT.md) |

### Фаза 8: Release и закриване

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| M8-01 | Доказване, че няма активна връзка със Supabase | A4 | `NOT STARTED` |
| M8-02 | Финален restore на архивите от off-site копие | A4 | `NOT STARTED` |
| M8-06 | 8A: финална документация, release tag и merge към `main` | M8-01, M8-02, одобрение за merge | `NOT STARTED` |
| M8-03 | 8B: архивиране на старите workflow-и и стария Dashboard проект | M8-06, Q6 | `NOT STARTED` |
| M8-04 | 8B: пауза на двата Supabase проекта за 7 дни, след това закриване | M8-03, Q6 | `NOT STARTED` |
| M8-05 | 8B: премахване на Supabase credential, func среда и временни тестови бази | M8-04 | `NOT STARTED` |

### След миграцията

| ID | Задача | Зависи от | Статус |
|---|---|---|---|
| POST-01 | Candle Finality Impact Audit. Не е част от 63-те задачи и не блокира миграцията. | Край на TECH3, M7-01 | `NOT STARTED` |

## 5. Последователност и одити

Последователността по-долу е за окончателно приемане. Изключението за изолираната разработка на фази 6–7 е в раздел 8.

A1 → корекции → фаза 0 → фази 1 и 2 паралелно → A2 → фаза 3 → фази 4 и 5 → фаза 6 → M7-01 → M7-02 → A3 → M7-03 → M7-05 → M7-04 → M7-06 → M7-07 → A4 → M8-01, M8-02, M8-06 → отделно разрешение → M8-03, M8-04, M8-05. Планът е за 11–13 работни сесии (раздел 1.4 на плана).

| Checkpoint | Кога | Обхват | Статус |
|---|---|---|---|
| A1 | Повторен преглед на 23.12.2026 | Spec, план, матрици и този файл | Приет на ниво документация |
| A2 | След фаза 2 | Baseline, права, wrappers, период, restore | **OPEN** · реален M2-08 и окончателен независим преглед |
| A3 | След M6-09 и M7-02, преди M7-03 | Еквивалентност, сигурност, RUNBOOK, финален TECH3 export | Не е започнат |
| A4 | След 14 дни наблюдение | Стабилност, backups, ресурси, останали зависимости | Не е започнат |

## 6. Отворени въпроси към собственика

Реалният архив и off-site проверките изискват достъп. Останалата работа по раздел 8 може да продължи.

| ID | Въпрос | Нужен за | Препоръка |
|---|---|---|---|
| Q1 | Достъп до отделна Google Drive директория за Crypto AI и нов `age` ключ, чиято частна част остава при собственика | M1-07 | `rclone` + Drive + `age` с отделен credential |
| Q2 | Как ще бъде подаден достъп за `pg_dump` от двата Supabase проекта? | M0-03 | Secret файл, без chat и Git |
| Q4 | Дати на следващия тестов период? | M7-03 | Начало след приет cutover; отделно решение за символите |
| Q5 | Разрешава ли се еднократен TAAPI smoke test до 3 заявки? | M4-07 | По избор; не е условие за A3 |
| Q6 | Кога да се закрият двата Supabase проекта? | M8-04 | Поне 30 дни след cutover и след A4 |

## 7. Основни рискове

| ID | Риск | Контрол |
|---|---|---|
| R1 | Работа по миграцията засяга TECH3 | Отделна среда, нови workflow копия, без live промени до 20.01.2027 16:15 UTC |
| R2 | JSON парсване променя `numeric` или receipt hash | Raw passthrough и precision тестове |
| R3 | Последната минутна свещ понякога се записва непълна | Точно сравнение само със записани входове; корекция извън миграцията |
| R4 | Вътрешният път n8n → API е порт на адреса на `docker0`, достъпен и за други контейнери | Bearer token за всички internal routes; портът е затворен отвън (spec 7.3) |
| R5 | Restore с активни triggers дублира позиции | Ред pre-data, data, post-data и проверка M2-08 |
| R6 | Други проекти изчерпват disk или RAM | Стоп при под 20 GB disk или 1,5 GB RAM |
| R7 | Старият достъп за запис изтича на 31.01.2027 15:32 UTC | Старата система остава за четене; грешка след cutover се коригира в новата |
| R9 | Прекъсване между `ingest` и `evaluate` в Monitor може да доведе до `CONFLICT` и пауза; съществува и днес | Повторение на `evaluate` за същия job преди следващия slot, описано в RUNBOOK |
| R10 | Част от историята на Scanner не може да се повтори точно | Матрица на входовете, резултат `NOT PROVEN` вместо предположение |
| R8 | Публичното репо разкрива чувствителни данни | Sanitised exports, secret scan и частни отчети |

## 8. Следваща разрешена сесия

[Одит на Етапи 6 и 7](docs/vps-migration/AUDIT_PHASE_6_7.md) · [Draft PR #34](https://github.com/mP3nchev/Crypto_AI/pull/34). Работи в същия клон `opus/f45-fixes-stage6-7` върху актуалния HEAD. Одитираният код е `bc53042`. Не създавай друг PR.

| ID | Задача извън основните 63 | Статус |
|---|---|---|
| F2-01 | Безопасно повторение на прекъснат restore след adopt | `DONE` (изолиран обхват): [доказателства](docs/vps-migration/A2_REMEDIATION.md) |
| F2-02 | Проверки на целта и режима преди работа с реални данни | `DONE` (изолиран обхват): [доказателства](docs/vps-migration/A2_REMEDIATION.md) |
| F2-03 | Проверка на всички граници на архивирания период | `DONE` (изолиран обхват): [доказателства](docs/vps-migration/A2_REMEDIATION.md) |
| F2-04 | Сериализация и възстановяване на административни операции | `DONE` (техническа част) (F3-03): [доказателства](docs/vps-migration/A2_REMEDIATION.md) |
| F2-05 | Синхронизация на спецификацията, плана, RUNBOOK и PROGRESS | `DONE` (изолиран обхват): [доказателства](docs/vps-migration/A2_REMEDIATION.md) |
| F3-01 | Последователност на skip/finish при прекъсване | `DONE` (техническа част): [доказателства](docs/vps-migration/PHASE_3_REMEDIATION.md) |
| F3-02 | До 5 връзки за роля при ротация на pools | `DONE` (техническа част): [доказателства](docs/vps-migration/PHASE_3_REMEDIATION.md) |
| F3-03 | Ненулев код при неуспешно съгласуване на правата (F2-04) | `DONE` (техническа част): [доказателства](docs/vps-migration/PHASE_3_REMEDIATION.md) |
| F3-04 | OpenAPI и тестове на статусите | `DONE` (техническа част): [доказателства](docs/vps-migration/PHASE_3_REMEDIATION.md) |
| F3-05 | Успешни тежки jobs под товар | `DONE` (чрез F45-01): [доказателства](docs/vps-migration/PHASE_3_REMEDIATION.md) |
| F45-01 | API load, бизнес статус и конкуренция при SKIPPED | `DONE` (техническа част): [доказателства](docs/vps-migration/PHASE_4_5_REMEDIATION.md) |
| F45-02 | Строго сравнение на повторно експортираните workflows | `DONE` (техническа част): [доказателства](docs/vps-migration/PHASE_4_5_REMEDIATION.md) |
| F45-03 | Точен slot, един execution и повторяем scheduler тест | `DONE` (техническа част): [доказателства](docs/vps-migration/PHASE_4_5_REMEDIATION.md) |
| F45-04 | Таван от три TAAPI заявки, включително retries, само в mock smoke сценарий | `DONE` (техническа част): [доказателства](docs/vps-migration/PHASE_4_5_REMEDIATION.md) |
| F45-05 | Проверка на всеки отговор при повторение и отрицателни контроли | `DONE` (техническа част): [доказателства](docs/vps-migration/PHASE_4_5_REMEDIATION.md) |
| F67-01 | HIGH · Обвързване на A3 с конкретния release | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md) |
| F67-02 | HIGH · Пълнота на доказателствата | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md) |
| F67-03 | HIGH · Валидно приключване след 14 дни | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md) |
| F67-04 | HIGH · Пропуснати или двойни изпълнения на n8n | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md) |
| F67-05 | MEDIUM-HIGH · Точност на финансовите сравнения | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md) |
| F67-06 | MEDIUM-HIGH · Доказателства за T10 и предварителен избор на replay | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md) |
| F67-07 | HIGH · Разрешение преди всяко оперативно действие | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md) |
| F67-08 | HIGH · Пълнота на backup комплекта и права след recovery | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md) |
| F67R-01 | HIGH · Противоречиви доказателства за ресурсите | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md#повторен-одит-f67r-0105) |
| F67R-02 | HIGH · Граници на 14-те дни и моменти на действията | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md#повторен-одит-f67r-0105) |
| F67R-03 | MEDIUM-HIGH · Изпълнения извън графика | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md#повторен-одит-f67r-0105) |
| F67R-04 | HIGH · Еднакво разрешение в JavaScript и SQL | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md#повторен-одит-f67r-0105) |
| F67R-05 | HIGH · Имена на базите при backup и recovery | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md#повторен-одит-f67r-0105) |
| F67R2-01 | Непрекъснато наблюдение от старта | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md#последни-забележки-f67r2-0102) |
| F67R2-02 | Recovery комплект след финалния архив на TECH3 | `IN REVIEW`: [доказателства](docs/vps-migration/PHASE_6_7_REMEDIATION.md#последни-забележки-f67r2-0102) |

1. Следва независим повторен одит на F67-01–08, F67R-01–05 и F67R2-01–02 върху финалния SHA от PR #34. Входът е [отчетът за корекциите](docs/vps-migration/PHASE_6_7_REMEDIATION.md).
2. До резултата няма нова разработка. При забележки се работи в същия клон, само в изолирана среда и със синтетични данни.
3. Без достъп до реални VPS, n8n, Supabase, TAAPI, Google Drive или реални архиви. Без промени по стратегията и POST-01, merge, публикуване на images, deployment или cutover. Спри преди Етап 8.
4. Изборът на исторически момент за T10 се прави и записва преди първата от трите нощи ([RUNBOOK](deploy/RUNBOOK.md)).

M0-05, M1-07, M4-07, A2, A3 и A4 остават отворени; M0-03 и M2-08 чакат преглед. Реален cutover остава `NO-GO`.

## 9. Журнал

| Дата | Събитие |
|---|---|
| 23.12.2026 | Анализ на Git, Supabase, n8n и VPS само за четене. Създадени spec, план и PROGRESS. |
| 23.12.2026 | A1 върху `cda97b0` изисква корекции. Публикуван [одитът](docs/vps-migration/AUDIT_A1.md). Разрешен е ограничен старт след документните корекции по раздел 8. |
| 23.12.2026 | Batch A: корекции по F1-01–F1-11, добавена POST-01, [матрица на входовете](docs/vps-migration/REPLAY_MATRIX.md) и [отчет за корекциите](docs/vps-migration/A1_REMEDIATION.md). |
| 23.12.2026 | Фаза 0: архив на n8n, проверки за Batch 9, Batch 10 и A1 на PostgreSQL 17, скриптове за архив, README и маркирани legacy документи. |
| 23.12.2026 | Фаза 1: `crypto-ai-func` е стартиран на VPS и проверен отвътре. TECH3 премина следващия си пълен цикъл без отклонение. |
| 23.12.2026 | M1-04: собственикът добави DNS запис; маршрутът и TLS на функционалната среда работят. Поправени са имената на Traefik правилата и грешна команда в RUNBOOK. |
| 23.12.2026 | A1 приет за документацията. [Одит на фази 0 и 1](docs/vps-migration/AUDIT_PHASE_0_1.md) върху `deb0ef8`. Разрешени са корекциите, архивните tags и ограничената работа по фаза 2 от раздел 8. |
| 23.12.2026 | Сесия 02: корекции F01-01–F01-05 в изпълнимата им част, шест архивни tags, M2-01–M2-07 и M2-09, синтетична репетиция на M2-08. [Отчет](docs/vps-migration/PHASE_2_REPORT.md). Без merge и без промени по работещите системи. |
| 23.12.2026 | [Одит A2](docs/vps-migration/AUDIT_A2.md) върху `d05ad7b` с пет констатации. Разрешени са корекциите и изолираната разработка на Етап 3 по раздел 8. Без merge и deployment. |
| 23.12.2026 | Корекции F2-01–F2-05 в клон `opus/a2-fixes-stage3`, само със синтетични данни. [Отчет](docs/vps-migration/A2_REMEDIATION.md). A2 остава отворен. |
| 23.12.2026 | Фаза 3 в същия клон, след изрично одобрение на собственика в сесията. Само изолирана среда. [Отчет](docs/vps-migration/PHASE_3_REPORT.md). Няма deployment и merge. |
| 23.12.2026 | [Повторен A2 и одит на Етап 3](docs/vps-migration/AUDIT_PHASE_3.md) върху `aaba3f7` от [#32](https://github.com/mP3nchev/Crypto_AI/pull/32). CI 30/30. Възложени F3-01–05 и изолирани Етапи 4–5. Стоп преди Етап 6. |
| 23.12.2026 | Корекции F3-01–F3-05 в клон `opus/f3-fixes-stage4-5`, код до `a882dea`. [Отчет](docs/vps-migration/PHASE_3_REMEDIATION.md). Следва Етап 4. |
| 23.12.2026 | Етап 4: копия на Monitor и Scanner и нов SKIPPED, проверени в локален n8n 3.4.4. [Отчет](docs/vps-migration/PHASE_4_REPORT.md). Нищо не е импортирано на сървъра. |
| 23.12.2026 | Етап 5: Dashboard без Supabase, с избор на период, проверен в истински браузър. [Отчет](docs/vps-migration/PHASE_5_REPORT.md). Няма deployment. |
| 23.12.2026 | Обща синтетична проверка от Scanner до Dashboard. Работата спира преди Етап 6 и чака одит. |
| 24.12.2026 | [Одит на Етапи 4–5](docs/vps-migration/AUDIT_PHASE_4_5.md) върху `1c310e5` от [#33](https://github.com/mP3nchev/Crypto_AI/pull/33). `37234eb` има неуспешен API load, а `1c310e5` е без CI. Разрешени са корекции, оптимизация на изпълнението и изолирани Етапи 6–7. |
| 24.12.2026 | Корекции F45-01–05, Етап 6 и инструментите за Етап 7, само в изолация и със синтетични данни. [Корекции](docs/vps-migration/PHASE_4_5_REMEDIATION.md) · [Етап 6](docs/vps-migration/PHASE_6_REPORT.md) · [Етап 7](docs/vps-migration/PHASE_7_REPORT.md) · [Матрица T1–T10](docs/vps-migration/evidence/README.md). Работата спира преди реални действия и чака преглед. |
| 24.12.2026 | [Одит на Етапи 6 и 7](docs/vps-migration/AUDIT_PHASE_6_7.md) върху `bc53042` в PR #34. F45-01–05 са приети технически. Следват F67-01–08 в изолация и повторен независим преглед. |
| 24.12.2026 | Корекции F67-01–08 само в изолация и със синтетични данни. [Отчет](docs/vps-migration/PHASE_6_7_REMEDIATION.md). Одитите и оперативните блокери остават отворени. Чака повторен независим одит. |
| 24.12.2026 | Повторен одит на PR #34 върху `4ba4ee1`: пет остатъчни констатации F67R-01–05. Коригирани са само в изолация и със синтетични данни. [Отчет](docs/vps-migration/PHASE_6_7_REMEDIATION.md#повторен-одит-f67r-0105). Чака нов независим преглед. |
| 24.12.2026 | Две последни забележки върху `37ba7ed`: F67R2-01 и F67R2-02. Коригирани са само в изолация. [Отчет](docs/vps-migration/PHASE_6_7_REMEDIATION.md#последни-забележки-f67r2-0102). Чака независим преглед. |
| 24.12.2026 | Оперативни задачи от Етапи 0–2. Off-site backup на `crypto-ai-func` е поправен и работи. Открита е пауза на TECH3 заради TAAPI. M0-03, M0-05, M1-07 и M2-08 остават отворени и чакат собственика. [Отчет](docs/vps-migration/OPERATIONAL_CLOSURE_REPORT.md). |
| 24.12.2026 | TAAPI работи отново с нов ключ. Собственикът вдигна паузата, после прекрати TECH3. Scanner е спрян. Миграцията продължава по [кратък план](docs/vps-migration/SHORT_PLAN.md). |
| 25.12.2026 | Финален архив на двете бази и restore от Google Drive с ключа на собственика: всичко съвпада. M0-03 и M2-08 са `IN REVIEW`. [Отчет](docs/vps-migration/OPERATIONAL_CLOSURE_REPORT.md#9-финален-архив-25122026) |
| 25.12.2026 | Новата версия `1108b66` е в `crypto-ai-func`: API, Dashboard и backup са `healthy`. Историята на TECH3 е заредена като `ARCHIVED` само за четене, 19 проверки минаха. Старият Monitor, старият Dashboard и Supabase не са пипани. [Кратък план](docs/vps-migration/SHORT_PLAN.md). |
| 26.12.2026 | Превключване: `trading.sotirov-penchev.com` показва новия Dashboard от `crypto-ai-func`. Старият Dashboard и Monitor са спрени, без изтриване. Собственикът сравни отчетите и те съвпадат. Остават restore от автоматичния backup, кратък външен преглед и закриване на Supabase. [Кратък план](docs/vps-migration/SHORT_PLAN.md). |
| 26.12.2026 | Restore от автоматичния backup с ключа на собственика: трите бази без разлики, доказателството е на сървъра, `guard.sh ready` мина. Остават кратък външен преглед и закриване на Supabase. [Кратък план](docs/vps-migration/SHORT_PLAN.md). |
