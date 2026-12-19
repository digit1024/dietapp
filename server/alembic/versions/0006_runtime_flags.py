"""runtime flags: persisted admin overrides for process switches

Adds ``app_runtime_flags``: a tiny key/value table holding runtime switches an
admin can change without a redeploy. v1 uses exactly one key,
``registration_enabled``.

The environment variable (``REGISTRATION_ENABLED``) is only the STARTUP
DEFAULT. This table is the override: the row is seeded from the env value the
first time the migration runs and from then on it WINS — an admin toggle
survives a restart, and changing the env variable afterwards only affects a
deployment whose row was never written.

``updated_by_user_id`` is metadata for operators (which admin flipped it); it is
NOT the audit trail — every toggle also writes one ``admin_audit_log`` row in
the same transaction (app/runtime_flags.py). ``ON DELETE SET NULL`` keeps the
flag row alive if the admin account is deleted.

No 17-only features: this runs unchanged on PostgreSQL 16 (the live
deployment) and 17 (local/CI).

Revision ID: 0006
Revises: 0005
Create Date: 2026-12-15
"""

from alembic import op

from app.config import get_settings

revision = "0006"
down_revision = "0005"
branch_labels = None
depends_on = None


def _schema() -> str:
    """Same resolution rule as 0001-0005: env.py passes the app schema through
    MigrationContext.opts; validated as a plain SQL identifier by Settings."""
    return op.get_context().opts.get("db_schema") or get_settings().db_schema


def upgrade() -> None:
    S = _schema()

    op.execute(f'''
        CREATE TABLE "{S}".app_runtime_flags (
            key text PRIMARY KEY,
            value boolean NOT NULL,
            updated_at timestamptz NOT NULL DEFAULT now(),
            -- NULL = the row was seeded from the env default, not toggled by
            -- an admin session.
            updated_by_user_id bigint
                REFERENCES "{S}".users(id) ON DELETE SET NULL
        )
    ''')

    # Seed the environment default ONLY when the row is absent: an existing
    # override must survive a redeploy that changes REGISTRATION_ENABLED.
    # The value is rendered as a boolean literal from a Python bool (never
    # interpolated user input), because op.execute() takes no bound parameters.
    seed = "true" if get_settings().registration_enabled else "false"
    op.execute(
        f'INSERT INTO "{S}".app_runtime_flags (key, value)'
        f" VALUES ('registration_enabled', {seed})"
        " ON CONFLICT (key) DO NOTHING"
    )


def downgrade() -> None:
    S = _schema()
    op.execute(f'DROP TABLE IF EXISTS "{S}".app_runtime_flags')
