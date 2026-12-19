"""Alembic environment — async engine, app-schema pinned.

Two things make this env.py special:

1. The database URL and schema come from the app Settings (DATABASE_URL /
   DB_SCHEMA), never from alembic.ini, so the CLI and the programmatic startup
   path (app.db.run_migrations) configure identically. A caller may inject a
   Settings object via ``cfg.attributes["settings"]`` to target another
   database (the test suite uses this).
2. Every migration connection is pinned to ``search_path = <db_schema>,
   public`` through libpq options, and the app schema is created up front *if
   it is missing*, so unqualified DDL in version scripts lands in the app
   schema and never in public. Version scripts still schema-qualify
   explicitly for clarity. The existence check matters: ``CREATE SCHEMA IF NOT
   EXISTS`` still demands CREATE ON DATABASE even when the schema is already
   there, which would make the documented least-privilege deployment (a DBA
   pre-creates the schema and grants only schema-level privileges) unstartable.

3. Two failure kinds have an operator fix, not a debugger's: a missing
   database privilege and data a migration refuses to express. Both are
   reported as the worded message the version code raised, plus their own
   exit code (``app.db.EXIT_PRIVILEGES`` / ``app.db.EXIT_DATA``) — never as a
   SQLAlchemy traceback. See ``_ensure_schema`` here and
   ``_ensure_extension`` in ``versions/0001_initial_schema.py`` for the
   privilege path, and ``versions/0007_off_foods.py``'s preflights for the
   data path (``app.db.MigrationPrivilegeError`` /
   ``app.db.MigrationDataError`` are the handled classes).

Migrations are hand-written SQL (op.execute) — there is no ORM metadata to
autogenerate from; the app queries through raw psycopg (docs/STACK.md §6).
"""

import asyncio
import sys
from logging.config import fileConfig

from alembic import context
from psycopg import errors as pg_errors
from sqlalchemy import pool, text
from sqlalchemy.engine import Connection
from sqlalchemy.exc import DBAPIError
from sqlalchemy.ext.asyncio import async_engine_from_config

from app.config import get_settings

# MigrationPrivilegeError / MigrationDataError are defined in app.db (which owns
# migrations); version scripts raise them and env.py turns them into operator
# messages. env.py importing app.db is the reverse of the usual direction but
# there is no cycle — app.db imports alembic lazily, inside run_migrations().
from app.db import EXIT_DATA, EXIT_PRIVILEGES, MigrationDataError, MigrationPrivilegeError

config = context.config
if config.config_file_name is not None:
    # disable_existing_loggers=False: run_migrations() executes inside the
    # server process; the default would silence uvicorn's loggers.
    fileConfig(config.config_file_name, disable_existing_loggers=False)

settings = config.attributes.get("settings") or get_settings()
SCHEMA = settings.db_schema

# SQLAlchemy needs its dialect prefix; psycopg3 is the driver.
_db_url = settings.database_url
if _db_url.startswith("postgresql://"):
    _db_url = "postgresql+psycopg://" + _db_url[len("postgresql://"):]
config.set_main_option("sqlalchemy.url", _db_url)

target_metadata = None


def _schema_privilege_help(role: str, database: str) -> str:
    """What a DBA has to run when the role may not create its own schema."""
    return (
        f"Database privilege missing — the server cannot start.\n"
        f"\n"
        f"The role \"{role}\" may not create the schema \"{SCHEMA}\" in the\n"
        f"database \"{database}\". Ask a DBA to run ONE of the following on that\n"
        f"database, then start the server again:\n"
        f"\n"
        f"  (a) least privilege — pre-create the schema, grant only it:\n"
        f"        CREATE SCHEMA \"{SCHEMA}\" AUTHORIZATION \"{role}\";\n"
        f"      or, if the DBA should stay the owner:\n"
        f"        CREATE SCHEMA \"{SCHEMA}\";\n"
        f"        GRANT USAGE, CREATE ON SCHEMA \"{SCHEMA}\" TO \"{role}\";\n"
        f"\n"
        f"  (b) or let the application create it itself:\n"
        f"        GRANT CREATE ON DATABASE \"{database}\" TO \"{role}\";\n"
        f"\n"
        f"Production should use (a): with a pre-created schema the app never\n"
        f"needs CREATE ON DATABASE. Note that food search also needs the\n"
        f"pg_trgm and unaccent extensions — see docs/DEPLOY.md §2."
    )


async def _ensure_schema(connection: Connection) -> None:
    """Create the app schema ONLY when it does not already exist.

    `CREATE SCHEMA IF NOT EXISTS` is not privilege-free when the schema is
    already there: Postgres checks CREATE ON DATABASE before it ever evaluates
    the IF NOT EXISTS clause. That made the least-privilege shape documented in
    docs/DEPLOY.md §2 — a DBA pre-creates the schema and grants only
    USAGE, CREATE ON SCHEMA — impossible to start with, and the failure was a
    raw `permission denied for database` traceback with no mention of what to
    grant. Reading pg_namespace first needs no privilege at all, so a
    pre-provisioned schema now migrates without CREATE ON DATABASE.
    """
    exists = (
        await connection.execute(
            text("SELECT 1 FROM pg_namespace WHERE nspname = :name"), {"name": SCHEMA}
        )
    ).first()
    if exists is not None:
        return
    role, database = (
        await connection.execute(text("SELECT current_user, current_database()"))
    ).one()
    try:
        await connection.exec_driver_sql(f'CREATE SCHEMA IF NOT EXISTS "{SCHEMA}"')
    except DBAPIError as exc:
        if isinstance(getattr(exc, "orig", None), pg_errors.InsufficientPrivilege):
            raise MigrationPrivilegeError(
                _schema_privilege_help(role, database)
            ) from None
        raise


def do_run_migrations(connection: Connection) -> None:
    context.configure(
        connection=connection,
        target_metadata=target_metadata,
        version_table_schema=SCHEMA,
        # Extra kwargs land in MigrationContext.opts, which version scripts
        # read via op.get_context().opts["db_schema"] so every object they
        # create goes into the same schema this env resolved.
        db_schema=SCHEMA,
    )
    with context.begin_transaction():
        context.run_migrations()


async def run_async_migrations() -> None:
    connectable = async_engine_from_config(
        config.get_section(config.config_ini_section, {}),
        prefix="sqlalchemy.",
        poolclass=pool.NullPool,
        # Pin search_path for every migration connection. SCHEMA is validated
        # as a plain SQL identifier by Settings, so interpolation is safe — and
        # it is stripped by that same validator, which matters here: a stray
        # newline would end this `options` token and silently drop `public` off
        # the migration search_path (config.SQL_IDENTIFIER_RE).
        connect_args={"options": f"-csearch_path={SCHEMA},public"},
    )

    async with connectable.connect() as connection:
        # Must exist before alembic looks for <schema>.alembic_version.
        await _ensure_schema(connection)
        await connection.commit()
        await connection.run_sync(do_run_migrations)

    await connectable.dispose()


def run_migrations_offline() -> None:
    context.configure(
        url=config.get_main_option("sqlalchemy.url"),
        target_metadata=target_metadata,
        literal_binds=True,
        dialect_opts={"paramstyle": "named"},
        version_table_schema=SCHEMA,
        db_schema=SCHEMA,
    )
    with context.begin_transaction():
        context.run_migrations()


def run_migrations_online() -> None:
    try:
        asyncio.run(run_async_migrations())
    except MigrationPrivilegeError as exc:
        # A missing privilege has a known DBA fix; it is not a bug to debug.
        # Print the instructions and stop with a distinct exit code rather than
        # dropping a ~100-line SQLAlchemy traceback — full of local file paths
        # and no mention of what to grant — on whoever reads `docker logs`.
        # Both entry points land here: `alembic upgrade head` and the app
        # lifespan's app.db.run_migrations.
        print(f"\n{exc}\n", file=sys.stderr)
        raise SystemExit(EXIT_PRIVILEGES) from None
    except MigrationDataError as exc:
        # The migration refused to run on the stored data; the rows and the
        # fix are named in the message, and the rolled-back transaction left
        # the database at its previous revision. Same operator treatment as
        # the privilege error: clean message + distinct exit code, never a
        # traceback — whichever direction (upgrade or downgrade) was asked
        # for, and whichever entry point ran it.
        print(f"\n{exc}\n", file=sys.stderr)
        raise SystemExit(EXIT_DATA) from None


if context.is_offline_mode():
    run_migrations_offline()
else:
    run_migrations_online()
