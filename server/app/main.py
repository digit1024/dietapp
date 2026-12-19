import asyncio
import logging
import math
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, HTTPException, Request
from fastapi.encoders import jsonable_encoder
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from starlette.datastructures import MutableHeaders
from starlette.exceptions import HTTPException as StarletteHTTPException
from starlette.middleware.gzip import GZipMiddleware

from .config import get_settings
from .db import close_pool, ensure_admin_user, get_pool, init_pool, run_migrations
from .deps import SECURITY_HEADERS, RateLimitMiddleware, SecurityHeadersMiddleware
from .routers import admin, auth, foods, meals, recipes
from .routers import profile as profile_router
from .routers import settings as settings_router
from .routers import tokens as tokens_router
from .runtime_flags import load_runtime_flags

log = logging.getLogger("dietapp.main")

# A 500 must never leak what actually went wrong. Every failure — expected or
# not — leaves through one envelope (docs/STACK.md §4), and this is the copy
# used when nothing more specific applies.
INTERNAL_ERROR_BODY = {
    "error": {
        "code": "internal_error",
        "message": "Internal server error",
        "details": {},
    }
}


def _json_safe(value):
    """Recursively strip anything a JSON response body cannot carry.

    Starlette's JSONResponse renders with ``json.dumps(allow_nan=False)``, so a
    422 that echoes the offending input straight back would blow up *inside the
    handler that is supposed to report it* whenever that input was `NaN`,
    `Infinity` or `1e400` — turning a correct rejection into a bare 500.
    Non-finite floats are the only values pydantic can put in ``errors()`` that
    are serialisable in Python but not in RFC 8259, so they are normalised to
    their repr (still useful to the caller: `"inf"` says what was rejected);
    anything unexpected degrades to a repr too rather than escaping as a 500.
    """
    if isinstance(value, float):
        return value if math.isfinite(value) else repr(value)
    if isinstance(value, dict):
        return {str(key): _json_safe(item) for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [_json_safe(item) for item in value]
    if value is None or isinstance(value, (bool, int, str)):
        return value
    return repr(value)


def _cache_control(path: str) -> str | None:
    if path.startswith("/api") or path == "/healthz":
        return "no-store"
    if path in ("/", "/index.html") or path.endswith(".html"):
        return "no-store"
    if path.endswith(".js"):
        return "no-cache, must-revalidate"
    if path.startswith("/assets") or path.startswith("/canvaskit"):
        return "public, max-age=3600"
    return None


class CacheHeadersMiddleware:
    """Pure-ASGI: injects Cache-Control on response start without buffering the
    body, so streaming FileResponses aren't truncated (BaseHTTPMiddleware does)."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        cc = _cache_control(scope.get("path", ""))

        async def send_wrapper(message):
            if message["type"] == "http.response.start" and cc:
                headers = MutableHeaders(scope=message)
                headers.setdefault("Cache-Control", cc)
            await send(message)

        await self.app(scope, receive, send_wrapper)


@asynccontextmanager
async def lifespan(app: FastAPI):
    settings = get_settings()
    # Migrations at startup rather than in an entrypoint script: one code path
    # for compose, bare uvicorn, and tests. Idempotent (fast-path check plus an
    # advisory lock in run_migrations), so restarts and redeploys are no-ops.
    await asyncio.to_thread(run_migrations, settings)
    await init_pool(settings)
    try:
        async with get_pool().connection() as conn:
            await ensure_admin_user(conn, settings)
            # Runtime overrides (app_runtime_flags, migration 0006) are read
            # AFTER migrations and pool init: an admin toggle persisted before
            # the restart wins over the REGISTRATION_ENABLED env default, which
            # is only the seed for a database that has no row yet. Every route
            # (public status, admin, flag-gated /register) resolves through the
            # in-process cache this fills.
            await load_runtime_flags(conn)
        yield
    finally:
        await close_pool()


def create_app() -> FastAPI:
    settings = get_settings()
    app = FastAPI(
        title="Diet Tracker API",
        version=settings.version,
        lifespan=lifespan,
        # DOCS_ENABLED=false removes the whole interactive surface. Setting
        # openapi_url to None would disable /docs and /redoc on its own; all
        # three are spelled out so the intent is obvious. Rationale: DEPLOY §9.
        openapi_url="/openapi.json" if settings.docs_enabled else None,
        docs_url="/docs" if settings.docs_enabled else None,
        redoc_url="/redoc" if settings.docs_enabled else None,
    )

    # add_middleware() inserts at the front, so the last call is the outermost
    # layer. Resulting nesting, outside in: SecurityHeaders -> CacheHeaders ->
    # GZip -> CORS -> RateLimit -> router. Rate limiting sits inside CORS so a
    # 429 still carries CORS headers and a browser client can read it.
    app.add_middleware(RateLimitMiddleware)
    app.add_middleware(
        CORSMiddleware,
        allow_origins=settings.cors_origin_list,
        allow_methods=["*"],
        allow_headers=["*"],
        # Bearer-token auth never needs cookies; keeping this False avoids the
        # invalid wildcard-origin + credentials combination entirely.
        allow_credentials=False,
    )
    app.add_middleware(GZipMiddleware, minimum_size=1024)
    app.add_middleware(CacheHeadersMiddleware)
    app.add_middleware(SecurityHeadersMiddleware)

    app.include_router(auth.router, prefix="/api/v1", tags=["auth"])
    # Self-registration is flag-gated at the ROUTING layer (auth._RegistrationRoute):
    # while the runtime flag resolves to false the route does not exist, so it
    # answers exactly like any unknown path and is absent from the schema below.
    # The flag is the stored admin override when present, else the
    # REGISTRATION_ENABLED default. GET /registration/status (on auth.router) is
    # the ONLY public disclosure of the state and always exists.
    app.include_router(auth.registration_router, prefix="/api/v1", tags=["auth"])
    app.include_router(meals.router, prefix="/api/v1", tags=["meals"])
    app.include_router(foods.router, prefix="/api/v1", tags=["foods"])
    # Recipes (reusable meal templates): own private + global library, with the
    # private-recipe quota enforced on create (B4).
    app.include_router(recipes.router, prefix="/api/v1", tags=["recipes"])
    # The user's own settings (goals + preferences). Deliberately on the /me
    # surface — there is no admin settings route and there must never be one
    # (docs/STACK.md §5); aliased import because `settings` is the local name
    # of the app Settings instance in create_app().
    app.include_router(settings_router.router, prefix="/api/v1", tags=["settings"])
    # The caller's OWN onboarding profile + plan. No admin profile route: an
    # admin sees only a derived setup status in the account list (users.py).
    app.include_router(profile_router.router, prefix="/api/v1", tags=["profile"])
    # Personal Access Tokens: the caller's OWN /me/tokens surface only. There
    # is deliberately no admin token route (an admin cannot see or manage
    # another user's credentials) — see routers/tokens.py.
    app.include_router(tokens_router.router, prefix="/api/v1", tags=["tokens"])
    # The admin surface is accounts-only by design — see routers/admin.py.
    app.include_router(admin.router, prefix="/api/v1", tags=["admin"])

    @app.get("/healthz")
    async def healthz():
        return {"ok": True, "version": settings.version}

    @app.exception_handler(StarletteHTTPException)
    async def http_exc(_, exc: StarletteHTTPException):
        # One envelope everywhere, `details` always present (docs/STACK.md §4).
        detail = exc.detail
        if isinstance(detail, dict):
            envelope = dict(detail)
            envelope.setdefault("details", {})
        else:
            envelope = {
                "code": str(exc.status_code),
                "message": str(detail),
                "details": {},
            }
        # Carry the exception's headers through: the per-username login throttle
        # attaches Retry-After to its 429, and rebuilding the response without
        # them would silently drop that contract.
        return JSONResponse(
            status_code=exc.status_code,
            content={"error": envelope},
            headers=exc.headers,
        )

    @app.exception_handler(RequestValidationError)
    async def validation_exc(_, exc: RequestValidationError):
        # 422s use the same envelope as every other failure. The echoed detail
        # is sanitised first: it contains the rejected input verbatim, which
        # may be a value JSON cannot represent (see _json_safe).
        return JSONResponse(
            status_code=422,
            content={
                "error": {
                    "code": "validation_error",
                    "message": "Request validation failed",
                    "details": {"errors": _json_safe(jsonable_encoder(exc.errors()))},
                }
            },
        )

    @app.exception_handler(Exception)
    async def unhandled_exc(request: Request, exc: Exception):
        """Last-resort envelope, so an unexpected failure still answers in the
        one shape every other failure uses (docs/STACK.md §4) instead of
        escaping as a bare `Internal Server Error`.

        Starlette installs this on the OUTERMOST middleware layer, so the
        response bypasses SecurityHeaders/CacheHeaders on the way out — the
        headers are set explicitly here to keep §5's "security headers on every
        response" true. The body says nothing about `exc`: the type, message,
        traceback, SQL and schema names stay in the server log only.
        """
        log.error(
            "unhandled %s on %s %s",
            type(exc).__name__,
            request.method,
            request.url.path,
            exc_info=exc,
        )
        return JSONResponse(
            status_code=500,
            content=INTERNAL_ERROR_BODY,
            headers={**SECURITY_HEADERS, "Cache-Control": "no-store"},
        )

    static = Path(settings.static_dir)
    if static.is_dir():
        for sub in ("assets", "canvaskit"):
            d = static / sub
            if d.is_dir():
                app.mount(f"/{sub}", StaticFiles(directory=str(d)), name=sub)

        root = static.resolve()
        index = static / "index.html"

        @app.get("/{full_path:path}", include_in_schema=False)
        async def spa(full_path: str):
            # Dropped legacy endpoints must 404 even with a web bundle
            # present — the SPA fallback would otherwise answer them with
            # index.html (docs/STACK.md §4: "no /health and no /api-docs*").
            if full_path.startswith("api/") or full_path in (
                "healthz", "docs", "redoc", "openapi.json",
                "health", "api-docs", "api-docs.json",
            ):
                raise HTTPException(status_code=404)
            if full_path:
                f = (static / full_path).resolve()
                if f.is_file() and f.is_relative_to(root):
                    return FileResponse(f)
            if index.is_file():
                return FileResponse(index)
            raise HTTPException(status_code=404)

    return app


app = create_app()
