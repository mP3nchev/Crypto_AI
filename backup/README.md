# Backup и възстановяване

| Скрипт | Предназначение |
|---|---|
| `source_archive.sh` | Архив на Supabase проект (M0-03), само четене |
| `portable_restore.sh` | Restore на преносимия архив в чист PostgreSQL 17 и сравнение с manifest |
| `backup.sh`, `service.sh`, `health.sh`, `retention.sh` | Редовен backup на VPS (M1-07) |
| `restore.sh` | Restore на редовен backup от off-site копие |
| `init.sh` | Първоначални secrets и роля за backup |

Скриптовете работят в image-а от `deploy/backup/Dockerfile`, който съдържа PostgreSQL 17 client, `age` и `rclone`. Те не отпечатват connection strings, пароли или ключове.

## Реален архив на Supabase (M0-03)

Синтетичният тест доказва скриптовете, **не** реалния архив. Нужни са:

1. Собственикът създава двойка `age` ключове на свое устройство с `age-keygen`. Частният ключ остава при него.
2. На машина с достъп до базата: частна папка **извън Git** с `recipients` (публичният ключ), `pg_service.conf` и `pgpass` (mode 0600). Параметрите са от Supabase → Connect → Session pooler, порт 5432. Transaction pooler (6543) не поддържа споделен snapshot.
3. Изпълнение между минути 20 и 55:

```bash
docker run --rm -v "$PRIVATE_DIR:/w" --user "$(id -u):$(id -g)" -e PGSERVICEFILE=/w/pg_service.conf -e PGPASSFILE=/w/pgpass -e PGSERVICE=crypto_ai -e AGE_RECIPIENTS=/w/recipients "$BACKUP_IMAGE" /opt/backup/source_archive.sh crypto_ai /w/archives
```

4. Същото с `PGSERVICE=legacy` и вид `legacy` за стария проект.
5. Качване на папката off-site, **изтегляне на ново място** и restore от изтегленото копие в чист PostgreSQL 17:

```bash
/opt/backup/portable_restore.sh /w/downloaded/crypto_ai-STAMP /w/key
```

6. M0-03 е `DONE` само при `match=yes` от изтегленото реално копие. Поредните имена и hashes остават при собственика.

Очаквани кодове при отказ: `DB_CONNECT`, `SNAPSHOT_LOST`, `CHECKSUM`, `DECRYPT`, `TARGET_NOT_EMPTY`, `MANIFEST_DIFFERS`, `SUPABASE_REFERENCE`. Неуспешен опит не оставя частичен архив.

## Проверки

```bash
bash tests/backup/archive.sh crypto-ai-backup:dev
```

```bash
bash tests/backup/service.sh crypto-ai-backup:dev
```
