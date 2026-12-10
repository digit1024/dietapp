"""initial schema: users, meals, user_settings, foods + trigram search

Creates the whole B1 schema inside the configured app schema (DB_SCHEMA,
default ``dietapp``) — never in ``public`` — because production shares a
Postgres instance with another project.

Ported from the sqlite SCHEMA string (see git history of server/app/db.py):

* ``meals`` gains ``user_id`` (NOT NULL, FK -> users, indexed). B1 attributes
  every meal to the seeded admin user; B2 makes it per-request. ``meal_type``
  stays derived from ``time`` at read time and is NOT a column.
* ``users`` and ``user_settings`` are created now so B2 (auth) and B3
  (settings endpoints) are purely additive. ``users.max_private_recipes``
  (NULL = instance default) is included now so B4 (recipe quota) does not
  need a pointless migration later.
* ``foods`` gains ``language`` (default 'en') for the B6 translation pipeline.
  Uniqueness is ``(fdc_id, language)`` rather than ``fdc_id`` alone: once
  translations exist, the same USDA fdc_id legitimately appears once per
  language. JSON columns become JSONB; timestamps become timestamptz.
* Food search uses pg_trgm + unaccent instead of sqlite FTS5. There is no
  ``polish`` tsvector config in postgres:17-alpine (nor a plausible one for a
  multi-language food DB), so search is accent-folded, case-insensitive
  trigram matching over an IMMUTABLE ``fold(text)`` wrapper with GIN indexes.

Revision ID: 0001
Revises:
Create Date: 2026-12-09
"""

from alembic import op
from psycopg import errors as pg_errors
from sqlalchemy import text
from sqlalchemy.exc import DBAPIError

from app.config import get_settings
from app.db import MigrationPrivilegeError

revision = "0001"
down_revision = None
branch_labels = None
depends_on = None

def _schema() -> str:
    """The app schema every object must be created in — never public.

    Resolved at migration time (not import time: alembic imports version
    modules while scanning heads, when no op context exists). env.py passes
    the value through MigrationContext.opts; the Settings fallback keeps the
    script runnable in unusual harnesses. Validated as a plain SQL identifier
    (config.SQL_IDENTIFIER_RE), so f-string interpolation below is safe.
    """
    return op.get_context().opts.get("db_schema") or get_settings().db_schema


_connect_identity: tuple[str, str] | None = None


def _connecting_as() -> tuple[str, str]:
    """(current_user, current_database), read ONCE and cached.

    Fetched before any statement that might fail: after an error the migration
    transaction is aborted and cannot be queried, and the message an operator
    gets is only actionable if it names the role and database to grant.
    """
    global _connect_identity
    if _connect_identity is None:
        row = op.get_bind().execute(
            text("SELECT current_user, current_database()")
        ).one()
        _connect_identity = (row[0], row[1])
    return _connect_identity


def _ensure_extension(name: str) -> str:
    """CREATE EXTENSION IF NOT EXISTS, returning the schema it lives in.

    DEPLOYMENT CAVEAT: CREATE EXTENSION needs CREATE ON DATABASE even for a
    TRUSTED extension (pg_trgm and unaccent both are trusted in PG 17), so on
    a locked-down shared instance the app role may not be allowed to install
    them. That is an operator problem with a one-line DBA fix, and it is
    reported as one: MigrationPrivilegeError makes alembic/env.py print the
    instructions and exit, instead of letting a "function unaccent does not
    exist" surface later at query time or a SQLAlchemy traceback surface now.
    If a DBA already installed the extension (typically into public), the
    IF NOT EXISTS path skips it without any privilege check and the runtime
    search_path (<schema>, public) still resolves it.
    """
    S = _schema()
    role, database = _connecting_as()
    try:
        op.execute(f'CREATE EXTENSION IF NOT EXISTS {name} SCHEMA "{S}"')
    except DBAPIError as exc:
        orig = getattr(exc, "orig", None)
        if isinstance(orig, pg_errors.InsufficientPrivilege):
            raise MigrationPrivilegeError(
                f"Database privilege missing — the server cannot start.\n"
                f"\n"
                f"Food search needs the Postgres extension \"{name}\", and the\n"
                f"role \"{role}\" may not install it into the database\n"
                f"\"{database}\". Even a trusted extension needs CREATE ON\n"
                f"DATABASE.\n"
                f"\n"
                f"Ask a DBA to run this ONCE on that database, then start the\n"
                f"server again:\n"
                f"\n"
                f"    CREATE EXTENSION IF NOT EXISTS {name};\n"
                f"\n"
                f"(optionally add SCHEMA \"{S}\" to install it into the app\n"
                f"schema instead of public — either works, the runtime\n"
                f"search_path is \"{S}, public\"). Do not hand-edit this\n"
                f"migration. See docs/DEPLOY.md §2."
            ) from None
        raise
    row = op.get_bind().execute(
        text(
            "SELECT n.nspname FROM pg_extension e"
            " JOIN pg_namespace n ON n.oid = e.extnamespace WHERE e.extname = :name"
        ),
        {"name": name},
    ).scalar()
    return row or "public"


def upgrade() -> None:
    S = _schema()
    unaccent_schema = _ensure_extension("unaccent")
    _ensure_extension("pg_trgm")

    # --- users (B2 will authenticate against this; B1 only seeds the admin) --
    op.execute(f'''
        CREATE TABLE "{S}".users (
            id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
            username text NOT NULL CONSTRAINT uq_users_username UNIQUE,
            -- Nullable for now; must be unique when present (PG treats NULLs
            -- as distinct, so many rows may leave it empty until B2).
            email text CONSTRAINT uq_users_email UNIQUE,
            password_hash text NOT NULL,
            role text NOT NULL DEFAULT 'user'
                CONSTRAINT ck_users_role CHECK (role IN ('user', 'admin')),
            status text NOT NULL DEFAULT 'active'
                CONSTRAINT ck_users_status
                CHECK (status IN ('pending', 'active', 'suspended')),
            -- NULL = fall back to the instance-wide default (B4 quota).
            max_private_recipes integer,
            created_at timestamptz NOT NULL DEFAULT now(),
            updated_at timestamptz NOT NULL DEFAULT now(),
            approved_at timestamptz,
            approved_by bigint REFERENCES "{S}".users(id),
            suspended_at timestamptz,
            suspension_reason text
        )
    ''')

    # --- meals (ported 1:1 from sqlite, plus user_id) ------------------------
    op.execute(f'''
        CREATE TABLE "{S}".meals (
            id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
            user_id bigint NOT NULL REFERENCES "{S}".users(id) ON DELETE CASCADE,
            date date NOT NULL,
            time time NOT NULL,
            meal_name text NOT NULL,
            quantity double precision NOT NULL,
            unit text NOT NULL,
            calories double precision NOT NULL,
            protein double precision,
            carbs double precision,
            fat double precision,
            fiber double precision,
            sugar double precision,
            notes text,
            created_at timestamptz NOT NULL DEFAULT now()
        )
    ''')
    op.execute(f'CREATE INDEX ix_meals_user_date ON "{S}".meals (user_id, date)')
    op.execute(f'CREATE INDEX ix_meals_date ON "{S}".meals (date)')

    # --- user_settings (table only; endpoints land in B3) --------------------
    op.execute(f'''
        CREATE TABLE "{S}".user_settings (
            user_id bigint PRIMARY KEY
                REFERENCES "{S}".users(id) ON DELETE CASCADE,
            calorie_goal double precision,
            protein_goal double precision,
            carbs_goal double precision,
            fat_goal double precision,
            fiber_goal double precision,
            sugar_goal double precision,
            -- Free-form UI prefs (language, theme, units). B3 defines the keys.
            preferences jsonb NOT NULL DEFAULT '{{}}'::jsonb,
            created_at timestamptz NOT NULL DEFAULT now(),
            updated_at timestamptz NOT NULL DEFAULT now()
        )
    ''')

    # --- foods ----------------------------------------------------------------
    op.execute(f'''
        CREATE TABLE "{S}".foods (
            id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
            fdc_id integer NOT NULL,
            ndb_number integer,
            description text NOT NULL,
            food_class text,
            food_category text,
            scientific_name text,
            -- Language-ready for the B6 translation pipeline: the same USDA
            -- fdc_id may legitimately exist once per language, hence the
            -- composite uniqueness below instead of fdc_id alone.
            language text NOT NULL DEFAULT 'en',
            calories double precision,
            protein double precision,
            carbs double precision,
            fat double precision,
            all_nutrients jsonb,
            food_portions jsonb,
            nutrient_conversion_factors jsonb,
            data_type text DEFAULT 'Foundation',
            publication_date text,
            is_historical_reference boolean NOT NULL DEFAULT false,
            created_at timestamptz NOT NULL DEFAULT now(),
            updated_at timestamptz NOT NULL DEFAULT now(),
            CONSTRAINT uq_foods_fdc_id_language UNIQUE (fdc_id, language)
        )
    ''')
    op.execute(f'CREATE INDEX idx_foods_language ON "{S}".foods (language)')
    op.execute(f'CREATE INDEX idx_foods_category ON "{S}".foods (food_category)')
    op.execute(f'CREATE INDEX idx_foods_calories ON "{S}".foods (calories)')

    # fold(text): accent-folded lowercase, the normalisation both the query and
    # the indexes use. Postgres marks unaccent() STABLE (it reads a dictionary
    # file), which expression indexes reject; wrapping it in an IMMUTABLE
    # function pinned to the extension's schema is the standard, safe idiom —
    # the ruleset never changes at runtime. STRICT so fold(NULL) IS NULL.
    op.execute(f'''
        CREATE FUNCTION "{S}".fold(text) RETURNS text
        LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT
        AS $$ SELECT "{unaccent_schema}".unaccent(lower($1)) $$
    ''')

    # GIN trigram indexes on the folded expressions keep LIKE '%…%' fast.
    # One per searched field so the OR in the search predicate can bitmap-OR
    # them (the old FTS5 index covered exactly these three fields).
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


def downgrade() -> None:
    S = _schema()
    # Extensions are deliberately NOT dropped: on a shared instance other
    # projects may depend on them, and re-creating needs elevated privileges.
    op.execute(f'DROP TABLE IF EXISTS "{S}".user_settings')
    op.execute(f'DROP TABLE IF EXISTS "{S}".meals')
    op.execute(f'DROP TABLE IF EXISTS "{S}".foods')
    op.execute(f'DROP TABLE IF EXISTS "{S}".users')
    op.execute(f'DROP FUNCTION IF EXISTS "{S}".fold(text)')
