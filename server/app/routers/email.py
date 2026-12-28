"""Codes by email: confirming a sign-up, resetting a password, changing the address.

The rules and the reasons are in app/account_email.py; this file adds the per-client
budgets. Everything that checks a password or a code shares the login budget of the
client address, so none of it is a way around the login throttle.
"""

from fastapi import APIRouter, Depends, HTTPException, Request

from .. import account_email, runtime_flags, users
from ..config import get_settings
from ..deps import (
    LOGIN_LIMITER,
    MAIL_LIMITER,
    _client_ip,
    clear_login_failures,
    current_user,
    db_conn,
    login_throttle_blocked,
    record_login_failure,
)
from ..models import (
    EmailChangeIn,
    EmailCodeIn,
    PasswordResetConfirmIn,
    PasswordResetIn,
    SignupConfirmIn,
    SignupCredentialsIn,
)
from ..users import User
from .auth import session_for
from .errors import error_envelope, translate_user_error

router = APIRouter()

DAY_SECONDS = 24 * 60 * 60


def _too_many() -> HTTPException:
    return HTTPException(
        status_code=429,
        detail=error_envelope("rate_limited", "Too many requests"),
        headers={"Cache-Control": "no-store", "Retry-After": "60"},
    )


def _spend_login_budget(request: Request) -> None:
    settings = get_settings()
    if not LOGIN_LIMITER.allow(
        _client_ip(request.scope), settings.login_rate_limit_max,
        settings.rate_limit_window_seconds,
    ):
        raise _too_many()


def _spend_mail_budget(key: str) -> None:
    if not MAIL_LIMITER.allow(key, get_settings().mail_per_ip_max, DAY_SECONDS):
        raise _too_many()


@router.post("/registration/confirm")
async def confirm_registration(
    body: SignupConfirmIn, request: Request, conn=Depends(db_conn)
):
    """Prove the address of a new account with the code from the mail.

    `status` is `active`, with a `session` shaped like the login answer, or `pending`
    when an admin still has to approve. 400 `invalid_code` covers wrong, expired,
    used and exhausted codes alike.
    """
    _spend_login_budget(request)
    if login_throttle_blocked(body.username):
        raise _too_many()
    settings = get_settings()
    try:
        row = await account_email.confirm_signup(
            conn, settings, body.username, body.password, body.code,
            auto_approve=runtime_flags.registration_approval() == "automatic",
        )
    except users.UserError as exc:
        if isinstance(exc, users.InvalidCredentials):
            record_login_failure(body.username)
        raise translate_user_error(exc)
    clear_login_failures(body.username)
    active = row["status"] == "active"
    return {
        "status": row["status"],
        "session": session_for(row, settings) if active else None,
    }


@router.post("/registration/resend", status_code=202)
async def resend_registration_code(
    body: SignupCredentialsIn, request: Request, conn=Depends(db_conn)
):
    """Send a new code; the previous one stops working."""
    _spend_login_budget(request)
    if login_throttle_blocked(body.username):
        raise _too_many()
    _spend_mail_budget(f"ip:{_client_ip(request.scope)}")
    try:
        await account_email.resend_signup(
            conn, get_settings(), body.username, body.password, body.language
        )
    except users.UserError as exc:
        if isinstance(exc, users.InvalidCredentials):
            record_login_failure(body.username)
        raise translate_user_error(exc)
    return {}


@router.post("/password-reset", status_code=202)
async def request_password_reset(
    body: PasswordResetIn, request: Request, conn=Depends(db_conn)
):
    """Ask for a reset code. Always the same answer: whether the address has an
    account is only looked up afterwards, by the mail worker."""
    _spend_mail_budget(f"ip:{_client_ip(request.scope)}")
    try:
        await account_email.request_reset(conn, get_settings(), body.email, body.language)
    except users.UserError as exc:
        raise translate_user_error(exc)
    return {}


@router.post("/password-reset/confirm")
async def confirm_password_reset(
    body: PasswordResetConfirmIn, request: Request, conn=Depends(db_conn)
):
    """Set a new password with the code. Ends every session, token and connected
    app of the account."""
    _spend_login_budget(request)
    try:
        username = await account_email.confirm_reset(
            conn, get_settings(), body.email, body.code, body.new_password
        )
    except users.UserError as exc:
        raise translate_user_error(exc)
    clear_login_failures(username)
    return {"username": username}


@router.post("/me/email", status_code=202)
async def request_email_change(
    body: EmailChangeIn, request: Request,
    user: User = Depends(current_user), conn=Depends(db_conn),
):
    """Add or change the address: password first, then a code sent to the NEW one.
    The same answer when that address belongs to another account."""
    _spend_login_budget(request)
    _spend_mail_budget(f"user:{user.id}")
    if not await users.verify_current_password(conn, user.id, body.current_password):
        raise HTTPException(
            status_code=403,
            detail=error_envelope("bad_current_password", "Current password is incorrect"),
        )
    try:
        await account_email.request_change(
            conn, get_settings(), user.id, body.email, body.language
        )
    except users.UserError as exc:
        raise translate_user_error(exc)
    return {}


@router.post("/me/email/confirm")
async def confirm_email_change(
    body: EmailCodeIn, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Use the new address. The old one, if any, is told."""
    try:
        row = await account_email.confirm_change(conn, get_settings(), user.id, body.code)
    except users.UserError as exc:
        raise translate_user_error(exc)
    return users.account_dict(row)

