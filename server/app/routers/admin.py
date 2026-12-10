"""Admin account management — /api/v1/admin/*.

THE INVARIANT (owner requirement, enforced by the whole shape of this file):
an admin may edit users, ban them, approve them, and audit those actions —
but must NEVER have access to user DATA. There is deliberately no route here
that touches `meals` rows, `user_settings`, or a user's private recipes: the
only user-data reference in the entire module is the bare COUNT(*) inside
users.list_users, a non-content aggregate. An admin who wants their OWN meals
or private recipes uses /api/v1/meals and /api/v1/recipes like anyone else and
sees exactly their own. The route surface is pinned by an enumeration test
(tests/test_tenancy.py) so a careless future addition fails the suite loudly.

B4 adds the **global (shared) recipe library** at /admin/recipes. Every one of
those handlers filters on `owner_id IS NULL`, so the admin manages only the
shared library and a private recipe id answers 404 — there is no path by which
an admin can even address a user's private recipe, let alone read it. Every
global change writes one admin_audit_log row (target_user_id NULL).

Every account-changing action writes one admin_audit_log row inside the same
transaction (users.py). All routes require the DB-verified admin role via
require_admin — never the token's role claim.
"""

from fastapi import APIRouter, Depends, HTTPException, Response

from .. import recipes, users
from ..deps import db_conn, require_admin
from ..models import (
    AdminPasswordResetIn,
    AdminUserCreateIn,
    QuotaIn,
    RecipeCreate,
    RecipeListOut,
    RecipeOut,
    RecipeUpdate,
    RoleIn,
    SuspendIn,
)
from ..users import User
from .errors import translate_recipe_error, translate_user_error

router = APIRouter(prefix="/admin", dependencies=[Depends(require_admin)])


def _recipe_not_found() -> HTTPException:
    # Same 404 for a nonexistent id and for a PRIVATE recipe id: an admin can
    # only address the shared library.
    return HTTPException(
        status_code=404,
        detail={"code": "not_found", "message": "Recipe not found", "details": {}},
    )


@router.get("/users")
async def list_users(page: int = 1, limit: int = 20, conn=Depends(db_conn)):
    return await users.list_users(conn, page, limit)


@router.post("/users", status_code=201)
async def create_user(
    body: AdminUserCreateIn, actor: User = Depends(require_admin), conn=Depends(db_conn)
):
    try:
        row = await users.create_user(
            conn,
            username=body.username,
            password=body.password,
            email=body.email,
            role=body.role,
            actor_id=actor.id,
        )
    except users.UserError as exc:
        raise translate_user_error(exc)
    return users.account_dict(row)


@router.post("/users/{user_id}/approve")
async def approve_user(
    user_id: int, actor: User = Depends(require_admin), conn=Depends(db_conn)
):
    try:
        row = await users.approve_user(conn, actor.id, user_id)
    except users.UserError as exc:
        raise translate_user_error(exc)
    return users.account_dict(row)


@router.post("/users/{user_id}/suspend")
async def suspend_user(
    user_id: int, body: SuspendIn, actor: User = Depends(require_admin), conn=Depends(db_conn)
):
    try:
        row = await users.suspend_user(conn, actor.id, user_id, body.reason)
    except users.UserError as exc:
        raise translate_user_error(exc)
    return users.account_dict(row)


@router.post("/users/{user_id}/reactivate")
async def reactivate_user(
    user_id: int, actor: User = Depends(require_admin), conn=Depends(db_conn)
):
    try:
        row = await users.reactivate_user(conn, actor.id, user_id)
    except users.UserError as exc:
        raise translate_user_error(exc)
    return users.account_dict(row)


@router.post("/users/{user_id}/role")
async def set_role(
    user_id: int, body: RoleIn, actor: User = Depends(require_admin), conn=Depends(db_conn)
):
    try:
        row = await users.set_role(conn, actor.id, user_id, body.role)
    except users.UserError as exc:
        raise translate_user_error(exc)
    return users.account_dict(row)


@router.post("/users/{user_id}/quota")
async def set_quota(
    user_id: int, body: QuotaIn, actor: User = Depends(require_admin), conn=Depends(db_conn)
):
    try:
        row = await users.set_quota(conn, actor.id, user_id, body.max_private_recipes)
    except users.UserError as exc:
        raise translate_user_error(exc)
    return users.account_dict(row)


@router.post("/users/{user_id}/password")
async def reset_password(
    user_id: int,
    body: AdminPasswordResetIn,
    actor: User = Depends(require_admin),
    conn=Depends(db_conn),
):
    try:
        row = await users.reset_password(conn, actor.id, user_id, body.password)
    except users.UserError as exc:
        raise translate_user_error(exc)
    return users.account_dict(row)


@router.get("/audit-log")
async def audit_log(page: int = 1, limit: int = 20, conn=Depends(db_conn)):
    return await users.list_audit(conn, page, limit)


# ---------------------------------------------------------------------------
# Global (shared) recipe library. These handlers operate ONLY on rows with
# owner_id IS NULL (see app/recipes.py); a private recipe id is a 404 here.
# ---------------------------------------------------------------------------


@router.get("/recipes", response_model=RecipeListOut)
async def list_global_recipes(page: int = 1, limit: int = 20, conn=Depends(db_conn)):
    """The shared/global recipe library (owner_id IS NULL) — no user data."""
    return await recipes.list_global_recipes(conn, page=page, limit=limit)


@router.post("/recipes", status_code=201, response_model=RecipeOut)
async def create_global_recipe(
    body: RecipeCreate, actor: User = Depends(require_admin), conn=Depends(db_conn)
):
    """Add a recipe to the shared library; audited as `recipe.create`."""
    try:
        return await recipes.create_global_recipe(conn, actor.id, body.model_dump())
    except recipes.RecipeError as exc:
        raise translate_recipe_error(exc)


@router.put("/recipes/{recipe_id}", response_model=RecipeOut)
async def update_global_recipe(
    recipe_id: int,
    body: RecipeUpdate,
    actor: User = Depends(require_admin),
    conn=Depends(db_conn),
):
    """Edit a shared recipe; a private recipe id answers 404 (never touchable
    by an admin). Audited as `recipe.update`."""
    try:
        recipe = await recipes.update_global_recipe(
            conn, actor.id, recipe_id, body.model_dump(exclude_unset=True)
        )
    except recipes.RecipeError as exc:
        raise translate_recipe_error(exc)
    if recipe is None:
        raise _recipe_not_found()
    return recipe


@router.delete("/recipes/{recipe_id}", status_code=204)
async def delete_global_recipe(
    recipe_id: int, actor: User = Depends(require_admin), conn=Depends(db_conn)
):
    """Delete a shared recipe; a private recipe id answers 404. Audited as
    `recipe.delete`."""
    if not await recipes.delete_global_recipe(conn, actor.id, recipe_id):
        raise _recipe_not_found()
    return Response(status_code=204)
