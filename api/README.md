# API

Замества PostgREST и Supabase Auth. Няма финансова логика: SQL функциите връщат текст и API го предава без промяна.

| Файл | Съдържание |
|---|---|
| `src/internal.ts` | Порт 8081 за n8n |
| `src/reports.ts`, `src/auth.ts` | Порт 8080 за Dashboard: отчети, вход, сесии |
| `src/db.ts` | Връзки и превод на SQL грешките |
| `src/config.ts`, `src/password.ts`, `src/server.ts` | Настройки, парола, общи правила и лог |
| `openapi.yaml` | Договорът |
| `tools/hash-password.mjs` | Създава login файла |

```bash
npm ci --ignore-scripts --prefix api
npm run check --prefix api
api/test/run.sh
```

Тестовете искат Docker и сами стартират временна PostgreSQL 17.
