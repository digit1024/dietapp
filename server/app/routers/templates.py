"""Templates for the caller — /api/v1/templates (B4 "recipes", renamed P6a).

A template is a reusable meal container (the UI calls these "My Meals" /
"shared meals"), distinct from the private per-user `meals` diary. The
caller's visible set is **their own private templates + every global one**;
they may modify/delete only their own private ones (a global template is
edited through the admin surface, never here).

Cross-tenant access is unaddressable in the same way as the diary: an id that
is not the caller's own private template and not global answers **404, never
403**, byte-identical to a nonexistent id. The handlers are thin — validation/
computation/quota live in `app.templates` (docs/STACK.md §2).

DEPRECATION SHIM (P6a, plan §2): the pre-rename path surface `/recipes` is
aliased onto THESE SAME handlers for exactly one release. The alias carries
`Deprecation: true` + `Link: rel=deprecation` response headers on every
method (pinned by tests); the payloads are byte-identical to `/templates` by
construction (one route table, mounted twice — no second implementation to
drift). Removal lands in the follow-up migration window of the compat release
(see docs/STACK.md §4 compat matrix).
"""

from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Response
from fastapi.routing import APIRoute

from .. import aggregate as agg
from .. import foods as foods_domain
from .. import templates
from ..config import get_settings
from ..deps import TEMPLATE_WRITE_LIMITER, current_user, db_conn
from ..models import (
    NulFreeText,
    TemplateCreate,
    TemplateListOut,
    TemplateLogIn,
    TemplateOut,
    TemplateUpdate,
)
from ..users import User
from .errors import error_envelope, translate_template_error

router = APIRouter()


def _template_not_found() -> HTTPException:
    # 404 (never 403) for another tenant's private template: a foreign id must
    # be indistinguishable from a nonexistent one.
    return HTTPException(
        status_code=404,
        detail={"code": "not_found", "message": "Template not found", "details": {}},
    )


def deprecation_headers(response: Response) -> None:
    """Alias-surface marker (RFC 9745 style, one release only): a caller of the
    retired /recipes paths gets the deprecation contract on the RESPONSE, not
    the request — set via the router-level dependency for JSON bodies."""
    response.headers["Deprecation"] = "true"
    response.headers["Link"] = '</api/v1/templates>; rel="deprecation"'


def _alias_marker(endpoint):
    """Alias wrapper for endpoints that RETURN A RAW Response (the 204 DELETE):
    FastAPI skips dependency-sub-response merging for raw Response returns,
    so the headers ride the object itself. functools.wraps keeps __wrapped__,
    which is what inspect.signature follows — FastAPI still injects the
    ORIGINAL parameters (pinned by the DELETE alias test)."""
    import functools

    @functools.wraps(endpoint)
    async def marked(*args, **kwargs):
        result = await endpoint(*args, **kwargs)
        if isinstance(result, Response):
            result.headers.setdefault("Deprecation", "true")
            result.headers.setdefault(
                "Link", '</api/v1/templates>; rel="deprecation"')
        return result

    return marked


@router.get("/templates", response_model=TemplateListOut)
async def list_templates(
    page: int = 1,
    limit: int = agg.DEFAULT_LIMIT,
    scope: Literal["all", "private", "global"] = "all",
    q: NulFreeText | None = None,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """Paged list of the caller's visible templates.

    `scope=all` (default) is own private + every global; `private` is the
    caller's own only; `global` is the shared library only. `q` is a
    case- and accent-insensitive name search. Neither param can widen
    visibility past the caller's own private templates and the shared library.
    """
    return await templates.list_templates(
        conn, user.id, page=page, limit=limit, scope=scope, q=q
    )


def _throttle_template_write(user: User) -> None:
    """P6c (F-1 closure): per-user budget for template DEFINITION writes
    (create/update), the scan-miss/custom-food pattern — derived
    Retry-After, standard `rate_limited` envelope."""
    settings = get_settings()
    key = f"template-write:{user.id}"
    if not TEMPLATE_WRITE_LIMITER.allow(
        key, settings.template_write_rate_max,
        settings.rate_limit_window_seconds,
    ):
        raise HTTPException(
            status_code=429,
            detail=error_envelope("rate_limited", "Too many requests"),
            headers={
                "Cache-Control": "no-store",
                "Retry-After": str(
                    TEMPLATE_WRITE_LIMITER.retry_after(
                        key, settings.rate_limit_window_seconds
                    )
                ),
            },
        )


@router.post("/templates", status_code=201, response_model=TemplateOut)
async def create_template(
    body: TemplateCreate, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Create a PRIVATE template owned by the caller. Enforces the
    private-template quota (per-user override, else
    MAX_PRIVATE_RECIPES_DEFAULT — the column name predates the rename) → 409
    `quota_exceeded` when full."""
    _throttle_template_write(user)
    try:
        return await templates.create_template(
            conn,
            user.id,
            body.model_dump(),
            default_limit=get_settings().max_private_recipes_default,
        )
    except templates.TemplateError as exc:
        raise translate_template_error(exc)


@router.get("/templates/{template_id}", response_model=TemplateOut)
async def get_template(
    template_id: int, user: User = Depends(current_user), conn=Depends(db_conn)
):
    template = await templates.get_template(conn, user.id, template_id)
    if template is None:
        raise _template_not_found()
    return template


@router.post("/templates/{template_id}/log", status_code=201)
async def log_template(
    template_id: int,
    body: TemplateLogIn,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """Snapshot a visible template (own private or global) into the caller's
    diary as ONE composite meal (P6a: header + per-line frozen snapshots).
    A foreign/unsupported id is a 404, and the meal is always attributed to
    the caller. A snapshot that would fall outside the diary bounds is a 422,
    exactly as POST /meals would reject it. Item labels resolve with the
    CALLER's display language (D4 context, same read as food search)."""
    _lang, _market = await foods_domain.user_context(conn, user.id)
    try:
        meal = await templates.log_template(
            conn, user.id, template_id, body.model_dump(), lang=_lang
        )
    except templates.TemplateError as exc:
        raise translate_template_error(exc)
    except agg.MealError as exc:
        raise translate_template_error(exc)
    if meal is None:
        raise _template_not_found()
    return meal


@router.put("/templates/{template_id}", response_model=TemplateOut)
async def update_template(
    template_id: int,
    body: TemplateUpdate,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """Update the caller's OWN private template (a global template is
    admin-only)."""
    _throttle_template_write(user)
    try:
        template = await templates.update_template(
            conn, user.id, template_id, body.model_dump(exclude_unset=True)
        )
    except templates.TemplateError as exc:
        raise translate_template_error(exc)
    if template is None:
        raise _template_not_found()
    return template


@router.delete("/templates/{template_id}", status_code=204)
async def delete_template(
    template_id: int, user: User = Depends(current_user), conn=Depends(db_conn)
):
    """Delete the caller's OWN private template."""
    if not await templates.delete_template(conn, user.id, template_id):
        raise _template_not_found()
    return Response(status_code=204)


def alias_router() -> APIRouter:
    """The deprecated `/recipes` surface: the SAME handlers mounted under the
    retired paths, for exactly one release (docs/STACK.md §4 compat matrix).

    Built from the live route table — one implementation, two mounts, so an
    alias response is byte-identical to /templates by construction (a second
    router file could drift; this cannot). The mount adds
    `deprecation_headers` as a router-level dependency. Path parameters keep
    the {template_id} name: routing is positional, the name never reaches an
    old client."""
    alias = APIRouter()
    for route in router.routes:
        if not isinstance(route, APIRoute):
            continue
        alias.add_api_route(
            route.path.replace("/templates", "/recipes", 1),
            _alias_marker(route.endpoint),
            methods=sorted(route.methods),
            name=f"{route.name}_alias",
            status_code=route.status_code,
            response_model=route.response_model,
            dependencies=list(route.dependencies),
        )
    return alias
