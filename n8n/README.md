# n8n workflows

| Път | Съдържание |
|---|---|
| `archive/scanner.full.json` | Пълният публикуван Scanner, 193 nodes, обезличен. Само за история. |
| `archive/monitor.full.json` | Пълният публикуван Paper Monitor, 16 nodes, обезличен |
| `base/scanner.json` | 145 nodes, достижими от triggers. Основа за новото копие във фаза 4. |
| `base/monitor.json` | 16 nodes. Основа за новото копие. |
| `allowed-changes.json` | Единствените разрешени промени спрямо `base/` |
| `tools/` | Export, сравнение и проверки без външни зависимости |

Обезличаването маха ID на nodes, webhooks и credentials и заменя адреса на Supabase с `__SUPABASE_PROJECT_URL__`. Имената на credentials остават. 48-те изолирани nodes са само в архива; девет от тях сочат към стари Supabase адреси.

`base/` още съдържа сегашните връзки и дати и **не е** готово работно копие. Проверката `work` го отказва, докато фаза 4 не ги смени.

```bash
node n8n/tools/check.mjs
```

Сравнение на нов live export с архива (файлът остава извън Git):

```bash
node n8n/tools/check.mjs live /path/to/export.json scanner
```

Проверка на работно копие във фаза 4:

```bash
node n8n/tools/check.mjs work n8n/scanner.json scanner
```
