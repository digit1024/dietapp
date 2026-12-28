"""Explicit consent for health data (GDPR Art. 9), and "prefer not to say".

* ``health_consents``: one row per user who currently consents. Withdrawing
  deletes the row together with the health profile it covered.
* ``user_profile.safety_flags`` may hold ``not_disclosed``: the user skipped the
  pregnancy / eating-disorder question and gets the safe (maintenance) plan.

Additive, and no existing row changes: profiles written before consent existed
stay readable, and their owners are asked.

Revision ID: 0014
Revises: 0013
Create Date: 2026-12-28
"""

from alembic import op

from app.config import get_settings

revision = "0014"
down_revision = "0013"
branch_labels = None
depends_on = None


def _schema() -> str:
    return op.get_context().opts.get("db_schema") or get_settings().db_schema


def _set_flags(S: str, flags: str) -> None:
    op.execute(
        f'ALTER TABLE "{S}".user_profile DROP CONSTRAINT ck_user_profile_safety_flags'
    )
    op.execute(
        f'ALTER TABLE "{S}".user_profile ADD CONSTRAINT ck_user_profile_safety_flags'
        f" CHECK (safety_flags <@ ARRAY[{flags}]::text[])"
    )


def upgrade() -> None:
    S = _schema()
    op.execute(f'''
        CREATE TABLE "{S}".health_consents (
            user_id bigint PRIMARY KEY REFERENCES "{S}".users(id) ON DELETE CASCADE,
            -- the version of the consent text the user agreed to
            policy_version text NOT NULL,
            granted_at timestamptz NOT NULL DEFAULT now()
        )
    ''')
    _set_flags(S, "'pregnancy_breastfeeding', 'eating_disorder_history', 'not_disclosed'")


def downgrade() -> None:
    S = _schema()
    # The old vocabulary has no word for "not disclosed" and inventing a health
    # condition would be worse. The stored plan stays maintenance until edited.
    op.execute(
        f'UPDATE "{S}".user_profile'
        " SET safety_flags = array_remove(safety_flags, 'not_disclosed')"
        " WHERE 'not_disclosed' = ANY(safety_flags)"
    )
    _set_flags(S, "'pregnancy_breastfeeding', 'eating_disorder_history'")
    op.execute(f'DROP TABLE "{S}".health_consents')
