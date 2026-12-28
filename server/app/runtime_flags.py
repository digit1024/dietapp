"""Runtime feature flags — admin-controlled overrides persisted in Postgres.

A few switches must be flippable WITHOUT a redeploy and must survive a restart.
The environment variable is only the startup default:

    env setting  ──seed once──►  app_runtime_flags row  ──wins──►  resolved value

For example ``REGISTRATION_ENABLED=false`` seeds ``registration_enabled=false``
when migration 0006 runs; after that, an admin toggle in
``POST /api/v1/admin/registration`` writes the row and THAT value is what the
public status route, the admin route, and the flag-gated ``/register`` route all
resolve — including after every restart.

Layering (docs/STACK.md §2): like the other business modules this file never
imports FastAPI and knows nothing about ``Request``/``Response``. It may import
``config``, ``users`` (the audit writer only), ``psycopg``, and the stdlib.

The resolved value is cached IN PROCESS. The v1 deployment is a single uvicorn
container, so that cache is exact: every write goes through this module and
updates the cache only after the database transaction committed. Scaling to more
than one worker/replica would need a shared store or a cross-process
invalidation signal (docs/DEPLOY.md §9) — the cache would otherwise go stale per
process.
"""

import logging

from .config import Settings, get_settings
from .users import record_audit

log = logging.getLogger("dietapp.runtime_flags")

# The persisted keys. The table is generic: a new switch is a new constant plus a
# resolver, never a new table.
REGISTRATION_ENABLED = "registration_enabled"
# Stored only once an admin chooses a mode; until then the env default applies.
REGISTRATION_AUTO_APPROVE = "registration_auto_approve"

# In-process cache of the persisted overrides. Absent key = no override stored,
# so the env default applies. Kept small and authoritative per process — see the
# module docstring for the single-process caveat.
_overrides: dict[str, bool] = {}


def reset_runtime_flags() -> None:
    """Forget every cached override (tests, and a fresh startup).

    Does not touch the database: the next ``load_runtime_flags`` re-reads it.
    """
    _overrides.clear()


def registration_enabled(settings: Settings | None = None) -> bool:
    """The resolved self-registration switch used by EVERY caller.

    The persisted override wins when one exists; otherwise the env default
    (``Settings.registration_enabled``) applies. Deliberately synchronous and
    database-free: the flag-gated ``/register`` route must answer from inside
    ``APIRoute.matches``, before a connection is ever borrowed. The value is
    refreshed at startup (``load_runtime_flags``) and by the admin toggle.
    """
    override = _overrides.get(REGISTRATION_ENABLED)
    if override is not None:
        return override
    return (settings or get_settings()).registration_enabled


def registration_approval(settings: Settings | None = None) -> str:
    """``automatic`` or ``manual``: does a new sign-up wait for an admin?"""
    override = _overrides.get(REGISTRATION_AUTO_APPROVE)
    if override is not None:
        return "automatic" if override else "manual"
    return (settings or get_settings()).registration_approval


async def load_runtime_flags(conn) -> dict[str, bool]:
    """Load the persisted overrides into the in-process cache.

    Called once from the app lifespan, AFTER migrations and pool init. A fresh
    load REPLACES the cache, so a restart (or a test that reloads) can never
    leave a stale value behind.
    """
    cur = await conn.execute("SELECT key, value FROM app_runtime_flags")
    rows = await cur.fetchall()
    loaded = {row["key"]: bool(row["value"]) for row in rows}
    _overrides.clear()
    _overrides.update(loaded)
    log.info("runtime flags loaded: %s", loaded)
    return loaded


async def set_registration_approval(conn, actor_id: int | None, mode: str) -> str:
    """Persist and audit the approval mode, with the guarantees of
    ``set_registration_enabled``. Applies to later sign-ups only: accounts that
    are already pending keep waiting for an admin."""
    automatic = mode == "automatic"
    async with conn.transaction():
        await _store(conn, REGISTRATION_AUTO_APPROVE, automatic, actor_id)
        await record_audit(
            conn, actor_id, "registration.approval", None, f"approval={mode}"
        )
    _overrides[REGISTRATION_AUTO_APPROVE] = automatic
    return mode


async def _store(conn, key: str, value: bool, actor_id: int | None) -> None:
    await conn.execute(
        "INSERT INTO app_runtime_flags (key, value, updated_at, updated_by_user_id)"
        " VALUES (%s, %s, now(), %s)"
        " ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value,"
        " updated_at = now(), updated_by_user_id = EXCLUDED.updated_by_user_id",
        (key, value, actor_id),
    )


async def set_registration_enabled(conn, actor_id: int | None, enabled: bool) -> bool:
    """Persist the self-registration override and audit it, atomically.

    The upsert (one row, ``key`` is the primary key) and the ``admin_audit_log``
    row are written in the SAME transaction, so a crash can never leave a
    switched flag without its audit trail. The ``registration.enable`` /
    ``registration.disable`` action has a NULL target (no user is affected) and
    a detail of ``enabled=true|false`` — never any user data or credential.

    The in-process cache is updated only AFTER the transaction commits: a failed
    write raises and leaves both the cache and the public status route on the
    previous value.
    """
    action = "registration.enable" if enabled else "registration.disable"
    detail = f"enabled={'true' if enabled else 'false'}"
    async with conn.transaction():
        await _store(conn, REGISTRATION_ENABLED, enabled, actor_id)
        await record_audit(conn, actor_id, action, None, detail)
    _overrides[REGISTRATION_ENABLED] = bool(enabled)
    return bool(enabled)
