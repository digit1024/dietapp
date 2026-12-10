from fastapi import APIRouter, Depends, HTTPException

from .. import users
from ..config import get_settings
from ..deps import (
    clear_login_failures,
    current_user,
    db_conn,
    login_throttle_blocked,
    record_login_failure,
)
from ..models import LoginIn, PasswordChangeIn, RegisterIn, TokenOut
from ..security import create_token
from ..users import User
from .errors import error_envelope, translate_user_error

router = APIRouter()


@router.post("/login", response_model=TokenOut)
async def login(body: LoginIn, conn=Depends(db_conn)):
    """Authenticate against the `users` table (B2).

    The env-based ADMIN_USER/ADMIN_PASSWORD* settings are ONLY the bootstrap
    for the first admin, seeded idempotently at startup — they are no longer
    consulted here. Operators should change that bootstrap password after the
    first login (POST /api/v1/me/password or scripts/manage_users.py
    reset-password).

    ENUMERATION DECISION (deliberate): an unknown username and a wrong
    password produce byte-identical 401 responses, and users.authenticate
    burns one full PBKDF2 round on the unknown-user path too, so login is
    neither a message-level nor a timing-level username oracle. Pending and
    suspended accounts DO get distinct 403 codes — but only after the
    password was verified, i.e. only to someone who already possesses valid
    credentials and genuinely needs to know why no token is issued. That
    disclosure is accepted; everything before the password check is uniform.
    """
    settings = get_settings()
    # Per-username failure budget, in addition to the per-IP login budget in
    # RateLimitMiddleware: slows a targeted brute force against ONE account
    # even when the attacker rotates source IPs.
    if login_throttle_blocked(body.username):
        raise HTTPException(
            status_code=429,
            detail=error_envelope("rate_limited", "Too many requests"),
            headers={"Cache-Control": "no-store", "Retry-After": "60"},
        )
    try:
        row = await users.authenticate(conn, body.username, body.password)
    except users.UserError as exc:
        if isinstance(exc, users.InvalidCredentials):
            record_login_failure(body.username)
        raise translate_user_error(exc)
    clear_login_failures(body.username)
    token = create_token(row["username"], settings, uid=row["id"], role=row["role"])
    return TokenOut(
        access_token=token,
        expires_in=settings.jwt_ttl_seconds,
        user=users.account_dict(row),
    )


@router.get("/me")
async def me(user: User = Depends(current_user), conn=Depends(db_conn)):
    row = await users.get_by_id(conn, user.id)
    if row is None:  # pragma: no cover — current_user just loaded this row
        raise HTTPException(
            status_code=401,
            detail=error_envelope("unauthorized", "Invalid or expired token"),
        )
    return users.account_dict(row)


@router.post("/me/password")
async def change_password(
    body: PasswordChangeIn, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Self-service password change. Required in practice because admin-created
    and bootstrap accounts start life with an operator-chosen password."""
    try:
        await users.change_password(conn, user.id, body.current_password, body.new_password)
    except users.UserError as exc:
        raise translate_user_error(exc)
    # Existing tokens stay valid (stateless JWT — see docs/STACK.md §5);
    # suspension is the immediate kill switch, not a password change.
    return {"password_changed": True}


@router.post("/register", status_code=201)
async def register(body: RegisterIn, conn=Depends(db_conn)):
    """Flag-gated self-registration (docs/REGISTRATION.md).

    DISABLED by default: while REGISTRATION_ENABLED is false the route
    answers exactly like an unknown path (404, same envelope), so a disabled
    feature is indistinguishable from a nonexistent one. When enabled it
    creates a `pending` account that cannot log in until an admin approves
    it. The captcha and email-confirmation extension points live in
    users.verify_captcha / users.queue_email_confirmation.
    """
    settings = get_settings()
    if not settings.registration_enabled:
        raise HTTPException(
            status_code=404, detail=error_envelope("not_found", "Not Found")
        )
    try:
        row = await users.register(
            conn,
            username=body.username,
            password=body.password,
            email=body.email,
            captcha_token=body.captcha_token,
            settings=settings,
        )
    except users.UserError as exc:
        raise translate_user_error(exc)
    return users.account_dict(row)
