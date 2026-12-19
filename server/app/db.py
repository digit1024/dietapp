"""Postgres connection layer: async pool, migrations, and startup bootstrap.

One `psycopg_pool.AsyncConnectionPool` is opened in the app lifespan and closed
on shutdown. Every pooled connection gets `SET search_path TO <db_schema>,
public` through the pool's `configure` hook, so all app objects resolve to (and
are created in) the configured schema and never in `public`; `public` stays on
the path only so pg_trgm/unaccent helpers resolve wherever they were installed.

Migrations are Alembic (server/alembic/). `run_migrations()` is the single
entry point, used both by the lifespan and by tooling; it is idempotent and
serialised across processes by a Postgres advisory lock.

The sqlite3 `check_same_thread` bug class (connection created on one threadpool
worker, handler executed on another → ProgrammingError 500s under concurrency)
is structurally impossible here: connections are async and never cross threads.
"""

import logging
from pathlib import Path

import psycopg
from psycopg import sql
from psycopg.rows import dict_row
from psycopg_pool import AsyncConnectionPool

from .config import Settings, get_settings

log = logging.getLogger("dietapp.db")

SERVER_ROOT = Path(__file__).resolve().parents[1]
ALEMBIC_INI = SERVER_ROOT / "alembic.ini"
ALEMBIC_DIR = SERVER_ROOT / "alembic"

# Arbitrary fixed key serialising concurrent `alembic upgrade` runs (e.g. two
# containers briefly overlapping during a redeploy) on the same database.
MIGRATION_LOCK_KEY = 7_240_001

# Distinct exit code for "a DBA has to grant something", so an orchestrator can
# tell it apart from a migration that is actually broken.
EXIT_PRIVILEGES = 2

# Distinct exit code for "the stored data cannot pass a migration's guard", so
# an orchestrator can tell a data fix-up apart from a privilege gap (2) and a
# genuinely broken migration (generic 1). See MigrationDataError.
EXIT_DATA = 3

_pool: AsyncConnectionPool | None = None


class MigrationPrivilegeError(RuntimeError):
    """A migration needs a database privilege the connecting role does not have.

    The message is written for the OPERATOR, not for a debugger: the exact SQL
    a DBA should run once, the role and database it should be run for, and
    nothing else. alembic/env.py prints it and exits with EXIT_PRIVILEGES
    instead of letting a ~100-line SQLAlchemy traceback (full of local file
    paths) be the only thing in `docker logs`.
    """


class MigrationDataError(RuntimeError):
    """A migration refuses to run because the STORED DATA cannot be expressed
    in the shape it targets.

    Operator-actionable exactly like MigrationPrivilegeError — the message
    names the problem rows and what to fix, and alembic/env.py prints it and
    exits with EXIT_DATA rather than a traceback (repo-wide rule for worded
    migration failures: the class lives here, next to the precedent, so every
    version script raises the same handled types). Because alembic runs each
    migration step inside its transaction, a refusal leaves the database
    fully at the source revision: nothing was changed.
    """


def get_pool() -> AsyncConnectionPool:
    if _pool is None:
        raise RuntimeError("database pool is not open (app not started?)")
    return _pool


async def _configure(conn: psycopg.AsyncConnection) -> None:
    """Per-connection init: pin search_path to the app schema and cap runaway
    queries. Runs on every new pooled connection."""
    settings = get_settings()
    await conn.execute(
        sql.SQL("SET search_path TO {}, public").format(sql.Identifier(settings.db_schema))
    )
    if settings.db_statement_timeout_ms > 0:
        # SET does not accept bound parameters; set_config does. Session scope
        # (false) — pooled connections keep the setting for their lifetime.
        await conn.execute(
            "SELECT set_config('statement_timeout', %s, false)",
            (str(settings.db_statement_timeout_ms),),
        )


async def init_pool(settings: Settings | None = None) -> AsyncConnectionPool:
    global _pool
    if _pool is not None:
        return _pool
    settings = settings or get_settings()
    _pool = AsyncConnectionPool(
        settings.database_url,
        min_size=settings.db_pool_min_size,
        max_size=settings.db_pool_max_size,
        # autocommit: each statement is its own transaction, matching the
        # per-operation commit the sqlite code did. Every write path is a
        # single statement (INSERT ... RETURNING, UPDATE, DELETE).
        kwargs={"autocommit": True, "row_factory": dict_row},
        configure=_configure,
        check=AsyncConnectionPool.check_connection,
        open=False,
        name="dietapp",
    )
    await _pool.open(wait=True)
    log.info(
        "db pool open (min=%d max=%d schema=%s)",
        settings.db_pool_min_size,
        settings.db_pool_max_size,
        settings.db_schema,
    )
    return _pool


async def close_pool() -> None:
    global _pool
    if _pool is not None:
        await _pool.close()
        _pool = None


def _alembic_config(settings: Settings):
    from alembic.config import Config

    cfg = Config(str(ALEMBIC_INI))
    cfg.set_main_option("script_location", str(ALEMBIC_DIR))
    # env.py prefers this over get_settings() so callers (tests, scripts) can
    # target a different database without touching the environment.
    cfg.attributes["settings"] = settings
    return cfg


_head_rev_cache: str | None = None


def _head_revision(settings: Settings) -> str:
    # Memoised: the script directory cannot change while the process runs, and
    # this keeps the per-startup (and per-test) fast path off the filesystem.
    global _head_rev_cache
    if _head_rev_cache is None:
        from alembic.script import ScriptDirectory

        _head_rev_cache = (
            ScriptDirectory.from_config(_alembic_config(settings)).get_current_head() or ""
        )
    return _head_rev_cache


def _current_revision(settings: Settings) -> str | None:
    """The database's alembic_version, or None when unset/unreachable."""
    query = sql.SQL("SELECT version_num FROM {}.alembic_version").format(
        sql.Identifier(settings.db_schema)
    )
    try:
        with psycopg.connect(settings.database_url, autocommit=True, connect_timeout=10) as conn:
            row = conn.execute(query).fetchone()
            return row[0] if row else None
    except psycopg.Error:
        return None


def run_migrations(settings: Settings | None = None) -> None:
    """Bring the database schema to head. Synchronous (call from async code via
    `asyncio.to_thread`).

    Idempotent: a fast-path check skips Alembic entirely when the database
    already reports the head revision, which keeps app startup — and the
    per-test lifespan — cheap. Concurrent processes are serialised by a
    pg_advisory_lock so overlapping redeploys cannot race DDL.
    """
    settings = settings or get_settings()
    if _current_revision(settings) == _head_revision(settings):
        return
    from alembic import command

    with psycopg.connect(settings.database_url, autocommit=True, connect_timeout=10) as lock:
        lock.execute("SELECT pg_advisory_lock(%s)", (MIGRATION_LOCK_KEY,))
        try:
            # Re-check under the lock: another process may have migrated
            # while this one was waiting.
            if _current_revision(settings) != _head_revision(settings):
                log.info("running alembic upgrade head")
                command.upgrade(_alembic_config(settings), "head")
        finally:
            lock.execute("SELECT pg_advisory_unlock(%s)", (MIGRATION_LOCK_KEY,))


async def ensure_admin_user(conn: psycopg.AsyncConnection, settings: Settings) -> None:
    """Seed the bootstrap admin — the FIRST admin only.

    Since B2, login authenticates against the users table; ADMIN_USER /
    ADMIN_PASSWORD* are read here and nowhere else. They exist so a fresh
    deployment has one working admin account; operators should change that
    password after first login (POST /api/v1/me/password or
    scripts/manage_users.py reset-password).

    Idempotent (ON CONFLICT DO NOTHING) and deliberately does not rotate the
    stored hash when ADMIN_PASSWORD* changes — a redeploy must not silently
    resurrect a password the admin has since changed. The fast SELECT first
    keeps the PBKDF2 cost off the common path.
    """
    from .security import effective_admin_hash

    cur = await conn.execute("SELECT id FROM users WHERE username = %s", (settings.admin_user,))
    row = await cur.fetchone()
    if row:
        user_id = row["id"]
    else:
        cur = await conn.execute(
            "INSERT INTO users (username, password_hash, role, status, approved_at)"
            " VALUES (%s, %s, 'admin', 'active', now())"
            " ON CONFLICT (username) DO NOTHING RETURNING id",
            (settings.admin_user, effective_admin_hash(settings)),
        )
        inserted = await cur.fetchone()
        if inserted is None:  # lost a race with another starting instance
            cur = await conn.execute(
                "SELECT id FROM users WHERE username = %s", (settings.admin_user,)
            )
            inserted = await cur.fetchone()
        user_id = inserted["id"]
        log.info("seeded bootstrap admin user %r", settings.admin_user)
    # Every account owns a settings row from birth (see users.create_user);
    # the bootstrap admin is no exception.
    await conn.execute(
        "INSERT INTO user_settings (user_id) VALUES (%s) ON CONFLICT (user_id) DO NOTHING",
        (user_id,),
    )
