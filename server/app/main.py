import asyncio
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, HTTPException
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
from .deps import RateLimitMiddleware, SecurityHeadersMiddleware
from .routers import admin, auth, foods, meals
from .routers import settings as settings_router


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
        yield
    finally:
        await close_pool()


def create_app() -> FastAPI:
    settings = get_settings()
    app = FastAPI(title="Diet Tracker API", version=settings.version, lifespan=lifespan)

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
    app.include_router(meals.router, prefix="/api/v1", tags=["meals"])
    app.include_router(foods.router, prefix="/api/v1", tags=["foods"])
    # The user's own settings (goals + preferences). Deliberately on the /me
    # surface — there is no admin settings route and there must never be one
    # (docs/STACK.md §5); aliased import because `settings` is the local name
    # of the app Settings instance in create_app().
    app.include_router(settings_router.router, prefix="/api/v1", tags=["settings"])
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
        return JSONResponse(status_code=exc.status_code, content={"error": envelope})

    @app.exception_handler(RequestValidationError)
    async def validation_exc(_, exc: RequestValidationError):
        # 422s use the same envelope as every other failure.
        return JSONResponse(
            status_code=422,
            content={
                "error": {
                    "code": "validation_error",
                    "message": "Request validation failed",
                    "details": {"errors": jsonable_encoder(exc.errors())},
                }
            },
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
