"""Recipes for the caller — /api/v1/recipes (B4).

A recipe is a reusable meal template (the UI calls these "meals" / "my meals" /
"shared meals"), distinct from the private, per-user `meals` diary. The
caller's visible set is **their own private recipes + every global recipe**;
they may modify/delete only their own private ones (a global recipe is edited
through the admin surface, never here).

Cross-tenant access is unaddressable in the same way as the diary: an id that is
not the caller's own private recipe and not global answers **404, never 403**,
byte-identical to a nonexistent id. The handlers are thin — validation/
computation/quota live in `app.recipes` (docs/STACK.md §2).
"""

from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Response

from .. import aggregate as agg
from .. import recipes
from ..config import get_settings
from ..deps import current_user, db_conn
from ..models import (
    NulFreeText,
    RecipeCreate,
    RecipeListOut,
    RecipeLogIn,
    RecipeOut,
    RecipeUpdate,
)
from ..users import User
from .errors import translate_recipe_error

router = APIRouter()


def _recipe_not_found() -> HTTPException:
    # 404 (never 403) for another tenant's private recipe: a foreign id must be
    # indistinguishable from a nonexistent one.
    return HTTPException(
        status_code=404,
        detail={"code": "not_found", "message": "Recipe not found", "details": {}},
    )


@router.get("/recipes", response_model=RecipeListOut)
async def list_recipes(
    page: int = 1,
    limit: int = agg.DEFAULT_LIMIT,
    scope: Literal["all", "private", "global"] = "all",
    q: NulFreeText | None = None,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """Paged list of the caller's visible recipes.

    `scope=all` (default) is own private + every global; `private` is the
    caller's own only; `global` is the shared library only. `q` is a
    case- and accent-insensitive name search. Neither param can widen
    visibility past the caller's own private recipes and the global library.
    """
    return await recipes.list_recipes(
        conn, user.id, page=page, limit=limit, scope=scope, q=q
    )


@router.post("/recipes", status_code=201, response_model=RecipeOut)
async def create_recipe(
    body: RecipeCreate, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Create a PRIVATE recipe owned by the caller. Enforces the private-recipe
    quota (per-user override, else MAX_PRIVATE_RECIPES_DEFAULT) → 409
    `quota_exceeded` when full."""
    try:
        return await recipes.create_recipe(
            conn,
            user.id,
            body.model_dump(),
            default_limit=get_settings().max_private_recipes_default,
        )
    except recipes.RecipeError as exc:
        raise translate_recipe_error(exc)


@router.get("/recipes/{recipe_id}", response_model=RecipeOut)
async def get_recipe(
    recipe_id: int, user: User = Depends(current_user), conn=Depends(db_conn)
):
    recipe = await recipes.get_recipe(conn, user.id, recipe_id)
    if recipe is None:
        raise _recipe_not_found()
    return recipe


@router.post("/recipes/{recipe_id}/log", status_code=201)
async def log_recipe(
    recipe_id: int,
    body: RecipeLogIn,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """Snapshot a visible recipe (own private or global) into the caller's
    diary as one meal. A foreign/unsupported id is a 404, and the meal is
    always attributed to the caller. A derived snapshot that would fall outside
    the diary meal bounds is a 422, exactly as POST /meals would reject it."""
    try:
        meal = await recipes.log_recipe(conn, user.id, recipe_id, body.model_dump())
    except recipes.RecipeError as exc:
        raise translate_recipe_error(exc)
    if meal is None:
        raise _recipe_not_found()
    return meal


@router.put("/recipes/{recipe_id}", response_model=RecipeOut)
async def update_recipe(
    recipe_id: int,
    body: RecipeUpdate,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """Update the caller's OWN private recipe (a global recipe is admin-only)."""
    try:
        recipe = await recipes.update_recipe(
            conn, user.id, recipe_id, body.model_dump(exclude_unset=True)
        )
    except recipes.RecipeError as exc:
        raise translate_recipe_error(exc)
    if recipe is None:
        raise _recipe_not_found()
    return recipe


@router.delete("/recipes/{recipe_id}", status_code=204)
async def delete_recipe(
    recipe_id: int, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Delete the caller's OWN private recipe."""
    if not await recipes.delete_recipe(conn, user.id, recipe_id):
        raise _recipe_not_found()
    return Response(status_code=204)
