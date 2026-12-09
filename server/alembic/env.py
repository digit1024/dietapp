"""Alembic environment — async engine, app-schema pinned.

Two things make this env.py special:

1. The database URL and schema come from the app Settings (DATABASE_URL /
   DB_SCHEMA), never from alembic.ini, so the CLI and the programmatic startup
   path (app.db.run_migrations) configure identically. A caller may inject a
   Settings object via ``cfg.attributes["settings"]`` to target another
   database (the test suite uses this).
2. Every migration connection is pinned to ``search_path = <db_schema>,
   public`` through libpq options, and the app schema is created up front, so
   unqualified DDL in version scripts lands in the app schema and never in
   public. Version scripts still schema-qualify explicitly for clarity.

Migrations are hand-written SQL (op.execute) — there is no ORM metadata to
autogenerate from; the app queries through raw psycopg (docs/STACK.md §6).
"""

import asyncio
from logging.config import fileConfig

from alembic import context
from sqlalchemy import pool
from sqlalchemy.engine import Connection
from sqlalchemy.ext.asyncio import async_engine_from_config

from app.config import get_settings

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
        # as a plain SQL identifier by Settings, so interpolation is safe.
        connect_args={"options": f"-csearch_path={SCHEMA},public"},
    )

    async with connectable.connect() as connection:
        # Must exist before alembic looks for <schema>.alembic_version.
        await connection.exec_driver_sql(f'CREATE SCHEMA IF NOT EXISTS "{SCHEMA}"')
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
    asyncio.run(run_async_migrations())


if context.is_offline_mode():
    run_migrations_offline()
else:
    run_migrations_online()
