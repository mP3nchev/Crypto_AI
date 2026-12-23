# Crypto AI: техническа спецификация за миграция към собствен VPS

| Поле | Стойност |
|---|---|
| Статус | **Чернова за независим одит. Не е одобрена за изпълнение.** |
| Базова ревизия | `3d7df01b8fb1102edae4ba3df6f6f5fa0e23fb48` (`codex/b10-skipped`) |
| Дата на проверките | 23.12.2026 г., UTC |
| Свързани файлове | [EXECUTION_PLAN.md](EXECUTION_PLAN.md), [PROGRESS.md](../../PROGRESS.md) |

Репозиторито е публично. Затова тук няма IP адреси, домейни, project refs, идентификатори на credentials, имена на други проекти на сървъра и стойности на secrets. Използват се означения като `<DASHBOARD_HOST>` и `<N8N_NETWORK>`.

Маркировка на твърденията: **[П]** означава проверено в тази сесия, **[И]** означава извод от проверени данни, **[Н]** означава непроверено, което трябва да се установи от посочената задача в плана.

## 1. Резюме и решения

Системата прави paper trading върху три символа (BTC, ETH, SOL). n8n събира данни от TAAPI и Binance и изчислява сигналите, PostgreSQL в Supabase изчислява портфейла, а React Dashboard показва отчетите. Почти цялата финансова логика е чист PL/pgSQL и не зависи от Supabase. Зависимостта е в тънък слой: шест функции, 10 n8n nodes и няколко Dashboard файла.

| # | Решение | Причина |
|---|---|---|
| D1 | Собствен контейнер PostgreSQL 17 | Същата major версия като източника. Upgrade и миграция не се смесват. |
| D2 | SQL engine се пренася без промяна в телата на функциите | 39 от 41 функции в `crypto_*` нямат външна зависимост [П] |
| D3 | Малък Node.js API (Fastify + `pg`), 13 endpoints | Замества PostgREST и Supabase Auth за един потребител |
| D4 | Съществуващият n8n остава, с **нови копия** на workflow-ите | Работещите workflow-и не се пипат по време на TECH3 |
| D5 | SKIPPED автоматизацията минава от `pg_cron`/`pg_net` към n8n | Двете extensions отпадат, а моделът вече съществува в Paper Monitor |
| D6 | Отделна база данни за всеки тестов период | Позволява нови периоди без пренаписване на SQL, който е фиксиран към run `b4` |
| D7 | Cutover след края на drain, 21–22.01.2027 | Текущият TECH3 тест приключва изцяло на старата система |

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
| Paper Monitor workflow | 16 nodes | Прочетен, но **не е сравнен програмно** с `batch8/monitor.json` + patch [Н → M0-04] |
| Dashboard | Контейнер на VPS | [П] Compose сваля tarball на точно `3d7df01` и го компилира при старт. Живият HTTP отговор не е проверен [Н → M0-05]. |
| `main` | Не работи никъде | [П] Изостава с 42 commits от базовата ревизия и няма собствени |

Открити несъответствия:

| Проблем | Значение | Действие |
|---|---|---|
| Схемата се получава от последователни patches `batch2` … `batch10`, а не от един източник | Clean install е възможен, но крехък: иска ръчен ред и dummy запис в `access_guard` | Един baseline (раздел 5.1) |
| Текстът на миграциите в Supabase за batch 2, 4, 5, 6 и 7 не съвпада байт по байт с Git | Крайната структура съвпада, историята не | Приема се крайният fingerprint, не историята |
| `EXECUTE` за `anon` върху `crypto_b2_control` е даден извън Git | Недокументирана зависимост | Отпада с новия API |
| `batch9/check.sh` и `batch10/test.sql` не се изпълняват в CI | Най-новата логика няма автоматична защита | M0-07 |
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
   мрежа: db │          │ мрежа: <N8N_NETWORK> (external)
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
- Бази: `crypto_app` за сесии и статус на backup, `crypto_<period>` за всеки период и `crypto_tech3_2026_12` като архив с `default_transaction_read_only=on`.
- `crypto_owner` притежава обектите и се използва само за миграции и backup. `crypto_api` има само `CONNECT`, `USAGE` върху `api` и `EXECUTE` върху конкретните wrappers, както и достъп до сесиите. `statement_timeout` е 55 s, под 60 s timeout на n8n.
- Baseline: `db/baseline/001_crypto.sql`, генериран от Git сборката, не от ръчно преписване. `002_ops.sql` добавя `ops.period` и `ops.migrations`. `003_api.sql` добавя wrappers и права. Промените след това са номерирани файлове, записани в `ops.migrations`.
- `db/period.sql` приема начало, край на scans и край на drain, създава `schedule_origin` и slot view и проверява броя slots според датите.

Wrappers в schema `api` (`SECURITY DEFINER`, фиксиран `search_path`):

| Wrapper | Извиква | Бележка |
|---|---|---|
| `api.control(body jsonb)` | `crypto_b2.dispatch(body->'p')` | Без проверка на header |
| `api.receipts(cycle_key text)` | Логиката на `crypto_b4_receipts` | Само четене |
| `api.skip_begin(slot timestamptz)` | `crypto_skip.plan()` | Пренася от `start_hour` 5-минутната защита от застъпване, `FAILED` за изоставен run и проверката на символите. Добавя уникален slot. |
| `api.skip_ingest(body jsonb)` | `crypto_skip.paper_ingest_candles` | Пренася от `finish_hour` проверките на HTTP статус, `closeTime`, OHLC, funding символ и `INVALID_RESPONSE` |
| `api.skip_evaluate(job uuid)` | `crypto_skip.evaluate` | Без промяна |
| `api.report(…)` | `crypto_b7.report` | Същите параметри като `crypto_b7_report` |
| `api.skip_report()` | Тялото на `crypto_skip_report` без Auth проверката | Същият JSON |
| `api.period()` | `ops.period` | Връща дати и `scan_allowed` / `monitor_allowed` по часовника на базата |

### 5.2 Разгледани алтернативи

| Вариант | Оценка |
|---|---|
| Пълен self-hosted Supabase | Отхвърлен. Над 10 контейнера за 6 заменяеми функции и един потребител. |
| PostgREST + отделен auth service | Отхвърлен. Запазва RPC, но login, cookies и rate limit пак изискват собствен код. |
| Използване на PostgreSQL на n8n | Отхвърлен по изискване и заради смесения жизнен цикъл |
| PostgreSQL 18 | Отложен. Няма нужда за миграцията и добавя променлива в сравненията. |
| Директна връзка n8n → PostgreSQL | Отхвърлен. Дава DB credentials на n8n и променя обработката на грешки в 10 nodes. |
| Собствен Node API | **Избран.** Един процес, 13 малки routes, познат език и малка повърхност. |

## 6. API и автентикация

### 6.1 Endpoints

| Endpoint | Порт | Auth | Вход | Изход / SQL |
|---|---|---|---|---|
| `POST /internal/v1/control` | 8081 | Bearer | `{ "p": … }`, както сега | `api.control` |
| `GET /internal/v1/receipts` | 8081 | Bearer | `cycle_key` | `api.receipts` |
| `GET /internal/v1/period` | 8081 | Bearer | няма | `api.period` |
| `POST /internal/v1/skip/begin` | 8081 | Bearer | `scheduled_for` | Job и targets, или статус |
| `POST /internal/v1/skip/ingest` | 8081 | Bearer | job, seq, статус, rows | `api.skip_ingest` |
| `POST /internal/v1/skip/evaluate` | 8081 | Bearer | job | `api.skip_evaluate` |
| `POST /api/login` | 8080 | Rate limit | username, password | `204` + cookie |
| `POST /api/logout` | 8080 | Сесия | няма | `204` |
| `GET /api/session` | 8080 | Сесия | няма | username, expiry; `401` без сесия |
| `GET /api/periods` | 8080 | Сесия | няма | Активен и архивни периоди |
| `GET /api/report` | 8080 | Сесия | `period` и филтрите `p_*` от сегашния RPC | `api.report` |
| `GET /api/skipped` | 8080 | Сесия | `period` | `api.skip_report` |
| `GET /healthz` | 8081 | Само вътрешна мрежа | няма | API, DB, възраст на последния backup |

Traefik насочва единствено порт 8080. Така вътрешните routes не са достъпни отвън дори при грешно path правило.

**Грешки.** n8n очаква `statusCode === 200` и чете `body.message`. API запазва този договор: SQL грешка връща не-200 с `{code, message}`. `42501` → 403, `P0001` и невалиден вход → 400, прекъсната база → 503, останалите → 500. Бизнес статуси като `SKIPPED_LOCKED` остават 200, както досега. Прокси грешките не изтичат към Dashboard с SQL детайли.

**Retry.** API сам не повтаря записи. Повторението остава в n8n и в идемпотентността на SQL.

### 6.2 Login

- Един потребител. Username и `scrypt` hash са в secret файл. Скрипт за hash се изпълнява локално от собственика. Няма регистрация, роли, 2FA и forgot password.
- Случаен 256-битов session token. В `crypto_app.sessions` се пази само SHA-256 на token-а.
- Cookie `__Host-crypto_session`: `HttpOnly`, `Secure`, `SameSite=Strict`, `Path=/`. Изтичане след 12 часа неактивност и най-много 7 дни.
- `Origin` проверка за `POST`. До 5 неуспешни опита за 15 минути за IP и общ лимит. Еднакъв отговор и време при грешно име и грешна парола.
- Реалният IP се приема от `X-Forwarded-For` само когато заявката идва от Traefik.

## 7. n8n

### 7.1 Scanner и Paper Monitor

Създават се нови копия от live версиите, не от непълния export. Промените са ограничени до:

| Workflow | Nodes за промяна |
|---|---|
| Scanner, URL и credential | `B2 Register`, `B2 Store selection`, `B2 Store batch`, `B2 Fetch cycle`, `B2 Finish`, `B4 Store signals`, `B4 Verify GET` |
| Monitor, URL и credential | `B5 Targets`, `B5 Ingest`, `B5 Evaluate` |
| Крайни дати | `B2 Mode`, `B5 Mode` четат отговора на нов node `Period` вместо фиксирани дати |

Стойностите в TECH3 selection и evidence етикетите остават, докато собственикът не утвърди нов период. Credential `TAAPI v2` се използва повторно. Създава се един нов `Crypto API internal` (Header Auth). Старият Supabase credential остава до фаза 8.

Запазват се: scan `2 8-22/2 * * *`, monitor `5 * * * *`, UTC, ограничението за един TAAPI retry при 429, 0 или 5xx с пауза до 60 s и `Retry-After`, страници от 1 000 минути, `$execution.id` като owner и timeout 60 s. Ако `Period` или `Register` не отговори, workflow-ът спира **преди** TAAPI заявка.

### 7.2 SKIPPED

```text
Schedule 10 * * * * → Period → skip/begin (slot HH:10)
   ├─ LOCKED / OVERLAP / DONE → край
   ├─ няма targets → skip/evaluate
   └─ targets по ред: trade → mark → funding → agg
        → Binance GET (до 1 retry) → skip/ingest → … → skip/evaluate
```

`seq` и редът на страниците се запазват. Неуспешна заявка също се подава към `skip/ingest` като problem, за да стане run-ът `PARTIAL`, както сега. Повторен старт за същия slot връща съществуващия резултат. Стартът в HH:10 запазва времето спрямо monitor. Единствената функционална разлика е един HTTP retry; при успех входът е същият. Двата стари cron jobs остават в Supabase и спират сами на 20.01.2027.

### 7.3 Нерешена проверка

Името на Docker мрежата на n8n и дали n8n позволява HTTP заявки към частни адреси не са проверени [Н → M1-02]. Compose файлът на n8n не беше отворен, за да не се прочетат secrets. Ако частните адреси са блокирани, резервният вариант е отделен Traefik route към 8081 с bearer token и IP ограничение. Това изисква кратка промяна на спецификацията и нов преглед, а не промяна на n8n по време на TECH3.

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
  compose.func.yaml      отделен проект crypto-ai-func, volume и alias
  env.example            само имена на променливи
  RUNBOOK.md
/opt/crypto-ai/secrets/  създава се ръчно, mode 0600, извън Git
```

| Service | Мрежи | Volume | Memory limit | CPU limit | Health check |
|---|---|---|---:|---:|---|
| `postgres` | `db` | `crypto_pg17` | 512 MB | 1.0 | `pg_isready` |
| `api` | `db`, `edge`, `<N8N_NETWORK>` | няма | 192 MB | 0.5 | `/healthz` |
| `dashboard` | `edge` | няма | 128 MB | 0.25 | HTTP `/` |
| `backup` | `db`, `edge` | малък spool | 256 MB | 0.5 | Възраст на последния успех |

- `db` е `internal: true`. API има уникален alias `crypto-api` в мрежата на n8n, а функционалната среда има `crypto-api-func`.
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

### 9.2 Backup, restore и rollback

- `pg_dump -Fc` за активната база и `crypto_app` на всеки 6 часа. Архивната база се копира веднъж и след промяна.
- Криптиране с `age` преди качване. Частният ключ се пази от собственика извън VPS.
- Retention: 7 дни на 6 часа, 30 дневни и 12 месечни копия в off-site storage. Целта е избор на собственика (Q1). Седмичният backup на доставчика е допълнение, не основна защита.
- RPO до 6 часа, RTO до 2 часа. За един потребител не е нужна replication или PITR.
- Restore е успешен само след изчистен контейнер, пълен restore, съвпадащ schema fingerprint, еднакъв брой редове и hash на отчетите. Проверява се преди cutover и след това на всеки 3 месеца.
- Преди SQL миграция се прави допълнителен dump. Rollback на код е връщане на предишния image digest. Rollback на схема е restore, без down migrations.

Clean install изисква Git ревизията, трите images, secrets, частния backup ключ и последния dump. Стъпките са в `deploy/RUNBOOK.md` и се проверяват без достъп до старата система.

## 10. Сигурност

| Заплаха | Контрол |
|---|---|
| Достъп до базата | Без публичен порт, `internal` мрежа, минимални права |
| Външно извикване на записи | Отделен порт без Traefik route, bearer token с константно време за сравнение |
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

### 11.2 Сравнителни тестове

| Тест | Вход | Критерий за успех |
|---|---|---|
| T1 Schema | Baseline спрямо live fingerprint | Телата на 39 запазени функции, колоните, constraints, индексите и triggers са еднакви. Разрешени са само `reader`, `start_hour`, `finish_hour` и изброените нови обекти. |
| T2 Scoring и сигнали | Всички `input_snapshot`, през кода на nodes от новото scanner копие | 0 разлики в score, посока, regime, Entry, TP1–TP3, SL, RR, причина за отказ и избор на символ |
| T3 Портфейл | Записани сигнали, свещи, funding и trade proof в празна база | 0 разлики в брой, `BUSY_SYMBOL` SKIPPED, статус, време, цена и причина за всяко събитие |
| T4 Пари | Същият replay | Точно равенство на `numeric` за количество, fees, slippage, funding, P&L, balance, equity и drawdown |
| T5 SKIPPED | Същите сигнали и recorded pages | 0 разлики за всеки независим run и общ резултат |
| T6 Отчети | Restore на един snapshot | Еднакъв canonical JSON за основни филтри, страници, периоди и часови зони, без `now()`, credential expiry и jobs полета. Percentile полета (`float8`): относителна разлика до 1e-9. |
| T7 Идемпотентност | Повторение на всяка заявка | Втори отговор без нови редове; променено съдържание дава `DIFFERENT_RETRY`/`CONFLICT` |
| T8 Прекъсване | Спиране на API, DB или n8n след всяка стъпка | След повторение крайното състояние е като непрекъснат run, или е явен `PARTIAL`/`DATA_GAP` |
| T9 Липсващи данни | Празна страница, липсваща минута, 429, 5xx, невалиден JSON | Същият статус и пауза като в старата логика; няма измислена цена |
| T10 Живо продължение | Snapshot след scan в 22:02, работа до преди 08:02 UTC | Еднакви позиции до общ cursor. Разлики се допускат само в последната минута на изтегляне и всяка се проверява спрямо финализираната Binance свещ. |

T10 е без scans и без TAAPI разход. Ако гранична минута промени TP/SL резултат, случаят се описва и се повтаря с един и същ записан вход. При еднакъв вход разлика не се приема. Изпълняват се най-малко 3 нощи, поне една с активна позиция.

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

Разрешение за cutover има само когато: T1–T10 са успешни; финалният dump е възстановен и отчетите му съвпадат със старата система; няма `QUEUED`, `PENDING` или `OPEN` позиции в основния портфейл и SKIPPED; restore от off-site копие е успешен; одит A3 е приет; собственикът е утвърдил датите на новия период писмено.

Условието е завършено състояние, а не печеливш или безупречен тест. Останала незатворена или блокирана позиция се архивира с нейния статус и се решава от собственика, без ръчна корекция на числа.

**Връщане.** Преди публикуване на новите workflow-и няма какво да се връща. След това: unpublish на новите workflow-и, насочване на hostname към стария Dashboard, запазване на новата база за анализ. Supabase остава за четене най-малко 30 дни, а контейнерът на стария Dashboard е спрян, но готов за стартиране. Пълно връщане на **нов** тест върху старата система не е автоматично, защото нейният период е фиксиран и достъпът изтича. Затова предпочитаният път след cutover е спиране, корекция и нов старт на период, а не паралелен запис в две системи. Понеже данните са тестови, престоят е приемлив.

## 12. Извън миграцията

Следните подобрения не са условие за завършване и изискват отделно решение:

1. Изчакване преди изтегляне на последната затворена минута (променя финансови резултати).
2. Корекция на `crypto_b7.schedule_log`.
3. Премахване на 48-те изолирани scanner nodes, след като новите копия са стабилни.
4. n8n error workflow с известие, външен uptime check.
5. PostgreSQL 18, partitioning или автоматично изтриване на стари снимки.
6. Фиксиране на Traefik версията и промени по общата защита на сървъра.
7. Различни символи, стратегия или повече от един едновременен период.

## 13. Непроверени точки

| ID | Точка | Задача | Влияние |
|---|---|---|---|
| U1 | n8n мрежа, SSRF ограничения, execution retention | M1-02 | Избор на вътрешен път |
| U2 | Firewall, SSH и filesystem на VPS | M1-01 | Условие за deployment |
| U3 | Paper Monitor спрямо Git | M0-04 | Източник за новото копие |
| U4 | Живият Dashboard през HTTPS | M0-05 | Сравнение на UI |
| U5 | Supabase план, настройки и начин за `pg_dump` | M0-03 | Архив и финален export |
| U6 | TAAPI план, квота и цена | M4-07 | Само за жив smoke test |
| U7 | DNS контрол и hostname за func среда | M1-04 | Външен достъп до тестовата среда |
| U8 | Baseline и тестове върху PostgreSQL 17 x86 | M2-02 | Локалната проверка беше с версия 16 |
| U9 | Прогноза за RAM и компресия на backup | M6-08 | Потвърждава бюджета |
