"""Users domain — accounts, credential checks, admin transitions, audit log.

Pure business logic like aggregate.py and foods.py: async functions that take
an open connection plus plain values and return plain dicts / dataclasses.
Nothing here imports FastAPI; domain failures are raised as ``UserError``
subclasses and translated into the standard error envelope by
``routers/errors.py``.

Security invariants enforced in this module (docs/STACK.md §5):

* **The admin-never-sees-user-data invariant starts here.** No function in
  this module ever selects from ``meals`` (except a bare ``COUNT(*)`` for the
  admin user list) or from ``user_settings``. ``account_dict`` is the only
  serialiser for user rows and whitelists its fields, so ``password_hash``
  can never ride along onto the wire.
* Passwords are verified with ``security.verify_password`` (PBKDF2, constant
  time). An unknown username still burns one full PBKDF2 verification against
  a dummy hash, so login timing does not reveal whether an account exists.
* Authorisation never trusts JWT claims: ``deps.current_user`` reloads the
  user through ``load_for_auth`` on EVERY request, which is what makes a
  suspension or demotion take effect immediately.
"""

import secrets
from dataclasses import dataclass
from datetime import datetime

from psycopg import errors as pg_errors

# Reused rather than duplicated: iso() is the project's single temporal wire
# format and clamp/pagination meta keep every collection endpoint identical.
from .aggregate import clamp_pagination, iso, offset_pagination_meta
from .security import hash_password, verify_password

ROLES = ("user", "admin")

# Names a public sign-up may not take, because other people would trust them.
# Compared in lower case. Admins can still create them (and the bootstrap admin).
RESERVED_USERNAMES = frozenset({
    "abuse", "admin", "administrator", "anonymous", "api", "billing", "contact",
    "diet", "dietapp", "diet-tracker", "diet.tracker", "diet_tracker",
    "diettracker", "help", "helpdesk", "info", "mail", "me", "mod", "moderator",
    "noreply", "no-reply", "official", "operator", "owner", "postmaster",
    "privacy", "root", "security", "staff", "support", "sysadmin", "system",
    "team", "user", "webmaster",
})
# unconfirmed: signed up, email address not proven yet (account_email.py).
STATUSES = ("pending", "active", "suspended", "unconfirmed")

# Minimum length for every password the service accepts (creation, change,
# admin reset, CLI). One constant, one place — never re-derive it per call
# site, and never store anything but the PBKDF2 hash from security.py.
MIN_PASSWORD_LENGTH = 8
WEAK_PASSWORD_MESSAGE = f"Password must be at least {MIN_PASSWORD_LENGTH} characters"

# Every admin action writes one admin_audit_log row with one of these action
# tokens. The audit-read endpoint and the tests treat this tuple as the
# authoritative vocabulary. Most actions change an account; the runtime-flag
# toggles (registration.enable / registration.disable) have a NULL target — no
# account is affected, but switching a public capability is an administrative
# act and is attributable after the fact all the same.
AUDIT_ACTIONS = (
    "user.create",
    "user.approve",
    "user.suspend",
    "user.reactivate",
    "user.set_role",
    "user.set_quota",
    "user.reset_password",
    "user.delete",
    "registration.enable",
    "registration.disable",
    "registration.approval",
)


@dataclass(frozen=True, slots=True)
class User:
    """The authenticated principal, reloaded from the DB on every request.

    `role` and `status` here are the CURRENT database values — never token
    claims — so require_admin and the active-status gate cannot go stale.
    """

    id: int
    username: str
    email: str | None
    role: str
    status: str


class UserError(Exception):
    """Base class for user-domain failures. Routers translate; never raised
    straight to a client."""


class UserNotFound(UserError):
    pass


class InvalidCredentials(UserError):
    """Unknown username or wrong password — deliberately indistinguishable."""


class AccountNotActive(UserError):
    def __init__(self, status: str):
        super().__init__(f"account is {status}")
        self.status = status


class WeakPassword(UserError):
    pass


class BadCurrentPassword(UserError):
    pass


class SignupLimitReached(UserError):
    """The per-address or the server-wide daily sign-up budget is used up."""


class DuplicateField(UserError):
    def __init__(self, field: str):
        super().__init__(f"{field} already exists")
        self.field = field


class InvalidUserState(UserError):
    """The transition is not legal from the account's current status."""


class SelfOperation(UserError):
    """An admin may not suspend or demote their own account."""


class CaptchaRejected(UserError):
    pass


_dummy_hash_cache: str | None = None


def _dummy_hash() -> str:
    """A real PBKDF2 hash verified against when the username is unknown, so
    the not-found path costs the same time as the wrong-password path."""
    global _dummy_hash_cache
    if _dummy_hash_cache is None:
        _dummy_hash_cache = hash_password(secrets.token_hex(16))
    return _dummy_hash_cache


def check_password_strength(password: str) -> None:
    if len(password) < MIN_PASSWORD_LENGTH:
        raise WeakPassword(WEAK_PASSWORD_MESSAGE)


async def get_by_username(conn, username: str) -> dict | None:
    cur = await conn.execute("SELECT * FROM users WHERE username = %s", (username,))
    return await cur.fetchone()


async def get_by_id(conn, user_id: int) -> dict | None:
    cur = await conn.execute("SELECT * FROM users WHERE id = %s", (user_id,))
    return await cur.fetchone()


async def _require_user(conn, user_id: int) -> dict:
    row = await get_by_id(conn, user_id)
    if row is None:
        raise UserNotFound(f"no user with id {user_id}")
    return row


async def load_for_auth(conn, *, uid=None, username: str | None = None,
                        epoch=None) -> User | None:
    """The per-request authorisation load used by ``deps.current_user``.

    One indexed lookup per request: the primary key when the token carries
    `uid` (every token this server issues does), or the unique username index
    as a fallback for tokens minted before B2 added the claim. Returns None
    when the account no longer exists. Deliberately NOT cached — a cache is
    exactly where the stale-role/stale-status bug this design avoids would
    creep back in, and a PK read on a pooled connection costs nothing worth
    trading correctness for.

    When BOTH identity claims are present they must AGREE: `uid` resolves the
    row and its `username` is then required to equal `sub`. A token whose
    claims disagree is rejected outright rather than resolved by whichever
    claim happens to be checked first — otherwise a caller holding the signing
    key could mint `{"sub": "alice", "uid": <admin id>}` and be served the
    admin's identity, which is precisely what docs/STACK.md §5 says must never
    happen. A `uid` that is present but not an integer is rejected for the
    same reason: it is not a claim this server mints. A `uid` that IS an
    integer but resolves to no row is rejected too, without falling back to
    `sub` — otherwise a token minted for a since-deleted username would
    authenticate against a later account re-created under the same name. The
    username fallback is for an ABSENT uid only (pre-B2 tokens). The
    comparison is a plain one — both sides come from a validly-signed token,
    so there is no secret whose timing could leak.

    ``epoch`` is the JWT's session epoch (0 for tokens without the claim). A
    password reset raises the account's, and every older token stops working.
    None skips the check, for credentials that are revoked in their own table.
    """
    row = None
    if uid is not None:
        try:
            row = await get_by_id(conn, int(uid))
        except (TypeError, ValueError):
            # A PRESENT `uid` that is not an integer is not a claim this server
            # minted (create_token always writes the row's int id), so the token
            # as a whole is untrustworthy: fail closed rather than fall back to
            # `sub`. An ABSENT uid is the documented pre-B2 case and still
            # resolves by username below.
            return None
        # A PRESENT `uid` that resolves to no row is equally one this server
        # would never have written (it always mints a live account's id). Fail
        # closed: falling back to `sub` would let a token for a since-deleted
        # username re-authenticate against a later account re-created under the
        # same name.
        if row is None:
            return None
        if username is not None and row["username"] != username:
            return None
    elif username:
        row = await get_by_username(conn, username)
    if row is None or (epoch is not None and row["session_epoch"] != epoch):
        return None
    return User(
        id=row["id"],
        username=row["username"],
        email=row["email"],
        role=row["role"],
        status=row["status"],
    )


async def verify_current_password(conn, user_id: int, password: str) -> bool:
    """Re-authentication helper: does ``password`` match the user's stored hash?

    Used by the PAT mint endpoint (B8a), which requires the current password so
    a hijacked session cannot create a persistent credential. Verification is
    ``security.verify_password`` (PBKDF2, constant-time compare) — the same
    scheme as login; a missing row is simply False.
    """
    row = await get_by_id(conn, user_id)
    if row is None:
        return False
    return verify_password(password, row["password_hash"])


async def check_credentials(conn, username: str, password: str) -> dict:
    """The row for a correct username and password, WHATEVER its status.

    Raises InvalidCredentials for BOTH an unknown username and a wrong
    password (same exception, same message, same PBKDF2 cost), so login is
    not a username-enumeration oracle.
    """
    row = await get_by_username(conn, username)
    if row is None:
        verify_password(password, _dummy_hash())  # timing equaliser
        raise InvalidCredentials("invalid credentials")
    if not verify_password(password, row["password_hash"]):
        raise InvalidCredentials("invalid credentials")
    return row


async def authenticate(conn, username: str, password: str) -> dict:
    """check_credentials for an ACTIVE account. AccountNotActive is raised only
    after the password checked out — see the enumeration note in routers/auth.py.
    """
    row = await check_credentials(conn, username, password)
    if row["status"] != "active":
        raise AccountNotActive(row["status"])
    return row


def setup_status(completed_at, version) -> str:
    """Derive the admin-list setup status from account metadata ONLY.

    ``pending``  — no completion timestamp (new, reset, or interrupted setup)
    ``done``     — completed v1 or later
    ``legacy``   — timestamp set, version 0 (grandfathered before v1)

    Lives here because it is derived from ``users`` columns; ``profile``
    re-exports it for the onboarding domain without importing this module.
    """
    if completed_at is None:
        return "pending"
    return "done" if int(version or 0) >= 1 else "legacy"


def account_dict(row, meal_count: int | None = None, setup: str | None = None) -> dict:
    """The ONLY wire shape for a user row: account metadata, whitelisted.

    `password_hash`, `suspension_reason` internals and anything from `meals`
    or `user_settings` are structurally excluded — the admin-never-sees-user-
    data invariant is enforced by what this function can express. The
    optional `meal_count` is a bare COUNT (non-content aggregate) so admins
    can see account activity without seeing any meal. `setup` is the derived
    onboarding status (account metadata) and is added ONLY on the admin list,
    keeping login/`/me` wire shapes unchanged.
    """

    def ts(key: str):
        value = row.get(key)
        return iso(value) if isinstance(value, datetime) else value

    account = {
        "id": row["id"],
        "username": row["username"],
        "email": row.get("email"),
        "email_verified": row.get("email_verified_at") is not None,
        "role": row["role"],
        "status": row["status"],
        "created_at": ts("created_at"),
        "approved_at": ts("approved_at"),
        "suspended_at": ts("suspended_at"),
        "max_private_recipes": row.get("max_private_recipes"),
    }
    if meal_count is not None:
        account["meal_count"] = meal_count
    if setup is not None:
        account["setup"] = setup
    return account


def _duplicate_field(exc: pg_errors.UniqueViolation) -> str:
    constraint = getattr(getattr(exc, "diag", None), "constraint_name", "") or ""
    if "email" in constraint:
        return "email"
    return "username"


async def record_audit(conn, actor_id: int | None, action: str, target_user_id: int | None,
                       detail: str | None = None) -> None:
    """Append one admin_audit_log row. `actor_id` is NULL for operations that
    did not come from an API admin session (e.g. scripts/manage_users.py).
    `target_user_id` is NULL when no account is affected (global-template and
    runtime-flag changes). `detail` must never contain a password, hash, or
    token."""
    await conn.execute(
        "INSERT INTO admin_audit_log (actor_user_id, action, target_user_id, detail)"
        " VALUES (%s, %s, %s, %s)",
        (actor_id, action, target_user_id, detail),
    )


async def create_user(conn, *, username: str, password: str, email: str | None = None,
                      role: str = "user", status: str = "active",
                      actor_id: int | None = None) -> dict:
    """Create an account plus its (empty) user_settings row in one transaction.

    Admin-created accounts (`actor_id` set) start active and are recorded as
    approved by the actor; self-registration passes status="pending" and no
    actor, and cannot log in until an admin approves it.
    """
    if role not in ROLES:
        raise InvalidUserState(f"role must be one of {', '.join(ROLES)}")
    if status not in STATUSES:
        raise InvalidUserState(f"status must be one of {', '.join(STATUSES)}")
    check_password_strength(password)
    try:
        async with conn.transaction():
            cur = await conn.execute(
                "INSERT INTO users (username, email, password_hash, role, status,"
                " approved_at, approved_by)"
                " VALUES (%s, %s, %s, %s, %s, CASE WHEN %s::text = 'active' THEN now() END, %s)"
                " RETURNING *",
                (username, email, hash_password(password), role, status, status, actor_id),
            )
            row = await cur.fetchone()
            # Every account owns a settings row from birth; B3 endpoints
            # read/update it and must never have to create it lazily under
            # concurrent requests.
            await conn.execute(
                "INSERT INTO user_settings (user_id) VALUES (%s)"
                " ON CONFLICT (user_id) DO NOTHING",
                (row["id"],),
            )
            if actor_id is not None:
                await record_audit(
                    conn, actor_id, "user.create", row["id"],
                    f"username={username} role={role} status={status}",
                )
        return row
    except pg_errors.UniqueViolation as exc:
        raise DuplicateField(_duplicate_field(exc)) from exc


async def set_password(conn, user_id: int, password: str) -> None:
    check_password_strength(password)
    await conn.execute(
        "UPDATE users SET password_hash = %s, updated_at = now() WHERE id = %s",
        (hash_password(password), user_id),
    )


async def change_password(conn, user_id: int, current_password: str,
                          new_password: str) -> None:
    """Self-service change: proves knowledge of the current password first."""
    row = await _require_user(conn, user_id)
    if not verify_password(current_password, row["password_hash"]):
        raise BadCurrentPassword("current password is incorrect")
    await set_password(conn, user_id, new_password)


async def approve_user(conn, actor_id: int | None, user_id: int) -> dict:
    row = await _require_user(conn, user_id)
    if row["status"] != "pending":
        raise InvalidUserState(f"only a pending user can be approved (status: {row['status']})")
    async with conn.transaction():
        cur = await conn.execute(
            "UPDATE users SET status = 'active', approved_at = now(), approved_by = %s,"
            " updated_at = now() WHERE id = %s RETURNING *",
            (actor_id, user_id),
        )
        updated = await cur.fetchone()
        await record_audit(conn, actor_id, "user.approve", user_id)
    return updated


async def suspend_user(conn, actor_id: int | None, user_id: int, reason: str) -> dict:
    row = await _require_user(conn, user_id)
    if actor_id is not None and actor_id == user_id:
        raise SelfOperation("an admin cannot suspend their own account")
    if row["status"] == "suspended":
        raise InvalidUserState("user is already suspended")
    async with conn.transaction():
        cur = await conn.execute(
            "UPDATE users SET status = 'suspended', suspended_at = now(),"
            " suspension_reason = %s, updated_at = now() WHERE id = %s RETURNING *",
            (reason, user_id),
        )
        updated = await cur.fetchone()
        await record_audit(conn, actor_id, "user.suspend", user_id, reason)
    return updated


async def reactivate_user(conn, actor_id: int | None, user_id: int) -> dict:
    row = await _require_user(conn, user_id)
    if row["status"] != "suspended":
        raise InvalidUserState(f"only a suspended user can be reactivated (status: {row['status']})")
    async with conn.transaction():
        cur = await conn.execute(
            "UPDATE users SET status = 'active', suspended_at = NULL, suspension_reason = NULL,"
            " updated_at = now() WHERE id = %s RETURNING *",
            (user_id,),
        )
        updated = await cur.fetchone()
        await record_audit(conn, actor_id, "user.reactivate", user_id)
    return updated


async def set_role(conn, actor_id: int | None, user_id: int, role: str) -> dict:
    row = await _require_user(conn, user_id)
    if role not in ROLES:
        raise InvalidUserState(f"role must be one of {', '.join(ROLES)}")
    if actor_id is not None and actor_id == user_id:
        # Locks the admin panel against self-inflicted lockout: the last
        # admin must not be able to demote itself through the API.
        raise SelfOperation("an admin cannot change their own role")
    async with conn.transaction():
        cur = await conn.execute(
            "UPDATE users SET role = %s, updated_at = now() WHERE id = %s RETURNING *",
            (role, user_id),
        )
        updated = await cur.fetchone()
        await record_audit(
            conn, actor_id, "user.set_role", user_id, f"role {row['role']} -> {role}"
        )
    return updated


async def set_quota(conn, actor_id: int | None, user_id: int,
                    max_private_recipes: int | None) -> dict:
    await _require_user(conn, user_id)
    async with conn.transaction():
        cur = await conn.execute(
            "UPDATE users SET max_private_recipes = %s, updated_at = now()"
            " WHERE id = %s RETURNING *",
            (max_private_recipes, user_id),
        )
        updated = await cur.fetchone()
        await record_audit(
            conn, actor_id, "user.set_quota", user_id,
            f"max_private_recipes={max_private_recipes}",
        )
    return updated


async def _delete_plan(conn, user_id: int) -> dict:
    """One read-only computation shared by the dry-run preview and the locked
    transaction (so both speak from the same numbers)."""
    counts = {}
    for key, sql in (
        ("meals", "SELECT count(*) AS n FROM meals WHERE user_id = %s"),
        ("templates", "SELECT count(*) AS n FROM templates WHERE owner_id = %s"),
        ("tokens", "SELECT count(*) AS n FROM personal_access_tokens"
                   " WHERE user_id = %s"),
        ("custom_foods", "SELECT count(*) AS n FROM foods WHERE source ="
                         " 'custom' AND origin_data->>'created_by' = %s"),
    ):
        params = (str(user_id),) if key == "custom_foods" else (user_id,)
        cur = await conn.execute(sql, params)
        counts[key] = (await cur.fetchone())["n"]
    cur = await conn.execute(
        "SELECT count(*) AS n FROM users"
        " WHERE role = 'admin' AND status = 'active' AND id <> %s",
        (user_id,),
    )
    other_active_admins = (await cur.fetchone())["n"]
    # BL-1: users.approved_by is a NO ACTION FK — an admin who APPROVED other
    # accounts blocks its own deletion unless the references are cleared first.
    cur = await conn.execute(
        "SELECT count(*) AS n FROM users WHERE approved_by = %s", (user_id,)
    )
    approval_refs = (await cur.fetchone())["n"]
    # BL-2: template_items.food_id is NO ACTION too — FOREIGN or global
    # template lines pointing at the target's stamped custom products block
    # the explicit food delete (the target's OWN templates do not: their item
    # rows die with the template cascade).
    cur = await conn.execute(
        "SELECT DISTINCT t.id, t.name FROM template_items ti"
        "  JOIN templates t ON t.id = ti.template_id"
        " WHERE t.owner_id IS DISTINCT FROM %s"
        "   AND ti.food_id IN (SELECT id FROM foods WHERE source = 'custom'"
        "        AND origin_data->>'created_by' = %s)",
        (user_id, str(user_id)),
    )
    blocking = [(r["id"], r["name"]) for r in await cur.fetchall()]
    return {**counts, "other_active_admins": other_active_admins,
            "approval_refs": approval_refs, "blocking_templates": blocking}


def _delete_guard(row: dict, plan: dict) -> None:
    """Worded refusals (item 6): evaluated on the LOCKED row inside the
    delete transaction; dry-run only reports the same fields."""
    if row["role"] == "admin" and plan["other_active_admins"] == 0:
        if row["status"] == "active":
            raise InvalidUserState(
                "refusing to delete the last ACTIVE admin — promote another"
                " account to admin first, then retry"
            )
        raise InvalidUserState(
            f"refusing to delete {row['username']}: it is an admin ({row["status"]})"
            " and NO active admin exists or would remain — promote or"
            " reactivate a successor first, then retry"
        )


async def delete_user(conn, actor_id: int | None, user_id: int, *,
                      dry_run: bool = False,
                      force_detach: bool = False,
                      self_service: bool = False) -> dict:
    """HARD-delete an account (manage_users `delete`, and `delete_own_account`).

    Destruction model (P6c, corrected by the review round):
    * meals, user_settings, personal_access_tokens, templates (and their own
      template_items), refresh state and the onboarding profile vanish via
      the schema's ON DELETE CASCADE (pinned by tests/test_manage_users.py);
    * custom products have NO user FK (ownership lives in origin_data) and
      are deleted EXPLICITLY — food_texts/markets/aliases cascade off foods,
      and meal_items.food_id rides SET NULL, so LOGGED meals (any account's)
      keep their frozen item snapshots while the diary of the DELETED account
      itself goes with its meals;
    * users.approved_by is NO ACTION: approvals are NULLed FIRST (the
      approval TIMESTAMPS stay; the trail survives, minus who approved);
    * template_items.food_id is NO ACTION: FOREIGN/global lines pointing at
      the target's custom products are detected BEFORE the food delete and
      refused with the blocking template ids — `force_detach` deletes just
      those lines (counted into the audit detail) instead;
    * admin_audit_log references are SET NULL: the trail survives, so the
      audit detail carries the username and every count;
    * `self_service` (the user asked for erasure) must not leave the name
      behind: the entry carries the user id and counts only, and the `detail`
      of EARLIER entries about this account (user.create stores the username,
      user.suspend an admin's free text) is cleared. Action and time stay.

    Race posture (item 13): the last-admin check and both FK scans run
    INSIDE the delete transaction after a FOR UPDATE lock on the target row;
    dry_run computes the same plan read-only (no lock, no writes, no audit).
    """
    row = await _require_user(conn, user_id)

    if dry_run:
        plan = await _delete_plan(conn, user_id)
        return {"username": row["username"], "user_id": user_id,
                "dry_run": True, **plan}

    async with conn.transaction():
        # Admin rows are locked too, in id order: two admins deleting their own
        # accounts at once would otherwise each count the other as the survivor.
        cur = await conn.execute(
            "SELECT id, status, role, username FROM users"
            " WHERE id = %s OR role = 'admin' ORDER BY id FOR UPDATE",
            (user_id,),
        )
        locked = next((r for r in await cur.fetchall() if r["id"] == user_id), None)
        if locked is None:
            raise InvalidUserState(f"user {user_id} vanished (deleted concurrently)")
        row = {**row, **locked}
        plan = await _delete_plan(conn, user_id)
        _delete_guard(row, plan)
        if plan["blocking_templates"] and not force_detach:
            listed = ", ".join(
                f"#{tid} “{name}”" for tid, name in plan["blocking_templates"]
            )
            raise InvalidUserState(
                f"refusing to delete: shared template lines still reference this"
                f" account's custom products — {listed}. Remove those shared lines"
                " first, or pass --force-detach to drop only the blocking"
                " ingredient lines"
            )

        if plan["approval_refs"]:
            await conn.execute(
                "UPDATE users SET approved_by = NULL WHERE approved_by = %s",
                (user_id,),
            )
        detached = 0
        if plan["blocking_templates"]:
            # exactly the FOREIGN/global lines the scan found (the target's
            # own template lines die with the template cascade anyway — they
            # must not inflate detached_lines)
            cur = await conn.execute(
                "DELETE FROM template_items ti USING templates t"
                " WHERE t.id = ti.template_id"
                "   AND t.owner_id IS DISTINCT FROM %s"
                "   AND ti.food_id IN (SELECT id FROM foods"
                "        WHERE source = 'custom'"
                "          AND origin_data->>'created_by' = %s)",
                (user_id, str(user_id)),
            )
            detached = cur.rowcount
        if self_service:
            # Before the user row goes: the FK is SET NULL, and afterwards
            # nothing ties these entries to the account any more.
            await conn.execute(
                "UPDATE admin_audit_log SET detail = NULL WHERE target_user_id = %s",
                (user_id,),
            )
        await conn.execute("DELETE FROM users WHERE id = %s", (user_id,))
        await conn.execute(
            "DELETE FROM foods WHERE source = 'custom'"
            " AND origin_data->>'created_by' = %s",
            (str(user_id),),
        )
        await record_audit(
            conn, actor_id, "user.delete", None,
            (f"self-service user_id={user_id}" if self_service
             else f"username={row['username']}")
            + f" meals={plan['meals']}"
            f" templates={plan['templates']} tokens={plan['tokens']}"
            f" custom_foods={plan['custom_foods']}"
            f" approvals_cleared={plan['approval_refs']}"
            f" detached_lines={detached}",
        )
    return {"username": row["username"], "user_id": user_id, "dry_run": False,
            **plan, "detached_lines": detached}


async def delete_own_account(conn, user_id: int) -> dict:
    """Self-service deletion. The caller has already re-authenticated.

    `force_detach`: someone else's template must not be able to block an
    erasure. Such a line is already dead for everybody but this account — reads
    mask it as "(removed food)" with zero macros and logging the template fails
    (templates._ingredients_by_template / log_template) — so dropping it changes
    no total and makes the template loggable again. The API only lets it exist
    where an ADMIN built a shared template on their own custom product, or in
    rows that predate the visibility check.

    No actor id: the audit row is written after the account is gone.
    """
    return await delete_user(conn, None, user_id, force_detach=True, self_service=True)


async def reset_password(conn, actor_id: int | None, user_id: int, password: str) -> dict:
    """Admin password reset. NOTE: stateless JWTs issued before the reset stay
    cryptographically valid until they expire — suspension, not a reset, is
    the immediate kill switch (docs/STACK.md §5). The audit detail never
    records the password or its hash."""
    row = await _require_user(conn, user_id)
    async with conn.transaction():
        check_password_strength(password)
        await conn.execute(
            "UPDATE users SET password_hash = %s, updated_at = now() WHERE id = %s",
            (hash_password(password), user_id),
        )
        await record_audit(conn, actor_id, "user.reset_password", user_id)
    return await get_by_id(conn, user_id) or row


def verify_captcha(token: str | None, settings) -> bool:
    """EXTENSION POINT — captcha verification. DO NOT SHIP REGISTRATION
    PUBLIC WITHOUT IMPLEMENTING THIS (docs/REGISTRATION.md §3).

    Registration is gated by the runtime switch (`app/runtime_flags.py`; its
    default is `REGISTRATION_ENABLED=false`) and
    no captcha provider is wired up yet. When one is chosen (Cloudflare
    Turnstile, hCaptcha, or a self-hosted challenge), implement it HERE:
    verify `token` server-side against the provider's siteverify endpoint
    (secret from Settings, never from the client) and return False on any
    failure, timeout, or replay. The router already forwards the client's
    `captcha_token` into this function — the plug-in point is the body below.
    The stub accepts everything so the pending->approved state machine is
    fully testable today.
    """
    return True


async def register(conn, *, username: str, password: str, email: str | None = None,
                   captcha_token: str | None = None, settings,
                   status: str = "pending") -> dict:
    """Public self-registration. ``active`` works at once, ``pending`` waits for an
    admin, ``unconfirmed`` for a code sent by email (account_email.register).
    Only reachable while the self-registration runtime switch resolves to true
    (checked by the router through app/runtime_flags); see docs/REGISTRATION.md
    for what is stubbed."""
    if not verify_captcha(captcha_token, settings):
        raise CaptchaRejected("captcha verification failed")
    check_password_strength(password)
    if username.lower() in RESERVED_USERNAMES:
        raise DuplicateField("username")
    async with conn.transaction():
        # Serialises sign-ups, so parallel requests cannot pass the cap together.
        await conn.execute(
            "SELECT pg_advisory_xact_lock(hashtext('dietapp.register'))"
        )
        # Usernames are case-sensitive, but a public form must not hand out a
        # look-alike of an existing one.
        cur = await conn.execute(
            "SELECT 1 FROM users WHERE lower(username) = lower(%s) LIMIT 1", (username,)
        )
        if await cur.fetchone() is not None:
            raise DuplicateField("username")
        cur = await conn.execute(
            "SELECT count(*) AS n FROM users WHERE created_at > now() - interval '1 day'"
        )
        if (await cur.fetchone())["n"] >= settings.register_daily_max:
            raise SignupLimitReached("daily sign-up cap reached")
        row = await create_user(
            conn, username=username, password=password, email=email, status=status,
        )
    return row


async def list_users(conn, page: int = 1, limit: int = 20) -> dict:
    """Admin account list: metadata + a bare meal COUNT per user.

    The invariant lives in this query: it selects from `users` only, and the
    single meals reference is COUNT(*) — no meal name, date, note, or setting
    can reach an admin through it.
    """
    page, limit = clamp_pagination(page, limit)
    cur = await conn.execute("SELECT COUNT(*) AS c FROM users")
    total = (await cur.fetchone())["c"]
    cur = await conn.execute(
        "SELECT u.id, u.username, u.email, u.email_verified_at, u.role, u.status, u.created_at, u.approved_at,"
        " u.suspended_at, u.max_private_recipes,"
        " u.onboarding_completed_at, u.onboarding_version,"
        " (SELECT COUNT(*) FROM meals m WHERE m.user_id = u.id) AS meal_count"
        " FROM users u ORDER BY u.id LIMIT %s OFFSET %s",
        (limit, (page - 1) * limit),
    )
    rows = await cur.fetchall()
    return {
        "total": total,
        "items": [
            account_dict(
                r,
                meal_count=r["meal_count"],
                setup=setup_status(r["onboarding_completed_at"], r["onboarding_version"]),
            )
            for r in rows
        ],
        "pagination": offset_pagination_meta(page, limit, total),
    }


async def list_audit(conn, page: int = 1, limit: int = 20) -> dict:
    """Admin audit feed: audit rows joined to USERNAMES only. Still no user
    data — the join resolves actor/target ids to account metadata."""
    page, limit = clamp_pagination(page, limit)
    cur = await conn.execute("SELECT COUNT(*) AS c FROM admin_audit_log")
    total = (await cur.fetchone())["c"]
    cur = await conn.execute(
        "SELECT a.id, a.actor_user_id, au.username AS actor_username, a.action,"
        " a.target_user_id, tu.username AS target_username, a.detail, a.created_at"
        " FROM admin_audit_log a"
        " LEFT JOIN users au ON au.id = a.actor_user_id"
        " LEFT JOIN users tu ON tu.id = a.target_user_id"
        " ORDER BY a.id DESC LIMIT %s OFFSET %s",
        (limit, (page - 1) * limit),
    )
    rows = await cur.fetchall()
    items = [
        {
            "id": r["id"],
            "actor_user_id": r["actor_user_id"],
            "actor_username": r["actor_username"],
            "action": r["action"],
            "target_user_id": r["target_user_id"],
            "target_username": r["target_username"],
            "detail": r["detail"],
            "created_at": iso(r["created_at"]) if isinstance(r["created_at"], datetime)
            else r["created_at"],
        }
        for r in rows
    ]
    return {
        "total": total,
        "items": items,
        "pagination": offset_pagination_meta(page, limit, total),
    }
