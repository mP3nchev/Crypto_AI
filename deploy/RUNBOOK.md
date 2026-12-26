# RUNBOOK

Отнася се за функционалната среда `crypto-ai-func`. Production проектът ще ползва същия `compose.yaml` с други променливи (фаза 8). Тук няма адреси, пароли и ключове.

## Какво има

| Service | Роля | Достъп |
|---|---|---|
| `secrets` | Еднократен: създава липсващите secret файлове | Без мрежа |
| `postgres` | PostgreSQL 17, volume `crypto_pg17_<INSTANCE>` | Само мрежа `db`, без порт |
| `roles` | Еднократен: база и роля за backup | Само `db` |
| `api` | Кодът е в `api/`, версия `1108b66` от 25.12.2026 | 8080 само за Traefik; 8081 само на Docker bridge адреса |
| `dashboard` | Кодът е в `dashboard/`, версия `1108b66` от 25.12.2026 | 8080 само за Traefik |
| `backup` | Копие на всеки 3 часа, 20 минути след кръглия час | Без порт |

n8n вика API на `http://<INTERNAL_BIND>/internal/v1/...` с bearer token. Не е нужна промяна в n8n или негова мрежа.

`INTERNAL_BIND` трябва да е адресът на `docker0`, **никога** `0.0.0.0` или публичният адрес.

## Стартиране и обновяване

1. Вземи digests от summary на workflow `images` за избрания commit.
2. Попълни променливите от `env.example`.
3. През Hostinger Docker Manager: проект `crypto-ai-func`, съдържание `https://raw.githubusercontent.com/mP3nchev/Crypto_AI/<SHA>/deploy/compose.yaml` и променливите. Или на сървъра:

```bash
docker compose -p crypto-ai-func --env-file .env -f compose.yaml up -d --wait
```

4. `postgres`, `api`, `dashboard` и `backup` трябва да са `healthy`, а `secrets` и `roles` да са приключили с код 0.

Не стартирай промени между минути 00 и 15 на часа: тогава работят Scanner, Paper Monitor и SKIPPED.

Предишна версия на кода: същата команда с предишните digests. Схемата на базата се връща само чрез restore.

## Спиране

```bash
docker compose -p crypto-ai-func stop
```

`down` пази volumes. **Не** използвай `down -v`, `docker volume rm` или `docker system prune`. Не изтривай проекта през Docker Manager: не е проверено дали операцията пази volumes, следователно и базата.

## Secrets

Файловете са в `SECRETS_DIR`, mode 0400, по една папка на service. Създават се автоматично и не се презаписват.

| Файл | Съдържание | При загуба |
|---|---|---|
| `postgres/superuser` | Парола на `postgres` | Нов файл и `alter role` през локалния socket |
| `backup/pgpass` | Парола на `crypto_backup` | Изтрий го и пусни отново `secrets` и `roles` |
| `backup/recipients` | Публичен `age` ключ | Не е secret |
| `backup/rclone.conf` | Достъп само до папката на Crypto AI; owner 999, mode 0400 | Нов credential |
| `api/internal_token` | Bearer token за n8n | Нов файл, рестарт на `api`, нов token в n8n |
| `backup/restore_proof` | Редът `PROOF …` от проверката на собственика | Нова проверка на изтеглено копие |

`TEST_KEY=yes` създава временен частен ключ **на същия сървър**. Допустимо е само без реални данни.

## Клас на данните

`DATA_CLASS` е задължителна променлива. `test` е само за празни или синтетични данни и се отказва за production имена. При `real` `guard.sh` спира първия старт и всяко копие при: `TEST_KEY=yes`, останал `test.key`, `REQUIRE_OFFSITE=false`, липсващ или невалиден ключ на собственика, липсваща off-site цел или конфигурация.

Валидният ключ не доказва, че собственикът може да го използва. Затова всеки off-site набор съдържа криптирано случайно число, а сървърът пази само неговия hash. Преди реални данни е нужно и:

```bash
docker exec <project>-backup-1 /opt/backup/guard.sh ready
```

Дотогава `health.sh` показва `UNPROVEN`.

Преминаване на съществуваща тестова среда към новите images: добави `DATA_CLASS=test`. Работещата среда не е променяна.

## Включване на off-site backup

1. Собственикът създава ключ на свое устройство с `age-keygen` и пази частния ключ на две места извън VPS.
2. Отделен Google Drive достъп за Crypto AI с обхват само до собствените му файлове (`drive.file`). Не се ползват credentials на други проекти. OAuth приложението трябва да е в състояние „In production“: в „Testing“ Google прекратява refresh token след 7 дни.
3. `rclone.conf` се поставя в `SECRETS_DIR/backup/`.
4. Променливи: `AGE_RECIPIENT=age1...`, `TEST_KEY=no`, `DATA_CLASS=real`, `BACKUP_REMOTE=<remote>:crypto-ai/func`, `REQUIRE_OFFSITE=true`.
5. Собственикът премахва `backup/test.key` и старите локални копия, криптирани с тестовия ключ.
6. Провери възстановяване от изтегленото копие на устройството с частния ключ: `ops/owner_backup_check.sh` възстановява всички бази от последното автоматично копие и записва `restore_proof`. Ръчно (виж „Възстановяване“): Запиши отпечатания ред `PROOF …` в `backup/restore_proof` (owner 999, mode 0400) и пусни `guard.sh ready`.

```bash
docker exec crypto-ai-func-backup-1 /opt/backup/backup.sh
```

Резултатът трябва да съдържа `offsite=yes`.

`rclone.conf` остава mount-нат само за четене. Access token изтича след около час и `rclone` иска да запише новия. Затова всяко копие работи с частно копие на конфигурацията в `/tmp` (tmpfs, 0600), което се изтрива накрая. Refresh token на Google не се сменя при обновяване, така че secret файлът остава валиден. При отнет достъп резултатът е `UPLOAD`, после `LATE` и `FAILED`.

M1-07 е завършена едва след два различни **автоматични** прозореца с `offsite=yes`, вторият след изтичане на първия access token, и restore от изтегленото копие. Ръчен старт и ускореният CI тест не ги заменят.

## Състояние на backup

```bash
docker exec crypto-ai-func-backup-1 /opt/backup/health.sh
```

| Отговор | Значение |
|---|---|
| `OK` | Реални данни, потвърдено off-site копие до 4 часа и валидно доказателство на собственика |
| `UNPROVEN` | Копието е навреме, но `guard.sh ready` не минава |
| `TEST_ONLY` | Off-site копие в тестова среда |
| `LATE` | Над 4 часа |
| `FAILED` | Над 6 часа или никога; контейнерът става `unhealthy` |
| `LOCAL_ONLY` | Само локално копие. Допустимо само за тест. |

Кодът на последната грешка е в `/state/status.json`: `DUMP_<база>`, `UPLOAD`, `RETENTION`, `RECIPIENT_MISSING`, `REMOTE_NOT_A_PROJECT_DIRECTORY`, `GUARD` (причините са в изхода на `guard.sh config`).

## Възстановяване

Винаги в **нова празна** база. Работещата база не се презаписва.

```bash
docker exec crypto-ai-func-postgres-1 createdb -h 127.0.0.1 -U postgres crypto_restore
```

Не възстановявай в самия `backup` контейнер: `/tmp` там е 64 MB, а частният ключ не бива да е на сървъра. На машина с частния ключ, мрежа до целевата база и `REMOTE`/`RCLONE_CONFIG` за off-site копието:

```bash
PGDATABASE=crypto_restore /opt/backup/restore.sh latest /path/to/key crypto_func
```

Успех е само `match=yes from=offsite`. При `CHECKSUM` или `DECRYPT` опитай предишния набор по име. При `MANIFEST_DIFFERS` не използвай базата.

## DNS и TLS

Първо A запис за hostname към сървъра. Когато той се вижда публично, задай `PUBLIC=true` и `PUBLIC_HOST=<hostname>` и пусни отново същия `compose.yaml`. По-рано Traefik би искал невъзможен сертификат. Връщане: `PUBLIC=false` и нов старт.

Проверка отвън след това: `/` и `/api/v1/health` отговарят, `/internal/v1/ping` връща страницата или 404 от Dashboard, но не и API, а портовете 5432, 8081 и 18081 са затворени.

## Периоди (подготвено във фаза 2, още не е внедрено)

Командите се пускат от корена на репото с PostgreSQL 17 client и връзка на superuser. Всяка може да се повтори след прекъсване.

| Стъпка | Команда |
|---|---|
| Роли и регистър, само първия път с вида на сървъра | `db/period.sh init <isolated\|operational>` |
| Списък | `db/period.sh list` |
| Нова база за период | `GATE=<gate-prepare.json> APPROVAL=<approvals.txt> GIT_SHA=<commit> db/period.sh create <име> <начало> <край на scans> <край на drain> [warmup]` |
| Проверка без запис | `db/period.sh check <име>` |
| Подготвителен Monitor | `GATE=<gate-start.json> APPROVAL=<approvals.txt> db/period.sh warmup <име>`; при реални данни изисква `backup/guard.sh ready` за всяка база от регистъра |
| Разрешаване на Scanner | `GATE=… APPROVAL=… db/period.sh activate <име>`; само след Monitor с `OK` или `EMPTY`, най-късно 2 минути след началото |
| Отказ преди първия scan | `db/period.sh cancel <име>` |
| Връщане след старт | `db/period.sh abort <име> --decision "причина"`; спира записа, базата остава, датите се освобождават |
| Освобождаване на датите на неизползван период | `db/period.sh discard <име>`; базата остава |
| След последния scan | `db/period.sh drain <име>` |
| Приключване | `db/period.sh close <име>`; при отворени позиции само с `--decision "причина"` |
| Архив само за четене | `db/period.sh archive <име>` |
| Продължаване след `ops/recover.sh` | `db/period.sh resume <име> --decision "причина"`; изисква доказан backup на новия сървър с всички периоди |

На оперативния сървър `DATA_CLASS` е `real`, а `guard.sh` чете настройките на backup услугата. Нужни са `BACKUP_SECRETS`, `RCLONE_CONFIG`, `REMOTE` и `STATE_DIR` на backup контейнера.

Код 5 означава, че периодът може да е сменил статуса си, но правата на API не са потвърдени (`RIGHTS_NOT_SET`, `REGISTER_NOT_READ` или `LOCK_LOST`). Повторете същата команда. Ако команда бъде прекъсната принудително, повторете я. Дотогава API може да няма право на запис. При прекъснат `close` периодът остава `DRAINING`: `close` продължава, а `drain` връща правата, ако още трябва да се пише.

| Отказ | Значение и действие |
|---|---|
| `TARGET_UNKNOWN` | Регистърът липсва или не отговаря. Проверете връзката; при нов сървър `init` |
| `TARGET_NOT_ISOLATED` | Сървърът е обявен за изолиран, но има backup роля или връзката е през мрежа |
| `MODE_CONFLICT` | `DATA_CLASS` не съответства на вида на сървъра или името е production |
| `BACKUP_NOT_READY` | Редовете `REFUSED …` преди него казват какво липсва |
| `ANOTHER_OPERATION_IS_RUNNING` | Друга команда за същия период работи повече от 120 секунди |
| `DATES_DIFFER_FROM_ARCHIVED_PERIODS`, `DATES_DIFFER_FROM_ARCHIVE` | Датите не са на този архив. Не сменяйте `db/archived_periods.txt`, без да проверите източника |
| `NOT_ALLOWED …` | Липсва валидно решение за този етап или писменият ред на собственика. Нищо не е променено. Текстът казва какво се различава; направете ново решение, не поправяйте файла |
| `PROVEN_SET_WITHOUT <база>` | Провереното off-site копие не съдържа този период. Добавете базата в `BACKUP_DATABASES`, нов backup, restore и `restore_proof` |
| `WRITE_HOLD_USE_RESUME` | Сървърът е възстановен. Записът е забранен до `resume` |
| `RECOVERY_NOT_FINISHED` | Повторете същата команда `ops/recover.sh` |
| `CONFIG_DIFFERS` | Настройките, които са в базата сега, не са одобрените. Статусът не е сменен. Нужен е преглед; не променяйте регистъра |
| `REGISTER_NOT_READ` | Списъкът на периодите не е прочетен докрай. Нищо не е променено. Проверете базата и повторете |
| `PERIOD_NOT_PREPARED` | Периодът липсва в регистъра или `create` не е завършил |
| `UNFINISHED_COPY_OF_ANOTHER_ARCHIVE`, `DATABASE_EXISTS` | Базата с това име не е недовършено копие на същия архив. Скриптът няма да я изтрие |
| `REGISTERED_…_DIFFERS` | Периодът вече е записан и не съвпада с архива. Нищо не е променено; нужен е преглед |

**Restore на TECH3.** Използва се изтегленото off-site копие, на изолиран сървър с `init isolated`:

```bash
db/restore_period.sh <комплект> <identity файл> tech3_2026_12 2026-12-17T16:00Z 2027-01-16T16:00Z 2027-01-20T16:00Z 2026-12-17T14:00Z
```

При отворени позиции или пауза се добавя `--decision "причина"`. Успех е ред `OK restored` или, при повторение, `OK already restored`. След авария на оперативния сървър командата започва с `RESTORE_MODE=recovery`. Досега този скрипт е изпълняван само със синтетични данни.

**Вход и история на TECH3 в `crypto-ai-func`.** Пуска се от собственика на компютъра с частния ключ; ключът не отива на сървъра. Може да се повтори: готов вход и готова база не се сменят.

```bash
bash ops/owner_history.sh <частна папка> <комплект crypto_ai-…> <файл с частния ключ> <rclone.conf>
```

След `ГОТОВО`: новият `IMAGE_API` и `BACKUP_DATABASES=crypto_func crypto_app crypto_tech3_2026_12`. Преди това новият API не може да стартира, защото входът липсва.

## API

**Преди първия старт на истинския API** (фаза 7, след отделно одобрение):

1. Собственикът създава login файла на своя компютър. Програмата пита за име и парола от поне 14 знака и не ги показва:

```bash
node api/tools/hash-password.mjs login
```

2. Файлът се качва като `SECRETS_DIR/api/login`. Услугата `secrets` поставя правилния собственик и mode 0400.
3. В настройките на проекта `PUBLIC_HOST` е задължителен.
4. `db/period.sh init operational` създава `crypto_app`. Без нея `/healthz` връща 503.

Паролите на `crypto_api` и `crypto_report` се създават автоматично от услугата `secrets` и се задават от `roles`.

| Съобщение или отговор | Значение |
|---|---|
| `ERROR CONFIG_MISSING …`, `ERROR SECRET_MISSING …` при старт | Липсва посочената настройка или файл |
| 401 на 8081 | Грешен `internal_token` в n8n credential |
| 409 `NO_LIVE_PERIOD` | Няма период във `WARMUP`, `ACTIVE` или `DRAINING` |
| 403 `42501` | Правата на периода са затворени: повторете последната команда на `db/period.sh` |
| 503 | Базата е недостъпна. API се възстановява сам |
| 429 при вход | Изчакайте секундите в `Retry-After` |

**Смяна на паролата за вход:** нов login файл и рестарт на `api`. Всички стари сесии спират.

**Смяна на парола за базата:** изтрийте двете копия в `SECRETS_DIR/postgres` и `SECRETS_DIR/api`, после стартирайте `secrets`, `roles` и `api`.

## Край на TECH3 и нов период (инструменти за Етапи 6 и 7)

**Нищо от този раздел още не е изпълнявано на сървъра.** Командите се пускат ръчно, от корена на репото. Без `--execute` променящите само описват какво биха направили. Резултатите се пазят в частна директория `$OPS` (0700) на машината на оператора, никога в Git.

Редът е задължителен: export → архивна база → приемане на A3 → решение `prepare` → база и подготовка → решение `switch` → Dashboard → решение `start` → старт → 24 часа → 14 дни → решение `finish`.

**Решения.** Всяко действие се пуска само с решение за своя етап, направено до 24 часа преди него:

```bash
node ops/gate.mjs prepare $OPS --json > $OPS/gate-prepare.json
```

По същия начин се правят `gate-switch.json`, `gate-start.json` и `gate-finish.json`. Файловете се пазят до края: `finish` ги проверява. При `GO` собственикът добавя своя ред в `$OPS/approvals.txt`:

```text
APPROVED <PREPARE|SWITCH|START> <период> <release_sha от решението>
```

Същата команда без `--json` изписва готовия ред. `release_sha` обхваща средата, проекта, адреса, датите, Git ревизията, конфигурацията, четирите images и версиите на трите workflows. Ако едно от тях се смени, трябват ново одобрение и нови решения. Ревизията в `release.json`, ревизията от A3 и файловете, от които се пускат командите, трябва да са една и съща. Решение с `--now` е само за тестове и не разрешава нищо.

| Стъпка | Команда | Резултат в `$OPS` |
|---|---|---|
| Момент за T10, **преди първата нощ** | `ops/night.sh choose <име> <директория>` върху наличен исторически архив с активна позиция | `moment.json` |
| T10, три нощи | `MOMENT=<moment.json> ops/night.sh start`, `stop`, `morning`; после `node ops/night.mjs compare <нощ>` | |
| T10, общо | `ops/night.sh replay`, `node ops/night.mjs replay <директория>`, после `node ops/night.mjs verdict <1> <2> <3> <директория>` | |
| Готов ли е краят, след 20.01.2027 16:15 UTC | `ops/export.sh check tech3_2026_12` | |
| Export | `ops/export.sh run tech3_2026_12 $OPS [--decision <файл>]` | |
| Две изтеглени копия | `ops/export.sh confirm <резултат> <ключ> <копие 1> <копие 2>` | `export.json` |
| Архивна база | `db/restore_period.sh …`, `db/period.sh archive tech3_2026_12`, `ops/archive_check.sh tech3_2026_12 <комплект> <ключ>` | `archive.json` |
| T1–T6 с истинския архив | `tests/migration/run.sh --archive <комплект> --key <ключ> --out $OPS/replay` | |
| Матрица | `node ops/evidence.mjs --git` трябва да даде код 0 | |
| Одобрение на release | `node ops/release.mjs $OPS/release.json` изписва реда за полето `approval` | |
| Решение `prepare`, после базата | `db/period.sh create …` (таблицата по-горе); новата база влиза в `BACKUP_DATABASES`; нов backup, restore и `restore_proof` | `gate-prepare.json` |
| Нова среда | `node ops/prepare.mjs $OPS/release.json --json` | `prepared.json` |
| Решение `switch`, после адресът | `ops/routing.sh show`; `GATE=$OPS/gate-switch.json APPROVAL=$OPS/approvals.txt JOURNAL=<journal от плана> ops/routing.sh switch --execute`; при проблем `restore --execute`, без решение | `gate-switch.json` |
| Workflows | `node ops/cutover.mjs check plan.json --json` | `workflows.json` |
| Решение `start` | `node ops/gate.mjs start $OPS --json` | `gate-start.json` |
| Старт | `node ops/cutover.mjs start plan.json --execute`; код 4 значи „повтори по-късно“ | |
| Връщане, без решение | `node ops/cutover.mjs rollback plan.json --execute`, после `db/period.sh abort …` | |
| Край на наблюдението | `node ops/cutover.mjs history plan.json --json`; пресни `workflows.json` и `observation.json`; после `node ops/gate.mjs finish $OPS` | `history.json`, `gate-finish.json` |

`release.json` и `plan.json` се попълват от `deploy/release.example.json` и `deploy/cutover.example.json`. Датите пише собственикът. Примерните дати са тестови и не минават през `gate.mjs`. `BACKUP_DATABASES` трябва да съдържа `crypto_app` и всяка база на период, също архивираните и спрените. Backup-ът добавя пропуснатите сам, но `prepare.mjs` отказва разликата. `ISOLATED=yes` пропуска решението на `routing.sh` само при `DATA_CLASS` различен от `real`.

**Файлове, които попълва човек.** Всеки има `kind` (името на файла), `at` (UTC, `2027-01-21T10:00:00Z`) и `"synthetic": false`.

| Файл | Още полета |
|---|---|
| `audit.json` | `audit: "A3"`, `result: "ACCEPTED"`, `archive_sha`, `revision` (същата като `git_sha` в `release.json`), `conditions: []` |
| `backup.json` | `restore`: редът `OK restored set=… from=offsite tables=… match=yes`; `guard`: `OK ready class=real` |
| `release.json` | `environment`, `project`, `host`, `period`, `approval`, `git_sha`, `config_hash`, `images`, `workflows` (одобрените `versionId`) |
| `recovery.json` | `result`, `from: "offsite"`, `application_seconds`, `recovered`: целият последен ред на `ops/recover.sh`, `OK recovered set=… databases=… archive=… required=… restored=… archived=…`. Комплектът трябва да е взет след `archive.json`; `archived` трябва да съдържа TECH3 със същия sha256 като `sums` в `export.json` |
| `visual.json` | `result: "APPROVED"` |

**Връщане.** Спира новите workflows, връща стария Dashboard и прави криптиран dump на новата база. Старите workflows не се пускат сами: решава собственикът. Ако стъпка не успее, повторете същата команда.

## Загубен сървър

Цел: приложението до 2 часа, загуба до 6 часа данни.

1. Нов сървър с Docker и същите images. Файлът `.env` и secrets се създават наново; login файлът се прави с `hash-password.mjs`.
2. `docker compose … up -d --wait` за новия stack.
3. На машината с частния ключ изтеглете последния комплект и пуснете:

```bash
ops/recover.sh <изтеглен комплект> <identity файл> --execute
```

4. Влезте в Dashboard и сравнете отчетите. Периодите `PLANNED`, `WARMUP`, `ACTIVE` и `DRAINING` са затворени за запис.
5. Направете нов backup с всички бази, restore от него и `restore_proof`. После собственикът решава за всеки период: `db/period.sh resume <име> --decision "причина"`. Никоя друга команда не връща записа.
6. Запишете двете времена поотделно: за сървъра и за приложението.

След прекъсване се повтаря същата команда. `SERVER_HAS_A_REGISTER` значи, че сървърът не е празен; друг комплект не го презаписва. `SET_INCOMPLETE <бази>` значи, че в комплекта липсват периоди от регистъра: нищо не е променено, вземете друг комплект.

## Наблюдение

`watch.json` съдържа `project`, `healthz` (`http://<INTERNAL_BIND>/healthz`), `disk`, `n8n` (`url`, `key_file`) и `workflows` (`scan`, `monitor`, `skipped` с техните id).

| Какво | Команда |
|---|---|
| Проба на всеки 5 минути, от cron на сървъра | `node ops/watch.mjs sample watch.json >> samples.jsonl` |
| 72 часа (M6-08) | `node ops/watch.mjs resources samples.jsonl --hours 72 --json > $OPS/resources.json` |
| Един ден | `psql … -v synthetic=false -v from=… -v to=… -f ops/day.sql > day-<дата>.json` |
| Изпълненията в n8n за същия ден | `node ops/watch.mjs executions watch.json <от> <до> > executions-<дата>.json` |
| Първите 24 часа (M7-06) | `node ops/watch.mjs day day-<дата>.json --executions executions-<дата>.json --json > $OPS/day.json` |
| 14 дни (M7-07) | `node ops/watch.mjs period <директория> --days 14 --json > $OPS/observation.json` |

14-те дни започват от `starts_at` или точно 24 часа след него, веднага след отчета за първите 24 часа. По-късно начало е `NO-GO`, защото оставя дни без наблюдение.

`from` и `to` са на кръгъл час и точно 24 часа един от друг. Програмата сама знае графика: Scanner в :02 на четните часове от 08 до 22 UTC, Monitor в :05 и SKIPPED в :10 на всеки час. Друга минута е `FAIL`.

Код 0 е `PASS`, 1 е `FAIL`, 3 е `NOT PROVEN`: дупка в пробите, липсващ ден или твърде кратко време.

**Всеки ден от 14-те:** съберете двата файла за изминалото денонощие, пуснете проверката за деня и запишете причината за всеки отказ на външна услуга в `notes.json`. Обяснението назовава проверката, източника (`Binance`, `TAAPI` или `network`) и точно засегнатите slots:

```json
{"api_errors": 0, "restarts": [], "restores": [], "explained": {"2027-01-24": {"monitor.clean": {"source": "Binance", "slots": ["18:05"], "reason": "Binance answered 503 at 18:05"}}}}
```

Обясняват се само `clean`, `duration` и `success`. Липсващ, двоен, чужд, грешен или извънреден scan или изпълнение, закъснение и разлика в парите не могат да бъдат обяснени. Поне веднъж в периода се прави restore от off-site копие.

**Спрете Scanner веднага** при: разлика между сметка, позиции и отчет; два scan за един slot; `DATA_GAP` или пауза без известна причина; backup над 6 часа; OOM.
