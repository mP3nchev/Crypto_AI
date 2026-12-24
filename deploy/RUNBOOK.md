# RUNBOOK

Отнася се за функционалната среда `crypto-ai-func`. Production проектът ще ползва същия `compose.yaml` с други променливи (фаза 8). Тук няма адреси, пароли и ключове.

## Какво има

| Service | Роля | Достъп |
|---|---|---|
| `secrets` | Еднократен: създава липсващите secret файлове | Без мрежа |
| `postgres` | PostgreSQL 17, volume `crypto_pg17_<INSTANCE>` | Само мрежа `db`, без порт |
| `roles` | Еднократен: база и роля за backup | Само `db` |
| `api` | Кодът е в `api/`. До следващия deployment на сървъра работи временният заместител | 8080 само за Traefik; 8081 само на Docker bridge адреса |
| `dashboard` | Кодът е в `dashboard/`. До следващия deployment на сървъра работи временната страница | 8080 само за Traefik |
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
6. Провери ръчно копие и възстановяване от изтегленото копие на устройството с частния ключ (виж „Възстановяване“). Запиши отпечатания ред `PROOF …` в `backup/restore_proof` (owner 999, mode 0400) и пусни `guard.sh ready`.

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
| Нова база за период | `GIT_SHA=<commit> db/period.sh create <име> <начало> <край на scans> <край на drain> [warmup]` |
| Проверка без запис | `db/period.sh check <име>` |
| Подготвителен Monitor | `db/period.sh warmup <име>`; при реални данни изисква `backup/guard.sh ready` |
| Разрешаване на Scanner | `db/period.sh activate <име>`; само след Monitor с `OK` или `EMPTY`, най-късно 2 минути след началото |
| Отказ преди първия scan | `db/period.sh cancel <име>` |
| Освобождаване на датите на неизползван период | `db/period.sh discard <име>`; базата остава |
| След последния scan | `db/period.sh drain <име>` |
| Приключване | `db/period.sh close <име>`; при отворени позиции само с `--decision "причина"` |
| Архив само за четене | `db/period.sh archive <име>` |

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
| `UNFINISHED_COPY_OF_ANOTHER_ARCHIVE`, `DATABASE_EXISTS` | Базата с това име не е недовършено копие на същия архив. Скриптът няма да я изтрие |
| `REGISTERED_…_DIFFERS` | Периодът вече е записан и не съвпада с архива. Нищо не е променено; нужен е преглед |

**Restore на TECH3.** Използва се изтегленото off-site копие, на изолиран сървър с `init isolated`:

```bash
db/restore_period.sh <комплект> <identity файл> tech3_2026_12 2026-12-17T16:00Z 2027-01-16T16:00Z 2027-01-20T16:00Z 2026-12-17T14:00Z
```

При отворени позиции или пауза се добавя `--decision "причина"`. Успех е ред `OK restored` или, при повторение, `OK already restored`. След авария на оперативния сървър командата започва с `RESTORE_MODE=recovery`. Досега този скрипт е изпълняван само със синтетични данни.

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
