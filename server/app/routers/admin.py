"""Admin account management — /api/v1/admin/*.

THE INVARIANT (owner requirement, enforced by the whole shape of this file):
an admin may edit users, ban them, approve them, and audit those actions —
but must NEVER have access to user DATA. There is deliberately no route here
that touches `meals` rows or `user_settings`: the only user-data reference in
the entire module is the bare COUNT(*) inside users.list_users, a non-content
aggregate. An admin who wants their OWN meals uses /api/v1/meals like anyone
else and sees exactly their own. The route surface is pinned by an
enumeration test (tests/test_tenancy.py) so a careless future addition fails
the suite loudly.

Every account-changing action writes one admin_audit_log row inside the same
transaction (users.py). All routes require the DB-verified admin role via
require_admin — never the token's role claim.
"""

from fastapi import APIRouter, Depends

from .. import users
from ..deps import db_conn, require_admin
from ..models import (
    AdminPasswordResetIn,
    AdminUserCreateIn,
    QuotaIn,
    RoleIn,
    SuspendIn,
)
from ..users import User
from .errors import translate_user_error

router = APIRouter(prefix="/admin", dependencies=[Depends(require_admin)])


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
