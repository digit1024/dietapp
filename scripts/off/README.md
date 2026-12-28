# scripts/off — OFF → dietapp import pipeline

Reproducible stages turning the raw Open Food Facts Parquet dump into a gated,
normalized dataset loaded into a **dedicated** dev database (`dietapp_off_dev`).
Never run any stage against `dietapp-db/dietapp` (the app DB) or nextcloud-db.
Full design: `~/.opencode/plan/OFF_FOOD_INTEGRATION.md` §4/§5; data research:
`data/off/REPORT.md`.

Interpreters (no new server deps):

| stage | file | run with |
|---|---|---|
| 0 fetch+assert | `00_fetch.sh` | bash (+ `data/off/venv` duckdb for assertions) |
| 0b taxonomy fetch | `00b_fetch_taxonomies.sh` | bash + curl (run by 00; standalone ok) |
| 1 slice | `01_slice.py` + `01_slice.sql` | `data/off/venv/bin/python` |
| 2 normalize (+ aliases, + translation merge) | `02_normalize.py` | `data/off/venv/bin/python` |
| 3 translate (P4a — channel decided: local ollama gemma3:4b; full pass owner-run) | `03_translate.py` | any python3 (stdlib) |
| 5 load+swap | `05_load.sh` + `05_load.py` | repo `.venv/bin/python` (psycopg) |
| 6 PL artifacts | `06_artifacts.py` | `data/off/venv/bin/python` |
| 7 miss-log TTL | `07_prune_misses.sh` | bash + repo `.venv/bin/python` (psycopg) |
| refresh chain (P5) | `run_refresh.sh` | bash — the ONLY file cron/systemd should call |
| fetch tests | `test_fetch_behaviour.sh` | bash (fake file:// remote, no network) |

(03_translate ships at P4a with the owner-chosen channel (local ollama,
gemma3:4b) — built + smoke-calibrated, the FULL pass is owner-triggered, see
"Translation runner" below; the planned 4_taxonomies stage was absorbed by
P4a: the alias stage reads `categories.txt` directly inside 02. 06 is an
extra: research-artifact refresh, independent of the load path. 07 is the P2
scan-miss retention job:
`DELETE FROM scan_misses WHERE created_at < now() - interval '<days> days'`
(default 90, per N2), logged and idempotent — P2 ships the script, P5 put it
ON the schedule: `run_refresh.sh` runs it as its last stage against the same
target database it loads (production: the app DB, where the miss log lives).
Run it against the database the APP is on (default DSN from `.env`; override
with `--dsn`), never a stale copy.)

## Fetch semantics (P1 fix, P5-critical)

The dump regenerates nightly. `data/off/get_parquet.sh` now:

* records verified-complete downloads in `food.parquet.verified`
  (`size sha epoch`);
* on a remote change (size/sha drift) it NEVER deletes a verified baseline —
  it moves it to `food_<batchdate>.parquet.keep` (newest keep only) and starts
  the fresh download; unverified partials are still discarded/resumed normally;
* `scripts/off/00_fetch.sh --allow-stale HOURS` accepts a verified local dump
  younger than HOURS when the remote moved (loud warning; the batch id carries
  the stale dump's real sha), so a stalled mirror cannot block the pipeline.
  Behaviour pinned by `test_fetch_behaviour.sh` (T1–T4b). P5 (N12 close-out):
  `--allow-stale` now VALIDATES its value — a missing or non-integer HOURS
  dies with usage (exit 2) instead of silently swallowing the next flag
  (`--allow-stale --force` used to disable BOTH).

## Data flow

```
data/off/{categories,labels,nutrients,allergens,additives}.txt
  └─ 00b_fetch_taxonomies.sh ─ pinned repo ref, shape-checked, sha256+date
      │               recorded in fetch_meta.json (idempotent; called by 00)
food.parquet (7.9 GB, sha-verified by 00)
  └─ 01_slice.sql ─ gate: all4 macros/100g (kcal, or kj fallback) + name + not
      │               obsolete; plausibility 0<=kcal<=900, macros<=105,
      │               kcal=0 ⇒ all macros=0; markets = facet ∪ EAN prefix
      └─> data/off/slice_world.parquet   (+ work/slice_stats.json funnel)
            └─ 02_normalize.py ─ per-row: nutriscore map, main-lang resolve,
                │                portions presets (never fabricated), stores
                │                casing, image whitelist + per-image rev
                │                (origin_data.image_files), dedupe, validation,
                │                P4a alias emission (categories.txt taxonomy)
                │                + optional --translations gap-fill merge
                └─> work/foods.csv, food_texts.csv, product_markets.csv,
                    work/search_aliases.csv, work/rejected.csv,
                    work/manifest.json
                      └─ 05_load.py ─ preflight (drop *_old residue; refuse
                          │             non-off/recipe-holding targets unless
                          │             --merge-existing) → COPY into *_stage
                          │             (NULL '') → one txn:
                          [merge: carry_map + copy fdc/custom (+vanished-
                          referenced off) into the stages] +
                          rename live→*_old + stage→live + adopt indexes +
                          [merge: recipe re-anchor UPDATE ... FROM map] +
                          setval → FKs → VACUUM ANALYZE
                          → counts/FK/EXPLAIN/latency/size checks → import_runs
                          (merge counters in notes)
```

## Idempotency / resume

Every stage skips when its inputs are unchanged (`work/*.json` meta keyed by the
dump sha + file sizes + the stage script/SQL digest; `--force` redoes). Since
P4a the 02 guard additionally keys on the categories-taxonomy sha and the
optional translations-file sha (new inputs of the alias/merge sub-stages — a
changed taxonomy must never skip as "up to date").
`05_load.py` refuses a batch already `swapped=true` in `import_runs` unless
`--force`. A target holding non-off foods or recipe rows is refused outright
WHEN `--merge-existing` is ABSENT (the P1 B1 guard stays pinned by tests), and
carried + re-anchored through the swap transaction WHEN IT IS GIVEN (P5 —
see "Merge-existing mode" below). The 7.9 GB fetch itself is resume-safe
(`data/off/get_parquet.sh`).

Index-build order is a measured decision (P1): `05_load.sh both` runs the full
load with `post` (thin swap, indexes on live) and `pre` (indexes on stage,
adopted inside the swap txn), writing `work/load_timings_post.json` /
`work/load_timings_pre.json` for comparison. The order word and flags
(`--recreate --force --verify-only --merge-existing`) may be given in ANY
arrangement.

**`both` benchmarking must use `--recreate`.** With it, each order runs against
its own freshly dropped + migrated DB, so neither run swaps over the other's
tables nor inherits its cache state. Without it the second run swaps over the
first's live tables: correct as a reload, wrong as a measurement. The first P1
`both` pass had no pre-drop, so the `pre` numbers shared buffer-cache/disk
state with the `post` run's tables and are superseded (the 2026-12-16 clean
re-run showed the contamination had FLATTERED `pre`: total 339.8s dirty →
370.5s clean, while `post` moved 231.9s → 229.0s). The clean numbers drive the
P5 order recommendation: **post** (thin swap; indexes built after visibility;
`run_refresh.sh` defaults to it via `OFF_INDEX_ORDER`).

## Merge-existing mode (P5 — the production swap)

CONTEXT DECISION (re-confirmed at P5, argued in the P5 pass record): the
refresh runs the FULL pipeline on schedule (weekly), NOT delta upserts —
fetch (~3 h) dominates the ~25 min pipeline, and deltas would add
delete-blindness + rev-guard complexity for a marginal saving. The production
swap must therefore handle REAL data: this is what `--merge-existing` is
(05_load.py §0), replacing the P1 refusal guard, which STAYS ACTIVE without
the flag (pinned: `test_preflight_refuses_non_off_target` unit + the
end-to-end `test_refusal_without_flag_survives_end_to_end`).

FK audit at 0009 (verified against the live catalog, not just the migrations):
the tables referencing `foods` are exactly `food_texts`, `product_markets`,
`search_aliases` (all three are SWAP-managed stage tables) and
**`recipe_ingredients` — the only referencing table outside the swap set**,
so it is the only remap target. `meals` stores snapshot macros, not ids
(REPORT.md "Recommended structure change") — by design nothing else can dangle.

Inside the swap transaction (`BEGIN … COMMIT`, all-or-nothing):

* a TEMP `carry_map(old_id → new_id, kind)` — `ON COMMIT DROP`, so a crash
  leaves nothing behind:
  1. every live product with `source IS DISTINCT FROM 'off'` (fdc/custom) is
     **carried**: foods + food_texts + product_markets + search_aliases rows
     copied into the stages under a FRESH id `max(foods_stage.id) + rn`
     (never collides with the batch's own ids; `origin_data`/jsonb verbatim);
  2. a live OFF product that `recipe_ingredients` still references and whose
     `(source='off', source_id)` EXISTS in the new batch is **re-anchored**:
     the line follows the BARCODE (the stable identity) to the new row — the
     numeric id may now belong to a DIFFERENT product (the exact B1
     mis-direction the P1 guard refused to ship);
  3. a referenced OFF product VANISHED from the new dump is **carried like
     fdc/custom** — the user's recipe line keeps working against the real
     product instead of dangling or silently re-pointing. Unreferenced
     vanished OFF rows are simply replaced (that IS the refresh).
* one set-based `UPDATE recipe_ingredients SET food_id = m.new_id FROM
  carry_map m WHERE ri.food_id = m.old_id` — batched through the temp map,
  no per-row loops (the recipe table is tiny by nature);
* `LOCK TABLE recipe_ingredients, foods IN SHARE ROW EXCLUSIVE` closes the
  read-then-swap race: a concurrent product INSERT (custom food) or recipe
  line cannot land mid-transaction (they need conflicting locks) — so the
  carry can never miss a row. THE ORDER IS PART OF THE FIX: the app's
  recipe-line INSERT locks recipe_ingredients BEFORE the foods FK lock, so
  locking child-first here makes the swap QUEUE behind an in-flight insert
  instead of deadlocking against it (P5 review N1). Practical consequence
  for operators, in measured words (P5 dress, 3.3M rows): the target is
  WRITE-blocked for the entire swap txn — **~97 s, plan 1.5–2 min** — and
  the RENAME phase inside it (~25 s under ACCESS EXCLUSIVE) additionally
  stalls READS: concurrent food reads queue behind the renames (bounded by
  the app's statement_timeout). See §P5 pass record + the RUNBOOK window
  plan below;
* a self-check BEFORE the commit: every carried product must sit in the new
  live table under its mapped id with intact (source, source_id), AND the
  carried-child COUNTS (food_texts / product_markets / search_aliases: rows
  visible in `*_old` for the carry set == rows under the mapped ids == the
  recorded `carried_*_rows`) must agree — a carry regression that drops
  texts/markets FAILS the gate and rolls the swap back, it is not merely
  recorded (`carry_verified_products`, `carry_child_counts`).

Bookkeeping: `import_runs.notes` gains a `"merge"` object (`preserved_fdc`,
`preserved_custom`, `carried_off_vanished`, `reanchored_off`, per-table
`carried_*_rows`, `recipe_lines_matched/rewritten`, `carry_verified_products`,
`carry_child_counts`) and `rows_loaded` becomes batch rows + carried (the live
table's honest size).
The post-load count gates compare against `manifest + carry`, and the
barcode-EXPLAIN gate EXEMPTS tables below 10k rows (a 9-row test fixture
plans a seq scan legitimately; the real 3.3M batch never hits the exemption —
`barcode_plan_note` records which branch ran).

Determinism: carried ids are `stage_max + row_number(ORDER BY old_id)`, so a
`--force` re-run of the SAME batch converges to byte-identical ids and recipe
targets (pinned end-to-end, incl. `--index-order pre` under merge).
`--merge-existing` on an EMPTY target (production first deploy) is exactly the
plain swap with an empty carry map — one command covers both paths (pinned by
`test_merge_flag_on_empty_target_is_the_plain_swap`). The multi-generation
behaviour is a permanent regression too:
`test_merge_recarries_across_generations_and_evicts_when_unreferenced`
(phantom carried at gen B survives a THIRD merge while referenced — child
counts gated — and is evicted as soon as its last recipe line goes).

Tests: `server/tests/test_off_merge.py` (scratch DBs
`dietapp_p5_{merge,first}_<pid>`, module-scoped, auto-dropped; synthetic
stage CSVs + `scripts/import_foods.py` FDC fixture + custom + alias/market
children + recipes; the full carry/re-anchor/vanish/idempotence/verify-only/
wire-shape matrix) and the preflight pins in `test_off_normalize.py`. The
3.3M-row reality check is the dress rehearsal (`P5 pass record` below).

## Scheduler (P5): run_refresh.sh

`scripts/off/run_refresh.sh` is the single scheduled entry point: provision +
migrate the target, then 00 (fetch; 00b runs inside it) → 01 → 02 →
05 `--merge-existing` → 06 → 07 prune — each stage timestamped to stdout and
`data/off/work/refresh_<ts>.log`, FAIL-FAST with the stage name and its exit
code preserved. One flock lockfile (`work/refresh.lock`): a stacked schedule
tick exits 75 ("REFRESH_BUSY") instead of double-loading. Flags:
`--skip-fetch` (slow-line days — reuses the verified local dump; 01/02
idempotency guards then no-op when nothing changed), `--db NAME`,
`--allow-app-db` (REQUIRED when the target is the app DB — a typo can't
"refresh" the live app; `--recreate` + app DB is refused outright, dev only),
`--no-artifacts`, `--no-prune`. Env knobs: `OFF_REFRESH_DB`,
`OFF_ALLOW_STALE_HOURS` (passes `--allow-stale N` to 00 — a stalled mirror
degrades to a loud stale warning instead of failing the chain; the batch id
records the ACTUAL dump sha), `OFF_INDEX_ORDER` (default post),
`OFF_MIN_FREE_GB` (disk guard floor).

Disk + memory preflight (P1 review N12 close-out): the run REFUSES to start
with words unless the filesystem holding `data/` has ≥ 12 GB free
(dump 7.9 GB + keep copy + ~4 GB work CSVs + artifacts; tune down deliberately
via `OFF_MIN_FREE_GB`). Memory: the box runs Postgres (~3.5 GB resident) +
the duckdb stages (threads≤4) + a 1 GB `maintenance_work_mem` swap on 7.5 GB
RAM with swap — keep the refresh the ONLY heavy job in its window (the flock
covers pipeline-vs-pipeline; nothing here covers backups: schedule the weekly
`pg_dump` AWAY from the refresh window).

Sample systemd timer (`/etc/systemd/system/dietapp-refresh.{service,timer}`,
weekly cadence — the commented crontab alternative is below; enable with
`sudo systemctl daemon-reload && sudo systemctl enable --now
dietapp-refresh.timer`):

```ini
# dietapp-refresh.service
[Unit]
Description=dietapp OFF weekly refresh (fetch+pipeline+merge load)
After=network-online.target postgresql.service   # bundled db: docker.service
Wants=network-online.target

[Service]
Type=oneshot
User=digit1024
WorkingDirectory=/home/digit1024/proj/dietapp
# production refresh targets the APP DB — the flag is the deliberate opt-in
ExecStart=/home/digit1024/proj/dietapp/scripts/off/run_refresh.sh \
    --db dietapp --allow-app-db
# Success is silent in the journal; FAILURE is the non-zero exit code plus
# the stage-named lines in data/off/work/refresh_<ts>.log. No mail plumbing:
# systemctl list-timers / journalctl -u dietapp-refresh.service is the audit.
TimeoutStartSec=4h        # fetch ~3h worst case; pipeline ~25 min
Nice=10
IOSchedulingClass=idle

# dietapp-refresh.timer
[Unit]
Description=Weekly dietapp OFF refresh
[Timer]
OnCalendar=Sun 03:30      # weekly cadence (the locked P5 decision)
RandomizedDelaySec=15m
Persistent=true           # catch up a missed window (machine was off)
[Install]
WantedBy=timers.target
```

Crontab equivalent (same cadence; `MAILTO=""` keeps success silent, exit codes
stay in the cron log; the flock guard covers any overlap):

```cron
MAILTO=""
# m h dom mon dow  command            # weekly, Sunday 03:30
0 3 * * 0  cd /home/digit1024/proj/dietapp && ./scripts/off/run_refresh.sh --db dietapp --allow-app-db >> data/off/work/cron.out 2>&1
```

## OPERATOR RUNBOOK — first deploy on a real instance

Sequence for a production host whose app DB is at 0006 (the ONLY place this
whole pass ever runs against the app DB; on the dev box the app DB stays
untouched — dress rehearsal used a clone of `dietapp_off_dev`):

1. **Back up first** (docs/DEPLOY.md §4): `pg_dump dietapp` — the migration
   ladder below is the rollback plan, but a fresh dump is the real one.
2. **Migrate the app DB 0006 → 0009** (start the server once — the startup
   path runs alembic — or `cd server && alembic upgrade head` with the app
   env). Revision notes that matter HERE:
   * **0007 transforms the PRODUCTION foods rows**: every legacy
     `(fdc_id, language)` row becomes product + text rows via the per-row
     Python transform — measured ~30–45 s at FDC scale (≈7k rows) of
     BLOCKING food reads. Treat 0006→0007 as a short MAINTENANCE WINDOW, not
     a rolling change (0007 docstring OPS RUNBOOK; nothing needs it at 0001–
     0006 — those were applied long ago). Custom products a live app has
     written since (source='custom') ride the same in-place rebuild — ids
     survive, so recipe lines never need touching by the migration itself.
   * 0008 (view/index drops) and 0009 (`search_aliases`) are pure DDL —
     seconds.
   * Preflights: 0007 refuses with WORDS (and changes nothing) on legacy rows
     it cannot express (`fdc_id <= 0` / >9 digits) — fix the data, re-run.
   * **Window plan for every refresh (measured, P5 dress at 3.3M rows):** the
     merge swap is the only user-facing step — food WRITES are blocked for the
     swap txn (~97 s; budget ≈ 2 min) and food READS queue behind the ~25 s
     rename phase executed under ACCESS EXCLUSIVE inside it. Schedule the
     chain off-peak accordingly (a ~2-minute degraded window, not seconds);
     §P5 pass record has the exact timings.
3. **First load**: `scripts/off/run_refresh.sh --db dietapp --allow-app-db`
   (or stage-by-stage: 00 → 01 → 02 → `05_load.py … --merge-existing`).
   The target now holds fdc/custom + recipes → merge carries them (they are
   the `preserved_*` counters in `import_runs.notes`). Verify:
   `05_load.py … --verify-only` (writes `work/load_checks_verify.json`), the
   admin scan/search latency spot-checks (docs/STACK.md §6a budgets), and the
   app itself (recipe display + barcode scan of a known code).
4. **Install the schedule** (previous section) — weekly cadence is the locked
   decision; 06 artifacts + 07 prune ride the same chain.
5. **Watch the fetch line**: mirrors measured ~0.8 MB/s here → ~3 h. Set
   `OFF_ALLOW_STALE_HOURS=72` to survive a stalled mirror (loud WARNING + the
   stale dump's sha in the batch id — a stale refresh is a DISTINCT batch,
   never a silent partial).

**Rollback = the downgrade ladder** (each step was re-verified by the probe
cycle test `test_0007_transform_merge_and_downgrade_cycle` + the P5
`pg_get_viewdef` fidelity pin):

* `alembic downgrade 0008` — drops `search_aliases` only (data-destroying for
  aliases; the next refresh re-emits them). Search loses category words.
* `alembic downgrade 0007` — **0008's recreate caveat**: its downgrade RE-CREATES
  `foods_legacy` + the three FDC-only indexes from copied 0007 text. The copy
  is pinned two ways now: textually (`test_0008_downgrade_recreates_the_view_
  verbatim`) and SEMANTICALLY (P5 checklist item: `pg_get_viewdef` of the
  recreated view == 0007's stored parse, `test_off_foods_schema` 5b/6c — the
  promised runtime comparison, on the probe DB). RECREATE REQUIRES the current
  `foods`/`food_texts` shape: a post-0008 swap is fine (same tables), but the
  view's CASE back-casts tolerate any OFF/FDC/custom rows (it filters to fdc).
  With OFF rows still loaded this downgrade is data-SAFE (view+index objects
  only).
* `alembic downgrade 0006` — the real data cut: 0007's downgrade DELETES all
  OFF/custom products (the legacy table cannot express them) and re-expands
  merged FDC translations under FRESH ids. Its preflight REFUSES WITH WORDS
  while `recipe_ingredients` references non-fdc rows — i.e. after any refresh
  that carried custom/OFF-referencing recipe lines, delete those lines FIRST
  (or accept: the ladder is an escape hatch, not a time machine; users' meals
  diary is snapshot-based and survives untouched at every step).
* Below 0006: unchanged app migrations (docs/DEPLOY.md §7).

After ANY rollback: `05_load.py --verify-only` against the DB (its head check
names the expected revision — re-derive `CANONICAL` if a future migration
changes the shape; the loader refuses to guess).

**P6c (N3) head gate:** since the composite-meal work the loader accepts ONLY
migration head **0012+** (currently 0012 to 0015 — 0013 to 0015 only add OAuth/MCP, health
consent and email tables: 0011 meal_items + 0012 the
templates rename). Pre-0012 targets REFUSE with wording (the script names
`template_items`/`meal_items` identifiers that do not exist there), and an
explicit identifier preflight (`to_regclass` over meal_items, templates,
template_items + the swapped four + import_runs) catches a manually-stamped
`alembic_version` before anything is swapped. A migration **0013+** is NOT
auto-accepted: re-validate `CANONICAL`/`EXPECTED_CHECKS` against the new
shape, then add the revision to the accepted set.

Bookkeeping wording (tester): the `import_runs` column is **`batch`** (not
`batch_id`; `batch_id` is only the manifest.json key). `import_runs.notes`
holds only the LAST run of the batch — an `both` pass overwrites it with the
second order — while the full per-run history (timings, checks, latencies) is
in `work/load_timings_<order>.json` / `work/load_checks_<order>.json`; a
`--verify-only` run writes `work/load_checks_verify.json` (no timings — it
loads nothing).

## Gotchas encoded in the code

* **`nutrition_data_per='serving'` is accepted**: the Parquet `"100g"` column is
  upstream-normalized per 100 g (ground-truthed against 16 live OFF API products
  on 2026-12-16, all match within rounding).
* **kcal=0 is legitimate** (waters/teas) but only when every macro is 0 too.
* **NULL convention**: CSVs use empty string as NULL (`COPY ... NULL ''`).
* **The swap manages no views anymore** — it used to drop and recreate the
  `foods_legacy` compat bridge (views bind table OIDs, so a renamed live table
  would otherwise leave a view silently reading the old rows). The bridge was
  retired in P3b by migration 0008, so that step is gone.
* **FKs are added post-swap** for the same OID-binding reason.
* `main_countries_tags` is empty across the whole dump — primary market comes
  from facet hits first, then EAN priority (`ean_prefixes.csv`).
* **GTIN width is normalized before EAN prefix matching** (01_slice): a
  14-digit GTIN-14 loses its leading packaging indicator digit, a 12-digit
  UPC-A is matched as its 0-prefixed GTIN-13 equivalent. Prefixes are read
  from the normalized key, so a 590-prefaced GTIN-14 lands PL instead of GB
  and UPC-A codes reach the US/CA band.
* **Junk barcodes die in validation** (02_normalize, reason `junk_code`):
  all-zero codes and codes with fewer than 8 significant digits once leading
  zeros (padding) are stripped — e.g. `00000000`, `000000000063`. Trailing
  zeros stay significant, so real EAN-8s survive.
* **Dedupe ties are fully broken**: scans → popularity_key → rev →
  last_modified_t, so the winner of a duplicate-code group cannot flip
  between runs.
* **`nul_mutations`** in normalize_stats/manifest counts every `nul_free()`
  call that stripped a 0x00 (call-site count, not distinct rows) — the
  sanitizer never runs silently.
* **Selected images need their own rev** (P2 close-out): the CDN serves
  `front_*`/`nutrition_*`/... only as `<key>.<rev>.<size>.jpg` — the rev is
  PER-IMAGE (`images[].rev`, sliced as `r`), not the product `rev`, and the
  rev-less URL 404s. 02_normalize emits `origin_data.image_files`
  `[{key, rev}]` beside `image_keys` (which stays the cheap gate); the server
  renders the frozen `image_urls` slot map from it (docs/STACK.md §4).
* **Alias emission is two-phase** (P4a): the streaming pass writes
  `work/search_aliases_raw.csv` (debug artifact, includes popularity); the
  duckdb per-(lang, term) top-K pass writes the FINAL `work/search_aliases.csv`
  that `05_load` copies and `manifest.rows_aliases` counts. Never load the
  raw file.
* **A rule-change re-run of the SAME dump keeps the batch id**
  (`off-<sha8>-<date>` names the DUMP, not the rule set; pass `--date` of
  the original run). The `import_runs` row is then UPDATED in place by
  `05_load --force` (`notes` keeps the last run — per-run history is
  work/load_timings_*.json). Deliberate collision handling of the close-out
  re-run; a suffixed pseudo-batch was rejected as polluting the id grammar.

## Known-data notes (contract for P2)

* **`xx` is OFF's unknown-language placeholder, NOT a locale.** It appears as
  a product `lang` value and as a resolved `food_texts.lang`; P2 must never
  offer it as a selectable language. The normalize stats split it out:
  `main_lang_resolved` counts only entries that resolved to a REAL language,
  `main_lang_xx` counts those where `lang='xx'` (or was empty) — rows stay,
  only the bookkeeping moved.
* **29,440 products have no text row in their own `main_lang`** — the product
  `lang` column does not guarantee a same-language name entry exists. P2's
  display fallback must resolve via the text rows actually present (en,
  lowest lang), never by assuming main_lang is covered.
* **OFF `lang` tag values include junk** (measured in text_langs_top: `at`,
  `ay`, `gb`, `hk`, `jp`, `mo`, …besides ISO codes). They are kept verbatim
  (provenance), but nothing downstream may treat the lang vocabulary as
  ISO-clean.
* **nutriments `unit` carries both `kJ` and `kj`** spellings for energy;
  01_slice matches on the nutriments `name` (`energy-kcal`/`energy-kj`), not
  the unit string, so the inconsistency is handled upstream of this pipeline.
* **no-name tail count depends on the dump day**: 06_artifacts dropped 411
  no-name rows on 2026-12-15 and 410 on 2026-12-16 — nightly regeneration,
  not a script change.
* **barcode padding is to 13 digits ONLY** (server lookup keys = exact width,
  then zfill(13)): UPC-A rows are STORED 0-padded to 13, EAN-8 stays 8-wide.
  Consequence P2/P3 must state: a row stored at a width the probe list cannot
  reach (e.g. an 11-digit code) is findable at its EXACT scanned width only.
* **Products without a `food_texts` row are invisible by design** (the display
  LATERAL collapses them, like the legacy view): the barcode route answers 404
  `unknown_barcode` for them. P3 must render that as "not in database" — a
  scanned-but-faceless product must never open a half-populated screen.
* **Codes wider than 14 exist in the dump** (P5 finding): ~53k rows carry
  32-digit internal codes (HelloFresh/AH lots). The server's width/junk rules
  already make them barcode- and CDN-invisible (N9/N-6); they remain
  search-visible with `source_id` as stored. Never assume `length(source_id)
  <= 14` in new readers.

## Read-path perf (P2, close-out restatement)

The honest numbers live in docs/STACK.md §6a (verification tester, 4-core
box, 3.3M products): search page-1 endpoint p95 ~80–100ms / SQL p95 ~46ms;
barcode endpoint p95 ~15–20ms / SQL <1ms; deep fallback-chain pages scale
with the candidate count the tail statement sorts (~180ms at 3.3k, ~400ms
at 5.7k, ~1.0s at 23k). At PL-pilot tier-0 volumes deep pages are rare —
the budget holds for the pilot; the escalation levers (partial
`(lang, fold(name))` GIN, materialized market) are documented in plan §8.
The P2-era latencies recorded during implementation did NOT reproduce on
this hardware and were replaced rather than restated.

## Search aliases (P4a)

The tier-0 surface is `fold(food_texts.name)`, so an OFF category word
(`en:dairies` → pl *Nabiał*) was unsearchable unless it literally occurred in
a name ("nabiał finds nothing"). Closed WITHOUT any LLM: migration **0009**
adds `search_aliases(food_id → foods CASCADE, lang, term, kind='category',
UNIQUE(food_id, lang, term))` + a `fold(term)` trigram GIN + a `(lang)` btree,
and 02_normalize emits `search_aliases.csv` from the OFF taxonomy's OFFICIAL
translations (`data/off/categories.txt` — FETCHED input, not in git:
`00b_fetch_taxonomies.sh` downloads it from `openfoodfacts/openfoodfacts-server@<ref>`
and records sha256 + ref in `work/fetch_meta.json`; parsed inside 02 — blocks, synonym
lines, `< ll:` parents, property lines; 9,590 en blocks).

Emission policy (measured on the 2026-12-16 slice):

* **tags**: the 3 leaf-most `en:` categories per product (leaf first, then
  deepest — generic parents like `plant-based-foods-and-beverages` lose the
  slots), junk subtrees (`non-food-products`, `incorrect-product-type`)
  skipped transitively (measured: non-en tags are 56% of distinct tag
  vocabulary but ~1.4% of occurrences — dropped by the en-only rule);
* **languages**: `ALIAS_LANGS = (pl, en)` — the vocabulary the server can
  actually route today (`PREFERENCE_ENUMS` is en|pl; an alias row in a
  language no user preference can hold is dead weight). The 21-market full
  language set measured 9.2M rows at cap 6; {pl,en} x 3 tags x cap 4 is the
  per-PRODUCT policy. Launching a market = add the language + refresh (see
  the P5 checklist — deliberately one commit);
* **per-TERM cap (the budget lever)**: emission is two-phase — the stream
  writes `search_aliases_raw.csv` (rows + popularity), then a duckdb pass
  keeps the `ALIAS_TOPK_PER_TERM = 1500` most-scanned products per
  (lang, term). WHY: generic taxonomy words carry 40-78k products each
  (measured: pl 'Słodkie przekąski' 78,575, en 'Biscuits and cakes' 82,219),
  and the tier-0 candidate cost scales with that FAN-OUT, not with the table
  size — uncapped, 'nabiał' searched ~27k candidates and measured 445-520ms
  on the 3.3M clone (profiled). The cap bounds any category query to
  (matching terms) x 1500 candidates; a product outside a term's top-K keeps
  all its other alias rows and the full name surface. Final P4a numbers:
  `normalize_stats.json` (`search_aliases`, `alias_cap_dropped`,
  `products_with_pl_aliases`) + the P4a pass record below;
* **guards**: primary synonym only, folded length >= 3, and per-(product,
  lang) name-containment dedupe (a term folded-contained in that language's
  name adds no row the trigram scan cannot already find);
* **order/cap**: (tag specificity, then language) with a per-product cap of 4
  so the cap degrades evenly instead of starving one language;
* `xx` never enters the table (the taxonomy's `xx:` lines are skipped, the
  server never offers `xx` as a language).

Loader: `search_aliases` rides the SAME stage/COPY/swap/FK path as the other
three (05_load refuses a pre-P4a manifest, so a stale work dir must re-run 02
before it can swap — an alias set from a previous batch never survives a
swap silently). Server: aliases are their OWN lazy segment between tier 0 and
the tail (user language only, products with no user-language name match),
ranked by the same tail keys; the tail's NOT EXISTS pair excludes the
user-language surfaces; `total` counts name-any UNION alias-userlang
DISTINCT products on every page (each leg GROUP BY — structurally
product-distinct, P4b-B); P4b token-AND applies to both surfaces alike.
The tier-0-UNION variant was built and MEASURED out of budget (every search
pays the full alias fan-out: clone jogurt 43→179ms, no-match 9→56ms) — the
segment only runs when a page actually reaches past the user-language names.
Ranking nuance, documented in STACK §6a: an alias-only product ranks after
EVERY user-language name match and before any other-language row.
Clone numbers (pre-close-out 2,016,336-alias table, 3.3M products, 4-core
box, SQL-level `search_page` p50/p95): nabiał 77/78ms (the closed hole),
jogurt 100/101, mleko 41, woda 39, twaróg 15/17, no-match 8 (unchanged from
P2's 9), barcode 5 (unchanged); page-straddle stable (nabial page120 ≈
78ms). Common high-fanout tokens keep the documented deep-scale class —
close-out A/B attributes +0.4-0.75s of the fast-path chain `total` to the
alias leg for 60k+-candidate tokens (ser, chocolate, pizza): pilot-shape
queries hold ~≤100ms, that class does NOT and is budgeted as deep-scale
with named levers. FINAL live-DB numbers (post tagifier fix, real reload):
P4a pass record below.

## Translation runner (P4a — channel DECIDED: local ollama `gemma3:4b`)

Owner decision 2026-12-17: backend A (local ollama), model `gemma3:4b`
(~5.8 tok/s steady measured on this box: 4 cores CPU-only, 7.5 GB RAM,
Postgres resident). `03_translate.py` ships built + CALIBRATED but the full
batch has NOT been run by this pass. The hosted path (`--backend openai`)
remains as the pluggable fallback.

```bash
# (0) calibrate — one REAL 10-name batch, prints tokens/tok-s + measured ETA
.venv/bin/python scripts/off/03_translate.py --backend ollama --market PL --smoke

# (0b) inspect without calling (exact prompt + body; key = env-var NAME only)
.venv/bin/python scripts/off/03_translate.py --backend ollama --market PL --limit 5 --dry-run

# (a) PL LAUNCH pass — tail products with >=5 scans (860 names, ~3 h):
.venv/bin/python scripts/off/03_translate.py --backend ollama --market PL --min-scans 5

# (b) FULL overnight pass — every PL-tail name (8,782, ~30 h serial):
.venv/bin/python scripts/off/03_translate.py --backend ollama --market PL

# (c) RESUME AFTER CRASH — re-run the same command; the checkpoint
#     (work/translate_PL_pl.state.json) skips every finished code; outputs are
#     rewritten atomically from state, so no partial CSV ever exists.

# then feed the merge (see "Translation merge" semantics below) + reload:
data/off/venv/bin/python scripts/off/02_normalize.py --force --date <batchdate> \
    --translations data/off/translations_PL.csv          # ~15 min
bash scripts/off/05_load.sh post --force                 # ~25-30 min reload
```

Knobs (all env, defaults baked for this box): `OLLAMA_HOST`
(http://127.0.0.1:11434), `OFF_TRANSLATE_MODEL` (**gemma3:4b**),
`OLLAMA_KEEP_ALIVE` (30m — no model reload between batches),
`OFF_TRANSLATE_NUM_CTX` (2048 — context memory stays inside RAM next to the
3.3 GB model), batch 20, timeout 300 s, **concurrency 1 by design** (parallel
calls just split the same CPU throughput). A faster comparison candidate:
`OFF_TRANSLATE_MODEL=qwen3:1.7b --extra-json '{"think": false}'` —
checkpoint/QA make an abandoned comparison harmless.

**Smoke calibration findings (2026-12-17, owner-relevant):** gemma3:4b at
temperature 0 returned all 10 smoke names VERBATIM against a rules-only
prompt; adding a MUST-translate instruction + one-shot example moved 2/10 to
correct Polish ("Ketchup pomidorowy", "Sól oczyszczona") — the rest still
copy (many German brand-adjacent names). The QA gate CATCHES every copy
(`untranslated` failures in the review file, nothing ships silently), so the
owner's remaining dial is PROMPT QUALITY (more examples / `--batch-size 1` /
temperature), not plumbing. Warm throughput measured 3.0–5.4 tok/s (first
batch includes model load — the ETA lines print both).

Loader side (decided: PIPELINE MERGE, not a post-swap upsert step):
02_normalize consumes the CSV via `--translations data/off/translations_PL.csv`
and emits the rows into `food_texts.csv` with `origin='translated'`. Merge
rule, pinned by tests: **the dump row always wins** — translations only FILL
missing (product, lang) pairs (the tail by definition has no name in the
target language; re-translating over live text would launder model output
into provenance-free rows). The swap then carries everything as one batch —
no second write window, no post-swap step to fail between. A changed
translations file busts the 02 skip-guard by its own sha.

## Market enablement checklist (P5)

Launching a new language/market is deliberately ONE coordinated commit + one
scheduled refresh (data arrives with the next weekly run — never a separate
migration; the P4a "deliberately one commit" decision). Per new language `XX`
(market `CC`), in order:

* **(a) server vocabulary** — `server/app/user_settings.py`
  `PREFERENCE_ENUMS["language"]` += `XX` AND `server/app/models.py`
  `PreferencesIn.language` `Literal[...]` += `XX`. The two are pinned together
  (`test_settings.py` vocabulary-equality test), so a half-edit fails the
  suite. `xx` (OFF's unknown-language placeholder) must NEVER be added
  (README "Known-data notes"). Client mirror: `app/lib/domain/models/
  user_preferences.dart` `allowedLanguages` (one-line, same commit).
* **(b) D4 market map** — `server/app/off_rules.py` `LANG_MARKET` already
  pairs pl/de/fr/es/it/uk/pt/nl/sv/da/fi/no/nb with their markets; a market
  whose language is missing gets a one-line entry (or ZERO-code deployment via
  the `LANG_MARKET_MAP` JSON env — `config.py`; an explicit `null` REMOVES a
  pairing). `en` stays ABSENT by design (world ranking, no single boost).
* **(c) alias data — already free**: the taxonomy arrives fully translated via
  `00b_fetch_taxonomies.sh` (`categories.txt` carries every language), so
  enabling `XX` aliases = add `XX` to `02_normalize.py` `ALIAS_LANGS`; the
  NEXT refresh emits the rows (no fetch change). Budget check before launch:
  (pl,en) at cap 1500 = 2.04M rows / 299 MB + 59 MB GIN on this box; each
  additional language measured ~+0.6–0.9M rows — `ALIAS_TOPK_PER_TERM` is the
  per-term fan-out lever, NOT the table size (README "per-TERM cap").
* **(d) OPTIONAL tail-translation pass** — `03_translate.py --market CC
  [--min-scans 5]` then `02_normalize.py --translations …` (runner is built +
  calibrated; the OWNER SKIPPED full passes at P4a/P5 — a market launches
  fine WITHOUT it: display falls back through the language-tier chain and
  names are identifiers).
* **(e) rollout order** (data/off/REPORT.md "Global rollout", §12 of the plan
  research — market sizes are import-ready products):

  | tier | markets | note |
  |---|---|---|
  | pilot | PL | live (pilot tier-0 budgets met, P4b record) |
  | wave 2 | FR (872k) → DE (232k) → UK (147k) → US (840k) | FR/DE names 95 %/81 % covered; US piggybacks the existing `en` surface (no new language at all — (a)–(c) free), UK wants the taxonomy `en_GB`? OFF uses one `en` — UK rides US's alias set, market rows separate |
  | wave 3 | ES (256k) → IT (213k) → NL (62k) → BE (81k) | NL taxonomy 4.8k entries; BE shares fr/nl |
  | wave 4 | Nordics (SE 25k / NO 21k / DK 20k / FI 19.5k) → CH (86k) → CA (111k) → AU (67k) → JP (43k) | smallest tails first; JP needs the alias-language question answered (ja names fold into trigrams fine, taxonomy ja coverage unmeasured) |

* **(f) client hint strings are language-agnostic**: the P5 min-3 notice
  ("Type at least 3 letters to search.") speaks about letter COUNT, not a
  locale, and the display fallback chain (user lang → main → any → xx) is
  data-driven — nothing to translate per market (no l10n in the app yet —
  all UI strings are English by current reality).

Verified NON-blockers (checked at P5, this is why one commit suffices):

* **Image keys' language suffixes**: the pipeline whitelist matches PREFIXES
  (`front_*` etc.), so `front_fr`/`front_de` selected images already flow
  through — one caveat: `pick_image_files` sorts by KEY, and the server's
  `image_urls` takes the FIRST entry per prefix, i.e. the alphabetically
  earliest language wins (`front_en` before `front_pl`) — language-blind by
  construction, already true for the PL pilot, and NOT a launch blocker (the
  per-user language preference has no image-slot surface in the contract —
  STACK §4). If a market ever needs "front_XX preferred", that is a read-path
  ticket, not a data one.
* **Barcode market variants**: the world slice already tags ALL 21 markets in
  `ean_prefixes.csv` — `dietapp_off_dev` carries 4,781,303 product_markets
  rows across those ISOS at the current batch; enabling a market reads
  existing rows (`product_markets` boost = query-time predicate only). A
  market NOT in `ean_prefixes.csv` needs one CSV line + refresh (facet ∪ EAN
  rule picks it up), still no code.
* **Server read path**: language is a bind parameter everywhere (`lang_tier_sql`
  binds it; aliases filter on it); no per-language SQL/index exists — the
  single trigram GINs serve every language (fold() unaccent rule).
* **Scan-miss derivation**: `derived_market` comes from the user language via
  the same LANG_MARKET map (b).

## Follow-ups (P4 list — P5 status inline)

* **Category-word search hole**: CLOSED at P4a by the alias stage above
  (migration 0009 + taxonomy-seeded `search_aliases` — the facet-GIN
  alternative was rejected: it re-derives nothing the taxonomy does not
  already give as text, and cannot carry per-language terms). Remaining P4b
  work: extend `ALIAS_LANGS` + `PREFERENCE_ENUMS` per market launch (one
  coordinated commit each — see the **Market enablement checklist** above;
  CLOSED at P5 as a documented checklist) and run the owner-decided
  translation channel through `03_translate.py` (owner decision P5: runner
  stays available-but-unused).
* ~~**P5 CLIENT: search type-ahead MIN LENGTH 3**~~ — **DONE at P5**:
  `FoodSearchController.isSearchable` (min 3 letters AND trigram-capable run;
  the server contract, STACK §4) gates both surfaces (log-meal panel +
  recipe picker), `SearchMinLengthNotice` explains inline (English copy —
  language-agnostic wording), and the "Nothing found" state can only appear
  after a query that ACTUALLY fired. Pinned: `food_search_test.dart`
  (debounce+gate), `search_polish_test.dart` (trigram-less + empty-state
  lie guard), `recipe_editor_test.dart` (picker shares the gate).
* ~~**PREFERENCE_ENUMS language vocabulary extension per market launch**~~ —
  documented as checklist item (a) above; `xx` must NEVER be added.
* ~~**P4b TRANSLATION pass (owner-triggered)**~~ — owner decision stands
  (P5): built + calibrated, NOT run; the checklist marks step (d) OPTIONAL.
* 06_artifacts' `image_keys` column still lists keys WITHOUT rev (research
  artifact, not the load path) — stays parked; rev it together with any
  future tail-pipeline image need. (The tail_market EAN rule was fixed at P5,
  see "Cleanup".)
* ~~`07_prune_misses.sh` cron scheduling — P5 (unchanged)~~ — **DONE**: it is
  the last stage of `run_refresh.sh` against the loaded target.

## P5 checklist (closure record)

* ~~**`pg_get_viewdef` recreate-fidelity test for the 0008 downgrade**~~ —
  **IMPLEMENTED**: `test_off_foods_schema.py` 5b/6c captures
  `pg_get_viewdef(foods_legacy)` while the probe DB sits at 0007 (fresh
  0007-upgrade parse) and again after `downgrade 0007` (0008's RECREATED
  view), whitespace-normalized. Semantic comparison — catches drift the
  textual pin (`_sql_literal` source equality) normalizes away. Both pins
  now cover the pair (source text AND stored parse).
* **Coordinated-edit caveat on applied migrations** (why the textual pin is
  what it is): the 0007/0008 view texts are an already-APPLIED pair — a
  docstring-only edit after application is safe (P4a did one; alembic NEVER
  compares revision scripts to applied state — no script-hash mechanism
  exists — but `upgrade`/`downgrade` EXECUTES the current file, so a future
  0008 downgrade runs the edited source), but touching either view/index SQL
  would need the MIRROR edit in the other file (the pin enforces the source
  pair) while already-migrated databases keep the definition as originally
  executed — source and stored `pg_get_viewdef` would silently drift (the
  new 5b/6c comparison catches exactly that on FRESH runs). Treat applied
  migration bodies as immutable; changes to schema objects belong in a NEW
  revision.
* ~~**PREFERENCE_ENUMS language extension per market launch**~~ — promoted
  into the Market enablement checklist (a); still one deliberate commit per
  market, never a migration.
* ~~07_prune_misses cron scheduling; P5 production merge~~ — **BOTH DONE**:
  the merge is `--merge-existing` (see "Merge-existing mode"); the refusal
  stays ACTIVE without the flag; the schedule is `run_refresh.sh` (see
  "Scheduler").

## P4a pass record (real numbers, 2026-12-17)

* Taxonomy parse: 9,590 en blocks → 13,780 slugs (synonyms); M2: a missing
  junk-subtree root now DIES with words. FINAL numbers (after the close-out
  M1 tagifier fix + real 02→05 re-reload): raw 5,705,926 rows →
  per-(lang, term) top-K=1500 cap → **2,036,815 rows** (3,669,111 dropped,
  cap pass 5.6s) — en 1,440,421 / pl 596,394; **870,433 products** carry
  >=1 alias, **466,123** carry >=1 PL alias. Live `dietapp_off_dev`
  post-swap: table 299 MB, GIN 59 MB, verify parity all-True, alias probe
  p95 14.7ms @3,000 rows, orphans 0.
* M1 tagifier close-out (the sheep story): `category_slug` folds accents
  BEFORE the non-alnum collapse and maps apostrophes to HYPHENS — the
  dump's own `en:sheep-s-milk-cheeses` (for taxonomy line "sheep's-milk
  cheeses", 3,292 products) proves OFF's rule; the pre-fix slug dropped
  apostrophs ('sheeps-…') and matched nothing. Isolated-workdir delta
  measurement: 2,016,336 → 2,036,815 rows (+20,479), PL-product coverage
  463,194 → 466,123 (+2,929); count CHANGED ⇒ the mandated REAL 02→05
  post-order re-run against `dietapp_off_dev` was performed and re-verified
  (this section's numbers are from it). Drift counter `taxonomy_miss`
  (en-tags the taxonomy lacks): 30,006 distinct / 191,350 rows — legacy
  junk dominates ('groceries' 48,048, 'undefined' 18,057, capitalized
  'Groceries' 6,666): expected unmappable history, now loud, never silent.
* Clone E2E (`CREATE DATABASE dietapp_p4a_bench TEMPLATE dietapp_off_dev`
  → 0009 → COPY → index rebuild → measure → DROP): COPY 94s,
  `search_page` SQL p50/p95: nabial 77/78, jogurt 100/101, mleko 41,
  woda 39, twarog 15/17, no-match 8, pizza 352/447, en yogurt 555/583,
  barcode 5. (The UNCAPPED 5.7M-alias table measured 445-520ms for
  category words — the top-K cap is what bought the budget.)
* A/B attribution, LIVE DB, P2 names-only statement vs shipped chain
  (same box, medians of 9): nabial 2.9→70.6 (+68), jogurt 55→118 (+63),
  kawa 52→64 (+12), no-match 38→50 (+13), **ser 348→789 (+441)**,
  **en chocolate 1540→2288 (+748)** — high-cardinality common tokens pay
  the alias leg of the fast-path chain `total` ON TOP of their pre-existing
  deep-scale cost. Tester-measured hotspots reproduce: page-1 `ser` ~790ms,
  `chocolate` 1176–2288 (cold variance), first-hit `ser` 847ms, straddle
  pages ~330ms. **Budget honesty (replaces any blanket '≤~100ms' claim):
  ≤~100ms holds for PILOT-SHAPE page-1 queries** (user-language names fill
  the page at ordinary food-word cardinality: nabial 70, jogurt ~100-110,
  mleko 41, twarog 15, no-match 8 — zero alias tax, the segment never
  runs); 60k+-candidate tokens are the documented deep-scale class whose
  A/B-attributed tax is +0.4-0.75s. Trigramless patterns ('ab', '---',
  '!!!') gate the alias surface OFF entirely (close-out 9a; the pre-P4a
  name-side degenerate scans — the 17s '---' class — remain the documented
  known-class tail). Escalation levers if hot: per-term pre-aggregated
  counts, partial (lang, fold(term)) GIN, total-lazy paging (plan §8;
  none built).
* Shape decision evidence (SQL, capped): tier-0 UNION vs segment —
  jogurt 179→100ms, no-match 56→8ms, nabial ~same 80ms; the segment won,
  name-sufficient searches never touch aliases.
* LIVE `dietapp_off_dev` after the close-out 02→05 re-reload (0009,
  post-order swap, LOAD_OK rc=0, all parity gates True): SQL-level
  `search_page` p50/p95 nabial 70/72, jogurt 99/110, no-match 8/8, barcode
  3. ENDPOINT-level (bare uvicorn :8099 → dev DB; warm pass, 12-run
  windows): nabiał/nabial page1 p95 **74–83ms** (cold first hit ~0.9s,
  same known plan-warmup class as P2), page4 84ms, jogurt 104/112, mleko
  45/56, woda 62/64, twaróg 41/55, no-match 11-16ms (P2: unchanged —
  segment never runs), pizza 415/438 (pre-existing deep-scale class,
  A/B-attributed above). `--verify-only` re-run wrote
  `work/load_checks_verify.json`: alias probes green
  (alias_common_candidates p95 14.7ms @3,000 rows), orphans 0, index/check
  parity all True. B1 regression (`calorie-filtered page past an exhausted
  alias segment`) red-tested against the buggy bind, green after the fix,
  and the generic text-vs-bind positional replay now covers ALL SIX chain
  statements structurally (negative control: re-injecting the swap fails
  the pin).

* Translation smoke (ollama gemma3:4b, the only backend calls of this
  pass): cold 106.7s/10 names (model load; 2.1 tok/s), warm 41.2s
  (5.4 tok/s); contention runs 78.9s/124.5s (3.0/2.7 tok/s) — printed
  honestly. CALIBRATION ARC: rules-only prompt → 10/10 VERBATIM copies
  (all flagged `untranslated`, none shippable); +MUST-translate/one answer
  example → model EXAMPLE-LEAKED its answer into an unrelated row (QA
  caught it as brand_lost) → final prompt: structure-only example, reply
  items must echo the source name (`name_mismatch` reject), `cross_row_leak`
  reject added; result **10/10 real translations** ("Milka Czekolada Alpine
  z Mlekiem", "Mielone Orzechy Laskowe", "Mini Czekoladki Kokosowe i
  Czekoladowe"), brands intact, zero echo mismatches, zero leaks. Model
  quality slips remain (gender: "Czerwony Pasta Curry", "Jodowany Sól") —
  visible in review files, owner's dial before the ~3h (launch, 860 names)
  / ~30h (full, 8,782) overnight pass. NO translations_<market>.csv was
  produced (full pass owner-run).

## P4b second fix round (close-out A-F, 2026-12-17)

All replayed on `dietapp_p4b_kpi` (CREATE DATABASE … TEMPLATE of the
fingerprint-verified live dev DB; live first re-fingerprinted: counts,
first-100k md5s, nabial=2,997 all matched my post-reload record — the
tester's restore was clean), endpoint-level (uvicorn :8123), then the
clone was DROPPED. No data reload was needed (no emission change), and
none was run.

* **A (zero-trigram short-circuit)**: '---' 18,337→3.7ms, '!!!' 17,696→3.7,
  '-!_.' 17,460→3.5, 'ze' 6,496→3.4, 'la' 8,817→3.5, 'a' 14,188→3.5,
  'ła' 7,999→3.5, '..' 5,846→4.5 — all total 0 (<150ms claim met by three
  orders of magnitude). 2-char queries return EMPTY by contract;
  type-ahead min-3 added to the P5 client follow-ups + STACK §4.
* **B (structural product-distinct totals)**: every `_count_all` leg now
  carries its own GROUP BY food_id (the old single-leg form counted
  TEXT rows — measured on the clone, fold(name) LIKE '%ze%' spans 84,297
  text rows but 76,871 distinct products: a path-dependent 7,426-row
  inflation whenever that leg answered alone; now distinctness is
  structural on every path); pinned by
  `test_chain_total_is_structurally_product_distinct` +
  multi-lang fixtures.
* **Positional bind audit (B1-class)**: the runtime capture test
  (`test_statement_placeholder_bind_parity`) classifies every `%s` of
  every executed statement by its SQL operator and asserts the bound
  value's TYPE/shape at each position — negative-controlled by
  re-injecting the B1 swap (test goes red; green after restore). All six
  chain statements + _fold_and_context + _fetch_items pass.
* **C/D (taxonomy fetch trust model)**: first-ever successful download
  records `source: "downloaded"` (D — was `existing-unrecorded`); remote
  unreachable + local present records `needs_reverify: true` (shape gate
  pass = "local-unverified", fail adds "shape_failed") and LATER RUNS
  REFUSE TO SKIP until a download verifies (C); `OFF_TAXO_BASE_URL` +
  `OFF_TAXO_DIR` envs make it testable — 17-assertion behavior suite
  `scripts/off/test_taxonomies_behaviour.sh` (T1-T5, file:// origin) green;
  live meta re-recorded clean (all five `downloaded-match`, shas equal to
  the pipeline inputs, needs_reverify false).
* **Token-AND (lever 5)**: KPI bigram subset 117 queries (tester harness,
  same clone+port): total<5 18→12 (6 recovered incl. BOTH named zero-hits:
  '100 pomarańcza' 0→34, 'czekoladowo orzechowy' 0→9), p50 54→30ms,
  p95 356→188ms, max 1142→554ms; order-reversal id-set equality holds
  except two top-10 WINDOW differences from tie-band reordering under
  different similarity strings (documented: rank key = full folded query;
  the AND itself is order-free). Single-word queries: totals byte-stable
  (nabial 2,997 / jogurt 11,864 / mleko 5,723 / twarog 333 / pizza
  27,820), p50/p95 within noise of the pre-round figures (jogurt-class
  108/124 vs 99/110; nabial 79/83 vs 77/78; pizza 426/435 vs 409/438).
  Remaining 12 sub-5 bigrams are genuine catalog sparsity (e.g.
  'choco bollz'), not matcher misses.
* **E (empty numeric filters)**: `minCalories=&maxCalories=` → 200 as
  absent (the coercion must live INSIDE the Annotated type — a
  `Query(allow_inf_nan=False)` kwarg silently preempts Annotated
  validators; models.py documents the trap); 'abc'/NaN/1e400 still 422.
* **F (failure-row dedupe)**: a reply item rejected by `name_mismatch`/
  `cross_row_leak` no longer also gets `missing_code` (first-reject wins);
  pruned in state + outputs.

## P5 pass record (production readiness, 2026-12-17)

Everything below ran against `dietapp_off_dev` + scratch clones; the app DB
(`dietapp`, @0006) and nextcloud were NOT touched (verified again after the
pass: revision 0006 + the P4-era row counts unchanged).

**Merge-existing unit/integration matrix** (all green, `server` suite):

| pin | where |
|---|---|
| refusal message + zero writes (unit) | `test_off_normalize.test_preflight_refuses_non_off_target` |
| refusal merge-flag lift (unit, incl. N5 residue rides) | `test_off_normalize.test_preflight_merge_flag_lifts_only_the_refusal` |
| refusal end-to-end (real DB, FDC-seeded target, zero debris) | `test_off_merge.test_refusal_without_flag_survives_end_to_end` |
| carry fdc/custom (+alias/market children, origin_data verbatim) + re-key above the stage range + no id collisions | `test_off_merge.test_merge_existing_carries_preserves_and_reanchors` |
| recipe re-anchor onto the id-SHIFTED batch (old id reused by a DIFFERENT product — the B1 scenario, now impossible) + vanished-but-referenced OFF product carried | same test, batch B |
| display-rule parity + FDC wire shape (`fdc_id` INT through `app.foods.search_page`) + recipe COUNT | same test |
| re-run idempotence (no-force skip, `--force` byte-identical ids, `--index-order pre` reload) | same test |
| `--verify-only` parity green with carry rows | same test |
| empty target + merge == plain swap (first-deploy path) | `test_off_merge.test_merge_flag_on_empty_target_is_the_plain_swap` |
| `pg_get_viewdef` recreate fidelity (0008 downgrade vs 0007 stored parse, probe DB) | `test_off_foods_schema` 5b/6c (closes the P4 checklist item) |

**Dress rehearsal** (`dietapp_p5_dress` = `CREATE DATABASE … TEMPLATE
dietapp_off_dev`, FDC fixture via `scripts/import_foods.py` (6 products,
en+pl), 1 custom, 1 phantom OFF product absent from the stage, 6-line recipe
over all classes, same real 3,315,834-row stage re-COPYed, `--merge-existing
--force`): the FULL contract re-verified at scale (`/tmp/opencode/p5/dress_post.py`,
36 checks green: rows verbatim incl. carried `created_at`, recipe lines, no
dangling refs, no id collisions, search/barcode domain routes, import_runs
merge counters {preserved_fdc 6, preserved_custom 1, carried_off_vanished 1,
reanchored_off 2, recipe_lines 2-moved/6-matched}). Timings:

| phase | plain post (P4a real load) | dress merge | note |
|---|---|---|---|
| COPY (4 stages) | 150.8 s | 151.9 s | unchanged (CSV-bound) |
| swap txn | 11.6 s | **97.1 s** | the WRITE-block window, end to end: reanchor_map 16.7 + carry_map 35.6 + carry inserts/counts ~20 (3.3M stage scans) + rename/setval/remap ~25 — and the rename part runs under ACCESS EXCLUSIVE, so food READS queue for ≈25 s too (plan a ~2 min degraded window; remap itself 0.00 s, set-based, 6 rows matched / 2 moved) |
| live indexes (post order) | 117.0 s | 138.6 s | cache-state noise, +8 rows — NOT merge cost |
| FKs + VACUUM + drop_old | 22.2 s | 10.1 s | |
| stage sum / wall | 301.7 s | 397.6 s / **7:24 wall** | incl. post-load probes; fetch ~3 h dominates — weekly cadence stays right |

Swap-window optimization headroom (not needed at pilot scale, recorded):
the 35.6 s carry_map scan is a semi-join over the OLD live foods; precomputing
`max(id)`/referenced-sets before `BEGIN` (they are stable under the SRE lock)
would shrink the blocking part to seconds.

**Chain smoke** (`run_refresh.sh --skip-fetch` against `dietapp_off_dev`):
provision→migrate no-op green, 01/02 skip on unchanged inputs (guards work),
05 skips the already-swapped batch, 06 real re-run (45 s; tail counts match
the P4a record: 8,793 rows = 8,782 DISTINCT NAMES on the same dump — the P4
number was names, not rows), 07 prune green (0 rows @90d). Flock: a second
concurrent invocation exited 75 `REFRESH_BUSY` while the first ran (observed
live). Log: `data/off/work/refresh_20261217_141559.log`.

**06 GTIN carry (P4 follow-up, done)**: tail_market's EAN leg now normalizes
14→13 / 12→13 exactly like 01_slice [MARKETS]. Measured effect on THIS
dump's PL tail: 0 codes are 12/14-wide (181 EAN-8 + 8,611 EAN-13 + one
32-wide, see below) — the fix is a no-op today, correctness for future dumps.

**Known-data finding (new)**: 53,504 live rows carry source_ids WIDER than
14 (32-digit HelloFresh/AH internal codes in the dump's `code` column). The
server is already immune by construction — `normalize_barcode` rejects
>BARCODE_MAX (N9/N-6), `image_base` returns None for >14 — so these rows are
search-visible with a raw `source_id` but barcode- and CDN-invisible. P5
documents it; a junk-width rule in 02 validation is a possible FUTURE ticket
(it would drop ~1.6 % of the batch — an owner-visible change, not a
silent one).

**Client min-3 gate (done, P4-contract closure)**:
`FoodSearchController.isSearchable` (>=3 trimmed chars AND one 3-char
letters/digits run) gates BOTH food-search surfaces; below it the panels
render `SearchMinLengthNotice` ("Type at least 3 letters to search.") and the
network never sees the query; "Nothing found" can only follow a real search.
Tests: `food_search_test` (gate+debounce rewritten), `search_polish_test`
(trigram-less never-fires + empty-state lie guard), `recipe_editor_test`
(picker shares the gate); suite 630 passed / analyze 0 warnings.

## P5 final fix round (review close-out, 2026-12-17)

* **B1 doc truth**: every "seconds" claim about the merge swap window is
  replaced by the MEASURED numbers (05_load.py §0 + the swap comment, README
  merge bullets + RUNBOOK): writes blocked for the whole swap txn (~97 s at
  3.3M dress — plan ~1.5–2 min) and ~25 s of it (the rename phase, ACCESS
  EXCLUSIVE) additionally queues READS on the swapped tables.
* **N1**: `LOCK TABLE recipe_ingredients, foods` — the referencing table
  FIRST matches the app's recipe-line INSERT lock order, so the swap QUEUES
  behind an in-flight insert instead of deadlocking against it (comment in
  05_load.py explains why the order matters).
* **N2**: `verify_carry_inside_swap` now also GATES the carried-child counts:
  per table (food_texts / product_markets / search_aliases) rows in `*_old`
  for the carry map == rows under the mapped ids in the swapped tables == the
  recorded `carried_*_rows`; mismatch ROLLS THE SWAP BACK. Recorded in
  `notes.merge.carry_child_counts`; pinned by the gen-C assertions in
  `test_off_merge.py`.
* **N3**: the refusal message is now TRUE: "refusing to swap over non-off
  data without --merge-existing; see scripts/off/README.md §Merge-existing
  mode (…; nothing was changed)" — both pins (test_off_normalize,
  test_off_merge) moved together.
* **N5 (secret-free argv)**: `run_refresh.sh` exports the standard libpq
  environment (PGHOST/PGPORT/PGUSER/PGPASSWORD — a PGPASSFILE works too since
  nothing but the environment is consulted) and EVERY child connects from it:
  05_load.py `--dsn` became optional (empty = libpq env), 07 accepts
  `--dsn -` (inherit the env) and hands the URL to its python worker through
  `DIETAPP_PRUNE_DSN` instead of argv. Verified by a `ps -eo pid,args` sweep
  sampled every 0.15 s across a real `--skip-fetch` full-merge run on the
  `dietapp_p5_n5` clone: **0 hits of `postgresql://`** in any child cmdline
  while 05 (COPY+merge swap), 06 and 07 ran.
* **N6**: the lock fd 9 is closed for every child (`stage … 9>&-`, `9>&-` on
  the tee process substitution and the migrate python), so the flock can
  never be outheld by a straggler past the script's own lifetime.
* **Permanent 3-generation trace**:
  `test_merge_recarries_across_generations_and_evicts_when_unreferenced`
  (scratch DB): generation C re-merges with the phantom STILL referenced →
  re-carried (row + display name + child counts verified in-txn), recipe
  line keeps following it; then the line is removed and generation D loads →
  the phantom is EVICTED (unreferenced vanished rows are replaced, per the
  design). FDC/custom survival asserted across both. (Chain side-observation,
  recorded: on the N5 chain clone the merge swap costs ~50 s even with an
  EMPTY carry map — the map queries still scan the 3.3M live table once;
  non-empty carry ~97 s. The optimization headroom above covers both.)
* **CI lint (app)**: `scan_provider.dart` used an initializing formal
  (`this.initial`, defaulted `const ScanState()`) — the last non-artifact
  analyze issue. Local toolchain now reports 77 issues, ALL
  `deprecated_member_use` infos for the `package:flutter/material.dart`
  re-export itself (3.50-vs-3.47 artifact): plain `flutter analyze` exits 1
  on THOSE ONLY, `--no-fatal-infos` exits 0; documented in app/README §Tests.
* **N4 note**: STACK §4 records the client/server trigram-class gap — the
  client gate accepts letters/digits of ANY script (`\p{L}\p{N}`), the server
  class is folded ASCII `[a-z0-9]{3,}`, so purely non-Latin queries are
  fire-then-empty (ms-cheap by the short-circuit; no client change).

## Measurements (P1 deliverable)

`work/slice_stats.json` (funnel + per-statement timings),
`work/normalize_stats.json` (feature counts; P4a: alias + translation-merge
counters incl. per-language emission and `taxonomy_slugs`),
`work/load_timings_*.json`, `work/load_checks_*.json` (latencies p50/p95,
sizes, parity; `--verify-only` writes `load_checks_verify.json`) — summarized in
the P1 report.

## History / work-dir leftovers (intentional)

* `work/load_checks_pre.json` / `work/load_timings_pre.json` (2026-12-16): the
  P1 `both` benchmark's `pre` pass — kept as the evidence behind the
  index-order decision ("both must use --recreate"); never regenerated unless
  a fresh `both` is run.
* `work/load_timings_dress.json` / `load_checks_dress.json` (2026-12-17): the
  P5 dress-rehearsal merge load ("P5 pass record").
* `data/off/work_p3b/` — P3b's isolated re-run work dir; history only (its
  manifest predates the P4a alias regeneration).
* `work/rerun_p1_closeout.log` — P1 closeout console capture.
* `work/refresh_<ts>.log` — one per `run_refresh.sh` tick; the chain never
  self-cleans (the disk guard is the backstop if they ever pile up).

Scratch DATABASES created by the P5 pass — `dietapp_p5_merge_<pid>`,
`dietapp_p5_first_<pid>` (test fixtures, module-scoped, dropped in teardown)
and the `dietapp_p5_dress` clone (dropped manually after verification) — are
ALL gone; the app DB (`dietapp`, @0006) and nextcloud were never written.
