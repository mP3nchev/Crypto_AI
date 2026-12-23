# M0-01: инвентаризация преди миграцията

Проверено на 23.12.2026, 03:52–04:03 UTC, само с четене. Адреси, project refs и ID не се публикуват.

| Обект | Одит A1 | Сега | Разлика |
|---|---|---|---|
| `main` | `41f61f9` | `41f61f9` | Няма |
| Работеща SQL ревизия | `3d7df01` | Същата | Няма |
| SQL функции | 45 | 45, еднакви MD5 с компилирания Git | Няма |
| Колони, constraints, индекси, views, triggers | 373 / 113 / 58 / 8 / 3 | Същите; hashes съвпадат с Git | Няма |
| Supabase migrations, cron jobs | 15 / 2 активни | 15 / 2 активни | Няма |
| Scanner (публикуван) | `879e7148…`, 193 nodes | Същата версия, еднакви nodes и connections | Няма |
| Paper Monitor (публикуван) | `4da57d14…`, 16 nodes | Същата версия | Няма |
| Dashboard | Build от `3d7df01` | Същият SHA в Compose; контейнерът работи от 4 дни | Няма |

Постоянната проверка е в `db/live/fingerprint.txt` и `scripts/ci/check_live_sql.sh`: CI сглобява базата от Git и я сравнява с записания live fingerprint. За нова проверка на работещата база се изпълнява `db/live/fingerprint.sql` (само четене) и резултатът се сравнява с файла.

Уточнение по F1-06: от 48-те изолирани nodes **девет** съдържат адрес на Supabase, както е в одита. Други 7 активни Scanner nodes и 3 в Monitor също сочат към него и се сменят във фаза 4.

## Архивни препратки

Създадени са шест клона `archive/2026-12-23/*`: `main`, `live-b10` (`3d7df01`) и четирите `claude/*` клона с уникални commits. Git средата на сесията отказва push на **tags** (HTTP 403), затова са клонове. Съдържанието е защитено, но клон може да бъде преместен по погрешка.

Собственикът може да създаде съответните tags от своя компютър:

```bash
git fetch origin && for b in $(git branch -r --list 'origin/archive/2026-12-23/*' --format='%(refname:lstrip=3)'); do git tag -a "vps-${b//\//-}" "origin/$b" -m "Before the VPS migration"; done && git push origin --tags
```
