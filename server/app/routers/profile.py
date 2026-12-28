"""The caller's OWN onboarding profile and plan surface (docs/ONBOARDING.md).

Every route is under ``/me`` and scopes to ``current_user.id`` only; there is
deliberately no admin profile route, so another user's body data, goal or
safety flags are unaddressable rather than merely denied. The admin account
list sees only the derived ``setup`` value built from two ``users`` columns.

Routes:
* ``GET  /me/profile``            — the bundle (pending or completed)
* ``POST /me/onboarding``         — commit profile + goals + completion (200)
* ``POST /me/onboarding/preview`` — read-only calculated reveal (no writes)
* ``PUT  /me/profile``            — recompute an already-completed plan (200)
* ``POST /me/onboarding/reset``   — clear profile + completion (204)
* ``POST /me/onboarding/skip``    — use the diary without a profile (200)
* ``POST /me/health-consent``     — agree to the health-data processing (200)
* ``DELETE /me/health-consent``   — withdraw; deletes the health profile (204)

Every route that takes body data (completion, preview, update) answers 403
``health_consent_required`` until the consent is on file.
"""

import logging

from fastapi import APIRouter, Depends, Response

from .. import profile
from ..config import get_settings
from ..deps import current_user, db_conn
from ..models import HealthConsentIn, OnboardingIn
from ..users import User
from .errors import translate_profile_error

router = APIRouter()

log = logging.getLogger("dietapp.account")


def _data(body: OnboardingIn) -> dict:
    # exclude_unset keeps the nested custom-target patch to only the fields the
    # client actually sent; the domain fills the rest from the calculated plan.
    return body.model_dump(exclude_unset=True)


@router.get("/me/profile")
async def get_my_profile(user: User = Depends(current_user), conn=Depends(db_conn)):
    """The caller's onboarding bundle: completion metadata, profile and plan.

    ``onboarding.required`` mirrors the current ONBOARDING_REQUIRED setting so
    a client can skip the redirect when an operator disables it. The server
    does not enforce the gate (it is a client redirect).
    """
    return await profile.get_bundle(
        conn, user.id, required=get_settings().onboarding_required
    )


@router.post("/me/onboarding")
async def complete_onboarding(
    body: OnboardingIn, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Commit the onboarding answer atomically and return the completed bundle.

    A second completion is a 409 ``already_onboarded``. Validation is the same
    cross-field set used by the preview.
    """
    try:
        return await profile.complete_onboarding(
            conn,
            user.id,
            _data(body),
            required=get_settings().onboarding_required,
        )
    except profile.ProfileError as exc:
        raise translate_profile_error(exc)


@router.post("/me/onboarding/preview")
async def preview_onboarding(
    body: OnboardingIn, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Authoritative read-only plan preview for the reveal screen.

    Persists nothing, does not require the caller to be un-onboarded, and
    validates exactly like completion. ``plan.source`` is ``custom`` when
    ``targets`` were supplied, otherwise ``calculated``.
    """
    try:
        await profile.require_consent(conn, user.id)
        return profile.build_preview(_data(body))
    except profile.ProfileError as exc:
        raise translate_profile_error(exc)


@router.put("/me/profile")
async def update_my_profile(
    body: OnboardingIn, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Recompute an existing plan. Never changes the completion fields."""
    try:
        return await profile.update_profile(
            conn,
            user.id,
            _data(body),
            required=get_settings().onboarding_required,
        )
    except profile.ProfileError as exc:
        raise translate_profile_error(exc)


@router.post("/me/onboarding/skip")
async def skip_onboarding(user: User = Depends(current_user), conn=Depends(db_conn)):
    """Finish setup without a health profile: default targets, no health data."""
    try:
        await profile.skip_onboarding(conn, user.id)
    except profile.ProfileError as exc:
        raise translate_profile_error(exc)
    return await profile.get_bundle(
        conn, user.id, required=get_settings().onboarding_required
    )


@router.post("/me/health-consent")
async def grant_health_consent(
    body: HealthConsentIn, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Record the caller's explicit consent. 409 `consent_version_mismatch` when
    the client showed another version of the text than the current one."""
    try:
        return await profile.grant_consent(conn, user.id, body.version)
    except profile.ProfileError as exc:
        raise translate_profile_error(exc)


@router.delete("/me/health-consent", status_code=204)
async def withdraw_health_consent(
    user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Withdraw consent and delete the health profile. Meals stay. Idempotent."""
    await profile.withdraw_consent(conn, user.id)
    # Repeated by the operator after restoring an older backup, like a deletion.
    log.warning("health consent withdrawn user_id=%s", user.id)
    return Response(status_code=204)


@router.post("/me/onboarding/reset", status_code=204)
async def reset_onboarding(user: User = Depends(current_user), conn=Depends(db_conn)):
    """Clear the profile, completion flag and goals. Meals stay untouched.

    Resetting an account that is not onboarded is an idempotent no-op 204.
    """
    try:
        await profile.reset_onboarding(conn, user.id)
    except profile.ProfileError as exc:
        raise translate_profile_error(exc)
    return Response(status_code=204)
