"""${message}

Revision ID: ${up_revision}
Revises: ${down_revision | comma,n}
Create Date: ${create_date}
"""
from alembic import op

from app.config import get_settings

revision = ${repr(up_revision)}
down_revision = ${repr(down_revision)}
branch_labels = ${repr(branch_labels)}
depends_on = ${repr(depends_on)}

def _schema() -> str:
    """The app schema every object must be created in — never public.

    Resolved at migration time (alembic imports version modules while scanning
    heads, when no op context exists). env.py passes the value through
    MigrationContext.opts; the Settings fallback keeps the script runnable in
    unusual harnesses. Validated as a plain SQL identifier, so f-string
    interpolation is safe.
    """
    return op.get_context().opts.get("db_schema") or get_settings().db_schema


def upgrade() -> None:
    ${upgrades if upgrades else "pass"}


def downgrade() -> None:
    ${downgrades if downgrades else "pass"}
