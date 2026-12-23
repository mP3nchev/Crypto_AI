# Backup и възстановяване

| Скрипт | Предназначение |
|---|---|
| `source_archive.sh` | Архив на Supabase проект (M0-03), само четене |
| `host_check.sh` | Изпълнява се **на хоста** преди mount: проверява, че папката за архив не е в Git checkout |
| `source_restore.sh` | Проверка на изходния архив: данни, owners, права, RLS, policies и код спрямо manifest и опис |
| `guard.sh` | Условия за реални данни (`DATA_CLASS=real`) |
| `portable_restore.sh` | Restore на преносимия архив в чист PostgreSQL 17 и сравнение с manifest |
| `backup.sh`, `service.sh`, `health.sh`, `retention.sh` | Редовен backup на VPS (M1-07) |
| `restore.sh` | Restore на редовен backup от off-site копие |
| `init.sh` | Първоначални secrets и роля за backup |

Скриптовете работят в image-а от `deploy/backup/Dockerfile`, който съдържа PostgreSQL 17 client, `age` и `rclone`. Те не отпечатват connection strings, пароли или ключове.

## Реален архив на Supabase (M0-03)

Синтетичният тест доказва скриптовете, **не** реалния архив. Нужни са:

1. Собственикът създава двойка `age` ключове на свое устройство с `age-keygen`. Частният ключ остава при него.
2. На машина с достъп до базата: частна папка **извън Git** с `recipients` (публичният ключ), `pg_service.conf` и `pgpass` (mode 0600). Параметрите са от Supabase → Connect → Session pooler, порт 5432. Transaction pooler (6543) не поддържа споделен snapshot.
3. Проверка на папката на хоста. Контейнерът вижда само mount-натата папка и не може да разбере дали над нея има `.git`. Командата проверява реалния път, включително през symlink, и издава еднодневен token. Без него `source_archive.sh` отказва с `OUTPUT_NOT_VERIFIED_ON_HOST`.

```bash
eval "$(bash backup/host_check.sh "$PRIVATE_DIR/archives")"
```

Изпълнение между минути 20 и 55:

```bash
docker run --rm -v "$PRIVATE_DIR:/w" --user "$(id -u):$(id -g)" -e ARCHIVE_DIR_TOKEN="$ARCHIVE_DIR_TOKEN" -e PGSERVICEFILE=/w/pg_service.conf -e PGPASSFILE=/w/pgpass -e PGSERVICE=crypto_ai -e AGE_RECIPIENTS=/w/recipients "$BACKUP_IMAGE" /opt/backup/source_archive.sh crypto_ai /w/archives
```

4. Същото с `PGSERVICE=legacy` и вид `legacy` за стария проект.
5. Качване на папката off-site, **изтегляне на ново място** и restore от изтегленото копие в чист PostgreSQL 17:

```bash
/opt/backup/portable_restore.sh /w/downloaded/crypto_ai-STAMP /w/key
```

6. Проверка на изходните архиви, всеки в отделна празна база на еднократен PostgreSQL 17. Скриптът създава липсващите роли без login, затова не се пуска върху работещ сървър.

```bash
/opt/backup/source_restore.sh crypto_ai /w/downloaded/crypto_ai-STAMP /w/key
```

```bash
/opt/backup/source_restore.sh legacy /w/downloaded/legacy-STAMP /w/key
```

7. M0-03 е `DONE` само при `match=yes` от трите проверки върху изтегленото реално копие. Поредните имена и hashes остават при собственика.

### Какво доказва всеки файл

| Файл | Обхват | Сравнява се от |
|---|---|---|
| `manifest.txt.age` | Редове, ключове, hashes, sequences, финансови суми и отчети. Общ за двата dump-а. | `portable_restore.sh`, `source_restore.sh` |
| `inventory.txt.age` | Само за източника: роли и членства, extensions, имена на настройки, owners, права, default privileges, RLS, policies, triggers и hashes на код и views | `source_restore.sh` |

Описът и manifest се четат от същия snapshot като dump-овете. Описът не съдържа пароли, hashes на пароли, стойности на настройки, текст на функции или редове. Ролите, членствата, настройките и extensions са свойства на стария сървър: записват се, но не се възстановяват и не се сравняват. Преносимият архив умишлено е без owners, права и policies, затова не се сравнява с описа.

Старият проект има само `public`. `source_restore.sh legacy` проверява същите факти за него; преносим архив не се прави. Ако реалният му dump сочи към обект, който заместителите не покриват, restore спира с `RESTORE_*` и причината се описва, без да се пропуска.

Очаквани кодове при отказ: `DB_CONNECT`, `SNAPSHOT_LOST`, `CHECKSUM`, `DECRYPT`, `TARGET_NOT_EMPTY`, `TARGET_NOT_SUITABLE`, `MANIFEST_DIFFERS`, `INVENTORY_DIFFERS`, `INVENTORY_INCOMPLETE`, `OUTPUT_INSIDE_GIT`, `SUPABASE_REFERENCE`. Неуспешен опит не оставя частичен архив.

Целевата база трябва да е отделна и без **никакъв** потребителски обект, в която и да е схема, включително `public`. Проверката приключва преди първата промяна; при неяснота restore спира.

## Проверки

```bash
bash tests/backup/archive.sh crypto-ai-backup:dev
```

```bash
bash tests/backup/source.sh crypto-ai-backup:dev
```

```bash
bash tests/backup/guard.sh crypto-ai-backup:dev
```

```bash
bash tests/backup/service.sh crypto-ai-backup:dev
```

```bash
bash tests/backup/schedule.sh crypto-ai-backup:dev
```
