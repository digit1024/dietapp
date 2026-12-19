"""Retire the ``foods_legacy`` compat bridge: drop the view + the three
FDC-only indexes 0007 built to back it (P3b, final cleanup)

Design/verification context: ``docs/STACK.md`` §4 (wire contract) / §6a
(read-path perf); P3 / P3b phase. NOTE: docstring-only edit applied AFTER
this migration was run — the plan-file reference was repointed to the repo
docs; no statement below (executable or historical) changed, and applied
databases are unaffected (alembic never compares revision scripts to applied
state — there is no script-hash check; a re-run of `upgrade`/`downgrade`
executes the CURRENT file, so only the docstring wording moved). Migration
0007 shipped
``foods_legacy`` as a TEMPORARY compat view ("lives until P3") over the
rebuilt product tables, with partial FDC-only indexes so legacy reads kept
index plans at OFF scale. P2 replaced every runtime reader with direct
product-table queries (``app/foods.py``'s tier-chain reads, ``recipes.py``'s
display subquery via ``off_rules.legacy_display_order_sql``); P3a shipped the
client journey on those endpoints. This migration deletes the bridge.

DROP EVIDENCE (P3b, repo-wide grep at implementation time):
* runtime SQL: ZERO ``FROM/JOIN foods_legacy`` references remain anywhere in
  ``server/app/`` or ``scripts/`` — the only textual mentions left are
  historical comments/docstrings (and 0007 itself, immutable history);
* ``ix_foods_category_legacy_trgm`` / ``ix_foods_scientific_name_legacy_trgm``
  existed only to serve the view's and the retired legacy UNION branches'
  ``origin_data`` trigram predicates (``app/foods.py`` matches
  ``fold(food_texts.name)`` only since P2 — pinned by
  ``test_the_domain_matches_names_only``);
* ``ix_foods_source_fdc`` (partial btree on id WHERE source='fdc'): the view's
  ``WHERE f.source = 'fdc'`` scan was its ONLY consumer. Post-P2 no runtime
  query filters on ``source = 'fdc'`` without a ``source_id`` equality
  (``scripts/import_foods.py`` and ``scripts/migrate_legacy_sqlite.py`` use
  ``source='fdc' AND source_id = …`` which ride ``uq_foods_source_source_id``;
  ``app/foods.py`` mentions ``source='fdc'`` only inside a CASE projection
  expression, never as a predicate). Confirmed live on ``dietapp_off_dev``:
  ``pg_stat_user_indexes`` showed idx_scan=1, idx_tup_read=0, 8 kB — and 0 FDC
  rows in the table. Dead; dropped with the rest. (A deployment re-seeding
  FDC rows still reads them through the unique key, never this index.)

DOWNGRADE FIDELITY: the recreate statements are copied VERBATIM from 0007's
step 6/7 — which already carry the P0 review-round fixes. That means this
downgrade reproduces the POST-P0-FIX shape of the bridge (collapsed display
row via the ``JOIN LATERAL … ORDER BY (lang='en') DESC, lang`` pick and the
CASE-guarded back-casts), NOT the original uncollapsed intermediate cut of
0007 that the compat-gap tests recorded as defects. ``tests/test_off_normalize``
pins the 0008 copy textually equal to 0007's, and the migration-cycle test
re-verifies the recreated view returns identical rows.

No data is touched: a view drop and three index drops change no table rows;
``3,315,834`` products and all companion tables survive untouched (pinned by
the P3b acceptance run and the loader's verify-only pass).

Revision ID: 0008
Revises: 0007
Create Date: 2026-12-17
"""

from alembic import op

from app.config import get_settings

revision = "0008"
down_revision = "0007"
branch_labels = None
depends_on = None


def _schema() -> str:
    """Same resolution rule as 0001-0007: env.py passes the app schema through
    MigrationContext.opts; validated as a plain SQL identifier by Settings."""
    return op.get_context().opts.get("db_schema") or get_settings().db_schema


# The three FDC-only objects 0007 step 6 created for the bridge. Names shared
# by upgrade() and downgrade() so the two lists cannot drift.
_FDC_INDEXES = (
    "ix_foods_source_fdc",
    "ix_foods_category_legacy_trgm",
    "ix_foods_scientific_name_legacy_trgm",
)


def upgrade() -> None:
    S = _schema()

    # View first: it is the object whose readers defined all three indexes.
    op.execute(f'DROP VIEW IF EXISTS "{S}".foods_legacy')
    for name in _FDC_INDEXES:
        op.execute(f'DROP INDEX IF EXISTS "{S}".{name}')


def downgrade() -> None:
    S = _schema()

    # --- recreate the three indexes, VERBATIM from 0007 step 6 --------------
    op.execute(
        f'CREATE INDEX ix_foods_source_fdc ON "{S}".foods (id)'
        f" WHERE source = 'fdc'"
    )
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

    # --- recreate the view, VERBATIM from 0007 step 7 (post-P0-fix shape) ---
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
