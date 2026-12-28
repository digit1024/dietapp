"""Personal Access Tokens domain (B8a) — mint, list, revoke, authenticate.

A PAT is an opaque, per-user API credential for external clients (a script, a
curl call). It is NOT a JWT: it carries no claims and is never trusted for
role/status. ``deps.current_user`` uses it only to resolve the owning user,
then re-loads that account and enforces the CURRENT role/status exactly as it
does for a JWT — so suspension and demotion take effect on the very next
request, and revocation kills the token immediately.

Everything here follows the project's domain rules: async functions take an
open connection plus plain values, return plain dicts, never import FastAPI,
and use bound parameters only. Only a token's SHA-256 ``token_hash`` and a
short display ``token_prefix`` are stored; the plaintext token is returned to
the caller exactly once (the create response) and never logged or listed.

Security invariants:

* **Never expires in v1** (``expires_at`` stays NULL), full user access
  (``scopes = '["*"]'``). The expired-row filter is present anyway so a future
  expiry feature needs no change to the auth path.
* **User-only surface.** Every function is scoped by ``user_id``: a foreign or
  nonexistent token id returns no row and the router answers 404. There is no
  admin entry point that can list or revoke another user's tokens.
* **Constant-time compare.** A presented token's hash is compared against each
  candidate row with ``hmac.compare_digest``; a wrong token is an ordinary
  ``None`` (generic 401 upstream), not a distinguishable error.
* **Throttled last-used stamp.** ``last_used_at`` is refreshed by a single
  conditional UPDATE, so concurrent requests cannot each rewrite the row.
"""

import hmac
import json
from datetime import datetime, timezone

from . import security, users
from .aggregate import clamp_pagination, iso, offset_pagination_meta

# GET /me/tokens page size. Larger than the shared meal/food default (20)
# because the list is metadata-only and a user rarely holds more than a
# handful of credentials; still bounded by aggregate.MAX_LIMIT (100).
DEFAULT_TOKEN_PAGE_LIMIT = 50


# Revoked tokens a user keeps for reference; older ones are dropped on the next mint.
REVOKED_HISTORY_MAX = 100


class TokenError(Exception):
    """Base class for token-domain failures. Routers translate; never raised
    straight to a client."""


class TokenLimitExceeded(TokenError):
    def __init__(self, limit: int):
        super().__init__(f"active token limit reached ({limit})")
        self.limit = limit


def _ts(value) -> str | None:
    return iso(value) if isinstance(value, datetime) else value


def _is_active(row, now: datetime | None) -> bool:
    """A token is active iff it is neither revoked nor expired.

    v1 never sets ``expires_at``, so in practice this tracks revocation — but
    the expiry clause is present from the start so a future expiry feature
    cannot label an already-expired row ``active``. ``now`` is injectable for
    deterministic tests; production uses the wall clock.
    """
    if row["revoked_at"] is not None:
        return False
    expires_at = row["expires_at"]
    if expires_at is None:
        return True
    return expires_at > (now or datetime.now(timezone.utc))


def token_dict(row, *, now: datetime | None = None) -> dict:
    """The ONLY wire shape for a token row: prefix and metadata, never the
    hash or the plaintext. ``scopes`` is stored as JSON text and exposed as a
    JSON array; ``active`` is derived from revocation AND expiry.
    """
    return {
        "id": row["id"],
        "name": row["name"],
        "token_prefix": row["token_prefix"],
        "scopes": json.loads(row["scopes"]),
        "created_at": _ts(row["created_at"]),
        "last_used_at": _ts(row["last_used_at"]),
        "expires_at": _ts(row["expires_at"]),
        "revoked_at": _ts(row["revoked_at"]),
        "active": _is_active(row, now),
    }


async def create_token(conn, user_id: int, name: str, max_per_user: int) -> tuple[dict, str]:
    """Mint a token for ``user_id`` and return ``(row, full_token)``.

    Enforces a per-user cap on ACTIVE (non-revoked) tokens. The check-then-insert
    is deliberately soft, like the recipe quota: two concurrent creates can
    briefly exceed the cap, which is harmless for a per-user credential list.
    Raises ``TokenLimitExceeded`` at/over the cap; the router maps it to 409
    ``token_limit_exceeded`` with ``details.limit``.

    The caller must return ``full_token`` to the client EXACTLY ONCE and never
    persist, log, or list it — only the prefix and hash are stored.
    """
    cur = await conn.execute(
        "SELECT COUNT(*) AS c FROM personal_access_tokens"
        " WHERE user_id = %s AND revoked_at IS NULL",
        (user_id,),
    )
    active_count = (await cur.fetchone())["c"]
    if active_count >= max_per_user:
        raise TokenLimitExceeded(max_per_user)

    # Revoked rows are kept as history, but not without end.
    await conn.execute(
        "DELETE FROM personal_access_tokens WHERE id IN ("
        " SELECT id FROM personal_access_tokens"
        " WHERE user_id = %s AND revoked_at IS NOT NULL"
        " ORDER BY id DESC OFFSET %s)",
        (user_id, REVOKED_HISTORY_MAX),
    )
    full_token, prefix, token_hash = security.generate_pat()
    cur = await conn.execute(
        "INSERT INTO personal_access_tokens"
        " (user_id, name, token_prefix, token_hash, scopes)"
        " VALUES (%s, %s, %s, %s, %s) RETURNING *",
        (user_id, name, prefix, token_hash, '["*"]'),
    )
    row = await cur.fetchone()
    return row, full_token


async def list_tokens(
    conn,
    user_id: int,
    page: int = 1,
    limit: int = DEFAULT_TOKEN_PAGE_LIMIT,
) -> dict:
    """A page of the caller's own tokens, newest first.

    Revoked rows are retained (the UI shows their history), so the active-token
    cap cannot bound this list — it is paginated instead, and ``total`` counts
    every row the caller owns, revoked included. Never includes the hash or the
    plaintext — ``token_dict`` is a whitelist.
    """
    page, limit = clamp_pagination(page, limit)

    cur = await conn.execute(
        "SELECT COUNT(*) AS c FROM personal_access_tokens WHERE user_id = %s",
        (user_id,),
    )
    total = (await cur.fetchone())["c"]
    cur = await conn.execute(
        "SELECT id, name, token_prefix, scopes, created_at, last_used_at,"
        " expires_at, revoked_at"
        " FROM personal_access_tokens WHERE user_id = %s"
        " ORDER BY id DESC LIMIT %s OFFSET %s",
        (user_id, limit, (page - 1) * limit),
    )
    rows = await cur.fetchall()
    return {
        "total": total,
        "items": [token_dict(r) for r in rows],
        "pagination": offset_pagination_meta(page, limit, total),
    }


async def revoke_token(conn, user_id: int, token_id: int) -> bool:
    """Soft-revoke one of the caller's tokens. Returns False for a foreign or
    nonexistent id (the router answers 404). Revoking an already-revoked token
    is idempotent: COALESCE keeps the original timestamp and still returns the
    row, so the caller still gets a 204."""
    cur = await conn.execute(
        "UPDATE personal_access_tokens SET revoked_at = COALESCE(revoked_at, now())"
        " WHERE id = %s AND user_id = %s RETURNING id",
        (token_id, user_id),
    )
    return (await cur.fetchone()) is not None


async def revoke_all(conn, user_id: int) -> int:
    """Revoke every ACTIVE token belonging to the caller; returns the count."""
    cur = await conn.execute(
        "UPDATE personal_access_tokens SET revoked_at = now()"
        " WHERE user_id = %s AND revoked_at IS NULL",
        (user_id,),
    )
    # rowcount is the number of rows the UPDATE actually touched (already-
    # revoked rows are excluded by the WHERE), so there is no need to fetch
    # every id just to count them.
    return cur.rowcount


async def authenticate_pat(
    conn, token: str, *, last_used_throttle_seconds: int
) -> users.User | None:
    """Resolve a PAT to its owning user, or None for anything invalid.

    Lookup is by display prefix (indexed) because the full token is only ever
    stored hashed; a prefix can in principle match more than one row, so every
    candidate's hash is compared in constant time. Revoked and expired rows are
    excluded in SQL. The user row is then re-loaded through
    ``users.load_for_auth`` — the SAME per-request load a JWT uses — so the
    caller's current role/status is what authorises the request, never anything
    embedded in the token (it embeds nothing). A deleted owner yields None.

    ``last_used_at`` is refreshed only when the owner is ACTIVE. The stamp used
    to run before the shared status gate, so a suspended/pending owner's token
    advanced it even though every request was rejected; a token is not "used"
    by a request that never succeeds. The UPDATE is still one conditional
    statement and throttled to at most once per ``last_used_throttle_seconds``
    per token, so a burst of requests cannot turn every authenticated call into
    a write.
    """
    if not security.is_pat(token):
        return None

    presented_hash = security.hash_pat(token)
    prefix = token[: security.PAT_DISPLAY_PREFIX_LEN]
    cur = await conn.execute(
        "SELECT id, user_id, token_hash FROM personal_access_tokens"
        " WHERE token_prefix = %s AND revoked_at IS NULL"
        " AND (expires_at IS NULL OR expires_at > now())",
        (prefix,),
    )
    matched = None
    for row in await cur.fetchall():
        if hmac.compare_digest(presented_hash, row["token_hash"]):
            matched = row
            break
    if matched is None:
        return None

    user = await users.load_for_auth(conn, uid=matched["user_id"])
    if user is None:
        return None

    # Only an ACTIVE owner's request can succeed, so only that request counts
    # as "use". ``deps.current_user`` enforces the status gate right after this
    # returns, which is why the stamp must be gated here: otherwise a
    # suspended/pending owner would keep advancing last_used_at on rejected
    # requests.
    if user.status == "active":
        await conn.execute(
            "UPDATE personal_access_tokens SET last_used_at = now()"
            " WHERE id = %s"
            " AND (last_used_at IS NULL"
            " OR last_used_at < now() - make_interval(secs => %s))",
            (matched["id"], last_used_throttle_seconds),
        )
    return user
