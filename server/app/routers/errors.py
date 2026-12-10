"""Translation from users-domain errors to the HTTP error envelope.

Business modules raise UserError subclasses (they know nothing about HTTP);
this is the single mapping onto status codes and the standard
`{"error": {"code", "message", "details"}}` body. Messages are hand-written
and safe: a raw psycopg error (SQL, constraint DDL, server details) must
never reach a client — unique violations arrive here pre-translated to
DuplicateField by users.create_user.
"""

from fastapi import HTTPException

from .. import users


def error_envelope(code: str, message: str, details: dict | None = None) -> dict:
    return {"code": code, "message": message, "details": details or {}}


def translate_user_error(exc: users.UserError) -> HTTPException:
    if isinstance(exc, users.UserNotFound):
        return HTTPException(404, error_envelope("not_found", "User not found"))
    if isinstance(exc, users.DuplicateField):
        message = (
            "Username already exists" if exc.field == "username" else "Email already in use"
        )
        return HTTPException(409, error_envelope("conflict", message, {"field": exc.field}))
    if isinstance(exc, users.InvalidCredentials):
        return HTTPException(401, error_envelope("unauthorized", "Invalid credentials"))
    if isinstance(exc, users.AccountNotActive):
        suspended = exc.status == "suspended"
        return HTTPException(
            403,
            error_envelope(
                "account_suspended" if suspended else "account_pending",
                "Account suspended" if suspended else "Account pending approval",
            ),
        )
    if isinstance(exc, users.CaptchaRejected):
        return HTTPException(400, error_envelope("captcha_rejected", "Captcha verification failed"))
    if isinstance(exc, users.WeakPassword):
        return HTTPException(400, error_envelope("weak_password", users.WEAK_PASSWORD_MESSAGE))
    if isinstance(exc, users.BadCurrentPassword):
        return HTTPException(
            400, error_envelope("invalid_password", "Current password is incorrect")
        )
    if isinstance(exc, users.SelfOperation):
        return HTTPException(400, error_envelope("invalid_operation", str(exc)))
    if isinstance(exc, users.InvalidUserState):
        return HTTPException(409, error_envelope("invalid_state", str(exc)))
    # Unknown domain error: generic 500 envelope, no internals.
    return HTTPException(500, error_envelope("internal_error", "Internal server error"))
