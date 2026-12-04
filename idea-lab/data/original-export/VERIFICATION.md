# Verification report

Export of Idea Lab Board (artifact `dac650d1-6ab7-444a-8d9f-b0b1a24ab59d`), 2026-12-04 UTC.

## Source completeness

- The database usage report gives **8 documents, 114,327 bytes**. The export holds 8 documents: 7 in `ideas` and 1 in `meta`. No collection or document is missing.
- After the export finished, usage was read again and was unchanged (8 documents, 114,327 bytes). No document changed during the export.
- Comment threads on the artifact: 0.
- Every field in every document maps to a column. No field was dropped (check "No unmapped fields" below).

## Automated checks (build script)

| Check | Result | Detail |
|---|---|---|
| Document count matches database usage report (8) | PASS | 8 documents read |
| Ideas collection count (7) | PASS | elixir-drops, home-gel-manicure, japanese-manicure, nail-stickers, press-on-nails, spirit-infusion-kits, wellness-patches |
| Meta collection count (1) | PASS | general |
| Idea ids unique | PASS |  |
| Round trip: every idea document rebuilt from normalised rows equals the raw document | PASS | 7 of 7 identical |
| Round trip: general task list equals meta/general.tasks | PASS |  |
| Referential integrity: idea_competitors.idea_id -> ideas.id | PASS | 0 orphans |
| Referential integrity: idea_signals.idea_id -> ideas.id | PASS | 0 orphans |
| Referential integrity: idea_suppliers.idea_id -> ideas.id | PASS | 0 orphans |
| Referential integrity: idea_legal_items.idea_id -> ideas.id | PASS | 0 orphans |
| Referential integrity: idea_tests.idea_id -> ideas.id | PASS | 0 orphans |
| Referential integrity: tasks.idea_id -> ideas.id | PASS | 0 orphans |
| Referential integrity: idea_offers.idea_id -> ideas.id | PASS | 0 orphans |
| Referential integrity: idea_scores.idea_id -> ideas.id | PASS | 0 orphans |
| Referential integrity: ideas.created_by/updated_by -> users.id | PASS |  |
| All stage values valid | PASS |  |
| All status values valid | PASS |  |
| All test results valid | PASS |  |
| All task types / priorities valid | PASS |  |
| All signal types valid | PASS |  |
| All score evidence values valid or blank | PASS |  |
| No unmapped fields in any document | PASS |  |
| CSV users.csv row count = 1 | PASS | 1 rows |
| CSV ideas.csv row count = 7 | PASS | 7 rows |
| CSV idea_competitors.csv row count = 135 | PASS | 135 rows |
| CSV idea_signals.csv row count = 32 | PASS | 32 rows |
| CSV idea_suppliers.csv row count = 21 | PASS | 21 rows |
| CSV idea_legal_items.csv row count = 68 | PASS | 68 rows |
| CSV idea_tests.csv row count = 25 | PASS | 25 rows |
| CSV tasks.csv row count = 62 | PASS | 62 rows |
| CSV idea_offers.csv row count = 0 | PASS | 0 rows |
| CSV idea_scores.csv row count = 42 | PASS | 42 rows |
| CSV board_meta.csv row count = 1 | PASS | 1 rows |

33 of 33 checks passed.

The round-trip check rebuilds each original idea document from the normalised rows (fields, array order, score objects) and compares it with the source document for exact equality. All 7 match, and so does the general task list.

## Import test on PostgreSQL 16

- `sql/01_schema.sql` + `sql/02_data.sql` imported with ON_ERROR_STOP, with no errors. All foreign keys and check constraints were enforced.
- The CSV path (schema + `\copy` of each CSV) was loaded into a second database. For every table, an md5 over all rows matched the SQL-loaded database exactly (11 of 11 tables identical). NULL vs empty string survives the CSV path.
- `idea_score_totals` reproduces the board's score arithmetic: 39, 34, 45, 39, 42, 45, 33 for elixir-drops, home-gel-manicure, japanese-manicure, nail-stickers, press-on-nails, spirit-infusion-kits and wellness-patches. These match the formula in the board code.

Query output from the imported database:

```
NOTICE:  drop cascades to 13 other objects
DETAIL:  drop cascades to table raw_documents
drop cascades to table users
drop cascades to table ideas
drop cascades to table idea_competitors
drop cascades to table idea_signals
drop cascades to table idea_suppliers
drop cascades to table idea_legal_items
drop cascades to table idea_tests
drop cascades to table tasks
drop cascades to table idea_offers
drop cascades to table idea_scores
drop cascades to table board_meta
drop cascades to view idea_score_totals
IMPORT_OK
        t         | count 
------------------+-------
 raw_documents    |     8
 ideas            |     7
 idea_competitors |   135
 idea_signals     |    32
 idea_suppliers   |    21
 idea_legal_items |    68
 idea_tests       |    25
 tasks            |    62
 idea_offers      |     0
 idea_scores      |    42
 users            |     1
 board_meta       |     1
(12 rows)

          id          | comp_ok | tasks_ok | legal_ok | verdict_ok | title_ok 
----------------------+---------+----------+----------+------------+----------
 elixir-drops         | t       | t        | t        | t          | t
 home-gel-manicure    | t       | t        | t        | t          | t
 japanese-manicure    | t       | t        | t        | t          | t
 nail-stickers        | t       | t        | t        | t          | t
 press-on-nails       | t       | t        | t        | t          | t
 spirit-infusion-kits | t       | t        | t        | t          | t
 wellness-patches     | t       | t        | t        | t          | t
(7 rows)

       idea_id        | score_points | criteria_scored | criteria_missing 
----------------------+--------------+-----------------+------------------
 elixir-drops         |           39 |               4 | {margin,excite}
 home-gel-manicure    |           34 |               4 | {margin,excite}
 japanese-manicure    |           45 |               4 | {margin,excite}
 nail-stickers        |           39 |               4 | {margin,excite}
 press-on-nails       |           42 |               4 | {margin,excite}
 spirit-infusion-kits |           45 |               4 | {margin,excite}
 wellness-patches     |           33 |               4 | {margin,excite}
(7 rows)

          id          | doc_version |     doc_server_updated_at     |         updated_at         
----------------------+-------------+-------------------------------+----------------------------
 elixir-drops         |          11 | 2026-12-04 08:07:22.295038+00 | 2026-12-04 08:07:21.569+00
 home-gel-manicure    |          10 | 2026-12-03 18:17:24.448898+00 | 2026-12-03 18:17:24.729+00
 japanese-manicure    |          30 | 2026-12-03 17:40:52.980942+00 | 2026-12-03 17:40:53.181+00
 nail-stickers        |          16 | 2026-12-03 18:09:38.21982+00  | 2026-12-03 18:09:38.492+00
 press-on-nails       |          16 | 2026-12-03 18:11:03.754361+00 | 2026-12-03 18:11:04.021+00
 spirit-infusion-kits |          10 | 2026-12-03 18:26:08.338094+00 | 2026-12-03 18:26:08.609+00
 wellness-patches     |          25 | 2026-12-03 18:11:33.225049+00 | 2026-12-03 18:11:33.473+00
(7 rows)
```
