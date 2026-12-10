"""Personal Access Tokens — the user's OWN /me surface (B8a).

A PAT is a revocable, never-expiring API credential for external clients
(scripts/curl). Every route here is scoped to ``current_user.id`` and sits on
the ``/me`` surface; there is deliberately NO admin token route, so an admin
can never list or revoke another user's credentials (the admin-never-sees-user-
data invariant, enforced by the route allowlist test).

Authentication accepts EITHER a JWT or a PAT (both via
``Authorization: Bearer``), so a script can mint its first token with a login
JWT and thereafter only carry the PAT.

Minting requires the CURRENT password (re-auth): a hijacked session must not be
able to create a long-lived credential. It is also throttled per user because
it runs a full PBKDF2 verification and writes a persistent credential. The
plaintext token is returned exactly once, by the create response; it is never
listed, logged, or stored.
"""

from fastapi import APIRouter, Depends, HTTPException, Response

from .. import tokens, users
from ..config import get_settings
from ..deps import PAT_CREATE_LIMITER, current_user, db_conn
from ..models import PatCreateIn, PatCreatedOut, PatListOut
from ..users import User
from .errors import error_envelope, translate_token_error

router = APIRouter()


def _token_not_found() -> HTTPException:
    # Same 404 for a nonexistent id and for another user's token: a foreign id
    # must be indistinguishable from a missing one.
    return HTTPException(
        status_code=404,
        detail=error_envelope("not_found", "Token not found"),
    )


@router.get("/me/tokens", response_model=PatListOut)
async def list_my_tokens(
    page: int = 1,
    limit: int = tokens.DEFAULT_TOKEN_PAGE_LIMIT,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """A page of the caller's own tokens, newest first.

    Metadata only — never the hash or the plaintext token (only the display
    prefix is exposed). Revoked rows are retained for history, so the active
    token cap cannot bound this list; ``total`` counts every row the caller
    owns (revoked included) and the page is clamped like every other
    collection (default 50, max 100).
    """
    return await tokens.list_tokens(conn, user.id, page=page, limit=limit)


@router.post("/me/tokens", status_code=201, response_model=PatCreatedOut)
async def create_my_token(
    body: PatCreateIn,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """Mint a new PAT and return it ONCE.

    Requires the caller's current password (re-auth) so a stolen session cannot
    quietly create a persistent credential. A wrong password is a 403
    `bad_current_password` and creates nothing. The per-user active-token cap
    yields a 409 `token_limit_exceeded` (details.limit).
    """
    settings = get_settings()
    # Throttle first: protects the PBKDF2 re-auth and the mint from abuse by an
    # authenticated (possibly compromised) session.
    if not PAT_CREATE_LIMITER.allow(
        f"pat-create:{user.id}",
        settings.pat_create_rate_max,
        settings.rate_limit_window_seconds,
    ):
        raise HTTPException(
            status_code=429,
            detail=error_envelope("rate_limited", "Too many requests"),
            headers={"Cache-Control": "no-store", "Retry-After": "60"},
        )

    if not await users.verify_current_password(conn, user.id, body.current_password):
        # Locked client contract: the wrong-current-password code on MINT is
        # `bad_current_password` with 403 (the token create form keys off it).
        # The other password flows (self-change, admin reset) use
        # `invalid_password`/400; this one deliberately differs and must not be
        # "normalised" without updating the client contract in docs/STACK.md.
        # 403 (not 401): the session itself is valid; only the re-auth failed,
        # so the client should not sign the user out over it.
        raise HTTPException(
            status_code=403,
            detail=error_envelope(
                "bad_current_password", "Current password is incorrect"
            ),
        )

    try:
        row, full_token = await tokens.create_token(
            conn, user.id, body.name, settings.pat_max_per_user
        )
    except tokens.TokenError as exc:
        raise translate_token_error(exc)

    created = tokens.token_dict(row)
    created["token"] = full_token
    return created


@router.delete("/me/tokens/{token_id}", status_code=204)
async def revoke_my_token(
    token_id: int,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """Revoke one of the caller's tokens. Foreign/nonexistent id → 404;
    revoking an already-revoked token is idempotent (still 204)."""
    if not await tokens.revoke_token(conn, user.id, token_id):
        raise _token_not_found()
    return Response(status_code=204)


@router.post("/me/tokens/revoke-all")
async def revoke_all_my_tokens(
    user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Revoke every active token belonging to the caller; returns the count."""
    return {"revoked": await tokens.revoke_all(conn, user.id)}
