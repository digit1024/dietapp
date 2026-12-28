"""Translation from domain errors to the HTTP error envelope.

Business modules raise their own error subclasses (they know nothing about
HTTP); this is the single mapping onto status codes and the standard
`{"error": {"code", "message", "details"}}` body. Messages are hand-written
and safe: a raw psycopg error (SQL, constraint DDL, server details) must
never reach a client — unique violations arrive here pre-translated to
DuplicateField by users.create_user.

P6a additions: `validation_http` lets a router that validates a shape-
dispatched body itself (POST /meals v1/v2 union) answer pydantic failures in
the IDENTICAL 422 envelope the global RequestValidationError handler produces
(the sanitiser `_json_safe` moved here with that duty; app.main imports it
back, keeping its historical module path).
"""

import math
from typing import Any

from fastapi import HTTPException
from fastapi.encoders import jsonable_encoder
from pydantic import ValidationError

from .. import account_email, aggregate, foods, profile, templates, tokens, users


def error_envelope(code: str, message: str, details: dict | None = None) -> dict:
    return {"code": code, "message": message, "details": details or {}}


def json_safe(value: Any) -> Any:
    """Recursively strip anything a JSON response body cannot carry.

    (Moved verbatim from app/main.py, where the global 422 handler still
    imports it under the historical name `_json_safe`; shape-dispatched
    routers validating a body themselves need the same guarantee.)"""
    if isinstance(value, float):
        return value if math.isfinite(value) else repr(value)
    if isinstance(value, dict):
        return {str(key): json_safe(item) for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [json_safe(item) for item in value]
    if value is None or isinstance(value, (bool, int, str)):
        return value
    return repr(value)


def validation_http(exc: ValidationError) -> HTTPException:
    """A manually-raised pydantic validation failure → the standard 422
    envelope, byte-comparable to the global handler's output."""
    return HTTPException(
        status_code=422,
        detail=error_envelope(
            "validation_error",
            "Request validation failed",
            {"errors": json_safe(jsonable_encoder(exc.errors()))},
        ),
    )


def translate_user_error(exc: users.UserError) -> HTTPException:
    if isinstance(exc, users.UserNotFound):
        return HTTPException(404, error_envelope("not_found", "User not found"))
    if isinstance(exc, users.DuplicateField):
        message = (
            "Username already exists" if exc.field == "username" else "Email already in use"
        )
        return HTTPException(409, error_envelope("conflict", message, {"field": exc.field}))
    if isinstance(exc, users.SignupLimitReached):
        return HTTPException(
            429,
            error_envelope(
                "signup_limit_reached",
                "No more new accounts can be created right now. Please try again"
                " tomorrow.",
            ),
            headers={"Cache-Control": "no-store", "Retry-After": "3600"},
        )
    if isinstance(exc, account_email.EmailError):
        return _translate_email_error(exc)
    if isinstance(exc, users.InvalidCredentials):
        return HTTPException(401, error_envelope("unauthorized", "Invalid credentials"))
    if isinstance(exc, users.AccountNotActive) and exc.status == "unconfirmed":
        return HTTPException(
            403,
            error_envelope(
                "email_unconfirmed",
                "Confirm your email address first. If you see no place for the code,"
                " update the app or use the web version.",
            ),
        )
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


_EMAIL_ERRORS = {
    account_email.MailDisabled: (
        503, "mail_disabled", "This server cannot send email"),
    account_email.EmailRequired: (
        422, "email_required", "An email address is required"),
    account_email.InvalidEmail: (
        422, "invalid_email", "This is not an address we can send mail to"),
    account_email.InvalidCode: (
        400, "invalid_code", "The code is wrong or no longer valid"),
    account_email.CodeCooldown: (
        429, "code_cooldown", "Please wait a minute before asking for another code"),
    account_email.MailLimitReached: (
        429, "mail_limit_reached",
        "No more emails can be sent today. Please try again tomorrow."),
}


def _translate_email_error(exc: account_email.EmailError) -> HTTPException:
    status, code, message = _EMAIL_ERRORS[type(exc)]
    headers = {"Retry-After": "60" if code == "code_cooldown" else "3600"}
    return HTTPException(status, error_envelope(code, message),
                         headers=headers if status == 429 else None)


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
    if isinstance(exc, profile.HealthConsentRequired):
        # Older apps show this message as it is, so it says what to do.
        return HTTPException(
            403,
            error_envelope(
                "health_consent_required",
                "Your consent to storing health data is needed first. Update the"
                " app, or use the web version, to review it. Your diary still works.",
                {"version": profile.HEALTH_CONSENT_VERSION},
            ),
        )
    if isinstance(exc, profile.ConsentVersionMismatch):
        return HTTPException(
            409,
            error_envelope(
                "consent_version_mismatch",
                "The consent text has changed. Update the app and try again.",
                {"version": profile.HEALTH_CONSENT_VERSION},
            ),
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


def meal_quota_http(exc: aggregate.MealQuotaExceeded) -> HTTPException:
    return HTTPException(
        409,
        error_envelope(
            "quota_exceeded", "Meal storage limit reached", {"limit": exc.limit}
        ),
    )


def translate_template_error(exc: Exception) -> HTTPException:
    """Template-domain errors → HTTP (P6a rename of translate_recipe_error;
    the ENVELOPES are unchanged — old clients keep their codes). Nothing here
    echoes SQL or internals.

    Also accepts the meals-domain errors the composite log path can raise
    (aggregate.MealUnknownFood / aggregate.InvalidMeal): same mappings, one
    funnel.

    * unknown food id: 422 `invalid_food` (a referenced entity does not exist
      — or is invisible to the caller; details lists the offending ids)
    * private-template quota hit: 409 `quota_exceeded` (details carries the
      limit; the users.max_private_recipes column name predates the rename)
    * anything else from the domain validator: 422 `validation_error`
    """
    if isinstance(exc, aggregate.MealQuotaExceeded):
        return meal_quota_http(exc)
    if isinstance(exc, (templates.QuotaExceeded,)):
        return HTTPException(
            409,
            error_envelope(
                "quota_exceeded",
                "Private template limit reached",
                {"limit": exc.limit},
            ),
        )
    if isinstance(exc, (templates.UnknownFood, aggregate.MealUnknownFood)):
        return HTTPException(
            422,
            error_envelope(
                "invalid_food",
                "Template references a food that does not exist",
                {"food_ids": exc.food_ids},
            ),
        )
    if isinstance(exc, (templates.InvalidTemplate, aggregate.InvalidMeal)):
        return HTTPException(
            422, error_envelope("validation_error", str(exc), {"field": exc.field})
        )
    # Unknown domain error: generic 500 envelope, no internals.
    return HTTPException(500, error_envelope("internal_error", "Internal server error"))


def translate_food_error(exc: foods.FoodError) -> HTTPException:
    """Custom-food domain errors → HTTP (P6a).

    * quota hit: 409 `quota_exceeded` (same envelope as templates — one
      machine token for "storage quota", details carries the limit)
    * shape violation: 422 `validation_error` with the offending field."""
    if isinstance(exc, foods.CustomQuotaExceeded):
        return HTTPException(
            409,
            error_envelope(
                "quota_exceeded",
                "Custom food limit reached",
                {"limit": exc.limit},
            ),
        )
    if isinstance(exc, foods.InvalidCustomFood):
        return HTTPException(
            422, error_envelope("validation_error", str(exc), {"field": exc.field})
        )
    if isinstance(exc, foods.CustomFoodNotFound):
        # One 404 for every miss (catalog row, foreign custom, unstamped
        # legacy cohort, absent) — existence is never confirmed (P7d).
        return HTTPException(
            404,
            error_envelope(
                "not_found", "No such food (or it is not yours to delete)"
            ),
        )
    if isinstance(exc, foods.CustomFoodInUse):
        return HTTPException(
            409,
            error_envelope(
                "food_in_use", str(exc), {"template_ids": exc.template_ids}
            ),
        )
    return HTTPException(500, error_envelope("internal_error", "Internal server error"))
