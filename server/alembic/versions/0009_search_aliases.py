"""P4a: ``search_aliases`` — category-synonym search aliases.

Design context: ``docs/STACK.md`` §6a (read paths). The OFF category tags on a
product (``foods.categories``: ``en:dairies`` …) were invisible to search: the
tier-0 surface is ``fold(food_texts.name)``, so a Polish query "nabiał" found
nothing unless the words literally occurred in a name. This table closes that
hole WITHOUT any LLM: the terms come from OFF's own category taxonomy
(``data/off/categories.txt``), whose official translations the pipeline emits
as per-product alias rows (``scripts/off/02_normalize.py`` →
``search_aliases.csv`` → ``05_load.py`` swap).

Shape (locked in the P4a pass, measured on the 2026-12-16 slice):

* ``(food_id, lang, term)`` is unique — alias rows are tiny
  (5.77M rows ≈ one every 4th catalog row; caps: 3 leaf-most tags ×
  {pl,en} languages, ≤4 per product, see the 02_normalize block comment).
* ``kind`` names the vocabulary the term came from ('category' from the
  categories taxonomy; future kinds must be added deliberately — the CHECK
  keeps the column honest instead of letting it silently accumulate rows the
  reader's predicates (which do NOT filter on kind) were not tuned for).
* ``lang`` is the language the alias MATCHES FOR (a tier-0 predicate column —
  the fold-term trigram scan alone cannot use the language, so the planner
  can bitmapAND the two indexes; also every reader path passes lang).
* ``food_id`` cascades with the product (the loader re-parents it like the
  other children; a hand-deleted product never leaves ghost aliases).

The trigram index mirrors ``ix_food_texts_name_trgm`` (0007): GIN over the
IMMUTABLE ``fold(term)`` so case/diacritic-folded LIKE + similarity ride the
same normalisation as names — queries typed without Polish diacritics still
match "Nabiał".

Revision ID: 0009
Revises: 0008
Create Date: 2026-12-17
"""

from alembic import op

from app.config import get_settings

revision = "0009"
down_revision = "0008"
branch_labels = None
depends_on = None


def _schema() -> str:
    """Same resolution rule as 0001-0008: env.py passes the app schema through
    MigrationContext.opts; validated as a plain SQL identifier by Settings."""
    return op.get_context().opts.get("db_schema") or get_settings().db_schema


def upgrade() -> None:
    S = _schema()

    op.execute(f'''
        CREATE TABLE "{S}".search_aliases (
            food_id bigint NOT NULL
                REFERENCES "{S}".foods(id) ON DELETE CASCADE,
            lang text NOT NULL,
            term text NOT NULL,
            kind text NOT NULL DEFAULT 'category'
                CONSTRAINT ck_search_aliases_kind
                CHECK (kind IN ('category')),
            CONSTRAINT uq_search_aliases_food_id_lang_term
                UNIQUE (food_id, lang, term)
        )
    ''')
    # Tier-0 alias matching runs fold(term) LIKE '%folded%' — the exact
    # idiom ix_food_texts_name_trgm pins for names (0007 step 6).
    op.execute(
        f'CREATE INDEX ix_search_aliases_term_trgm ON "{S}".search_aliases'
        f' USING gin ("{S}".fold(term) gin_trgm_ops)'
    )
    # The language predicate side of the bitmapAND (and any future
    # per-language maintenance scan).
    op.execute(
        f'CREATE INDEX ix_search_aliases_lang ON "{S}".search_aliases (lang)'
    )


def downgrade() -> None:
    S = _schema()
    op.execute(f'DROP TABLE IF EXISTS "{S}".search_aliases')
