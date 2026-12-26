# Crypto AI: техническа спецификация за миграция към собствен VPS

| Поле | Стойност |
|---|---|
| Статус | **Коригирана след A1, очаква повторен независим преглед.** Матрица на корекциите: [A1_REMEDIATION.md](A1_REMEDIATION.md). Разрешени са само фази 0 и 1. |
| Базова ревизия | `3d7df01b8fb1102edae4ba3df6f6f5fa0e23fb48` (`codex/b10-skipped`) |
| Дата на проверките | 23.12.2026 г., UTC |
| Свързани файлове | [EXECUTION_PLAN.md](EXECUTION_PLAN.md), [PROGRESS.md](../../PROGRESS.md) |

Репозиторито е публично. Затова тук няма IP адреси, домейни, project refs, идентификатори на credentials, имена на други проекти на сървъра и стойности на secrets. Използват се означения като `<DASHBOARD_HOST>`.

Маркировка на твърденията: **[П]** означава проверено в тази сесия, **[И]** означава извод от проверени данни, **[Н]** означава непроверено, което трябва да се установи от посочената задача в плана.

## 1. Резюме и решения

Системата прави paper trading върху три символа (BTC, ETH, SOL). n8n събира данни от TAAPI и Binance и изчислява сигналите, PostgreSQL в Supabase изчислява портфейла, а React Dashboard показва отчетите. Почти цялата финансова логика е чист PL/pgSQL и не зависи от Supabase. Зависимостта е в тънък слой: шест функции, 10 n8n nodes и няколко Dashboard файла.

| # | Решение | Причина |
|---|---|---|
| D1 | Собствен контейнер PostgreSQL 17 | Същата major версия като източника. Upgrade и миграция не се смесват. |
| D2 | SQL engine се пренася без промяна в телата на функциите | 39 от 41 функции в `crypto_*` нямат външна зависимост [П] |
| D3 | Малък Node.js API (Fastify + `pg`), 12 endpoints | Замества PostgREST и Supabase Auth за един потребител |
| D4 | Съществуващият n8n остава, с **нови копия** на workflow-ите | Работещите workflow-и не се пипат по време на TECH3 |
| D5 | SKIPPED автоматизацията минава от `pg_cron`/`pg_net` към n8n | Двете extensions отпадат, а моделът вече съществува в Paper Monitor |
| D6 | Отделна база данни за всеки тестов период | Позволява нови периоди без пренаписване на SQL, който е фиксиран към run `b4` |
| D7 | SKIPPED страниците се записват и оценяват в **една** SQL транзакция | Запазва атомарността на `finish_hour` (раздел 7.2) |
| D8 | Активният период е ред в `crypto_app.periods`, не настройка в n8n | Смяната е една транзакция и n8n не се пренасочва (раздел 5.3) |
| D9 | Отделни DB роли за запис и за отчети | Архивите остават недостъпни за запис и при грешка в API (раздел 5.4) |
| D10 | Cutover след края на drain, 21–22.01.2027 | Текущият TECH3 тест приключва изцяло на старата система |

## 2. Текущо състояние

### 2.1 Архитектура

```text
 TAAPI v2 ──┐
 Binance ───┤
            ▼
   n8n на VPS (scanner, 8 пъти дневно; paper monitor, всеки час)
            │ HTTPS RPC, custom header token
            ▼
   Supabase PostgreSQL 17 ◄── pg_cron + pg_net ──► Binance (SKIPPED)
            ▲
            │ supabase-js: login + RPC отчети
   React Dashboard (nginx на VPS, зад Traefik)
```

### 2.2 GitHub спрямо работещата версия

| Компонент | Работеща версия | Резултат от сравнението |
|---|---|---|
| SQL engine | Supabase проект `crypto_ai` | [П] Сборката от Git (`batch9/setup.sql`, `upgrade.sql`, `windows.sql`, `tech.sql`, `batch10/shadow.sql`) дава 45 от 45 идентични тела на функции. Digest-ите на 373 колони, 113 constraints, 58 индекса, 8 views и 3 triggers съвпадат. |
| Scanner workflow | 193 nodes | [П] 145 достижими nodes съвпадат с `batch8/scanner.json` + `batch9/patch.json`. Разликата е само в URL placeholder. **48 изолирани legacy nodes липсват в export-а.** |
| Paper Monitor workflow | 16 nodes | [П] Одит A1 потвърди съвпадение на 16 от 16 nodes. M0-04 прави проверката повторима. |
| Dashboard | Контейнер на VPS | [П] Compose сваля tarball на точно `3d7df01` и го компилира при старт. Живият HTTP отговор не е проверен [Н → M0-05]. |
| `main` | Не работи никъде | [П] Изостава с 42 commits от базовата ревизия и няма собствени |

Открити несъответствия:

| Проблем | Значение | Действие |
|---|---|---|
| Схемата се получава от последователни patches `batch2` … `batch10`, а не от един източник | Clean install е възможен, но крехък: иска ръчен ред и dummy запис в `access_guard` | Един baseline (раздел 5.1) |
| Текстът на миграциите в Supabase за batch 2, 4, 5, 6 и 7 не съвпада байт по байт с Git | Крайната структура съвпада, историята не | Приема се крайният fingerprint, не историята |
| `EXECUTE` за `anon` върху `crypto_b2_control` е даден извън Git | Недокументирана зависимост | Отпада с новия API |
| `batch9/check.sh` и `batch10/test.sql` не се изпълняват в CI | Най-новата логика няма автоматична защита | M0-07 |
| `batch10/test.sql` няма `ON_ERROR_STOP`: при провален assert `psql` връща код 0 [П] | Изпълнение по код на изход дава фалшив PASS | M0-07 изисква и негативен тест |
| `crypto_b7.schedule_log` е старата версия, а новата е създадена като `public.schedule_log` (липсва schema в `batch9/upgrade.sql`) | Отчетът чете старата версия за jobs и пропуски | Пренася се както е. Корекцията е отделна промяна (раздел 12). |
| `Supabase Structure.md`, одитите в корена, `supabase/paper_trading/`, `netlify.toml`, `vercel.json` и части от README описват минали версии | Подвеждат следващ изпълнител | Маркиране като legacy в M0-06 |
| Четири `claude/*` клона имат общо 6 commits извън базовата ревизия | Възможна незавършена работа | Преглед и archive tag, без автоматичен merge |

Във Vercel не е открит проект, свързан с това репо. Услугите в Render и Railway са на други проекти. Активна зависимост от тях **не е потвърдена** [П].

### 2.3 Консолидация на репозиторито

1. Archive tags върху `main`, базовата ревизия и четирите клона с уникални commits. Tag върху `3d7df01` е важен, защото сегашният Dashboard се компилира от този commit.
2. Интеграционен клон `migration/vps`, създаден от одобрената ревизия на `opus/vps-migration-plan`. Всяка фаза работи в свой клон и влиза в `migration/vps` с PR.
3. `batch*` директориите остават непроменени като история и източник за проверка. Новият код е в `db/`, `api/`, `n8n/` и `deploy/`.
4. Merge към `main` се прави веднъж, след одит A4 и с изричното разрешение на собственика. Дотогава `main` не се променя.
5. Репото остава публично поне докато старият Dashboard работи, защото той сваля кода без автентикация.

## 3. PostgreSQL и Supabase inventory

### 3.1 Обекти

| Schema | Таблици | Функции | Роля | Решение |
|---|---:|---:|---|---|
| `crypto_b2` | 7 | 4 | Dispatcher, registry, `access_guard` | Запазване |
| `crypto_b4` | 7 | 4 | Цикли, резултати, сигнали | Запазване |
| `crypto_b5` | 13 | 16 | Портфейл, свещи, funding, equity, receipts | Запазване |
| `crypto_b7` | 5 | 3 | Lease, evidence, график, отчет, `reader` | Запазване без `reader` |
| `crypto_skip` | 13 | 14 | Независими симулации на SKIPPED сигнали | Запазване без `start_hour` и `finish_hour` |
| `public` legacy | 11 | 2 от 6 | Стар scanner и paper v1 | Само архив |
| `public` RPC | 0 | 4 от 6 | Входове за n8n и Dashboard | Замяна с `api` schema |

Views: 8 в `crypto_*` (запазват се) и 5 в `public` (архив). Triggers в `crypto_*`: `paper_on_signal_insert` създава позиция при нов сигнал, `paper_confirmation` потвърждава цикъл, `paper_origin` пази произхода на позицията. И трите се запазват. Нито една колона не е `float`; всички финансови стойности са `numeric` [П].

### 3.2 Зависимости и решения

| Зависимост | Къде | Решение |
|---|---|---|
| `auth.uid()`, `auth.users`, `crypto_b7.reader` | `crypto_b7_report`, `crypto_skip_report`, една RLS policy | **Премахване.** Достъпът се проверява от API сесията. |
| `request.headers` с token и digest в `access_guard` | `crypto_b2_control` | **Замяна** с bearer token в API. Таблицата остава празна, за да съвпада схемата. |
| PostgREST | 10 n8n nodes, supabase-js | **Замяна** с API |
| `pg_net` | `crypto_skip.start_hour`, `finish_hour` | **Замяна** с n8n workflow и две SQL wrapper функции |
| `pg_cron` | 2 jobs | **Замяна** с n8n Schedule Trigger |
| Роли `anon`, `authenticated`, `service_role` | Grants | **Замяна** с `crypto_owner` и `crypto_api` |
| RLS на всички таблици | Без app policies освен една | **Запазване** включено. `crypto_api` няма директни права върху таблици. |
| `supabase_vault`, `uuid-ossp`, `pgcrypto` | Vault е празен | **Не се инсталират**, доказано от restore теста |
| `pg_stat_statements` | Диагностика | Запазване, по избор |

Доказателство: schema dump само на `crypto_*` без `reader` се възстанови в празна база **без Supabase обекти и без грешки**, с 41 от 41 идентични функции. Единствените останали външни препратки са `net.*` в двете SKIPPED функции [П]. Тестът беше върху PostgreSQL 16 и трябва да се повтори върху 17 (M2-02).

### 3.3 Транзакции, конкурентност и възстановяване

| Механизъм | Поведение, което трябва да се запази |
|---|---|
| Верига | `dispatch` → `dispatch_b7` → `crypto_b4.control`/`base_run` или monitor функциите в `crypto_b5` |
| Lease | `crypto_b7.claim`: 12 минути, с heartbeat. Резултати `CLAIMED`, `SKIPPED_LOCKED`, `ARCHIVED`, `MISSED` (над 45 минути), `OUTSIDE_SLOT`, `MONITOR_DELAYED`. |
| Monitor slot | HH:05, прозорец 15 минути, unique index `(run_id, scheduled_for)`, advisory lock |
| Една активна позиция | Unique index за `PENDING`/`OPEN` по `(run_id, market, symbol)` |
| Receipts | Идемпотентност чрез md5 на `rows::text`. Друго съдържание за същата заявка дава `DIFFERENT_RETRY` или `CONFLICT`. |
| Портфейл | `advance_portfolio` работи минута по минута под lock. Липсваща минута спира с `DATA_GAP`, а неяснота в реда спира с `AMBIGUOUS`, без догадки. |
| Частичен цикъл | `PARTIAL` поставя портфейла на пауза и блокира следващия monitor |
| SKIPPED | Един run с 1000 USDT на сигнал, отделен schema и lock. Не променя основния портфейл. |

**JSON точност.** md5 се смята върху текста на `jsonb`. Ако API парсва числата с `JSON.parse` и ги сериализира отново, `1.10` може да стане `1.1` и receipt-ът ще се промени. Затова API предава тялото като текст към `$1::jsonb` и връща `result::text` без междинно парсване.

**Права.** Dump с `--no-privileges` оставя стандартното `EXECUTE` за `PUBLIC`. Baseline трябва изрично да отнеме правата от `PUBLIC` върху schemas и функции.

**Restore.** Зареждане само на данни в готова схема би задействало `paper_on_signal_insert` и би дублирало позиции. Разрешен е само пълен dump, при който triggers се създават след данните.

**Чиста инсталация и restore са различни процедури.** Чистата инсталация изпълнява `001` → `002` → `003` → `period.sql`. Restore използва преносимия архив от раздел 3.6 и не изпълнява `001` или `period.sql`.

### 3.3.1 Договор за повторения

Изведен е от кода на `crypto_b2.dispatch`, `dispatch_b7`, `crypto_b7.claim`, `crypto_b4.control`, `base_run` и `crypto_b5`. „Загубен отговор“ означава, че SQL е направил commit, но n8n не е получил резултата. Няма общ код за грешка: всяка операция се проверява по статус **и** по крайно състояние.

| Операция | Повторение със същия вход | Различен вход | Загубен отговор след commit | Допустима промяна при повторение |
|---|---|---|---|---|
| `start` (register) | Същият owner: `CLAIMED` и съществуващото състояние. Друг owner до 12 мин: `SKIPPED_LOCKED`. Завършен цикъл: статус `ARCHIVED` в `claim` и затворен отчет, без нов цикъл. | Грешен slot: `OUTSIDE_SLOT`. Над 45 мин: `MISSED`. Без скорошен monitor: `MONITOR_DELAYED`. Пауза, gap или unresolved: `MONITOR_BLOCKED`. | Както при същия вход | Heartbeat на lease и един ред за всеки owner в `crypto_b7.calls` (брояч на заявките) |
| `select` | Същата selection | `{"status":"CONFLICT"}`; други символи: грешка `TECH_UNIVERSE` | Същата selection | Няма; при различен вход един ред в `conflicts` |
| `batch` | Същият `candidates`. Hash не включва `received_at`, `requests` и `retries`. | `CONFLICT_INPUT` или `CONFLICT_CANDLE`: за `PENDING` символ става `INVALID_DATA`, за `READY` връща `CONFLICT` | Същият `candidates` | Няма нови резултати или свещи; при различен вход ред в `conflicts` |
| `done` | Същите редове | Не е приложимо, само чете | Повтаря се свободно | Няма |
| `stage` | `STAGED` със същия брой | Целият цикъл става `FAILED` с причина `CONFLICT` | `STAGED`, без втори сигнал | Няма нов сигнал или позиция |
| `confirm` | Затвореният отчет | След завършване: `{"status":"FAILED","reason":"CONFLICT"}`, без промяна в базата | Затвореният отчет | Няма втори запис на позиции |
| `receipts` | Същите сигнали | Непознат цикъл: `{"signals": []}`; неправилен ключ: грешка `BAD_ID` | Повтаря се свободно | Няма |
| `paper_get_monitor_targets` | `DUPLICATE_SLOT` със същия job и `skip` | Извън HH:05–HH:20: грешка `OUTSIDE_MONITOR_SLOT` | `DUPLICATE_SLOT`. Job остава незавършен, а следващият час продължава от cursor. | Няма втори job за slot |
| `paper_ingest_candles` | Записаният receipt | Същият `seq`: грешка `DIFFERENT_RETRY`. Нова страница в затворен job: `CLOSED_JOB`. Невалиден `seq`: `INVALID_PAGE`. | Записаният receipt | Няма |
| `paper_evaluate_positions` | Записаният резултат | Липсваща страница: `INCOMPLETE`. Зает lock: `SKIPPED_LOCKED`. Job над 3 часа: `STALE_JOB`. | Записаният резултат | Няма второ начисляване |
| `skip/begin` (нов) | Незавършен job до 5 мин: `IN_PROGRESS`. Завършен slot: `DUPLICATE_SLOT`. | Невалиден slot: `OUTSIDE_SLOT` | `IN_PROGRESS`; следващият час започва от непроменения cursor | Изоставен job над 5 мин става `FAILED` |
| `skip/finish` (нов) | Записаният резултат | Затворен job: записаният резултат, без сравнение и без запис. Липсваща или невалидна страница: `INVALID_RESPONSE` и `PARTIAL`. | Записаният резултат | Няма |

**Прекъсване между `ingest` и `evaluate` в Paper Monitor.** Страниците вече са записани, но cursor не е преместен. Следващият час иска същите минути и ако последната минута междувременно е финализирана с други стойности, резултатът е `CONFLICT` и пауза на портфейла. Това е сегашно поведение и се запазва. Процедура в RUNBOOK: до 3 часа и преди следващия slot се повтаря `paper_evaluate_positions` за същия job, което е идемпотентно.

### 3.4 Фиксирани периоди и конфигурации

| Място | Фиксирана стойност |
|---|---|
| `batch9/tech.sql` | `schedule_origin`, view `tech3_slots` за 17.12.2026 16:00 – 16.01.2027 16:00 UTC, проверка за 240 scan и 720 monitor slots |
| n8n `B2 Mode` / `B5 Mode` | Край 16.01.2027 16:00 / 20.01.2027 16:00 UTC |
| `pg_cron` commands | Край 20.01.2027 16:00 UTC |
| n8n `B2 Select 5`, `B2 Decisions`, `B2 Finish preview`, `B8 scanner evidence`, `B8 monitor evidence` | Символи TECH3, profile и release етикети |
| `crypto_b2.dispatch` | Universe точно BTC, ETH, SOL |
| Constraint, regex, views и функции | Run `b4` |

Решение: премахването на `b4` би засегнало engine и ще наложи нова финансова проверка. Вместо това **всеки период получава собствена база**, създадена от един и същ baseline и параметризиран `period.sql`. Run `b4` остава вътрешно име. Датите се четат от един ред `ops.period`. Смяна на символите е промяна на стратегията и е извън миграцията.

### 3.5 Данни

| Данни | Обем | Решение |
|---|---|---|
| `crypto_*` в `crypto_ai` | Около 50 MB за цялата база | Финален пълен dump, възстановен като read-only архивна база на VPS |
| `public` legacy в `crypto_ai` | 4 396 свещи, 285 резултата, последно от май 2026 | Криптиран архив, без зареждане |
| По-старият проект `Crypto_Analyze_AI` | 14 MB, 80 резултата, последно от ноември 2025 | Криптиран архив, без зареждане |
| Auth потребител | 1 | Не се мигрира. Нова парола. |
| `net._http_response`, cron история | Служебни | Не се мигрират |

DDL на част от legacy `public` таблиците липсва в Git. Затова архивът трябва да включва схема и данни, преди проектът да бъде закрит.

### 3.6 Два вида архив

| | Source Archive | Portable Migration Archive |
|---|---|---|
| Цел | Пълно доказателство за източника | Работеща база на стандартен PostgreSQL 17 |
| `crypto_ai` | `public`, всички `crypto_*`, `supabase_migrations`; отделен CSV на `cron.job` и `net._http_response`; manifest с owners, ACL, policies, extensions и роли | Само `crypto_b2`, `b4`, `b5`, `b7`, `skip` |
| `Crypto_Analyze_AI` | `public` и manifest | **Не се прави.** Няма работеща зависимост. |
| Изключено | `auth`, `storage`, `realtime`, `vault`; стойности на роли и ключове | `crypto_b7.reader` с policy, данните в `crypto_b2.access_guard`, `start_hour`, `finish_hour`, всички `public` RPC и views |
| Формат | `pg_dump -Fc`, криптиран с `age` | Същият snapshot, `pg_dump -Fc --no-owner --no-privileges`, криптиран |
| Целева среда за restore | PG 17 с временни роли и заместители за `auth`, само за проверка и четене | Чист PG 17 без Supabase обекти |

**Един snapshot.** Скрипт отваря `REPEATABLE READ READ ONLY` транзакция, изнася `pg_export_snapshot()`, подава го на двата dump-а и изчислява в нея manifest: брой редове, минимален и максимален ключ и hash за всяка таблица, sequences, финансови суми и canonical отчети.

**Ред на преносимия restore.** Всяка стъпка спира при първата грешка (`--exit-on-error`):

1. Празна база и роля `crypto_owner`.
2. `pg_restore --section=pre-data` със списък (`-L`), от който са премахнати изключените обекти. RLS остава включено, без policies.
3. `pg_restore --section=data`: таблици и sequences. Triggers още не съществуват, затова няма нови позиции.
4. `pg_restore --section=post-data`: ключове, constraints, индекси и трите triggers.
5. `002_ops.sql`, след това `003_api.sql` и правата. `period.sql` не се изпълнява. `db/restore_period.sh` проверява данните и обектите и чрез `period.sh adopt` записва периода като `CLOSED`, със затворени за запис права (раздел 5.3).
6. Проверка спрямо manifest: редове, ключове, hashes, sequences, позиции, финансови суми, отчети и липса на препратки към `auth`, `net`, `cron` и Supabase роли извън описаните.

Добавянето на `002` и `003` върху произволен dump не е валидна процедура. Архивът е приет едва когато restore е направен от **изтегленото off-site копие**. Архивите, manifests и ключовете стоят извън Git; тук се записват само статус и обобщение.

## 4. Открити рискове в сегашната логика

**Непълна последна минута.** Сравнението на едни и същи минути в `crypto_b5` и `crypto_skip` (12 998 trade и 12 998 mark свещи) показва разлики при 231 trade и 373 mark реда, всички на границата на изтеглянето [П]. За HH:04 в основния портфейл 41 от 235 trade свещи имат по-малък обем от по-късното изтегляне, а 7 имат различен high или low. Най-голямата относителна разлика в close е 0,115 % при trade и 0,91 % при mark. Вероятната причина е, че monitor взема минутата секунди след края ѝ, преди Binance да я финализира, а първият запис остава [И].

Последици за миграцията:

- Две независими живи изтегляния не могат да дадат гарантирано идентичен резултат. Точно равенство се изисква само при **записани входове**.
- Корекцията, например изчакване преди последната минута, може да промени TP/SL резултати. Тя **не е част от миграцията** и се решава отделно за нов период.

**Срок на стария достъп.** Записът в `access_guard` изтича на 31.01.2027 в 15:32 UTC. След това старите n8n workflow-и не могат да пишат. Това не засяга TECH3, който завършва на 20.01, но ограничава връщането към старата система.

## 5. Целева архитектура

```text
                     Internet
                        │ 443
                 Traefik (съществуващ)
              ┌─────────┴───────────┐
   Host + /api│                     │Host
              ▼                     ▼
      ┌──────────────┐       ┌──────────────┐
      │ api :8080    │       │ dashboard    │   мрежа: edge
      │     :8081 ───┼──┐    │ nginx        │
      └──────┬───────┘  │    └──────────────┘
   мрежа: db │          │ порт само на docker0 адреса
   (internal)│          ▼
      ┌──────┴──────┐  n8n (съществуващ) ──► TAAPI, Binance
      │ postgres 17 │
      └──────┬──────┘
             │
         backup ──► криптиран off-site storage
```

### 5.1 PostgreSQL

- Официален image `postgres:17`, фиксиран с digest. Без публикуван порт.
- Инициализация с UTF-8, ICU `en-US` и `TimeZone=UTC`, както е източникът.
- Бази: `crypto_app` за сесии и регистър на периодите, `crypto_<period>` за всеки период и `crypto_tech3_2026_12` като архив с `default_transaction_read_only=on`.
- `crypto_owner` притежава обектите и се използва само за миграции и backup. Приложните роли са описани в раздел 5.4. `statement_timeout` е 55 s, под 60 s timeout на n8n.
- Baseline: `db/baseline/001_crypto.sql`, генериран от Git сборката, не от ръчно преписване. `002_ops.sql` добавя `ops.period` и `ops.migrations`. `003_api.sql` добавя wrappers и права. Промените след това са номерирани файлове, записани в `ops.migrations`.
- `db/period.sql` приема начало, край на scans и край на drain, записва `schedule_origin` и slot view, задава `warmup_from` и проверява броя slots според датите.

Wrappers в schema `api` (`SECURITY DEFINER`, фиксиран `search_path`):

| Wrapper | Извиква | Бележка |
|---|---|---|
| `api.control(body jsonb)` | `crypto_b2.dispatch(body->'p')` | Без проверка на header |
| `api.receipts(cycle_key text)` | Логиката на `crypto_b4_receipts` | Само четене |
| `api.skip_begin(slot timestamptz)` | `crypto_skip.plan()` | Пренася от `start_hour` lock 810, 5-минутната защита от застъпване, `FAILED` за изоставен job и проверката на символите. Записва slot в съществуващия unique index `(run_id, scheduled_for)`. |
| `api.skip_finish(body jsonb)` | `paper_ingest_candles` за всяка страница, после `evaluate` | Тялото на `finish_hour`, в което отговорите идват от заявката вместо от `net._http_response`. Записът на всички страници и оценяването са една транзакция. `skip_begin` само планира и е отделна транзакция; докато n8n тегли страниците, няма отворена SQL транзакция. |
| `api.report(…)` | `crypto_b7.report` | Същите параметри като `crypto_b7_report` |
| `api.skip_report()` | Тялото на `crypto_skip_report` без Auth проверката | Същият JSON |
| `api.period()` | `ops.period` | Връща дати и `scan_allowed` / `monitor_allowed` по часовника на базата |

### 5.2 Първи scan в нов период

`crypto_b7.claim` връща `MONITOR_DELAYED`, докато няма успешен Monitor извън probe режим от последните 3 часа. Проверено на PostgreSQL 17 с работещия SQL [П]: чиста база блокира; probe изпълнение и незавършен job не отблокират; след Monitor с резултат `EMPTY` първият claim е успешен, с баланс 1000 и без позиции.

Последователност без заобикаляне на проверките:

1. `period.sql` записва `schedule_origin` с началото на периода и `warmup_from`, по подразбиране 2 часа по-рано.
2. От `warmup_from` `api.period()` връща `monitor_allowed=true` и `scan_allowed=false`. Monitor се публикува и работи в обичайния си slot HH:05.
3. Подготвителните изпълнения са преди `schedule_origin`, затова не влизат в броя slots на периода.
4. Scanner се публикува само ако последният Monitor е `OK` или `EMPTY` с 0 грешки, `delayed=false`, балансът е началният и няма позиции, сигнали или цикли.
5. При неуспех Scanner остава спрян и началото се премества. Не се вписват ръчни monitor записи.

### 5.3 Жизнен цикъл на периодите

`crypto_app.periods` съдържа име, база, дати, статус и данни за версиите. Partial unique index допуска само един ред във `WARMUP`, `ACTIVE` или `DRAINING`: подготвителният Monitor вече пише в новата база.

```text
PLANNED ──► WARMUP ──► ACTIVE ──► DRAINING ──► CLOSED ──► ARCHIVED
                └── отказ ──► PLANNED (Scanner не е стартиран)
PLANNED ──► DISCARDED          датите се освобождават, базата остава
ACTIVE, DRAINING ──► ABORTED   връщане след старт: писмено решение, базата остава за анализ
проверен restore ──► CLOSED    без WARMUP и ACTIVE
```

Един скрипт `db/period.sh` изпълнява всички преходи: `init`, `create`, `check`, `warmup`, `activate`, `cancel`, `discard`, `abort`, `drain`, `close`, `adopt`, `archive` и `list`:

- `init <isolated|operational>` създава ролите и регистъра и записва еднократно за какво е сървърът.

- `create` проверява дати, 2-часов grid, липса на застъпване и начален баланс. Създава нова база от baseline. Повторно пускане върху непразна база отказва.
- `warmup` допуска Monitor и SKIPPED, `cancel` връща недокоснат период в `PLANNED`, `discard` освобождава датите на неизползван период, `drain` спира scans след последния.
- `activate` сменя активния ред в една транзакция. API чете активната база от този ред при всяка internal заявка, затова n8n не се променя. n8n не подава период.
- `close` отказва при `QUEUED`, `PENDING`, `OPEN`, `AMBIGUOUS`, пауза, gap или незавършен job. Продължаването изисква записано решение на собственика; статусът и числата не се редактират.
- `adopt` се вика от `db/restore_period.sh` само за проверено копие на архив. Нищо не се преизчислява. При отворени позиции е нужно записано решение.
- `archive` прави dump, проверен restore и включва правата за архив.

**Проверка преди промяна.** `create`, `warmup`, `activate`, `adopt` и `restore_period.sh` първо проверяват обявения вид на сървъра и `DATA_CLASS`, и при повторение:

| Сървър | Условие | Нов период | Restore на архив |
|---|---|---|---|
| `isolated` | Връзка само през loopback и роля `crypto_backup` без login | Само `DATA_CLASS=test`, без production име | Разрешен без предварително доказателство, защото самият той го създава |
| `operational` | `DATA_CLASS=real` | `create`: `guard.sh config`; `warmup` и `activate`: `guard.sh ready` | `guard.sh ready`; след авария `RESTORE_MODE=recovery` с `guard.sh config` |

Недостъпен регистър, необявен сървър или противоречие спират командата преди първата промяна. Възстановен период винаги е `CLOSED`, затова нито един restore не пуска търговия.

**Една операция за период.** Командата държи advisory lock за името от първата проверка до последната промяна в двете бази. Втората чака до 120 секунди и проверява статуса наново. При `kill -9` lock-ът се освобождава с края на последната изпълнявана заявка. Правата на API се изравняват със статуса в края на всяка команда; след `kill -9` това прави следващата команда за същия период.

**Дати на възстановен период.** Аргументите трябва да съвпадат с `db/archived_periods.txt`. Началото и краят на scans се сравняват и с данните в самия архив: `schedule_origin` и `tech3_slots`. Краят на drain и `warmup_from` не се съдържат в архива и са миграционни настройки.

**Повторен restore.** Копие се заменя само ако носи маркера на скрипта, същия архив и няма ред в регистъра. Регистрирана база никога не се изтрива: сравнява се с архива отново и се довършват само липсващите последни стъпки.

**Кога се записват версиите.** Празно поле означава „още не е известно“, не „проверено“.

| Поле | Записва се | Проверява се |
|---|---|---|
| `git_sha` | При `create` и `adopt`, от `GIT_SHA` | При release (M7-03) |
| `strategy_version` | При `create`, по подразбиране `FIX` | При release; за възстановен период остава празно, стойността е в самите позиции |
| `config_hash` | При `create` и `adopt`, от `paper_config` | При `check`, `warmup` и `activate` |
| `archive_sha` | При `adopt` | При всеки повторен restore |
| `workflows`, `images` | Още не се записват. Стойностите ще съществуват след фаза 4 и release (M7-03) | Преди старта в M7-04 |

`PLANNED` с дати е план. Реално активиран е само период с ред `ACTIVE` в `period_log`.

Балансът и позициите никога не се пренасят. Отказ между две стъпки оставя предишния статус и командата може да се повтори.

### 5.4 Роли и защита на архивите

| Роля | Активна база | Архивна база |
|---|---|---|
| `crypto_api` (internal routes) | `EXECUTE` върху control, receipts, period, skip_begin, skip_finish | **Няма `CONNECT`** |
| `crypto_report` (Dashboard routes) | `EXECUTE` само върху report, skip_report, period | Същото |
| `crypto_owner` | Миграции и backup | Backup |

И двете приложни роли нямат права върху таблици и нямат `EXECUTE` от `PUBLIC`. В архива записващите wrappers са и с отнет `EXECUTE`. `default_transaction_read_only=on` е допълнителна защита, не основна, защото сесията може да я промени. Името на базата идва само от `crypto_app.periods`; непознат период връща 404 и не участва в SQL или connection string.

### 5.5 Разгледани алтернативи

| Вариант | Оценка |
|---|---|
| Пълен self-hosted Supabase | Отхвърлен. Над 10 контейнера за 6 заменяеми функции и един потребител. |
| PostgREST + отделен auth service | Отхвърлен. Запазва RPC, но login, cookies и rate limit пак изискват собствен код. |
| Използване на PostgreSQL на n8n | Отхвърлен по изискване и заради смесения жизнен цикъл |
| PostgreSQL 18 | Отложен. Няма нужда за миграцията и добавя променлива в сравненията. |
| Директна връзка n8n → PostgreSQL | Отхвърлен. Дава DB credentials на n8n и променя обработката на грешки в 10 nodes. |
| Собствен Node API | **Избран.** Един процес, 12 малки routes, познат език и малка повърхност. |

## 6. API и автентикация

### 6.1 Endpoints

| Endpoint | Порт | Auth | Вход | Изход / SQL |
|---|---|---|---|---|
| `POST /internal/v1/control` | 8081 | Bearer | `{ "p": … }`, както сега | `api.control` |
| `GET /internal/v1/receipts` | 8081 | Bearer | `cycle_key` | `api.receipts` |
| `GET /internal/v1/period` | 8081 | Bearer | няма | `api.period` |
| `POST /internal/v1/skip/begin` | 8081 | Bearer | `scheduled_for` | Job и targets, или статус |
| `POST /internal/v1/skip/finish` | 8081 | Bearer | job и масив `{seq, status, body}`, където `body` е суровият текст | `api.skip_finish` |
| `POST /api/login` | 8080 | Rate limit | username, password | `204` + cookie |
| `POST /api/logout` | 8080 | Сесия | няма | `204` |
| `GET /api/session` | 8080 | Сесия | няма | username, expiry; `401` без сесия |
| `GET /api/periods` | 8080 | Сесия | няма | Активен и архивни периоди |
| `GET /api/report` | 8080 | Сесия | `period` и филтрите `p_*` от сегашния RPC | `api.report` |
| `GET /api/skipped` | 8080 | Сесия | `period` | `api.skip_report` |
| `GET /healthz` | 8081 | Само вътрешна мрежа | няма | API и DB; статусът на backup е информативен и не сваля health |

Traefik насочва единствено порт 8080. Така вътрешните routes не са достъпни отвън дори при грешно path правило.

**Грешки.** n8n очаква `statusCode === 200` и чете `body.message`. API запазва този договор: SQL грешка връща не-200 с `{code, message}`. `42501` → 403, `P0001` и невалиден вход → 400, прекъсната база → 503, останалите → 500. Бизнес статуси като `SKIPPED_LOCKED` остават 200, както досега. Прокси грешките не изтичат към Dashboard с SQL детайли.

Без жив период вътрешните routes връщат 409 `NO_LIVE_PERIOD`. Ограничение на тялото: 2 MiB, а за `skip/finish` 8 MiB; по-голямо дава 413. На 8080 грешките са само общи кодове. Пълният договор е в `api/openapi.yaml`.

**Период.** API чете `crypto_app.live()` при всяка вътрешна заявка, затова смяна на период не изисква рестарт. `GET /internal/v1/period` връща датите от базата на периода и статуса от регистъра. `scan_allowed` е `true` само при `ACTIVE` и в границите на scans. Dashboard избира период по име от регистъра, никога по име на база.

**Връзки.** До 5 за `crypto_api` и до 5 за `crypto_report`: една към `crypto_app` и четири към периоди. `skip/finish` се изпълнява един по един.

**Backup.** Услугата `backup` записва само статуса си в общ малък volume. API го чете и няма достъп до архивите.

**Retry.** API сам не повтаря записи. Повторението остава в n8n и в идемпотентността на SQL.

### 6.2 Login

- Един потребител. Username и `scrypt` hash са в secret файл. Скрипт за hash се изпълнява локално от собственика. Няма регистрация, роли, 2FA и forgot password.
- Случаен 256-битов session token. В `crypto_app.sessions` се пази само SHA-256 на token-а.
- Cookie `__Host-crypto_session`: `HttpOnly`, `Secure`, `SameSite=Strict`, `Path=/`. Изтичане след 12 часа неактивност и най-много 7 дни.
- `Origin` проверка за `POST`. До 5 неуспешни опита за 15 минути за IP (за IPv6 на мрежа /64) и общо 50. Броячът е в паметта на единствения процес. При масова атака общият лимит временно спира и нов вход на собственика; отворените сесии продължават. Еднакъв отговор и време при грешно име и грешна парола.
- Реалният IP е последният адрес в `X-Forwarded-For` и се приема само когато заявката идва от gateway на мрежата `edge`. Traefik работи в мрежата на сървъра, затова заявките му идват оттам.
- Сесията е вързана към hash на login файла. Нова парола прекратява всички стари сесии.

## 7. n8n

### 7.1 Scanner и Paper Monitor

Пълните live версии (193 и 16 nodes) се пазят отделно като обезличен архив. Новият Scanner се създава от **проверените 145 nodes**, достижими от използваните triggers. Останалите 48 са изолирани и част от тях сочат към стари Supabase адреси, затова не влизат в работното копие. Paper Monitor се копира с всичките 16 nodes. Оригиналите не се редактират. Автоматичен diff допуска само следните промени:

| Workflow | Nodes за промяна |
|---|---|
| Scanner, URL и credential | `B2 Register`, `B2 Store selection`, `B2 Store batch`, `B2 Fetch cycle`, `B2 Finish`, `B4 Store signals`, `B4 Verify GET` |
| Monitor, URL и credential | `B5 Targets`, `B5 Ingest`, `B5 Evaluate` |
| Крайни дати | `B2 Mode`, `B5 Mode` четат отговора на нов node `Period` вместо фиксирани дати |

Стойностите в TECH3 selection и evidence етикетите остават, докато собственикът не утвърди нов период. Credential `TAAPI v2` се използва повторно. Създава се един нов `Crypto API internal` (Header Auth). Старият Supabase credential остава до фаза 8.

Запазват се: scan `2 8-22/2 * * *`, monitor `5 * * * *`, UTC, ограничението за един TAAPI retry при 429, 0 или 5xx с пауза до 60 s и `Retry-After`, страници от 1 000 минути, `$execution.id` като owner и timeout 60 s. Ако `Period` или `Register` не отговори, workflow-ът спира **преди** TAAPI заявка.

### 7.2 SKIPPED

**Защо не ingest и evaluate поотделно.** Днес `finish_hour` записва всички страници и оценява в една транзакция. Ако новият поток записва страници една по една и прекъсне преди evaluate, свещите остават, а cursor не е преместен. Проверено на PostgreSQL 17 [П]: при следващия опит финализираната последна минута се различава от записаната и страницата получава `CONFLICT`, който се повтаря всеки час. Затова записът и оценката остават в една SQL операция.

```text
Schedule 10 * * * * → Period → skip/begin (slot HH:10)
   ├─ LOCKED / IN_PROGRESS / DUPLICATE_SLOT / OUTSIDE_SLOT → край
   └─ job + targets, в реда на масива
        → за всеки индекс: Binance GET (15 s, до 1 retry), отговор като текст
        → skip/finish с всички страници → OK / PARTIAL
```

| Правило | Стойност |
|---|---|
| Ред и ключ | `seq` е индексът в върнатия от `plan()` масив. n8n не го сортира и не групира. |
| Обхват | По trade, mark и funding страница за символ и до 1 000 минути, плюс 12 agg прозореца за неясна минута |
| Празни targets | `skip/finish` се извиква с празен масив и оценява веднага, както `start_hour` |
| 429, 5xx, timeout | Един retry, `Retry-After` до 60 s. След това страницата се подава с реалния статус и SQL я записва като `INVALID_RESPONSE`. |
| Липсваща страница в тялото | SQL я третира като `INVALID_RESPONSE`, като `LEFT JOIN` в `finish_hour`. Няма тихо пропускане. |
| Оценка | Винаги в същата транзакция. `until_ms` е фиксиран от `plan()`, затова моментът на оценка не променя обхвата. |
| Timeout на job | 5 минути. Следващият `begin` отбелязва изоставения job като `FAILED` и започва от непроменения cursor. |
| Прекъсване преди commit | Няма записани данни |
| Прекъсване след commit | Повторен `finish` връща записания резултат |

Разлики спрямо стария поток: един HTTP retry и оценка веднага след последната страница вместо в HH:11 или HH:13. При еднакви отговори резултатът е същият. Двата стари cron jobs остават в Supabase и спират сами на 20.01.2027.

Остатъчен риск, който съществува и днес: ако trade страницата се провали, а mark успее, записаната последна mark минута може да даде `CONFLICT` следващия час. Това е следствие от раздел 4 и се решава само чрез POST-01, не в миграцията.

### 7.3 Вътрешен път от n8n към API

Проверено в M1-02 с временен workflow и контейнер [П]: n8n достига HTTP адрес на Docker bridge (`docker0`) на сървъра и SSRF защитата не го спира. Избраният път е порт 8081 на API, публикуван **само** на този адрес (`INTERNAL_BIND`). API не влиза в мрежа на n8n и настройките на n8n не се променят.

Последици: всеки контейнер на сървъра може да стигне порта, затова bearer token е задължителен за всички `/internal/v1/*`. Портът не е достъпен през публичния адрес. Съдържанието не е криптирано по пътя, но не напуска сървъра.

## 8. Dashboard

| Файл | Промяна |
|---|---|
| `src/lib/supabase.ts` | Премахване |
| `src/lib/api.ts` | `fetch` към `/api/report`, `credentials: 'same-origin'`, обработка на 401 |
| `src/hooks/useSession.ts` | `/api/session`; запазва формата на сесията, за да не се променя `App.tsx` |
| `src/components/Login.tsx`, `Layout.tsx` | Username + password; logout; избор на период |
| `src/pages/SkippedPage.tsx` | `/api/skipped` |
| `src/lib/types.ts` | Тип за период и коментари |
| `package.json`, lockfile | Премахване на `@supabase/supabase-js` |
| `Dockerfile`, `.env.example` | Без `VITE_SUPABASE_*` |
| `site.conf` | CSP `connect-src 'self'` |
| `netlify.toml`, `vercel.json` | Премахване |
| `README.md`, CI | Нови команди и променливи |

Страниците, изчисленията, филтрите, часовите зони и автоматичното обновяване на 5 минути не се променят. `health.credential_expires` ще е `null` и вече се показва като „N/A“ [П].

## 9. VPS и Docker Compose

Проектът следва наличната практика: `/opt/crypto-ai/deploy/compose.yaml`, images от GHCR, фиксирани с digest, memory limits и health checks. Build не се прави на сървъра.

```text
deploy/
  compose.yaml           postgres, api, dashboard, backup
  env.example            променливи; един файл за всяка среда, без secrets
  RUNBOOK.md
/opt/crypto-ai/<env>/secrets/  генерира се при първия старт, mode 0400, извън Git
```

| Service | Мрежи | Volume | Memory limit | CPU limit | Health check |
|---|---|---|---:|---:|---|
| `postgres` | `db` | `crypto_pg17_<env>` | 512 MB | 1.0 | `pg_isready` |
| `api` | `db`, `edge` | няма | 192 MB | 0.5 | `/healthz` |
| `dashboard` | `edge` | няма | 128 MB | 0.25 | HTTP `/` |
| `backup` | `db`, `edge` | малък spool | 256 MB | 0.5 | Възраст на последния успех, от собствения status файл |

- `db` е `internal: true`. Internal портът на API се публикува само на адреса на `docker0` (раздел 7.3); двете среди имат различни портове.
- Контейнерите `api`, `dashboard` и `backup` работят като non-root, с read-only filesystem, `no-new-privileges` и без Linux capabilities.
- Начална настройка на PostgreSQL: `shared_buffers=128MB`, `max_connections=20`, `work_mem=8MB`. API pool е до 5 връзки.
- Логове: `json-file`, 10 MB × 5. Не се записват body, cookie, token и парола.
- Secrets: owner и API пароли за базата, bearer token, login hash, public ключ за backup и storage credentials.

### 9.1 Ресурси и прогноза за 12 месеца

Измерено: сървър с 2 vCPU, 8 GB RAM и 100 GB disk; среден CPU 4–8 % и около 3,7 GB използвана RAM. Използваният disk е нараснал от 13 на 31,4 GB за седмица заради други проекти [П].

| Ресурс | Очаквано | Бюджет |
|---|---|---|
| RAM | 250–350 MB в покой [И] | 1,1 GB сума от limits |
| CPU | Кратки пикове. Сегашните RPC са средно 35 ms, максимум 1,5 s. | 2,25 vCPU сума от limits, реално далеч под това |
| Растеж | Около 5 MB дневно: scan 1,4–1,5, `crypto_b5` 1,7, `crypto_skip` 1,4 | 1,8 GB за година с 3 символа |
| Растеж при 5 символа | Линейна оценка | Около 3 GB за година |
| Disk общо | База, WAL, spool, images и func среда | 10 GB |

Сегашните ресурси са достатъчни. Основният риск е растежът на **другите** проекти: при свободен disk под 20 GB или налична RAM под 1,5 GB deployment спира до преглед.

### 9.2 Backup и restore

- `pg_dump -Fc` на активната база и `crypto_app` на всеки **3 часа**. Така един пропуснат опит още се вмества в RPO до 6 часа. Над 4 часа статусът е `LATE`, над 6 часа е `FAILED`. Архивната база се копира веднъж и след промяна.
- Файлът се криптира с `age` преди качване. На VPS има само public key; частният се пази от собственика на друго място. Checksum се проверява след качване.
- Предпочитан транспорт е вече познатият модел `rclone` + Google Drive + `age`, но с **отделни** конфигурация, credential, директория и ключ за Crypto AI. Credentials на други проекти не се използват.
- Retention: 7 дни на 3 часа, 30 дневни, 12 месечни. Изтриване се прави само в директорията на Crypto AI и само след успешно ново копие.
- Седмичният backup на доставчика е допълнение, не основна защита.
- Преди SQL миграция се прави допълнителен dump. Rollback на код е предишен image digest. Rollback на схема е restore, без down migrations.
- Restore е успешен при чист контейнер, `--exit-on-error`, съвпадащ manifest и отчети. Проверява се преди cutover, при A4 и на всеки 3 месеца.

### 9.3 Disaster recovery

| Част от комплекта | Къде | Възстановяване |
|---|---|---|
| Бази и `crypto_app` | Off-site, `age` | Restore по раздел 3.6 |
| Compose, SQL, RUNBOOK | Git, по записания SHA | Checkout |
| `api`, `dashboard`, `backup` | GHCR по digest | Pull; при липса повторен build от SHA |
| Workflows | Git, обезличени, 3 работни и пълният архив | Import; остават `Unpublished` до проверка |
| Версии и периоди | `crypto_app.periods` и release manifest | Проверка след restore |
| Credentials: `TAAPI v2`, `Crypto API internal`, DB пароли, login hash, backup достъп | Списък без стойности в RUNBOOK | Генериране наново или ръчно въвеждане от собственика |
| Частен `age` ключ | Собственикът, на две места извън VPS | Проверка на четенето на всеки 3 месеца |
| DNS и TLS | Списък на записите при собственика | Нов A запис; Traefik издава сертификата |

| Цел | Обхват | Стойност |
|---|---|---|
| RPO | Последно **потвърдено off-site** копие | До 6 часа |
| RTO на приложението | Работещи Docker, Traefik и n8n; измерва се от начало на restore до успешен login и отчет | До 2 часа |
| RTO на цялата инфраструктура | Нов VPS, Traefik, n8n, DNS, credentials и приложението | Измерва се отделно в M6-08; ориентир един работен ден |

Процедурата се изпълнява без достъп до Supabase и без стария VPS.

## 10. Сигурност

| Заплаха | Контрол |
|---|---|
| Достъп до базата | Без публичен порт, `internal` мрежа, минимални права |
| Външно извикване на записи | Отделен порт без Traefik route, bearer token с константно време за сравнение |
| Запис в архивен период | Роля без `CONNECT`, отнет `EXECUTE`, затворен списък от периоди |
| Открадната сесия | HttpOnly cookie, hash в базата, изтичане и logout |
| Brute force | Rate limit, `scrypt`, силна парола |
| Изтичане в публично репо | Secret scan в CI, `env.example` без стойности, sanitised workflow exports |
| Влияние върху други проекти | Собствени мрежи, volumes, limits и имена. Traefik и n8n compose не се променят. |

Състоянието на firewall и SSH се проверява в M1-01. Резултатът се предава директно на собственика и не се публикува тук.

## 11. Защита на TECH3 и доказване на еквивалентност

### 11.1 Правила до 20.01.2027 16:15 UTC

- Без промяна на live workflow-и, credentials, SQL, cron, стария Dashboard, Traefik и n8n compose.
- Функционалната среда има отделни containers, volume, token и hostname. Тя не получава credential за запис в Supabase.
- Четене от Supabase се прави с `pg_dump` между минути 20 и 55 на часа. Dump взема само shared locks.
- Тестовете използват записани входове и не извикват TAAPI. Жив TAAPI smoke test изисква отделно разрешение.
- При пауза, `DATA_GAP` или пропуск в стария тест миграционната работа със същия сървър спира до изясняване.

### 11.2 Входове и сравнителни тестове

Всеки тест има един от три вида доказателства, които не се заместват взаимно:

- **H, историческо състояние:** сравнение на вече записани резултати след restore.
- **R, точно повторение:** нов старт на логиката с пълни записани входове.
- **C, контролиран сценарий:** синтетични или умишлено променени входове. Доказва само описаното поведение.

Подробната матрица с покритие и липси е в [REPLAY_MATRIX.md](REPLAY_MATRIX.md) и се обновява от M0-05 и след финалния export. Установено към 23.12.2026 [П]:

- Портфейлът може да се повтори точно: записани са сигналите, началните състояния, свещите, funding и trade proof.
- Суровите Binance отговори не са запазени. За SKIPPED само 36 от 720 отговора още съществуваха в `net._http_response`. Проверките върху суровия отговор се тестват само с C.
- За Scanner са записани 2h серия, индикатори, `decision_snapshot` и order book, но **не** и отговорът на `B4 Freshness` и точният момент на оценяване. Scoring се повтаря точно; крайното решение за свежест се сравнява само с H и C.

| Тест | Вид | Вход | Минимална извадка | Критерий за успех |
|---|---|---|---|---|
| T1 Schema | H | Baseline спрямо live fingerprint | Всички обекти | Телата на 39 запазени функции, колони, constraints, индекси и triggers са еднакви; разрешени са само изброените разлики |
| T2 Scoring | R | Всички `input_snapshot`, през nodes от новото копие | Всички записани резултати, поне 1 LONG, SHORT и REJECTED | 0 разлики в score, посока, regime, SL/TP кандидати и tier |
| T2b Крайно решение | H + C | `decision_snapshot`; синтетичен Freshness и Book | Всички записани; по един C случай за всяка причина за отказ | H: еднакво след restore. C: очакваната причина. Не се отчита като исторически replay. |
| T3 Портфейл | R | Сигнали, `run_origin`, свещи, funding, trade proof в празна база | Всички позиции, поне една за всяка налична причина за изход | 0 разлики в брой, `BUSY_SYMBOL`, статус, ред, време, цена и причина за всяко събитие |
| T4 Пари | R | Същият replay | Всички затворени позиции и equity редове | Точно равенство на `numeric` за количество, fees, slippage, funding, P&L, balance, equity и drawdown |
| T5 SKIPPED | R | Начални състояния и записани свещи | Всички независими runs | 0 разлики за всеки run |
| T5b SKIPPED отговори | C | Синтетични сурови страници | Всяка проверка от `finish_hour` | Същият `problem` и статус като старата функция при същия вход |
| T6 Отчети | H | Restore на един snapshot | Поне 6 филтъра, 2 часови зони, всички страници | Еднакъв canonical JSON без `now()`, credential expiry и jobs. `float8` percentile: относителна разлика до 1e-9. |
| T7 Повторения | C | Таблицата в 3.3.1 | Всеки ред и колона | Очакваният статус **и** непроменено крайно състояние |
| T8 Прекъсване | C | Спиране на API, DB или n8n преди и след commit на всяка стъпка | Всяка записваща операция | Крайното състояние съвпада с непрекъснат run или е явният статус от 3.3.1 |
| T9 Липсващи данни | C | Празна или липсваща страница, минута, 429, 5xx, timeout, невалиден JSON | Всеки случай за Monitor и SKIPPED | Същият статус и пауза като старата логика; няма измислена цена |
| T10 Живо продължение | R + живо | Snapshot след scan в 22:02, работа до преди 08:02 UTC | 3 нощи | Еднакви позиции до общ cursor; допускат се само обяснени гранични минути |

**Общи правила.** Празна извадка или липсващ задължителен вход дава `NOT PROVEN`, никога `PASS`. Всеки отчет записва брой сравнени случаи. При еднакъв вход няма финансова толерантност. Времето се фиксира само в еднократна тестова база, след проверката на fingerprint, чрез замяна на `clock_timestamp()` в копие на функциите, както вече прави `batch9/cycle.sql`.

**T10 без активна позиция.** T10 е без scans и без TAAPI разход. Ако през трите нощи няма активна позиция, трите нощи остават като живо доказателство за връзката и графика, а поведението с позиция се доказва с R върху предварително избран исторически snapshot с активна позиция, контролирано време и записани входове. Snapshot-ът се избира и записва **преди** теста. Живото и възпроизведеното покритие се отчитат отделно. В TECH3 не се създава изкуствена позиция. При недостатъчно покритие A3 и cutover се преместват.

### 11.3 Cutover

| Момент (UTC) | Събитие |
|---|---|
| 16.01.2027 14:02 | Последен TECH3 scan |
| 16.01.2027 16:00 | Край на scan периода |
| 19.01.2027 около 16:05 | Най-късно очаквано затваряне: 2 часа entry + 72 часа |
| 20.01.2027 16:00 | Край на drain и SKIPPED |
| 20.01.2027 след 16:15 | Финален export и проверка |
| **21–22.01.2027** | Прозорец за cutover |
| 31.01.2027 15:32 | Изтича старият достъп за запис |

Разрешение за cutover има само когато: T1–T10 са успешни и никой задължителен ред не е `NOT PROVEN`; финалният dump е възстановен и отчетите му съвпадат със старата система; няма `QUEUED`, `PENDING` или `OPEN` позиции в основния портфейл и SKIPPED; restore от off-site копие е успешен; одит A3 е приет; собственикът е утвърдил датите на новия период писмено.

Условието е завършено състояние, а не печеливш или безупречен тест. Останала незатворена или блокирана позиция се архивира с нейния статус и се решава от собственика, без ръчна корекция на числа.

**Връщане.** Преди публикуване на новите workflow-и няма какво да се връща. След това: unpublish на новите workflow-и, насочване на hostname към стария Dashboard, запазване на новата база за анализ. Supabase остава за четене най-малко 30 дни, а контейнерът на стария Dashboard е спрян, но готов за стартиране. Пълно връщане на **нов** тест върху старата система не е автоматично, защото нейният период е фиксиран и достъпът изтича. Затова предпочитаният път след cutover е спиране, корекция и нов старт на период, а не паралелен запис в две системи. Понеже данните са тестови, престоят е приемлив.

## 12. Извън миграцията

Следните подобрения не са условие за завършване и изискват отделно решение:

1. **POST-01 Candle Finality Impact Audit** (раздел 14) и евентуално последващо решение за последната затворена минута.
2. Корекция на `crypto_b7.schedule_log`.
3. Премахване на 48-те изолирани scanner nodes, след като новите копия са стабилни.
4. n8n error workflow с известие, външен uptime check.
5. PostgreSQL 18, partitioning или автоматично изтриване на стари снимки.
6. Фиксиране на Traefik версията и промени по общата защита на сървъра.
7. Различни символи, стратегия или повече от един едновременен период.

## 13. Непроверени точки

| ID | Точка | Задача | Влияние |
|---|---|---|---|
| U1 | Execution retention в n8n | M4-01 | Пътят и SSRF са проверени в M1-02 |
| U4 | Отчетите зад login в живия Dashboard | M0-05 | Кодът е потвърден: build от `3d7df01` дава същия JS bundle |
| U5 | Supabase план, настройки и начин за `pg_dump` | M0-03 | Архив и финален export |
| U6 | TAAPI план, квота и цена | M4-07 | Само за жив smoke test |
| U8 | Baseline и тестове върху PostgreSQL 17 x86 | M2-02 | Локалната проверка беше с версия 16 |
| U9 | Прогноза за RAM и компресия на backup | M6-08 | Потвърждава бюджета |

## 14. POST-01: Candle Finality Impact Audit

Бъдеща самостоятелна задача **след** края на TECH3 и преди решение за стратегията на следващ период. Не е условие за миграцията и не се изпълнява сега.

- Сравняват се оригиналните и финализираните trade и mark свещи за еднакви символи и минути.
- В изолирано повторение се сменят единствено засегнатите свещи.
- Отчитат се покритие, брой засегнати позиции, промени в Entry, TP/SL, ред и време на събитията, абсолютна и относителна разлика в P&L, win rate, expectancy и drawdown. При нулева база относителната промяна е „неприложима“.
- Основният портфейл и SKIPPED са в отделни резултати.
- Разлика в цената сама по себе си не доказва финансов ефект. Историята, engine и времето на изтегляне не се променят.
