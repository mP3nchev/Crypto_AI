# n8n workflows

| Път | Съдържание |
|---|---|
| `archive/scanner.full.json` | Пълният публикуван Scanner, 193 nodes, обезличен. Само за история. |
| `archive/monitor.full.json` | Пълният публикуван Paper Monitor, 16 nodes, обезличен |
| `base/scanner.json` | 145 nodes, достижими от triggers. Основа за новото копие във фаза 4. |
| `base/monitor.json` | 16 nodes. Основа за новото копие. |
| `allowed-changes.json` | Единствените разрешени промени спрямо `base/` |
| `work/` | Новите копия: Monitor, Scanner и SKIPPED. Създават се само от `tools/build.mjs`; не се редактират на ръка. |
| `tools/` | Създаване на копията, export, сравнение и проверки без външни зависимости |
| `test/` | Копията в истински n8n 3.4.4 с API, PostgreSQL 17 и подменени Binance и TAAPI, в мрежа без изход |

Обезличаването маха ID на nodes, webhooks и credentials и заменя адреса на Supabase с `__SUPABASE_PROJECT_URL__`. Имената на credentials остават. 48-те изолирани nodes са само в архива; девет от тях сочат към стари Supabase адреси.

`base/` съдържа сегашните връзки и дати и **не е** работно копие; проверката `work` го отказва. `work/` няма адрес на API, token, връзка към Supabase и крайна дата. Дали е разрешено да се работи, казва `GET /internal/v1/period`.

```bash
node n8n/tools/check.mjs
```

Сравнение на нов live export с архива (файлът остава извън Git):

```bash
node n8n/tools/check.mjs live /path/to/export.json scanner
```

Промяна на копие се прави в `tools/build.mjs`. CI отказва файл, който не е точно неговият резултат:

```bash
node n8n/tools/build.mjs
```

Проверка на копие, взето обратно от n8n (файлът остава извън Git). Сравнява се всяко поле с одобреното копие: код, заявки, връзки, график, retries и credentials по име и вид. Вторият адрес е точният адрес на API. С `active` на края копието трябва да е публикувано, без него не трябва:

```bash
node n8n/tools/check.mjs export /path/to/export.json scanner http://ADDRESS:8081
```

Файл за import с истинския адрес на API:

```bash
node n8n/tools/build.mjs import monitor http://ADDRESS:8081 > /path/outside/git/monitor.json
```

Тестове в n8n (Docker, Node 22, `npm ci` в `api/`, образите `crypto-ai-api:dev` и `crypto-ai-backup:dev`):

```bash
n8n/test/run.sh equal skipped faults scan smoke control
```

## Import

1. В n8n се създава credential **Header Auth** с име `Crypto API internal`: header `Authorization`, стойност `Bearer <token>`. Token се въвежда само там.
2. Файлът от `build.mjs import` се импортира. Копието остава **непубликувано**.
3. В HTTP nodes към API се избира `Crypto API internal`, а в `B2 TAAPI` и `B1 HTTP POST TAAPI BULK` съществуващият TAAPI credential.
4. Копието се изтегля обратно и се проверява с `check.mjs export`. Режимът `work` проверява само файла в Git и **не** стига за копие от n8n.

За пробата по M4-07 има отделен файл: `node n8n/tools/build.mjs import smoke http://ADDRESS:8081`. Той няма активен график, спира преди четвъртата TAAPI заявка и не стига до запис.
