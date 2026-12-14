"""Translation from domain errors to the HTTP error envelope.

Business modules raise their own error subclasses (they know nothing about
HTTP); this is the single mapping onto status codes and the standard
`{"error": {"code", "message", "details"}}` body. Messages are hand-written
and safe: a raw psycopg error (SQL, constraint DDL, server details) must
never reach a client — unique violations arrive here pre-translated to
DuplicateField by users.create_user.
"""

from fastapi import HTTPException

from .. import profile, recipes, tokens, users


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


def translate_profile_error(exc: profile.ProfileError) -> HTTPException:
    """Profile-domain errors → HTTP. Duplicate completion/update are 409s with
    stable codes; cross-field validation is a clean 422 (the safety/custom-
    target conflict gets its own machine token)."""
    if isinstance(exc, profile.AlreadyOnboarded):
        return HTTPException(
            409, error_envelope("already_onboarded", "Onboarding is already complete")
        )
    if isinstance(exc, profile.NotOnboarded):
        return HTTPException(
            409, error_envelope("not_onboarded", "Onboarding has not been completed")
        )
    if isinstance(exc, profile.SafetyOverrideCustomTargets):
        return HTTPException(
            422,
            error_envelope(
                "safety_override_custom_targets",
                "Custom targets are not available while a safety override applies",
            ),
        )
    if isinstance(exc, profile.InvalidProfile):
        return HTTPException(
            422, error_envelope("validation_error", str(exc))
        )
    # Unknown domain error: generic 500 envelope, no internals.
    return HTTPException(500, error_envelope("internal_error", "Internal server error"))


def translate_token_error(exc: tokens.TokenError) -> HTTPException:
    """Token-domain errors → HTTP. The per-user active-token cap is a 409 with
    the configured limit in `details`; nothing else escapes the domain."""
    if isinstance(exc, tokens.TokenLimitExceeded):
        return HTTPException(
            409,
            error_envelope(
                "token_limit_exceeded",
                "Active token limit reached",
                {"limit": exc.limit},
            ),
        )
    # Unknown domain error: generic 500 envelope, no internals.
    return HTTPException(500, error_envelope("internal_error", "Internal server error"))


def translate_recipe_error(exc: recipes.RecipeError) -> HTTPException:
    """Recipe-domain errors → HTTP. Nothing here echoes SQL or internals.

    * unknown food id: 422 `invalid_food` (a referenced entity does not exist;
      details lists the offending ids)
    * private-recipe quota hit: 409 `quota_exceeded` (details carries the limit)
    * anything else from the domain validator: 422 `validation_error`
    """
    if isinstance(exc, recipes.QuotaExceeded):
        return HTTPException(
            409,
            error_envelope(
                "quota_exceeded",
                "Private recipe limit reached",
                {"limit": exc.limit},
            ),
        )
    if isinstance(exc, recipes.UnknownFood):
        return HTTPException(
            422,
            error_envelope(
                "invalid_food",
                "Recipe references a food that does not exist",
                {"food_ids": exc.food_ids},
            ),
        )
    if isinstance(exc, recipes.InvalidRecipe):
        return HTTPException(
            422, error_envelope("validation_error", str(exc), {"field": exc.field})
        )
    # Unknown domain error: generic 500 envelope, no internals.
    return HTTPException(500, error_envelope("internal_error", "Internal server error"))
