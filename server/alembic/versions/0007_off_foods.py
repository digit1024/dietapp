"""OFF foods schema: rebuild ``foods``, add ``food_texts`` / ``product_markets``
/ ``scan_misses`` / ``import_runs`` + the ``foods_legacy`` compat view

Design context: ``docs/STACK.md`` §4 (API contracts) / §6a (schema & read
paths); plan phase P0. NOTE: docstring-only edit applied AFTER this migration
was run — the plan-file reference was repointed to the repo docs; no executable
statement changed and applied databases are unaffected. The single ``foods``
table used to be
a USDA-FDC-shaped row per ``(fdc_id, language)``. From here it is a
source-neutral PRODUCT table (``source``/``source_id``: 'off'+barcode,
'fdc'+fdcId, 'custom'), the per-language texts move to ``food_texts``, and
market membership moves to ``product_markets``. ``scan_misses`` /
``import_runs`` are the offline-pipeline bookkeeping tables (N2 / §4).

Design decisions encoded here (all locked in the plan):

* ``foods`` is rebuilt **in place** (ADD/UPDATE/DROP COLUMN, never rename):
  the bigint ``id`` values survive, so ``recipe_ingredients.food_id`` keeps
  pointing at real rows without the FK ever being touched.
* The old ``(fdc_id, language)`` rows are *translations of one product*:
  rows sharing an ``fdc_id`` merge into ONE product (macros from the ``en``
  row, else lowest id) whose ``id`` is the survivor's. Losing ids are
  remapped in ``recipe_ingredients`` before deletion. Real FDC data is
  single-language today, so in practice every row keeps its id.
* ``origin_data`` PRESERVES the legacy jsonb values as stored (a double-encoded
  import row stays double-encoded) so the compat reader keeps its exact
  decode-tolerance; ``portions`` gets the canonical list derived from the
  decoded value via ``app.portions`` (never fabricated grams — an ambiguous
  legacy array degrades to ``[]`` and the raw array stays in ``origin_data``).
* ``foods_legacy`` is the temporary compat VIEW (dropped in P3; RETIRED IN
  P3b BY 0008 — ``0008_drop_foods_legacy`` drops it together with the three
  FDC-only indexes below, after P2 moved every reader off it): exactly ONE
  row per product — the display text row picked with the same deterministic
  rule the downgrade uses below (prefer 'en', else lowest lang) — exposing the
  old column set so ``app/foods.py`` output stays byte-identical while routers
  migrate. Multi-language products therefore appear once (``/foods/{id}`` and
  search agree; per-language reads arrive with P2). It is deliberately
  filtered to ``source = 'fdc'``: legacy endpoints keep FDC-only semantics
  until P2 introduces the OFF-aware search/scan reads. The FDC set is tiny and
  pinned by ``ix_foods_source_fdc``; the 3.4M-row OFF set never enters the
  view. Back-casts of ``fdc_id`` / ``ndb_number`` / ``is_historical_reference``
  are CASE-guarded so one malformed ``origin_data`` blob can never break every
  legacy query.
* Every ``app.foods.SEARCH_FIELDS`` expression stays trigram-indexed:
  ``fold(food_texts.name)`` (0007), plus partial GINs over the two product-
  level ``origin_data`` expressions — they mirror exactly what the view and
  the per-field candidate branches of ``app/foods.py`` filter on, so legacy
  search keeps BitmapOr-style index plans at 3.4M-row OFF scale (measured:
  ~80ms p95 at 7k FDC rows as a single OR across the view; ~10ms per-field
  branch UNION).
* FDC legacy rows receive ``portions`` entries with key ``usda`` (1:1 mapping
  of the old ``foodPortions`` items); the OFF pipeline (P1) adds
  ``100g``/``serving``/``package``. P2/P3 renderers must know both.
* Guards: ``source``/``origin`` vocabularies, ``nutriscore_grade IN (a..f)``
  (turns the 'unknown'-truncation trap into a loud import error), and
  ``source='fdc' => source_id numeric ≤9 digits`` (keeps the view's int
  back-cast — and thus the legacy ``fdc_id`` contract — unconditionally true).
* ``recipe_ingredients.food_id`` finally gets the index 0003 lacked
  (``ix_recipe_ingredients_food``): this revision's UPDATE-remap needs it, and
  every future downgrade's FK check scans it.

OPS RUNBOOK: the transform is per-row Python — a measured ~30–45 s of blocked
food reads at FDC scale (~7k rows ≈ 14–31 s). Deployments should treat the
0007 step as a maintenance window. A set-based rewrite is NOT needed now
(FDC data is small and OFF bulk loads never pass through this transform — P1
COPYs into the final shape and swaps), but it is the escape hatch if any
deployment ever pre-loads a bigger legacy set.
The migration keeps its own post-deploy latency window clean: every GIN is
built AFTER the transform (no bulk-write pending list), and ANALYZE runs at
the end (fresh plans). Measured on 7k rows: worst search p95 ~215ms right
after an index-before-transform ordering vs ~80ms with the current order —
the latter matches the pre-0007 baseline (~78ms).

P1 WINDOW (dev-only OFF loads) — known, accepted, measured: legacy search
branch 1 (app/foods.py) trigram-matches food_texts.name over the NON-partial
ix_food_texts_name_trgm, so its cost scales with the number of OFF text
matches, not just FDC products. Production never carries OFF rows until P2
ships the OFF-aware reader that replaces this path; a P1 bulk load in the dev
window can therefore make common-token legacy queries (e.g. 'jogurt' against
~50k matching OFF names) reach ~200ms p95 — measured on 7k FDC + 500k OFF pad
(507,004 texts): endpoint p95 201ms vs the 79ms quiet-7k baseline, while rare-
token and no-match queries stay unaffected. Re-binding branch 1 to the FDC set
was evaluated and rejected on measurements: an EXISTS semi-join changes
nothing (the food_texts side still drives: 120ms → 112ms), and an FDC-driven
LATERAL probe fixes the padded case (57ms) but regresses EVERY quiet query
(3–37ms → 106–136ms, 7k products probed per query regardless of matches). The
correct fix is P2's OFF-aware reader, not a P0 SQL tweak.

No 17-only features: this runs unchanged on PostgreSQL 16 (the live
deployment) and 17 (local/CI).

Revision ID: 0007
Revises: 0006
Create Date: 2026-12-16
"""

import json

from alembic import op
from sqlalchemy import text

from app.config import get_settings
from app.db import MigrationDataError
from app.portions import canonical_portions, decode_json_value

revision = "0007"
down_revision = "0006"
branch_labels = None
depends_on = None


def _upgrade_preflight(S: str) -> None:
    """Fail with words, before ANY change, on legacy rows the product shape
    cannot carry: ``fdc_id`` must land in ``source_id`` under the
    ``ck_foods_fdc_source_id`` regex (positive, at most 9 digits). A manual
    writer could have put 0, a negative id, or a 10-digit int4 (1000000000..
    2147483647) into the old column; the step-5 CHECK would reject the
    transform's own output mid-migration (transform first, constraint after) —
    loud here instead, and the database stays at 0006. Real USDA ids are < 1e6,
    so this never fires on imported data."""
    bind = op.get_bind()
    bad = bind.execute(text(f'''
        SELECT count(*) FROM "{S}".foods
        WHERE fdc_id <= 0 OR fdc_id > 999999999
    ''')).scalar()
    if bad:
        raise MigrationDataError(
            f"Cannot upgrade 0007: {bad} legacy food row(s) carry an fdc_id\n"
            "outside the positive range the new schema can express (1 ..\n"
            "999999999, the ck_foods_fdc_source_id digit cap). Renumber or\n"
            "delete those rows first, then run the migration again. Nothing\n"
            "was changed; the database stays at 0006."
        )


def _downgrade_preflight(S: str) -> None:
    """Fail with words, not a NOT NULL / FK traceback, on data the old table
    cannot express (rows a manual writer could have created on top of 0007 —
    the scripts and the transform never do):

    (a) ``source='fdc'`` products without any ``food_texts`` row — the legacy
        ``description NOT NULL`` cannot be back-filled for them;
    (b) ``source='fdc'`` rows whose ``source_id`` is not a clean int
        (guarded by ``ck_foods_fdc_source_id`` since this revision, checked
        again here for hand-mended data);
    (c) non-FDC rows still referenced by ``recipe_ingredients`` — step 3 of
        the downgrade deletes OFF/custom products, and the raw FK violation
        that would abort it names no intent. The DELETE stays as a backstop.

    Raising BEFORE any DDL keeps the operator message the only output;
    alembic's transaction would roll the steps back either way.
    """
    bind = op.get_bind()
    missing = bind.execute(text(f'''
        SELECT count(*) FROM "{S}".foods f
        WHERE f.source = 'fdc'
          AND NOT EXISTS (SELECT 1 FROM "{S}".food_texts t WHERE t.food_id = f.id)
    ''')).scalar()
    if missing:
        raise MigrationDataError(
            f"Cannot downgrade 0007: {missing} source='fdc' product(s) in\n"
            f'"{S}".foods have no food_texts row, so the legacy\n'
            "foods.description NOT NULL cannot be rebuilt. Either insert a\n"
            "text row for them (food_id, lang, name) or delete those\n"
            "products, then run the downgrade again. Nothing was changed;\n"
            "the database stays at 0007."
        )
    bad = bind.execute(text(f'''
        SELECT count(*) FROM "{S}".foods
        WHERE source = 'fdc' AND source_id !~ '^[0-9]{{1,9}}$'
    ''')).scalar()
    if bad:
        raise MigrationDataError(
            f"Cannot downgrade 0007: {bad} source='fdc' row(s) carry a\n"
            "source_id that is not a plain positive integer up to 9 digits,\n"
            "so the legacy foods.fdc_id integer NOT NULL cannot be rebuilt.\n"
            "Fix those source_ids (they should hold the numeric FDC id) or\n"
            "delete the rows, then run the downgrade again. Nothing was\n"
            "changed; the database stays at 0007."
        )
    referenced = bind.execute(text(f'''
        SELECT f.id, f.source, f.source_id FROM "{S}".foods f
        WHERE f.source IS DISTINCT FROM 'fdc'
          AND EXISTS (SELECT 1 FROM "{S}".recipe_ingredients ri
                      WHERE ri.food_id = f.id)
        ORDER BY f.id LIMIT 10
    ''')).fetchall()
    if referenced:
        rows = ", ".join(
            f"id={r._mapping['id']} ({r._mapping['source']} "
            f"{r._mapping['source_id']})"
            for r in referenced
        )
        raise MigrationDataError(
            "Cannot downgrade 0007: the legacy FDC-only foods table cannot\n"
            "hold OFF/custom products, and the downgrade would delete them\n"
            f"while recipe_ingredients still reference them: {rows}\n"
            "(first 10). Remove those recipe lines (or export and re-import\n"
            "the affected products afterwards), then run the downgrade\n"
            "again. Nothing was changed; the database stays at 0007."
        )


def _schema() -> str:
    """Same resolution rule as 0001-0006: env.py passes the app schema through
    MigrationContext.opts; validated as a plain SQL identifier by Settings."""
    return op.get_context().opts.get("db_schema") or get_settings().db_schema


# Legacy FDC-only columns moved into foods.origin_data by the transform
# (kept in module scope so upgrade() and downgrade() cannot drift).
_ORIGIN_KEYS = (
    "ndb_number",
    "food_class",
    "food_category",
    "scientific_name",
    "all_nutrients",
    "food_portions",
    "nutrient_conversion_factors",
    "data_type",
    "publication_date",
    "is_historical_reference",
)

# All columns this revision adds to foods; downgrade drops exactly these.
_NEW_COLUMNS = (
    "source",
    "source_id",
    "brands",
    "quantity_g",
    "quantity_raw",
    "fiber",
    "sugar",
    "salt",
    "nutriscore_grade",
    "nova_group",
    "vegan",
    "vegetarian",
    "allergens",
    "stores",
    "categories",
    "portions",
    "image_keys",
    "popularity",
    "completeness",
    "source_rev",
    "source_updated_at",
    "import_batch",
    "origin_data",
)

# The old FDC-shaped columns; upgrade drops them after the transform has
# copied their data (id/calories/protein/carbs/fat/created_at/updated_at stay).
_OLD_COLUMNS = (
    "fdc_id",
    "ndb_number",
    "description",
    "food_class",
    "food_category",
    "scientific_name",
    "language",
    "all_nutrients",
    "food_portions",
    "nutrient_conversion_factors",
    "data_type",
    "publication_date",
    "is_historical_reference",
)


def _display_text_subquery(S: str, column: str) -> str:
    """The product's display text row: 'en' first (it is what the legacy
    single-language table actually held), then lowest lang as a deterministic
    tiebreak. Shared by the downgrade backfill so upgrade and downgrade pick
    the same row."""
    return (
        f"(SELECT t.{column} FROM \"{S}\".food_texts t"
        f" WHERE t.food_id = f.id"
        f" ORDER BY (t.lang = 'en') DESC, t.lang LIMIT 1)"
    )


def _transform_fdc_rows(S: str) -> None:
    """Move every legacy ``(fdc_id, language)`` row into the product shape.

    One UPDATE + one food_texts INSERT per surviving row; loser language-duplicate
    rows get their recipe references remapped and are deleted. op.execute takes
    no bound parameters, so everything user-shaped goes through
    ``op.get_bind().execute`` with named binds.
    """
    bind = op.get_bind()
    rows = bind.execute(text(f'''
        SELECT id, fdc_id, language, description,
               calories, protein, carbs, fat,
               ndb_number, food_class, food_category, scientific_name,
               all_nutrients, food_portions, nutrient_conversion_factors,
               data_type, publication_date, is_historical_reference
        FROM "{S}".foods
        ORDER BY fdc_id, (language <> 'en')::int, id
    ''')).fetchall()

    # Group by fdc_id; the ORDER BY makes group[0] the primary row (en row,
    # else lowest id) whose values describe the merged product.
    groups: dict[int, list] = {}
    for row in rows:
        groups.setdefault(row._mapping["fdc_id"], []).append(row._mapping)

    for fdc_id, group in groups.items():
        primary = group[0]
        survivor = primary["id"]

        # One food_texts row per legacy row: description was language-specific,
        # so each (fdc_id, language) row contributes its own text.
        for legacy in group:
            bind.execute(
                text(
                    f'INSERT INTO "{S}".food_texts (food_id, lang, name)'
                    " VALUES (:food_id, :lang, :name)"
                ),
                {
                    "food_id": survivor,
                    "lang": legacy["language"] or "en",
                    "name": legacy["description"],
                },
            )

        # Merge losers into the survivor: remap recipe ingredient references
        # first (the FK has no cascade), then delete the duplicate rows.
        for legacy in group[1:]:
            bind.execute(
                text(
                    f'UPDATE "{S}".recipe_ingredients'
                    " SET food_id = :survivor WHERE food_id = :loser"
                ),
                {"survivor": survivor, "loser": legacy["id"]},
            )
            bind.execute(
                text(f'DELETE FROM "{S}".foods WHERE id = :loser'),
                {"loser": legacy["id"]},
            )

        # origin_data keeps the primary row's legacy values EXACTLY as stored
        # (a double-encoded JSON string stays a JSON string — the compat reader
        # must decode it the same way it always has).
        origin = {key: primary[key] for key in _ORIGIN_KEYS}
        origin["is_historical_reference"] = bool(origin["is_historical_reference"])
        portions = canonical_portions(decode_json_value(primary["food_portions"]))
        bind.execute(
            text(f'''
                UPDATE "{S}".foods
                   SET source = 'fdc',
                       source_id = :source_id,
                       portions = CAST(:portions AS jsonb),
                       origin_data = CAST(:origin AS jsonb)
                 WHERE id = :survivor
            '''),
            {
                "source_id": str(fdc_id),
                "portions": json.dumps(portions),
                "origin": json.dumps(origin),
                "survivor": survivor,
            },
        )


def upgrade() -> None:
    S = _schema()

    # --- 0. worded preflight on data the product shape cannot express --------
    _upgrade_preflight(S)

    # --- 1. new product columns on foods (nullable until backfilled) --------
    op.execute(f'''
        ALTER TABLE "{S}".foods
            ADD COLUMN source text,
            ADD COLUMN source_id text,
            ADD COLUMN brands text,
            -- parsed net contents in grams/ml; quantity_raw keeps the source
            -- string ('390 g') for transparency when the parse disagrees.
            ADD COLUMN quantity_g numeric,
            ADD COLUMN quantity_raw text,
            -- per 100 g/ml, same convention as calories/protein/carbs/fat.
            ADD COLUMN fiber double precision,
            ADD COLUMN sugar double precision,
            ADD COLUMN salt double precision,
            -- OFF single-letter grade; the importer maps 'unknown' to NULL.
            ADD COLUMN nutriscore_grade char(1),
            ADD COLUMN nova_group integer,
            -- ingredients_analysis_tags (en:vegan / en:vegetarian) resolved.
            ADD COLUMN vegan boolean,
            ADD COLUMN vegetarian boolean,
            -- canonical 'en:' OFF tag lists; text[] keeps NULL-free sets.
            ADD COLUMN allergens text[],
            ADD COLUMN stores text[],
            ADD COLUMN categories text[],
            -- canonical list of {{key,label,grams}} objects (app/portions.py).
            ADD COLUMN portions jsonb,
            -- OFF image keys; URLs are built deterministically (P2/P3).
            ADD COLUMN image_keys text[],
            -- OFF popularity_key is a BIGINT in the Parquet dump.
            ADD COLUMN popularity bigint,
            ADD COLUMN completeness numeric,
            ADD COLUMN source_rev integer,
            ADD COLUMN source_updated_at timestamptz,
            ADD COLUMN import_batch text,
            -- source-specific extras (FDC legacy fields; OFF additive/label
            -- tags etc.). Writer-side convention, never queried hot.
            ADD COLUMN origin_data jsonb
    ''')

    # --- 2. companion tables -------------------------------------------------
    # 0003 left the recipe_ingredients.food_id FK unindexed; this revision's
    # loser-remap UPDATE needs it, and every downgrade's FK integrity check on
    # the foods DELETE scans it. Cheap insurance on a table the recipe reads
    # already fan out of.
    op.execute(
        f'CREATE INDEX ix_recipe_ingredients_food'
        f' ON "{S}".recipe_ingredients (food_id)'
    )

    op.execute(f'''
        CREATE TABLE "{S}".food_texts (
            food_id bigint NOT NULL
                REFERENCES "{S}".foods(id) ON DELETE CASCADE,
            -- resolved real language ('main' is resolved at import time,
            -- fallback 'xx'). NOT NULL DEFAULT 'en' keeps the legacy
            -- foods.language default semantics.
            lang text NOT NULL DEFAULT 'en',
            name text NOT NULL,
            generic_name text,
            ingredients_text text,
            -- provenance of THIS text row (N3: translations land as rows
            -- tagged 'translated', never as a new column).
            origin text NOT NULL DEFAULT 'dump'
                CONSTRAINT ck_food_texts_origin
                CHECK (origin IN ('dump', 'translated', 'manual')),
            CONSTRAINT uq_food_texts_food_id_lang UNIQUE (food_id, lang)
        )
    ''')
    # Display-row pick (en first, then lowest lang) — the exact ORDER BY the
    # foods_legacy view's LATERAL and the downgrade backfill use, so the
    # per-product top-1 collapses to a single forward index descent instead of
    # a top-N sort per probe (legacy ranking joins cost O(matches) of these).
    # Created empty; the transform below maintains it as a normal btree.
    op.execute(
        f'CREATE INDEX ix_food_texts_display_pick ON "{S}".food_texts'
        f" (food_id, (lang = 'en') DESC, lang)"
    )
    # NOTE: ix_food_texts_name_trgm (GIN) is created in step 6, AFTER the
    # data transform. Building it before the bulk text inserts would leave
    # thousands of entries in the GIN pending list — every legacy search then
    # scans that list until autovacuum flushes it (measured: ~60ms of dead
    # latency per query right after a 7k-row migration, exactly the deploy-
    # time window operators hit).

    op.execute(f'''
        CREATE TABLE "{S}".product_markets (
            food_id bigint NOT NULL
                REFERENCES "{S}".foods(id) ON DELETE CASCADE,
            -- ISO country code ('PL', 'DE', …) from countries_tags /
            -- EAN-prefix fallback ('world' rows are simply absent here).
            country text NOT NULL,
            -- the product's primary market (facet winner) — search ranks
            -- is_primary rows first for that market's users.
            is_primary boolean NOT NULL DEFAULT false,
            CONSTRAINT uq_product_markets_food_id_country UNIQUE (food_id, country)
        )
    ''')
    op.execute(f'CREATE INDEX ix_product_markets_country ON "{S}".product_markets (country)')

    # N2: scan-miss log. Aggregated admin-only, 90-day TTL enforced by the
    # P2 retention job (nothing user-visible ever selects it).
    op.execute(f'''
        CREATE TABLE "{S}".scan_misses (
            id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
            code text NOT NULL,
            derived_market text,
            created_at timestamptz NOT NULL DEFAULT now()
        )
    ''')
    op.execute(f'CREATE INDEX ix_scan_misses_code ON "{S}".scan_misses (code)')
    # The P2 90-day TTL job deletes by age: a second index for the purge range
    # scan (N2 retention), not for the aggregate report.
    op.execute(
        f'CREATE INDEX ix_scan_misses_created_at'
        f' ON "{S}".scan_misses (created_at)'
    )

    # §4 pipeline bookkeeping: one row per import batch (full or delta).
    op.execute(f'''
        CREATE TABLE "{S}".import_runs (
            batch text PRIMARY KEY,
            dump_sha text,
            started_at timestamptz NOT NULL DEFAULT now(),
            finished_at timestamptz,
            rows_in bigint,
            rows_ready bigint,
            rows_loaded bigint,
            -- atomic swap actually completed (§4 stage 6).
            swapped boolean NOT NULL DEFAULT false,
            notes text
        )
    ''')

    # --- 3. move the legacy FDC data into the new shape ----------------------
    _transform_fdc_rows(S)

    # --- 4. drop the old columns (data moved in step 3) and their indexes ----
    # idx_foods_language / idx_foods_category and the three GIN trigram indexes
    # are tied to the dropped columns; the UNIQUE(fdc_id, language) identity of
    # a food row is replaced by UNIQUE(source, source_id) + UNIQUE(food_id, lang).
    op.execute(f'DROP INDEX IF EXISTS "{S}".ix_foods_description_trgm')
    op.execute(f'DROP INDEX IF EXISTS "{S}".ix_foods_category_trgm')
    op.execute(f'DROP INDEX IF EXISTS "{S}".ix_foods_scientific_name_trgm')
    op.execute(f'DROP INDEX IF EXISTS "{S}".idx_foods_language')
    op.execute(f'DROP INDEX IF EXISTS "{S}".idx_foods_category')
    op.execute(
        f'ALTER TABLE "{S}".foods'
        " DROP CONSTRAINT IF EXISTS uq_foods_fdc_id_language"
    )
    op.execute(f'''
        ALTER TABLE "{S}".foods
            DROP COLUMN fdc_id,
            DROP COLUMN ndb_number,
            DROP COLUMN description,
            DROP COLUMN food_class,
            DROP COLUMN food_category,
            DROP COLUMN scientific_name,
            DROP COLUMN language,
            DROP COLUMN all_nutrients,
            DROP COLUMN food_portions,
            DROP COLUMN nutrient_conversion_factors,
            DROP COLUMN data_type,
            DROP COLUMN publication_date,
            DROP COLUMN is_historical_reference
    ''')

    # --- 5. identity: (source, source_id) is the natural key -----------------
    # ck_foods_fdc_source_id keeps the foods_legacy int back-cast (and with it
    # the legacy fdc_id contract) unconditionally true for FDC rows: pure
    # digits, at most 9. The cap is deliberately one digit SHORTER than int4's
    # 10-digit maximum (2147483647 is 10 digits): the view's back-cast regex is
    # uncapped ('^[0-9]+$'), so a source_id in 2147483648..9999999999 would
    # pass the CASE and make every legacy read touching that row fail on
    # integer overflow — this CHECK turns the whole band into a loud insert
    # error instead. (10-digit ids up to 2147483647 are legal int4 values;
    # they are rejected here too, since real FDC ids are < 1e6 and one simple
    # rule is the contract.) Rows this CHECK cannot accept are kept out of the
    # transform as well: _upgrade_preflight fails the migration with words
    # before any change if the old table holds fdc_id <= 0 or > 999999999, and
    # both import scripts pass the numeric source_id through the same CHECK.
    # ck_foods_nutriscore_grade pins the OFF vocabulary: char(1) alone already
    # rejects 'unknown' (string-too-right 22001 — verified by the tester), but
    # any other single letter (a stray 'u' from a half-mapped import) would
    # store silently. The CHECK makes the whole grade domain explicit.
    op.execute(f'''
        ALTER TABLE "{S}".foods
            ALTER COLUMN source SET NOT NULL,
            ALTER COLUMN source_id SET NOT NULL,
            ALTER COLUMN portions SET DEFAULT '[]'::jsonb,
            ALTER COLUMN portions SET NOT NULL,
            ALTER COLUMN origin_data SET DEFAULT '{{}}'::jsonb,
            ADD CONSTRAINT ck_foods_source
                CHECK (source IN ('off', 'fdc', 'custom')),
            ADD CONSTRAINT ck_foods_fdc_source_id
                CHECK (source <> 'fdc' OR source_id ~ '^[0-9]{{1,9}}$'),
            ADD CONSTRAINT ck_foods_nutriscore_grade
                CHECK (nutriscore_grade IS NULL
                       OR nutriscore_grade IN ('a', 'b', 'c', 'd', 'e', 'f')),
            ADD CONSTRAINT uq_foods_source_source_id UNIQUE (source, source_id)
    ''')

    # --- 6. indexes for the new access paths (AFTER the data transform: GINs
    #      built over settled data start with an empty pending list) ---------
    # One trigram index on the folded name (fold() is the same IMMUTABLE
    # wrapper 0001 created; lang is filtered at query time — see plan §3).
    op.execute(
        f'CREATE INDEX ix_food_texts_name_trgm ON "{S}".food_texts'
        f' USING gin ("{S}".fold(name) gin_trgm_ops)'
    )
    # Barcode lookup is source='off' AND source_id=$1 (plan §3): the partial
    # index keeps it narrow even with the FDC/custom rows mixed in.
    op.execute(
        f'CREATE INDEX ix_foods_source_id_off ON "{S}".foods (source_id)'
        f" WHERE source = 'off'"
    )
    # The compat view filters on source='fdc'; this partial index bounds the
    # legacy read path to the (small) FDC set even at 3.4M OFF rows.
    op.execute(
        f'CREATE INDEX ix_foods_source_fdc ON "{S}".foods (id)'
        f" WHERE source = 'fdc'"
    )
    # Trigram parity for the other two SEARCH_FIELDS expressions: expression
    # GINs over exactly the strings the foods_legacy view and the per-field
    # candidate branches of app/foods.py filter on
    # (fold(COALESCE(origin_data->>'food_category'|'scientific_name', ''))).
    # Partial on source='fdc': only FDC rows are ever read through the view,
    # so the OFF mass (where categories are a tag array, not a legacy string)
    # neither pays for these indexes nor can match them by accident.
    op.execute(
        f'CREATE INDEX ix_foods_category_legacy_trgm ON "{S}".foods'
        f" USING gin (\"{S}\".fold(COALESCE(origin_data->>'food_category', ''))"
        f" gin_trgm_ops) WHERE source = 'fdc'"
    )
    op.execute(
        f'CREATE INDEX ix_foods_scientific_name_legacy_trgm ON "{S}".foods'
        f" USING gin (\"{S}\".fold(COALESCE(origin_data->>'scientific_name', ''))"
        f" gin_trgm_ops) WHERE source = 'fdc'"
    )
    # idx_foods_calories (0001) survives untouched: the column survives.

    # Fresh statistics right after the bulk rewrite: the first post-deploy
    # queries must not plan against pre-0007 estimates. ANALYZE is
    # transaction-safe (VACUUM is not — autovacuum finishes the dead-tuple
    # cleanup shortly after this migration commits).
    op.execute(f'ANALYZE "{S}".foods')
    op.execute(f'ANALYZE "{S}".food_texts')
    op.execute(f'ANALYZE "{S}".product_markets')

    # --- 7. the foods_legacy compat view (P3 deletes it) ----------------------
    # EXACTLY ONE row per FDC product: the display text row, picked by the same
    # deterministic rule as the downgrade backfill (_display_text_subquery:
    # 'en' first, then lowest lang). Legacy endpoints therefore expose the
    # product's display text row (description + language columns) — per-
    # language reads arrive with P2. Everything else is read back from
    # origin_data. All three back-casts are CASE-guarded (regex / jsonb
    # equality) so no malformed origin_data can turn a legacy read into a 500;
    # ck_foods_fdc_source_id additionally guarantees the fdc_id cast is safe.
    op.execute(f'''
        CREATE VIEW "{S}".foods_legacy AS
        SELECT
            f.id,
            CASE WHEN f.source_id ~ '^[0-9]+$'
                 THEN f.source_id::integer
            END AS fdc_id,
            CASE WHEN (f.origin_data->>'ndb_number') ~ '^-?[0-9]+$'
                 THEN (f.origin_data->>'ndb_number')::integer
            END AS ndb_number,
            t.name AS description,
            f.origin_data->>'food_class' AS food_class,
            f.origin_data->>'food_category' AS food_category,
            f.origin_data->>'scientific_name' AS scientific_name,
            f.calories,
            f.protein,
            f.carbs,
            f.fat,
            f.origin_data->'all_nutrients' AS all_nutrients,
            f.origin_data->'food_portions' AS food_portions,
            f.origin_data->'nutrient_conversion_factors'
                AS nutrient_conversion_factors,
            f.origin_data->>'data_type' AS data_type,
            f.origin_data->>'publication_date' AS publication_date,
            -- jsonb equality instead of a text cast: anything that is not
            -- the literal true decodes as false, exactly like the old
            -- NOT NULL boolean column, and never raises.
            COALESCE(
                f.origin_data->'is_historical_reference' = 'true'::jsonb,
                false
            ) AS is_historical_reference,
            f.created_at,
            f.updated_at,
            t.lang AS language
        FROM "{S}".foods f
        JOIN LATERAL (
            SELECT tt.name, tt.lang
            FROM "{S}".food_texts tt
            WHERE tt.food_id = f.id
            ORDER BY (tt.lang = 'en') DESC, tt.lang
            LIMIT 1
        ) t ON TRUE
        WHERE f.source = 'fdc'
    ''')


def downgrade() -> None:
    S = _schema()

    # 1. Worded preflight failures before ANY change (see _downgrade_preflight).
    _downgrade_preflight(S)

    # 2. The compat view goes next (it depends on both foods and food_texts).
    op.execute(f'DROP VIEW IF EXISTS "{S}".foods_legacy')

    # 3. OFF/custom rows cannot be expressed in the old FDC-only shape; plan
    # P0 explicitly allows dropping them ("does not need to preserve OFF rows
    # added after the upgrade"); recipe references to them were preflighted in
    # step 1, so this DELETE only backstops a concurrent writer.
    #
    # Multi-language products merged by the upgrade come back as one row per
    # text language with FRESH ids and the merged product's (primary row's)
    # macros/origin_data — never exactly the old per-row values for the
    # losers. Single-language round-trips are exact, including ids.
    op.execute(
        f'DELETE FROM "{S}".foods'
        f" WHERE source IS DISTINCT FROM 'fdc'"
    )

    # 4. Re-add the legacy columns nullable, then backfill from origin_data.
    op.execute(f'''
        ALTER TABLE "{S}".foods
            ADD COLUMN fdc_id integer,
            ADD COLUMN ndb_number integer,
            ADD COLUMN description text,
            ADD COLUMN food_class text,
            ADD COLUMN food_category text,
            ADD COLUMN scientific_name text,
            ADD COLUMN language text,
            ADD COLUMN all_nutrients jsonb,
            ADD COLUMN food_portions jsonb,
            ADD COLUMN nutrient_conversion_factors jsonb,
            ADD COLUMN data_type text,
            ADD COLUMN publication_date text,
            ADD COLUMN is_historical_reference boolean
    ''')
    op.execute(f'''
        UPDATE "{S}".foods f SET
            fdc_id = CASE WHEN f.source_id ~ '^[0-9]+$'
                          THEN f.source_id::integer END,
            -- Guarded back-casts, the foods_legacy view's idioms VERBATIM:
            -- one malformed origin_data blob (a manual writer can create them
            -- on top of 0007) must downgrade to NULL/False, never abort the
            -- whole migration with a cast-error traceback.
            ndb_number = CASE WHEN (f.origin_data->>'ndb_number') ~ '^-?[0-9]+$'
                              THEN (f.origin_data->>'ndb_number')::integer END,
            description = {_display_text_subquery(S, "name")},
            food_class = f.origin_data->>'food_class',
            food_category = f.origin_data->>'food_category',
            scientific_name = f.origin_data->>'scientific_name',
            language = {_display_text_subquery(S, "lang")},
            all_nutrients = f.origin_data->'all_nutrients',
            food_portions = f.origin_data->'food_portions',
            nutrient_conversion_factors =
                f.origin_data->'nutrient_conversion_factors',
            data_type = f.origin_data->>'data_type',
            publication_date = f.origin_data->>'publication_date',
            -- jsonb equality (literal true only), same rule as the view: the
            -- old raw ::boolean back-cast additionally accepted the STRING
            -- "true", a semantic drift between the two read paths. The upgrade
            -- transform stores a real JSON boolean, so both rules agree on
            -- every row any script produced.
            is_historical_reference = COALESCE(
                f.origin_data->'is_historical_reference' = 'true'::jsonb, false
            )
    ''')

    # 5. Release the new identity constraints BEFORE re-expanding: the extra
    # language rows have no source/source_id, and re-inserting a product's
    # source pair would violate uq_foods_source_source_id anyway — those
    # columns die with step 8 regardless.
    op.execute(f'DROP INDEX IF EXISTS "{S}".ix_foods_source_id_off')
    op.execute(f'DROP INDEX IF EXISTS "{S}".ix_foods_source_fdc')
    op.execute(f'DROP INDEX IF EXISTS "{S}".ix_foods_category_legacy_trgm')
    op.execute(
        f'DROP INDEX IF EXISTS "{S}".ix_foods_scientific_name_legacy_trgm'
    )
    op.execute(f'''
        ALTER TABLE "{S}".foods
            DROP CONSTRAINT IF EXISTS uq_foods_source_source_id,
            DROP CONSTRAINT IF EXISTS ck_foods_source,
            DROP CONSTRAINT IF EXISTS ck_foods_fdc_source_id,
            DROP CONSTRAINT IF EXISTS ck_foods_nutriscore_grade,
            ALTER COLUMN source DROP NOT NULL,
            ALTER COLUMN source_id DROP NOT NULL,
            ALTER COLUMN portions DROP DEFAULT,
            ALTER COLUMN portions DROP NOT NULL
    ''')

    # 6. Restore the old (fdc_id, language) granularity: one extra row per
    # non-display text row. Surrogate ids are fresh and recipe_ingredients
    # keeps pointing at the display row — the upgrade's merge direction is NOT
    # un-merged per-recipe. Downgrade is an escape hatch, not a time machine.
    op.execute(f'''
        INSERT INTO "{S}".foods (
            fdc_id, ndb_number, description, food_class, food_category,
            scientific_name, language, calories, protein, carbs, fat,
            all_nutrients, food_portions, nutrient_conversion_factors,
            data_type, publication_date, is_historical_reference,
            created_at, updated_at
        )
        SELECT
            f.fdc_id, f.ndb_number, t.name, f.food_class, f.food_category,
            f.scientific_name, t.lang, f.calories, f.protein, f.carbs, f.fat,
            f.all_nutrients, f.food_portions, f.nutrient_conversion_factors,
            f.data_type, f.publication_date, f.is_historical_reference,
            f.created_at, f.updated_at
        FROM "{S}".foods f
        JOIN "{S}".food_texts t ON t.food_id = f.id
        WHERE t.lang <> f.language
    ''')

    # 7. Legacy constraints and indexes (0001 shape).
    op.execute(f'''
        ALTER TABLE "{S}".foods
            ALTER COLUMN fdc_id SET NOT NULL,
            ALTER COLUMN description SET NOT NULL,
            ALTER COLUMN language SET NOT NULL,
            ALTER COLUMN language SET DEFAULT 'en',
            ALTER COLUMN data_type SET DEFAULT 'Foundation',
            ALTER COLUMN is_historical_reference SET NOT NULL,
            ALTER COLUMN is_historical_reference SET DEFAULT false,
            ADD CONSTRAINT uq_foods_fdc_id_language UNIQUE (fdc_id, language)
    ''')
    op.execute(f'CREATE INDEX idx_foods_language ON "{S}".foods (language)')
    op.execute(f'CREATE INDEX idx_foods_category ON "{S}".foods (food_category)')
    op.execute(
        f'CREATE INDEX ix_foods_description_trgm ON "{S}".foods'
        f' USING gin ("{S}".fold(description) gin_trgm_ops)'
    )
    op.execute(
        f'CREATE INDEX ix_foods_category_trgm ON "{S}".foods'
        f" USING gin (\"{S}\".fold(COALESCE(food_category, '')) gin_trgm_ops)"
    )
    op.execute(
        f'CREATE INDEX ix_foods_scientific_name_trgm ON "{S}".foods'
        f" USING gin (\"{S}\".fold(COALESCE(scientific_name, '')) gin_trgm_ops)"
    )

    # 8. Drop the columns this revision added to foods (the constraints and
    # indexes on them are already gone from step 5; portions defaults too).
    drop_list = ", ".join(f"DROP COLUMN {c}" for c in _NEW_COLUMNS)
    op.execute(f'ALTER TABLE "{S}".foods {drop_list}')

    # 9. Companion tables (FKs cascade from foods; nothing else references
    # them), plus the recipe_ingredients.food_id index this revision added.
    op.execute(f'DROP INDEX IF EXISTS "{S}".ix_recipe_ingredients_food')
    op.execute(f'DROP TABLE IF EXISTS "{S}".import_runs')
    op.execute(f'DROP TABLE IF EXISTS "{S}".scan_misses')
    op.execute(f'DROP TABLE IF EXISTS "{S}".product_markets')
    op.execute(f'DROP TABLE IF EXISTS "{S}".food_texts')
