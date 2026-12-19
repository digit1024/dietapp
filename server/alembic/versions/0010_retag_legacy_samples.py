"""P5 follow-up (owner ruling C): re-tag the legacy-Sample seed cohort.

Design context: ``docs/STACK.md`` §6a (source-neutral foods table), plan P0/P5;
the cohort story lives in ``local/backup/deploy-20261218/INCIDENT.md``.

Background: the live lab deployment carried 12 legacy ``foods`` rows created by
the REMOVED Node/Sequelize app (``fdc_id = -1..-12``, ``data_type='Sample'``).
Negative ids were the legacy convention for not-real-FDC seed foods. Migration
0007 cannot express them (``ck_foods_fdc_source_id``: 1..999999999), so the
operator FIRST applied the documented repair — the exact statement, run at 0006
before this migration exists::

    UPDATE dietapp.foods SET fdc_id = 999000000 - fdc_id WHERE fdc_id < 0;

moving the cohort into a RESERVED band (999000001..999000999, ≤ the 9-digit cap
and unreachable by real USDA ids, which are < 1e6 — see 0007's preflight
note). The band formula is a bijection over negatives -1..-999, so the original
id is recovered EXACTLY as ``999000000 - fdc_id`` — this is the capture
"before the renumber mutates it": 0006 has no ``origin_data`` column, so a
pre-mutation JSON marker was impossible; the inverse formula is loss-free.

This revision then makes the catalog HONEST: those rows are the user's own
seed foods, not USDA products, so they are re-tagged ``source='custom'`` (the
read path already answers ``fdc_id = NULL`` for custom rows — app/foods.py
int-casts only ``source='fdc'``). Identification is deliberately narrow —
``source='fdc'`` AND source_id in the reserved band AND the origin_data
``data_type='Sample'`` value 0007 copied verbatim. Two worded preflights refuse
data this revision must not touch:

* a band row that does NOT carry ``data_type='Sample'`` (a real product must
  never be silently re-tagged by its id alone), and
* an existing ``custom`` row already holding one of the band source_ids (the
  ``uq_foods_source_source_id`` collision would abort mid-migration).

Bookkeeping written into ``origin_data`` (the pipeline carries it verbatim
through every future merge swap, so the provenance survives):

* ``legacy_fdc_id``: the original negative id (int, recomputed from the band);
* ``retagged_reason``: the human-readable audit string.

Idempotent: the predicate requires ``source='fdc'`` — after the flip the rows
are ``custom`` and a replayed statement changes nothing (pinned by
tests/test_off_retag_samples.py). ``downgrade`` restores ``source='fdc'`` and
strips exactly the two keys this revision added (marker-guarded, so rows a
manual writer made ``custom`` in the meantime stay untouched). Downgrade-ladder
note: 0007's own downgrade still refuses while ``recipe_ingredients``
reference non-fdc rows — this downgrade runs FIRST in the ladder (0010→0009),
which is exactly what makes the legacy-Sample cohort's recipe lines survivable
again at 0006.

No 17-only features: runs unchanged on PostgreSQL 16 (live) and 17 (dev/CI).
No schema objects change (no index/constraint/view), so the OFF loader's
CANONICAL pins stay valid from 0009 onward.

Revision ID: 0010
Revises: 0009
Create Date: 2026-12-18
"""

from alembic import op
from sqlalchemy import text

from app.config import get_settings
from app.db import MigrationDataError

revision = "0010"
down_revision = "0009"
branch_labels = None
depends_on = None

# The reserved renumber band (see docstring): fdc_id n<0 was moved to
# _BASE - n, so the cohort lives in 999000001..999000999 and its original id
# is _BASE - source_id. Pinned as one constant so the operator SQL and this
# migration cannot drift.
_BASE = 999000000
BAND_RE = "^999000[0-9]{3}$"  # 9-char ids 999000000..999000999
BAND_LO_EXCLUSIVE = "999000000"
REASON = "legacy sample seed, fake fdc_id"

# WHERE clause for exactly this cohort, shared by preflight + the flip UPDATE
# (kept in module scope so upgrade() and downgrade() cannot drift). The
# source_id regex pins width+digits, so the ::integer arithmetic below is
# total for every matched row.
_COHORT = (
    "f.source = 'fdc'"
    f" AND f.source_id ~ '{BAND_RE}'"
    f" AND f.source_id > '{BAND_LO_EXCLUSIVE}'"
    " AND COALESCE(f.origin_data->>'data_type', '') = 'Sample'"
)
_IN_BAND = f"source = 'custom' AND source_id ~ '{BAND_RE}'"


def _schema() -> str:
    """Same resolution rule as 0001-0009."""
    return op.get_context().opts.get("db_schema") or get_settings().db_schema


def upgrade_statements(S: str) -> list[str]:
    """The flip, as data so the tests can replay it verbatim (idempotence pin)."""
    return [f'''
        UPDATE "{S}".foods f
           SET source = 'custom',
               origin_data = jsonb_set(
                   jsonb_set(COALESCE(f.origin_data, '{{}}'::jsonb),
                             '{{legacy_fdc_id}}',
                             to_jsonb({_BASE} - f.source_id::integer)),
                   '{{retagged_reason}}',
                   to_jsonb('{REASON}'::text))
         WHERE {_COHORT}
    ''']


def downgrade_statements(S: str) -> list[str]:
    """Exact inverse, marker-guarded: only rows THIS revision flipped go back
    (a manual custom row without the reason marker is left alone)."""
    return [f'''
        UPDATE "{S}".foods f
           SET source = 'fdc',
               origin_data = f.origin_data - 'retagged_reason' - 'legacy_fdc_id'
         WHERE {_IN_BAND}
           AND f.origin_data->>'retagged_reason' = '{REASON}'
    ''']


def upgrade() -> None:
    S = _schema()
    bind = op.get_bind()

    # Preflight 1 (words): band rows that are NOT the legacy-Sample cohort.
    foreign = bind.execute(text(f'''
        SELECT count(*) FROM "{S}".foods f
         WHERE f.source = 'fdc'
           AND f.source_id ~ '{BAND_RE}'
           AND f.source_id > '{BAND_LO_EXCLUSIVE}'
           AND COALESCE(f.origin_data->>'data_type', '') <> 'Sample'
    ''')).scalar()
    if foreign:
        raise MigrationDataError(
            f"Cannot upgrade 0010: {foreign} source='fdc' row(s) sit in the\n"
            f"reserved legacy band ({BAND_LO_EXCLUSIVE}..{_BASE + 999}) but do\n"
            "not carry origin_data->>'data_type' = 'Sample', so they are not\n"
            "the renumbered seed cohort this revision re-tags. Fix those\n"
            "source_ids (real FDC ids are < 1e6) or move the rows out of the\n"
            "band, then run the migration again. Nothing was changed; the\n"
            "database stays at 0009."
        )

    # Preflight 2 (words): custom rows already owning a band source_id would
    # collide with uq_foods_source_source_id mid-UPDATE.
    collide = bind.execute(text(f'''
        SELECT count(*) FROM "{S}".foods f
         WHERE {_COHORT}
           AND EXISTS (SELECT 1 FROM "{S}".foods g
                        WHERE g.source = 'custom'
                          AND g.source_id = f.source_id)
    ''')).scalar()
    if collide:
        raise MigrationDataError(
            f"Cannot upgrade 0010: {collide} legacy-band product(s) would\n"
            "collide with an existing source='custom' row on\n"
            "(source, source_id). Remove or re-key those custom rows, then\n"
            "run the migration again. Nothing was changed; the database\n"
            "stays at 0009."
        )

    for stmt in upgrade_statements(S):
        op.execute(stmt)
    op.execute(f'ANALYZE "{S}".foods')


def downgrade() -> None:
    S = _schema()
    for stmt in downgrade_statements(S):
        op.execute(stmt)
    op.execute(f'ANALYZE "{S}".foods')
