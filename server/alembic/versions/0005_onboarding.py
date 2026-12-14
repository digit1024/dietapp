"""onboarding: completion metadata, profile record, goal provenance

Adds the storage behind first-run onboarding (docs/ONBOARDING.md):

* ``users.onboarding_completed_at`` — the nullable gate; a timestamp means the
  account has completed setup. This lives on ``users`` (account metadata) so
  the admin account list can show a derived setup status without ever reading
  a user's profile (the admin-never-sees-user-data invariant).
* ``users.onboarding_version`` — ``0`` = no v1 completion (never onboarded,
  reset, or grandfathered legacy); ``1`` = completed v1.
* ``user_profile`` — one row per user holding the body/goal inputs and the
  effective plan mode. Safety flags are a small enumerated ``text[]``, never
  free text.
* ``user_settings.goals_source`` — ``calculated`` / ``custom`` / ``default`` so
  a reset can restore the canonical defaults without pretending they were
  calculated.

Rows that exist at migration time are grandfathered: they get a completion
timestamp and ``onboarding_version = 0`` so the client sends them to Today
(with a dismissible personalize prompt) instead of the wizard. Rows created
after the migration keep the column defaults (NULL / 0).

No 17-only features: this runs unchanged on PostgreSQL 16 (the live
deployment) and 17 (local/CI).

Revision ID: 0005
Revises: 0004
Create Date: 2026-12-14
"""

from alembic import op

from app.config import get_settings

revision = "0005"
down_revision = "0004"
branch_labels = None
depends_on = None


def _schema() -> str:
    """Same resolution rule as 0001-0004: env.py passes the app schema through
    MigrationContext.opts; validated as a plain SQL identifier by Settings."""
    return op.get_context().opts.get("db_schema") or get_settings().db_schema


def upgrade() -> None:
    S = _schema()

    op.execute(
        f'ALTER TABLE "{S}".users'
        " ADD COLUMN onboarding_completed_at timestamptz"
    )
    op.execute(
        f'ALTER TABLE "{S}".users'
        " ADD COLUMN onboarding_version integer NOT NULL DEFAULT 0"
    )

    # Grandfather ONLY rows that exist right now (this UPDATE runs once, before
    # any post-migration account can be created). The version column already
    # reads 0 on those rows from its DEFAULT; setting it explicitly keeps the
    # intent obvious and survives a future change to that default.
    op.execute(
        f'UPDATE "{S}".users'
        " SET onboarding_completed_at = now(), onboarding_version = 0"
    )

    op.execute(
        f'ALTER TABLE "{S}".user_settings'
        " ADD COLUMN goals_source text NOT NULL DEFAULT 'default'"
        " CONSTRAINT ck_user_settings_goals_source"
        " CHECK (goals_source IN ('calculated', 'custom', 'default'))"
    )

    op.execute(f'''
        CREATE TABLE "{S}".user_profile (
            user_id bigint PRIMARY KEY
                REFERENCES "{S}".users(id) ON DELETE CASCADE,
            sex text NOT NULL
                CONSTRAINT ck_user_profile_sex CHECK (sex IN ('female', 'male')),
            birth_year integer NOT NULL
                CONSTRAINT ck_user_profile_birth_year
                CHECK (birth_year BETWEEN 1900 AND 2100),
            height_cm double precision NOT NULL
                CONSTRAINT ck_user_profile_height
                CHECK (height_cm BETWEEN 120 AND 230),
            weight_kg double precision NOT NULL
                CONSTRAINT ck_user_profile_weight
                CHECK (weight_kg BETWEEN 30 AND 300),
            activity_level text NOT NULL
                CONSTRAINT ck_user_profile_activity CHECK (activity_level IN (
                    'sedentary', 'light', 'moderate', 'active', 'very_active'
                )),
            -- recomp is reserved in the stored vocabulary for v2; the v1 API
            -- rejects it at the request boundary.
            goal_type text NOT NULL
                CONSTRAINT ck_user_profile_goal_type CHECK (goal_type IN (
                    'lose', 'maintain', 'gain', 'recomp'
                )),
            plan_mode text NOT NULL
                CONSTRAINT ck_user_profile_plan_mode CHECK (plan_mode IN (
                    'lose', 'maintain', 'gain', 'recomp'
                )),
            goal_weight_kg double precision
                CONSTRAINT ck_user_profile_goal_weight
                CHECK (goal_weight_kg BETWEEN 30 AND 300),
            goal_rate_kg_per_week double precision
                CONSTRAINT ck_user_profile_goal_rate
                CHECK (goal_rate_kg_per_week > 0
                       AND goal_rate_kg_per_week <= 1),
            -- A stored lose/gain plan must carry both goal fields; maintenance
            -- (and the reserved recomp mode) must carry neither. This keeps a
            -- malformed row from reaching the plan calculator at read time.
            CONSTRAINT ck_user_profile_goal_shape CHECK (
                (
                    plan_mode IN ('lose', 'gain')
                    AND goal_weight_kg IS NOT NULL
                    AND goal_rate_kg_per_week IS NOT NULL
                ) OR (
                    plan_mode IN ('maintain', 'recomp')
                    AND goal_weight_kg IS NULL
                    AND goal_rate_kg_per_week IS NULL
                )
            ),
            diet_style text NOT NULL
                CONSTRAINT ck_user_profile_diet_style CHECK (diet_style IN (
                    'balanced', 'high_protein', 'lower_carb',
                    'vegetarian', 'vegan'
                )),
            safety_flags text[] NOT NULL DEFAULT '{{}}'
                CONSTRAINT ck_user_profile_safety_flags
                CHECK (safety_flags <@ ARRAY[
                    'pregnancy_breastfeeding', 'eating_disorder_history'
                ]::text[]),
            safety_updated_at timestamptz,
            plan_formula_version integer NOT NULL DEFAULT 1,
            personalize_prompt_dismissed_at timestamptz,
            created_at timestamptz NOT NULL DEFAULT now(),
            updated_at timestamptz NOT NULL DEFAULT now()
        )
    ''')


def downgrade() -> None:
    S = _schema()
    op.execute(f'DROP TABLE IF EXISTS "{S}".user_profile')
    op.execute(
        f'ALTER TABLE "{S}".user_settings DROP COLUMN IF EXISTS goals_source'
    )
    op.execute(
        f'ALTER TABLE "{S}".users DROP COLUMN IF EXISTS onboarding_version'
    )
    op.execute(
        f'ALTER TABLE "{S}".users DROP COLUMN IF EXISTS onboarding_completed_at'
    )
