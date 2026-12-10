"""The user's OWN settings — GET/PUT /api/v1/me/settings (B3).

Settings live on the user's own surface (``/me/...``) and deliberately NOT on
the admin surface: no route in this API can address another user's settings —
not for reading, not for writing, not for admins (docs/STACK.md §5 hard
invariant, pinned by tests/test_tenancy.py). Both handlers scope to
``current_user.id`` and nothing else, so cross-tenant access is not "denied"
but unaddressable in the first place.

The merge contract for PUT is documented on the handler below (which is also
its OpenAPI description) and in docs/STACK.md §4.
"""

from fastapi import APIRouter, Depends

from .. import user_settings
from ..deps import current_user, db_conn
from ..models import SettingsUpdateIn
from ..users import User

router = APIRouter()


@router.get("/me/settings")
async def get_my_settings(user: User = Depends(current_user), conn=Depends(db_conn)):
    """The caller's goals + preferences, as a bare object:
    ``{"goals": {"calorie_goal", "protein_goal", "carbs_goal", "fat_goal",
    "fiber_goal", "sugar_goal"}, "preferences": {"language", "theme_mode",
    "units", "week_start_day"}, "updated_at"}``.

    The server owns the canonical defaults (user_settings.DEFAULT_GOALS /
    DEFAULT_PREFERENCES): goal columns left NULL at account creation read
    back as those defaults, and every known preference key is always present.
    Never 404 and never 500 for a missing row — every account owns a
    settings row from birth, and a somehow-absent row is lazily re-created
    with defaults by the same call.
    """
    return await user_settings.get_settings(conn, user.id)


@router.put("/me/settings")
async def update_my_settings(
    body: SettingsUpdateIn, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Partial update with well-defined merge semantics; answers with the
    full settings object (same shape as GET).

    Merge contract:

    * The body sections ``goals`` and ``preferences`` are BOTH optional and
      an omitted section is untouched — sending only goals never wipes
      preferences, and vice versa.
    * Within ``goals`` every field merges individually: sent fields replace,
      omitted fields stay unchanged.
    * Within ``preferences`` the patch is shallow-merged into the stored
      JSONB (Postgres ``jsonb || jsonb``): sent keys replace, unsent keys
      survive. Keys cannot be removed, only overwritten.
    * Unknown keys, out-of-bounds goals, bad enum values and explicit nulls
      are rejected with the standard 422 envelope BEFORE anything is stored
      ("leave unchanged" is omission, never null).
    * A body carrying neither section changes nothing and does not bump
      ``updated_at``.
    """
    return await user_settings.update_settings(
        conn,
        user.id,
        goals=body.goals.model_dump(exclude_unset=True) if body.goals is not None else None,
        preferences=(
            body.preferences.model_dump(exclude_unset=True)
            if body.preferences is not None
            else None
        ),
    )
