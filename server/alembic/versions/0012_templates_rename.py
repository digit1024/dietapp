"""P6a: ``recipes`` -> ``templates`` rename (vocabulary, plan P6 §0/§2).

The word "recipe" is retired from the domain: a saved composite meal is a
TEMPLATE (UI: "My Meals"). This revision renames the two tables, the one
child column, and every dependent constraint/index/sequence identifier. It
is a pure RENAME migration — no data movement, no constraint re-creation —
so FK integrity (``template_items.food_id -> foods``, ownership to ``users``)
survives untouched: Postgres keeps constraint/index OIDs across renames, and
``tests/test_migration_p6a.py`` (+ ``tests/test_schema.py`` table-shape pins) re-verify names AND confdeltype after the
flip (CASCADE ownership semantics, the SET NULL created_by, the grams CHECK)
and that the production loader's swap SQL (scripts/off/05_load.py, renamed
in lock-step) finds every identifier it names.

Objects renamed (exactly the catalog at 0011 — verified live):

  recipes            -> templates          recipe_ingredients -> template_items
  recipes_id_seq     -> templates_id_seq   recipe_ingredients_id_seq ->
                                           template_items_id_seq  (identities)
  recipes_pkey, recipes_owner_id_fkey, recipes_created_by_fkey,
  ck_recipes_servings_positive, ix_recipes_owner
      -> templates_pkey, templates_owner_id_fkey, templates_created_by_fkey,
         ck_templates_servings_positive, ix_templates_owner
  recipe_ingredients_pkey, recipe_ingredients_recipe_id_fkey,
  recipe_ingredients_food_id_fkey, ck_recipe_ingredients_grams_positive,
  ix_recipe_ingredients_recipe, ix_recipe_ingredients_food
      -> template_items_pkey, template_items_template_id_fkey,
         template_items_food_id_fkey, ck_template_items_grams_positive,
         ix_template_items_template, ix_template_items_food
  template_items.recipe_id -> template_items.template_id

Plain RENAME (not new-tables+copy+drop) is deliberate: the recipe lines' FK
to ``foods`` keeps its identity (and the ``ix_template_items_food`` GIN-free
btree 0007 added), and every constraint keeps its confdeltype (CASCADE/SET
NULL) — a copy-based rebuild would re-validate all of it for no gain.

SPLIT from 0011 deliberately: 0011 is the data-touching diary change (it
needs the worded preflights and the rehearsal); this one is instant
metadata-only DDL. Keeping them apart gives the deploy runbook independent
rehearsal/rollback units (plan §4: "migrations 0011(+0012 if templates-rename
split)"), and a rename-only downgrade can never lose diary data.

No 17-only features: runs unchanged on PostgreSQL 16 (live) and 17 (dev/CI).

Revision ID: 0012
Revises: 0011
Create Date: 2026-12-19
"""

from alembic import op

from app.config import get_settings

revision = "0012"
down_revision = "0011"
branch_labels = None
depends_on = None

# Every rename as one (old, new) tuple list per object class; upgrade applies
# them forward, downgrade in reverse order with swapped names — one table,
# no two lists that could drift.
_TABLES = (
    ("recipes", "templates"),
    ("recipe_ingredients", "template_items"),
)

_COLUMNS = (
    # (table-at-time-of-statement, old, new): the child table is already
    # renamed when the column rename runs on upgrade.
    ("template_items", "recipe_id", "template_id"),
)

_CONSTRAINTS = (
    # (renamed-table-at-time-of-statement, old, new)
    ("templates", "recipes_pkey", "templates_pkey"),
    ("templates", "recipes_owner_id_fkey", "templates_owner_id_fkey"),
    ("templates", "recipes_created_by_fkey", "templates_created_by_fkey"),
    ("templates", "ck_recipes_servings_positive", "ck_templates_servings_positive"),
    ("template_items", "recipe_ingredients_pkey", "template_items_pkey"),
    ("template_items", "recipe_ingredients_recipe_id_fkey",
     "template_items_template_id_fkey"),
    ("template_items", "recipe_ingredients_food_id_fkey",
     "template_items_food_id_fkey"),
    ("template_items", "ck_recipe_ingredients_grams_positive",
     "ck_template_items_grams_positive"),
)

# plain (non-constraint-backed) indexes: the pkey/unique renames ride their
# constraint; these btrees are standalone objects.
_INDEXES = (
    ("ix_recipes_owner", "ix_templates_owner"),
    ("ix_recipe_ingredients_recipe", "ix_template_items_template"),
    ("ix_recipe_ingredients_food", "ix_template_items_food"),
)

_SEQUENCES = (
    # bigint GENERATED ... AS IDENTITY auto-sequences (0001/0003 convention).
    ("recipes_id_seq", "templates_id_seq"),
    ("recipe_ingredients_id_seq", "template_items_id_seq"),
)


def _schema() -> str:
    """Same resolution rule as 0001-0011."""
    return op.get_context().opts.get("db_schema") or get_settings().db_schema


def upgrade() -> None:
    S = _schema()
    for old, new in _TABLES:
        op.execute(f'ALTER TABLE "{S}"."{old}" RENAME TO "{new}"')
    for table, old, new in _COLUMNS:
        op.execute(f'ALTER TABLE "{S}"."{table}" RENAME COLUMN "{old}" TO "{new}"')
    for table, old, new in _CONSTRAINTS:
        op.execute(f'ALTER TABLE "{S}"."{table}" RENAME CONSTRAINT "{old}" TO "{new}"')
    for old, new in _INDEXES:
        op.execute(f'ALTER INDEX "{S}"."{old}" RENAME TO "{new}"')
    for old, new in _SEQUENCES:
        op.execute(f'ALTER SEQUENCE "{S}"."{old}" RENAME TO "{new}"')


def downgrade() -> None:
    S = _schema()
    for old, new in reversed(_SEQUENCES):
        op.execute(f'ALTER SEQUENCE "{S}"."{new}" RENAME TO "{old}"')
    for old, new in reversed(_INDEXES):
        op.execute(f'ALTER INDEX "{S}"."{new}" RENAME TO "{old}"')
    for table, old, new in reversed(_CONSTRAINTS):
        # the tables are STILL at their renamed names here (they flip back at
        # the end of this ladder): the constraint currently lives on
        # `table` (= templates / template_items) and gets its old name.
        op.execute(f'ALTER TABLE "{S}"."{table}" RENAME CONSTRAINT "{new}" TO "{old}"')
    table, old, new = _COLUMNS[0]
    op.execute(f'ALTER TABLE "{S}"."{table}" RENAME COLUMN "{new}" TO "{old}"')
    for old, new in reversed(_TABLES):
        op.execute(f'ALTER TABLE "{S}"."{new}" RENAME TO "{old}"')
