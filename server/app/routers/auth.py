import logging

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from fastapi.routing import APIRoute
from starlette.routing import Match

from .. import account_email, runtime_flags, users
from ..config import get_settings
from ..deps import (
    ACCOUNT_DELETE_LIMITER,
    SIGNUP_LIMITER,
    _client_ip,
    clear_login_failures,
    current_user,
    db_conn,
    login_throttle_blocked,
    record_login_failure,
)
from ..models import (
    AccountDeleteIn,
    LoginIn,
    PasswordChangeIn,
    RegisterIn,
    PublicRegistrationStatusOut,
    TokenOut,
)
from ..security import create_token
from ..users import User
from .errors import error_envelope, translate_user_error

router = APIRouter()

log = logging.getLogger("dietapp.account")

SIGNUP_WINDOW_SECONDS = 24 * 60 * 60


class _RegistrationRoute(APIRoute):
    """A route that does not EXIST while self-registration is disabled.

    Refusing the request from inside the handler is not enough: the route would
    still answer with its own status code and envelope, still be listed in
    /openapi.json, and so stay trivially distinguishable from a path that was
    never registered. Returning ``Match.NONE`` makes Starlette's router skip it
    entirely, so a disabled /register is byte-for-byte whatever an unknown path
    is in this deployment — which is 404 or 405 depending on the method and on
    whether the SPA catch-all is mounted.

    The flag is resolved per request through runtime_flags — the SAME resolver
    the public status route and the admin toggle use — so an admin flip takes
    effect immediately, without rebuilding the app. Resolution is the in-process
    cached override (seeded from the env default), never a query: this runs
    before a connection is borrowed.
    """

    def matches(self, scope):
        if not runtime_flags.registration_enabled():
            return Match.NONE, {}
        return super().matches(scope)

    @property
    def include_in_schema(self) -> bool:  # type: ignore[override]
        # FastAPI reads this when it generates /openapi.json. Deriving it from
        # the same resolver that gates matching keeps the published spec and the
        # router consistent: a disabled /register is absent from both. The
        # admin toggle clears FastAPI's cached schema so the advertisement is
        # regenerated from the new value (routers/admin.py).
        return runtime_flags.registration_enabled()

    @include_in_schema.setter
    def include_in_schema(self, value: bool) -> None:
        # APIRoute.__init__ assigns this; the constructor value is deliberately
        # ignored in favour of the live flag above.
        self._schema_include_hint = value


# Its own router only because route_class applies to every route in a router,
# and /login, /me and /me/password must obviously keep existing.
registration_router = APIRouter(route_class=_RegistrationRoute)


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
    return session_for(row, settings)


def session_for(row, settings) -> TokenOut:
    return TokenOut(
        access_token=create_token(
            row["username"], settings, uid=row["id"], role=row["role"],
            epoch=row["session_epoch"],
        ),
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


@router.post("/me/delete", status_code=204)
async def delete_my_account(
    body: AccountDeleteIn, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Permanently delete the caller's own account and everything it owns.

    Requires the caller's current password (re-auth, the PAT-mint contract): a
    wrong one is a 403 `bad_current_password` and deletes nothing. The last
    active admin is refused with a 409 `invalid_state`. On 204 every JWT and
    personal access token of the account is dead on its next request, because
    `current_user` reloads the account each time.

    POST rather than `DELETE /me`: the body carries the password, and a DELETE
    body is dropped by some proxies and HTTP clients.
    """
    settings = get_settings()
    # Throttle first, before any PBKDF2 work (see routers/tokens.py).
    if not ACCOUNT_DELETE_LIMITER.allow(
        f"account-delete:{user.id}",
        settings.account_delete_rate_max,
        settings.rate_limit_window_seconds,
    ):
        raise HTTPException(
            status_code=429,
            detail=error_envelope("rate_limited", "Too many requests"),
            headers={"Cache-Control": "no-store", "Retry-After": "60"},
        )
    if not await users.verify_current_password(conn, user.id, body.current_password):
        # 403, not 401: the session is valid, only the re-auth failed.
        raise HTTPException(
            status_code=403,
            detail=error_envelope(
                "bad_current_password", "Current password is incorrect"
            ),
        )
    try:
        await users.delete_own_account(conn, user.id)
    except users.UserError as exc:
        raise translate_user_error(exc)
    # Outlives the database: after restoring an older backup this line is how the
    # operator knows which deletions to repeat (docs/PLAY_DEPLOY.md).
    log.warning("account deleted user_id=%s", user.id)
    return Response(status_code=204)


@router.get("/registration/status", response_model=PublicRegistrationStatusOut)
async def registration_status():
    """Public availability probe for self-registration (docs/REGISTRATION.md).

    Always served, whatever the switch currently says: the client needs a
    truthful answer to choose between the signup form and the "administrator
    disabled registration" state, and to say whether the account will wait for
    approval or needs a proven email address. It never reveals who changed a
    switch, when, or why. `Cache-Control: no-store` comes from the /api middleware,
    so a flip is visible immediately.

    The value comes from the shared resolver (runtime_flags), never from
    get_settings() directly: the env variable is only the startup default, and
    an admin override wins.
    """
    settings = get_settings()
    return {
        "enabled": runtime_flags.registration_enabled(),
        "approval": runtime_flags.registration_approval(),
        "email_verification": settings.email_verification_required,
        "password_reset": settings.mail_enabled,
    }


@registration_router.post("/register", status_code=201)
async def register(body: RegisterIn, request: Request, conn=Depends(db_conn)):
    """Create an account (docs/REGISTRATION.md). `status` in the answer says
    whether it is usable at once (`active`, automatic approval) or waits for an
    admin (`pending`, manual approval). Never returns a token: the client signs in
    with the password it still has.

    With EMAIL_VERIFICATION_REQUIRED the status is `unconfirmed` and a code is on
    its way (POST /registration/confirm). The answer is the same when the address
    already has an account; its owner gets a notice instead of a code.

    429 `signup_limit_reached` when this address or the whole server has used up
    its new accounts for the day.

    This route only exists while self-registration is enabled — see
    `_RegistrationRoute`. The switch is resolved from runtime_flags, so it is
    the admin override when one is stored and the REGISTRATION_ENABLED env
    default otherwise. The captcha step is still an extension point
    (`users.verify_captcha`).

    While disabled this handler is unreachable AND the route is invisible: it
    answers exactly like an unknown path, so `/register` never discloses the
    disabled state. That disclosure belongs to GET /registration/status alone.
    """
    settings = get_settings()
    verify = settings.email_verification_required
    if verify and not body.email_code:
        raise HTTPException(
            status_code=403,
            detail=error_envelope(
                "update_required",
                "Update the app, or use the web version, to create an account here.",
            ),
        )
    key = f"signup:{_client_ip(request.scope)}"
    # Reserved up front and given back below, so parallel requests cannot share it.
    if not SIGNUP_LIMITER.allow(key, settings.register_per_ip_max, SIGNUP_WINDOW_SECONDS):
        raise translate_user_error(users.SignupLimitReached("per address"))
    created = False
    try:
        if verify:
            row = await account_email.register(
                conn, settings, username=body.username, password=body.password,
                email=body.email, captcha_token=body.captcha_token, lang=body.language,
            )
        else:
            automatic = runtime_flags.registration_approval() == "automatic"
            row = await users.register(
                conn,
                username=body.username,
                password=body.password,
                email=body.email,
                captcha_token=body.captcha_token,
                settings=settings,
                status="active" if automatic else "pending",
            )
        created = True
    except users.UserError as exc:
        raise translate_user_error(exc)
    finally:
        if not created:
            SIGNUP_LIMITER.refund(key)
    return users.account_dict(row)
