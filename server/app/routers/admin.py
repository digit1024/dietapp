"""Admin account management — /api/v1/admin/*.

THE INVARIANT (owner requirement, enforced by the whole shape of this file):
an admin may edit users, ban them, approve them, and audit those actions —
but must NEVER have access to user DATA. There is deliberately no route here
that touches `meals` rows, `user_settings`, or a user's private templates: the
only user-data reference in the entire module is the bare COUNT(*) inside
users.list_users, a non-content aggregate. An admin who wants their OWN meals
or private templates uses /api/v1/meals and /api/v1/templates like anyone else
and sees exactly their own. The route surface is pinned by an enumeration test
(tests/test_tenancy.py) so a careless future addition fails the suite loudly.

B4 adds the **global (shared) template library** (P6a name; formerly
"recipes") at /admin/templates, aliased at the deprecated /admin/recipes for
one release. Every one of those handlers filters on `owner_id IS NULL`, so the
admin manages only the shared library and a private template id answers 404 —
there is no path by which an admin can even address a user's private template,
let alone read it. Every global change writes one admin_audit_log row
(`template.create/update/delete` since P6a; pre-rename rows keep their
historical `recipe.*` strings — audit history is immutable).

Every account-changing action writes one admin_audit_log row inside the same
transaction (users.py). All routes require the DB-verified admin role via
require_admin — never the token's role claim.

The self-registration control (GET/POST /admin/registration) is a deployment
switch, not account data: it stores the runtime override and audits the change
with a NULL target. It reads and writes nothing about any user.
"""

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from fastapi.routing import APIRoute

from .. import account_email, mailer, runtime_flags, templates, users
from ..config import get_settings
from ..deps import db_conn, require_admin
from ..models import (
    AdminPasswordResetIn,
    AdminUserCreateIn,
    QuotaIn,
    TemplateCreate,
    TemplateListOut,
    TemplateOut,
    TemplateUpdate,
    RegistrationStatusOut,
    RegistrationToggleIn,
    RoleIn,
    SuspendIn,
)
from ..users import User
from .errors import error_envelope, translate_template_error, translate_user_error

router = APIRouter(prefix="/admin", dependencies=[Depends(require_admin)])


def _template_not_found() -> HTTPException:
    # Same 404 for a nonexistent id and for a PRIVATE template id: an admin can
    # only address the shared library.
    return HTTPException(
        status_code=404,
        detail={"code": "not_found", "message": "Template not found", "details": {}},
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
# Self-registration control (runtime flag). A deployment-wide switch: it
# persists an override and writes one audit row with a NULL target. No user
# content is read or written here.
# ---------------------------------------------------------------------------


def _invalidate_openapi_schema(app) -> None:
    """Make the next /openapi.json regenerate from the CURRENT switch value.

    ``/register`` advertises itself through a live ``include_in_schema``
    property, but FastAPI memoises the generated spec AND snapshots route
    inclusion when it first flattens the included routers. Dropping
    ``app.openapi_schema`` alone is therefore not always enough: bump the route
    version of each included router (``_mark_routes_changed``) so that snapshot
    is rebuilt from the new value. Both attributes are private FastAPI
    internals, hence the defensive ``getattr`` — if a future release renames
    them the toggle still persists and the route gating (``APIRoute.matches``,
    resolved per request) still takes effect immediately; only the
    advertisement could lag.
    """
    app.openapi_schema = None
    candidates = [getattr(app, "router", None)]
    candidates += [getattr(route, "original_router", None) for route in app.routes]
    for router in candidates:
        mark_changed = getattr(router, "_mark_routes_changed", None)
        if callable(mark_changed):
            mark_changed()


def _registration_state() -> dict:
    return {
        "enabled": runtime_flags.registration_enabled(),
        "approval": runtime_flags.registration_approval(),
    }


@router.get("/registration", response_model=RegistrationStatusOut)
async def get_registration_flag():
    """The resolved self-registration state (stored override, else env default).

    Read-only and account-free; the same resolver the public status route and
    the flag-gated /register route use.
    """
    return _registration_state()


@router.post("/registration", response_model=RegistrationStatusOut)
async def set_registration_flag(
    body: RegistrationToggleIn,
    request: Request,
    actor: User = Depends(require_admin),
    conn=Depends(db_conn),
):
    """Enable or disable self-registration immediately; audited as
    `registration.enable` / `registration.disable` (target_user_id NULL).

    The override and its audit row commit in one transaction; the in-memory
    value is replaced only after the commit, so a failed write leaves every
    reader (public status, this route, /register) on the previous state.
    """
    # The mode first: opening with "automatic" must not admit a sign-up under the
    # old mode in between. A mode-only change sends the unchanged `enabled` along,
    # which must not add an audit row for a switch nobody touched.
    if body.approval and body.approval != runtime_flags.registration_approval():
        await runtime_flags.set_registration_approval(conn, actor.id, body.approval)
    if body.approval is None or body.enabled != runtime_flags.registration_enabled():
        await runtime_flags.set_registration_enabled(conn, actor.id, body.enabled)
        _invalidate_openapi_schema(request.app)
    return _registration_state()


@router.get("/mail")
async def mail_status(conn=Depends(db_conn)):
    """Is outgoing mail working? `state` is off, unknown (nothing sent since the
    start), ok or failing. No address appears here."""
    return await account_email.status(conn, get_settings())


@router.post("/mail/test")
async def send_test_mail(actor: User = Depends(require_admin), conn=Depends(db_conn)):
    """Send one mail to the acting admin's own address and wait for the result.
    502 `mail_failed` says why it did not work."""
    settings = get_settings()
    try:
        await account_email.send_test(conn, settings, actor.id, None)
    except mailer.MailError as exc:
        raise HTTPException(
            502, detail=error_envelope("mail_failed", f"Not sent: {exc.reason}")
        )
    except users.UserError as exc:
        raise translate_user_error(exc)
    return await account_email.status(conn, settings)


# ---------------------------------------------------------------------------
# Global (shared) template library. These handlers operate ONLY on rows with
# owner_id IS NULL (see app/templates.py); a private template id is a 404 here.
# ---------------------------------------------------------------------------


@router.get("/templates", response_model=TemplateListOut)
async def list_global_templates(
    page: int = 1, limit: int = 20,
    actor: User = Depends(require_admin), conn=Depends(db_conn),
):
    """The shared/global template library (owner_id IS NULL) — no user data.
    The ACTOR id is passed only as the line-visibility viewer (B1): rows the
    actor cannot address render masked, never leaked."""
    return await templates.list_global_templates(
        conn, actor.id, page=page, limit=limit)


@router.post("/templates", status_code=201, response_model=TemplateOut)
async def create_global_template(
    body: TemplateCreate, actor: User = Depends(require_admin), conn=Depends(db_conn)
):
    """Add a template to the shared library; audited as `template.create`
    (P6a vocabulary rename: PRE-rename audit rows keep their historical
    `recipe.*` action strings — audit history is immutable; readers accept
    both vocabularies, pinned by tests/test_templates.py)."""
    try:
        return await templates.create_global_template(conn, actor.id, body.model_dump())
    except templates.TemplateError as exc:
        raise translate_template_error(exc)


@router.put("/templates/{template_id}", response_model=TemplateOut)
async def update_global_template(
    template_id: int,
    body: TemplateUpdate,
    actor: User = Depends(require_admin),
    conn=Depends(db_conn),
):
    """Edit a shared template; a private template id answers 404 (never
    touchable by an admin). Audited as `template.update`."""
    try:
        template = await templates.update_global_template(
            conn, actor.id, template_id, body.model_dump(exclude_unset=True)
        )
    except templates.TemplateError as exc:
        raise translate_template_error(exc)
    if template is None:
        raise _template_not_found()
    return template


@router.delete("/templates/{template_id}", status_code=204)
async def delete_global_template(
    template_id: int, actor: User = Depends(require_admin), conn=Depends(db_conn)
):
    """Delete a shared template; a private template id answers 404. Audited as
    `template.delete`."""
    if not await templates.delete_global_template(conn, actor.id, template_id):
        raise _template_not_found()
    return Response(status_code=204)


def admin_alias_router() -> APIRouter:
    """Deprecated /admin/recipes mount over the /admin/templates handlers
    (one release, Deprecation headers — see routers/templates.py)."""
    from .templates import _alias_marker, deprecation_headers

    alias = APIRouter()
    for route in router.routes:
        if not isinstance(route, APIRoute):
            continue
        if "/templates" not in route.path:
            continue
        # CRITICAL: copy the ORIGINAL route-level dependencies (the admin
        # router bakes `Depends(require_admin)` into every route at creation)
        # — an alias without them would be an UNAUTHENTICATED admin surface.
        # Pinned by tests/test_tenancy.py::test_non_admin_gets_403_on_every
        # _admin_route, which probes the live route table (the aliases are in
        # it). The deprecation marker rides ON TOP of the copied list.
        alias.add_api_route(
            route.path.replace("/templates", "/recipes", 1),
            _alias_marker(route.endpoint),
            methods=sorted(route.methods),
            name=f"{route.name}_alias",
            status_code=route.status_code,
            response_model=route.response_model,
            dependencies=[*route.dependencies, Depends(deprecation_headers)],
        )
    return alias
