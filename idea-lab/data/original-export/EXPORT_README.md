# Idea Lab Board: data export and migration package

Source: Claude artifact "Idea Lab Board" (slug `dac650d1-6ab7-444a-8d9f-b0b1a24ab59d`, https://claude.ai/artifact/U1tENB8PAJRrpDWQhe5yCG), shared artifact database.
Exported: 2026-12-04 (UTC). Method: read-only listing of every collection in the database. Nothing was written, deleted or reset, and the artifact and its storage were left as they were.

## Contents

| Path | What it is |
|---|---|
| `idea_lab_export.json` | **Primary file.** `documents` = every database document exactly as stored (id, version, server `updatedAt`, `data`). `tables` = the same data normalised into the tables below. `reference` = the enum lists and score weights the board uses. |
| `raw_documents/*.json` | One file per database document, as returned by the database (`<collection>__<id>.json`). |
| `csv/*.csv` | One CSV per table, UTF-8, header row. Text values are quoted; an unquoted empty value means NULL (field absent). `raw_documents.csv` holds each document's `data` as JSON text. |
| `sql/01_schema.sql` | PostgreSQL / Supabase schema: tables, keys, foreign keys, checks, a score view. |
| `sql/02_data.sql` | INSERT statements for all rows, including `raw_documents` as `jsonb`. |
| `VERIFICATION.md` | Completeness and integrity checks, with results. |

## Source structure

The artifact database is a document store with two collections:

- `ideas/<id>`: one document per idea (7). Each holds scalar text fields, six arrays of sub-records (competitors, signals, suppliers, legal, tests, tasks), one possibly empty array (offers) and a `scores` object keyed by criterion.
- `meta/general`: one document holding the board-wide "General" task list.

Array items have no ids in the source. The export gives each one a stable synthetic key, `<idea_id>:<array>:<position>` (for example `japanese-manicure:tasks:3`), plus `idea_id` and `position`. Order is preserved through `position` (0-based, same order as on the board).

## Tables and relationships

```
users 1 ─── * ideas (updated_by, created_by)
ideas 1 ─── * idea_competitors | idea_signals | idea_suppliers | idea_legal_items
            | idea_tests | idea_offers | idea_scores | tasks (scope='idea')
board_meta (meta/general) 1 ─── * tasks (scope='general', idea_id NULL)
raw_documents: untouched copy of all 8 source documents (jsonb)
```

### ideas
| Column | Source field | Notes |
|---|---|---|
| id | document id | primary key, e.g. `elixir-drops` |
| doc_version | document version | database revision counter at export |
| doc_server_updated_at | document `updatedAt` (server) | server write time |
| title, stage, status | title, stage, status | stage ∈ Spark, Research, Numbers & feasibility, Test, Decision; status ∈ Active, Parked, Go, Dropped |
| pitch, description, market, why_like, worries, unknowns, related, links | Overview section | `links` is newline-separated "label URL" lines |
| customer, problem, how_buy, product, angle, bg_check, sourcing | Research section | |
| research, blocker, numbers_notes, verdict, decision, notes | free text | |
| score_note | scoreNote | only on wellness-patches ("47-56") |
| doc_url | docUrl | link to the full write-up doc (3 ideas) |
| tags | tags | legacy field: the board no longer shows it, but 4 documents still hold it. Kept. |
| startup | startup | legacy field, empty string in 4 documents. Kept. |
| created_at, updated_at | createdAt, updatedAt | client-side timestamps written by the board |
| created_by, updated_by | createdBy, updatedBy | opaque user ids. `createdBy` is not present in any document (NULL). |

NULL in a column means the field did not exist in that document. An empty string means it existed and was empty.

### Child tables (all: `id`, `idea_id`, `position` plus the columns below)
| Table | Source array | Columns |
|---|---|---|
| idea_competitors | competitors | name, product, country, price, url, notes |
| idea_signals | signals | type, note, url, date |
| idea_suppliers | suppliers | name, country, moq, unit, sample, url, notes |
| idea_legal_items | legal | done (boolean), text, notes |
| idea_tests | tests | name, cost, time, pass, result, outcome |
| idea_offers | offers | name, price, cost, mkt, notes |
| tasks | tasks (ideas) + tasks (meta/general) | scope ('idea' / 'general'), done, text, type, prio, who, answer |
| idea_scores | scores.{criterion} | criterion, criterion_label, weight, value, evidence, why |

Prices, costs and dates are stored as text, exactly as typed ("EUR 13.90 (15.60 Berry and Cocoa)", "150-200"). They are not reliably numeric, so converting them would lose information.

Score criteria and weights (from the board code): demand 20, margin 20, gap 15, ease 15, risk 15, excite 15. Values are "1"–"5" or "". View `idea_score_totals` reproduces the board's score: the sum of weight × value / 5 over filled criteria. Margin and excite are blank on all ideas, so the board shows each total as "N+ (incomplete)".

## Record counts

| Entity | Records |
|---|---|
| raw_documents (all source documents) | 8 |
| ideas | 7 |
| idea_competitors | 135 |
| idea_signals | 32 |
| idea_suppliers | 21 |
| idea_legal_items | 68 |
| idea_tests | 25 |
| tasks | 62 (60 on ideas + 2 general) |
| idea_scores | 42 (6 per idea) |
| idea_offers | 0 (the arrays exist but are empty in all 7 ideas) |
| users | 1 |
| board_meta | 1 |

Per idea:

| Idea id | Title | Ver | Competitors | Signals | Suppliers | Legal | Tests | Tasks | Scores |
|---|---|---|---|---|---|---|---|---|---|
| elixir-drops | Elixir drops | 11 | 13 | 5 | 3 | 10 | 4 | 11 | 6 |
| home-gel-manicure | Home gel manicure (long wear, easy removal) | 10 | 7 | 4 | 3 | 9 | 3 | 5 | 6 |
| japanese-manicure | Japanese manicure home sets | 30 | 28 | 6 | 3 | 12 | 4 | 13 | 6 |
| nail-stickers | Nail stickers (gel strips) | 16 | 5 | 3 | 2 | 8 | 3 | 5 | 6 |
| press-on-nails | Press-on nails | 16 | 7 | 4 | 2 | 7 | 3 | 5 | 6 |
| spirit-infusion-kits | Cocktail and infusion kits (alcoholic and alcohol-free) | 10 | 25 | 6 | 5 | 13 | 6 | 12 | 6 |
| wellness-patches | Wellness patches | 25 | 50 | 4 | 3 | 9 | 2 | 9 | 6 |
| meta/general | General (board-wide) | 1 | – | – | – | – | – | 2 | – |

## What is not in the export, and why

| Item | Status |
|---|---|
| User names and emails | The database stores only an opaque id (`u_tu4vM0dV3IEjIhq8VCo31Q`). The board shows a display name it gets from the Claude profile service when the page opens, and that name is never saved in the database. `users.display_name` is NULL; fill it in by hand after import (one row). Only one user id appears: every idea was last saved by the same account. Your partner's id does not appear because no document records his edits as the latest. |
| Creator of each idea | The board never wrote `createdBy`, so who created an idea was never recorded. `created_at` exists. |
| Edit history / earlier versions | The database keeps only the current version of each document. `doc_version` gives the revision count, but earlier contents can't be retrieved. |
| Comments | The board has no comment feature. The artifact has 0 comment threads (checked). Notes live in the text fields (`notes`, `answer`, `outcome`, `why` and so on), and all of them are exported. |
| Task assignee (`who`) | The column exists but is empty everywhere: no task was ever assigned. |
| Offers / unit economics | The `offers` arrays are empty in all ideas, because they were cleared earlier at your request. The table is created with 0 rows. |
| Per-user private storage | The board never wrote per-user data, and private per-user areas are not readable from outside. |
| Documents linked by `doc_url` | Those are separate Claude Docs (write-ups). The export keeps the links, not the documents' content. |

## Import into Supabase / PostgreSQL

Option A (SQL, simplest): in the Supabase SQL editor, or with `psql "$DATABASE_URL"`, run `sql/01_schema.sql`, then `sql/02_data.sql`.

Option B (CSV): run `sql/01_schema.sql`, then load the CSVs in this order: users, ideas, idea_competitors, idea_signals, idea_suppliers, idea_legal_items, idea_tests, tasks, idea_offers, idea_scores, board_meta. Use the Supabase table importer or:

```
\copy ideas from 'csv/ideas.csv' csv header
```

Both paths were tested on PostgreSQL 16 and give identical tables (see VERIFICATION.md).

After import:
- Enable Row Level Security on every table before exposing it through the Supabase API, and add policies for the two of you.
- Map `users.id` to your Supabase auth users, or add an `auth_user_id uuid` column.
- `raw_documents` is your untouched backup. Keep it until the new app is confirmed.

## Design (page code)

`design/idea_lab_board.html` is the board's complete page: layout, styles, sections, tables, filters, score logic and texts, in one file. It is the reference for rebuilding the interface in the new app.

It will not run outside Claude as it is. It reads and saves data through `claude.use("db")` and gets user names through `claude.use("user")`. In the new app, replace those two calls with Supabase: queries on the tables above, and Supabase Auth for users. Everything else (HTML, CSS, rendering) can be reused.
