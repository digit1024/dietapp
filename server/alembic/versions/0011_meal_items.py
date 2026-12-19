"""P6a: composite meals — ``meal_items`` + meals→items backfill.

Design context: plan ``P6_MY_MEALS.md`` §2, ``docs/STACK.md`` §4 "Meals v2" /
§6a. A meal becomes header + items: ``meal_items`` carries the per-logged-
quantity lines, ``meals`` keeps its flat macro/name columns as DEPRECATED
MIRRORS (the v1 wire stays populated for installed clients; removal lands in
a follow-up migration after P6c, see STACK compat matrix).

Semantics locked by the plan:

* ``macro_snapshot`` is ALWAYS the macros per 100 units of ``unit`` (the
  fields the diary sums), so the read math is one rule everywhere:
  ``contribution = snapshot.macro * grams / 100`` (unrounded per line, the
  aggregate rounds once at the end — the existing summary semantics). The
  snapshot freezes history: a later food refresh never rewrites it.
* ``food_id`` is a nullable FK ``ON DELETE SET NULL``: deleting a (custom)
  product keeps history readable through ``label`` + ``macro_snapshot``.
* ``unit`` is free text (default 'g'): the backfill preserves legacy units
  verbatim ('serving', 'sztuka', ...), with ``grams`` = the stored quantity
  in THAT unit — history rows never claim grams they do not have.
* ``created_at`` mirrors ``meals.created_at`` on backfilled rows: history
  ranking (frequency x recency, 30-day window) reads the ORIGINAL log time,
  not the migration moment.

Backfill conversion (the one arithmetic decision here): every legacy meal
becomes ONE item with ``label = meal_name``, ``grams = quantity``,
``unit = unit``, and ``snapshot.macro = flat.macro * 100 / quantity`` — the
inverse of the line-contribution formula, so the new items-derived daily
sums reproduce the old flat-column sums. The double round-trip is inexact at
~1e-13/row (measured worst |diff| 2.3e-13 over all 81 live rows); it never
moves a 2-dp rounded daily total on real data, and the production-clone
rehearsal (docs/STACK.md §6a) pins byte-identical per-day totals BEFORE this
ships. Non-NULL macro columns stay NULL in the snapshot (jsonb null), which
the read COALESCEs to 0 exactly like the old ``COALESCE(col, 0)`` SUM.

Guards (worded preflights, the 0007/0010 pattern — fail with words before
ANY change, leaving the database at the previous revision):

* rows the item shape cannot express: ``quantity`` NULL / non-finite / <= 0
  (``NOT (quantity > 0)`` also rejects NaN) or outside the grams CHECK band
  ``(0, 5000]``;
* rows whose macros would overflow the snapshot conversion: any non-finite
  ``calories`` or |macro| above 1e300 (the *100 step would raise a bare
  float8-overflow inside the INSERT — loud here instead; no API has ever
  accepted such a value, the wire cap is 1e6 since B1).

Downgrade rebuilds nothing — ``meals`` is UNTOUCHED by the upgrade (the flat
columns keep their exact stored doubles), so dropping ``meal_items`` restores
the 0011 shape byte-for-byte. It REFUSES while any meal has > 1 item:
multi-item meals are a v2-client product whose flat mirror cannot carry the
decomposition (they cannot exist before the P6b APK ships, and a mixed
database must not silently collapse). Meals whose mirror columns went NULL
(a v2 multi-item row) are refused for the same reason.

No 17-only features: runs unchanged on PostgreSQL 16 (live) and 17 (dev/CI).

Revision ID: 0011
Revises: 0010
Create Date: 2026-12-19
"""

from alembic import op
from sqlalchemy import text

from app.config import get_settings
from app.db import MigrationDataError

revision = "0011"
down_revision = "0010"
branch_labels = None
depends_on = None

# The wire/domain bounds (models.MEAL_ITEM_GRAMS_MAX pins the first).
GRAMS_MAX = 5000.0
# Snapshot-conversion safety band: |flat.macro| must stay below 1e300 so the
# *100 division step can never overflow double precision (see docstring).
MACRO_ABS_MAX = 1e300

_MACRO_COLS = ("calories", "protein", "carbs", "fat", "fiber", "sugar")


def _schema() -> str:
    """Same resolution rule as 0001-0010."""
    return op.get_context().opts.get("db_schema") or get_settings().db_schema


def _snapshot_expr(S: str, col: str) -> str:
    """One snapshot macro key: flat.macro * 100 / quantity, NULL-preserving
    (jsonb_build_object stores a SQL NULL as JSON null, which the read path
    COALESCEs to 0 — the old COALESCE(col,0) SUM semantics)."""
    return f"CASE WHEN m.{col} IS NULL THEN NULL ELSE m.{col} * 100.0 / m.quantity END"


def backfill_sql(S: str) -> str:
    """The meals -> single-item backfill, exposed as data so the rehearsal and
    the tests can inspect/replay the exact statement."""
    snapshot_keys = ", ".join(
        f"'{col}', {_snapshot_expr(S, col)}" for col in _MACRO_COLS
    )
    return f'''
        INSERT INTO "{S}".meal_items
            (meal_id, position, food_id, label, grams, unit,
             macro_snapshot, created_at)
        SELECT m.id, 0, NULL, m.meal_name, m.quantity, m.unit,
               jsonb_build_object(
                   {snapshot_keys},
                   'source', 'legacy',
                   'origin', 'legacy',
                   'food_source_id', NULL,
                   'image_base', NULL
               ),
               m.created_at
          FROM "{S}".meals m
    '''


def _preflight(S: str) -> None:
    """Fail with words, before ANY change, on rows the item shape cannot
    express (docstring). The database stays at 0010."""
    bind = op.get_bind()
    bad_qty = bind.execute(text(f'''
        SELECT count(*) FROM "{S}".meals
        WHERE quantity IS NULL OR NOT (quantity > 0) OR quantity > {GRAMS_MAX}
    ''')).scalar()
    if bad_qty:
        raise MigrationDataError(
            f"Cannot upgrade 0011: {bad_qty} meal row(s) carry a quantity the\n"
            f"item shape cannot express (NULL, non-finite, <= 0, or above the\n"
            f"grams bound {GRAMS_MAX:.0f}). Repair those rows (quantity is a\n"
            "positive number of `unit`s) before migrating; nothing was\n"
            "changed and the database stays at 0010."
        )
    null_name = bind.execute(text(f'''
        SELECT count(*) FROM "{S}".meals WHERE meal_name IS NULL
    ''')).scalar()
    if null_name:
        raise MigrationDataError(
            f"Cannot upgrade 0011: {null_name} meal row(s) have no meal_name\n"
            "to use as the item label. The column is NOT NULL in this shape\n"
            "(a manual writer bypassed it); repair the rows first. Nothing\n"
            "was changed and the database stays at 0010."
        )
    # float8 ordering: NaN sorts above every number and Infinity above that
    # (same fact the aggregate clamp relies on, docs/STACK.md), so `abs > cap`
    # catches huge values, NaN and Infinity in one arm.
    macro_check = " OR ".join(
        ["calories IS NULL", f"abs(calories) > {MACRO_ABS_MAX:.0f}"]
        + [f"({c} IS NOT NULL AND abs({c}) > {MACRO_ABS_MAX:.0f})"
           for c in _MACRO_COLS[1:]]
    )
    bad_macro = bind.execute(text(f'''
        SELECT count(*) FROM "{S}".meals WHERE {macro_check}
    ''')).scalar()
    if bad_macro:
        raise MigrationDataError(
            f"Cannot upgrade 0011: {bad_macro} meal row(s) carry a macro the\n"
            f"snapshot conversion cannot safely scale (NULL calories, or an\n"
            f"absolute value above {MACRO_ABS_MAX:.0e}, which covers NaN and\n"
            "Infinity). The wire bound is 1e6 since B1, so only hand-written\n"
            "rows hit this. Repair them first; nothing was changed and the\n"
            "database stays at 0010."
        )


def _downgrade_preflight(S: str) -> None:
    """Refuse while the diary holds data the FLAT shape cannot carry back:
    multi-item meals and meals whose deprecated mirror is incomplete (the
    v1 surface wrote every mirror column NOT NULL; a NULL means the row only
    ever existed through a v2 writer). Same worded pattern as upgrade."""
    bind = op.get_bind()
    multi = bind.execute(text(f'''
        SELECT count(*) FROM (
            SELECT meal_id FROM "{S}".meal_items
            GROUP BY meal_id HAVING count(*) > 1
        ) x
    ''')).scalar()
    if multi:
        raise MigrationDataError(
            f"Cannot downgrade 0011: {multi} meal(s) have MORE THAN ONE item.\n"
            "Multi-item meals exist only from v2 clients; the pre-P6 flat\n"
            "shape stores one line per meal and cannot carry the\n"
            "decomposition without loss. Remove or collapse those meals\n"
            "first (the flat mirror columns of single-item rows are kept\n"
            "byte-exact by this migration and survive a downgrade as-is).\n"
            "Nothing was changed: the step stays at 0011 (and a multi-step\n"
            "walk-down like `alembic downgrade 0010` rolls its whole\n"
            "transaction back to the revision it started from)."
        )
    null_mirror = bind.execute(text(f'''
        SELECT count(*) FROM "{S}".meals
        WHERE meal_name IS NULL OR quantity IS NULL
           OR unit IS NULL OR calories IS NULL
    ''')).scalar()
    if null_mirror:
        raise MigrationDataError(
            f"Cannot downgrade 0011: {null_mirror} meal row(s) have NULL flat\n"
            "mirror columns (meal_name/quantity/unit/calories) — the 0010\n"
            "shape requires them NOT NULL, and only a v2 writer (or a hand\n"
            "edit) produces such rows. Repair them first; nothing was\n"
            "changed: the step stays at 0011 (multi-step walk-backs roll the\n"
            "whole transaction back to their starting revision)."
        )


def upgrade() -> None:
    S = _schema()

    # 0. worded preflight on data the item shape cannot express
    _preflight(S)

    # 1. the items table
    op.execute(f'''
        CREATE TABLE "{S}".meal_items (
            id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
            meal_id bigint NOT NULL
                REFERENCES "{S}".meals(id) ON DELETE CASCADE,
            -- ordering within the meal (the API writes it from list order,
            -- the same rule as the recipe/template lines)
            position integer NOT NULL,
            -- NULL for free-text/legacy lines; a deleted (custom) product
            -- keeps history readable via label + macro_snapshot.
            food_id bigint REFERENCES "{S}".foods(id) ON DELETE SET NULL,
            -- displayed name snapshot at log time (food name or free text)
            label text NOT NULL,
            grams double precision NOT NULL
                CONSTRAINT ck_meal_items_grams
                CHECK (grams > 0 AND grams <= {GRAMS_MAX}),
            -- 'g' | 'ml' for v2 writes; free legacy text preserved by the
            -- backfill ('serving', 'sztuka', ...). grams is in THIS unit.
            unit text NOT NULL DEFAULT 'g',
            -- macros PER 100 `unit`s + UI/provenance meta:
            -- {{calories,protein,carbs,fat,fiber,sugar,
            --  source, origin, food_source_id, image_base}}
            macro_snapshot jsonb NOT NULL
                CONSTRAINT ck_meal_items_snapshot_object
                CHECK (jsonb_typeof(macro_snapshot) = 'object'),
            created_at timestamptz NOT NULL DEFAULT now()
        )
    ''')
    # (meal_id, position) serves the ordered per-meal fan-out AND the
    # downgrade multi-item probe; the food FK needs its own scan index
    # (SET NULL on product delete runs it on the hot 3.3M-row foods side).
    op.execute(
        f'CREATE INDEX ix_meal_items_meal ON "{S}".meal_items (meal_id, position)'
    )
    op.execute(
        f'CREATE INDEX ix_meal_items_food ON "{S}".meal_items (food_id)'
    )
    # History fusion ranks recent items by label match (30-day window driven
    # through the meals.user_id/date index; the label probe rides this GIN).
    op.execute(
        f'CREATE INDEX ix_meal_items_label_trgm ON "{S}".meal_items'
        f' USING gin ("{S}".fold(label) gin_trgm_ops)'
    )

    # 2. backfill: every legacy meal becomes exactly ONE item (the label/
    #    grams/unit/snapshot rule in the docstring; created_at is inherited).
    op.execute(backfill_sql(S))

    # 3. the deprecated mirrors become nullable: a v2 multi-item header has
    #    no single quantity/unit to mirror. meal_name and the macro mirrors
    #    STAY NOT NULL — every write path maintains them (v1 wire guarantee).
    op.execute(f'''
        ALTER TABLE "{S}".meals
            ALTER COLUMN quantity DROP NOT NULL,
            ALTER COLUMN unit DROP NOT NULL
    ''')

    op.execute(f'ANALYZE "{S}".meal_items')


def downgrade() -> None:
    S = _schema()
    _downgrade_preflight(S)
    op.execute(f'DROP INDEX IF EXISTS "{S}".ix_meal_items_label_trgm')
    op.execute(f'DROP INDEX IF EXISTS "{S}".ix_meal_items_food')
    op.execute(f'DROP INDEX IF EXISTS "{S}".ix_meal_items_meal')
    op.execute(f'DROP TABLE IF EXISTS "{S}".meal_items')
    op.execute(f'''
        ALTER TABLE "{S}".meals
            ALTER COLUMN quantity SET NOT NULL,
            ALTER COLUMN unit SET NOT NULL
    ''')
