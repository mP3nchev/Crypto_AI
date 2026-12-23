# RUNBOOK

Отнася се за функционалната среда `crypto-ai-func`. Production проектът ще ползва същия `compose.yaml` с други променливи (фаза 8). Тук няма адреси, пароли и ключове.

## Какво има

| Service | Роля | Достъп |
|---|---|---|
| `secrets` | Еднократен: създава липсващите secret файлове | Без мрежа |
| `postgres` | PostgreSQL 17, volume `crypto_pg17_<INSTANCE>` | Само мрежа `db`, без порт |
| `roles` | Еднократен: база и роля за backup | Само `db` |
| `api` | Временен заместител до фаза 3 | 8080 само за Traefik; 8081 само на Docker bridge адреса |
| `dashboard` | Временна страница до фаза 5 | 8080 само за Traefik |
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

`TEST_KEY=yes` създава временен частен ключ **на същия сървър**. Допустимо е само без реални данни.

## Включване на off-site backup

1. Собственикът създава ключ на свое устройство с `age-keygen` и пази частния ключ на две места извън VPS.
2. Отделен Google Drive достъп за Crypto AI с обхват само до собствените му файлове (`drive.file`). Не се ползват credentials на други проекти.
3. `rclone.conf` се поставя в `SECRETS_DIR/backup/`.
4. Променливи: `AGE_RECIPIENT=age1...`, `TEST_KEY=no`, `BACKUP_REMOTE=<remote>:crypto-ai/func`, `REQUIRE_OFFSITE=true`.
5. Изтрий `backup/test.key` и старите локални копия, криптирани с тестовия ключ.
6. Провери ръчно копие и възстановяване от изтегленото копие.

```bash
docker exec crypto-ai-func-backup-1 /opt/backup/backup.sh
```

Резултатът трябва да съдържа `offsite=yes`.

## Състояние на backup

```bash
docker exec crypto-ai-func-backup-1 /opt/backup/health.sh
```

| Отговор | Значение |
|---|---|
| `OK` | Потвърдено off-site копие до 4 часа |
| `LATE` | Над 4 часа |
| `FAILED` | Над 6 часа или никога; контейнерът става `unhealthy` |
| `LOCAL_ONLY` | Само локално копие. Допустимо само за тест. |

Кодът на последната грешка е в `/state/status.json`: `DUMP_<база>`, `UPLOAD`, `RETENTION`, `RECIPIENT_MISSING`, `REMOTE_NOT_A_PROJECT_DIRECTORY`.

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

`compose.tls.yaml` се добавя едва след DNS запис. По-рано Traefik би искал невъзможен сертификат. За Docker Manager, който приема един файл:

```bash
docker compose --env-file .env -f compose.yaml -f compose.tls.yaml config --no-interpolate > merged.yaml
```

Проверка отвън след това: `/` и `/api/v1/health` отговарят, `/internal/v1/ping` връща страницата или 404 от Dashboard, но не и API, а портовете 5432, 8081 и 18081 са затворени.
