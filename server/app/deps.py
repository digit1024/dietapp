import threading
import time
from collections import deque

import jwt
from fastapi import Header, HTTPException
from starlette.datastructures import MutableHeaders
from starlette.responses import JSONResponse

from .config import get_settings
from .db import get_pool
from .security import decode_token

API_PREFIX = "/api/v1"
LOGIN_PATH = "/api/v1/login"


async def db_conn():
    """Yield a pooled async connection. The pool's context manager always
    returns the connection, including when the handler raises."""
    async with get_pool().connection() as conn:
        yield conn


def current_user(authorization: str = Header(default="")) -> str:
    settings = get_settings()
    if not authorization.lower().startswith("bearer "):
        raise HTTPException(
            status_code=401,
            detail={"code": "unauthorized", "message": "Missing bearer token"},
        )
    token = authorization.split(" ", 1)[1].strip()
    try:
        payload = decode_token(token, settings)
    except jwt.PyJWTError:
        raise HTTPException(
            status_code=401,
            detail={"code": "unauthorized", "message": "Invalid or expired token"},
        )
    return payload["sub"]


class SlidingWindowLimiter:
    """Sliding-window request counter keyed by an arbitrary string (client IP).

    State lives in this process only. That is deliberate: the deployment is a
    single uvicorn container (see docker-compose.yml), so an in-memory counter
    is exact. Scaling out to replicas needs a shared store first.
    """

    def __init__(self) -> None:
        self._hits: dict[str, deque[float]] = {}
        self._lock = threading.Lock()

    def allow(self, key: str, limit: int, window: float, now: float | None = None) -> bool:
        """Record a hit and report whether it is within the limit."""
        stamp = time.monotonic() if now is None else now
        cutoff = stamp - window
        with self._lock:
            hits = self._hits.setdefault(key, deque())
            while hits and hits[0] <= cutoff:
                hits.popleft()
            if len(hits) >= limit:
                return False
            hits.append(stamp)
            return True

    def reset(self) -> None:
        with self._lock:
            self._hits.clear()


GLOBAL_LIMITER = SlidingWindowLimiter()
LOGIN_LIMITER = SlidingWindowLimiter()


def reset_rate_limits() -> None:
    """Drop all accumulated counters. Used by the test harness between tests."""
    GLOBAL_LIMITER.reset()
    LOGIN_LIMITER.reset()


def _client_ip(scope) -> str:
    # scope["client"] is the socket peer. Behind a reverse proxy, run uvicorn
    # with --proxy-headers (and --forwarded-allow-ips) so it reflects the real
    # client instead of the proxy; trusting X-Forwarded-For directly here would
    # let any client spoof its own bucket.
    client = scope.get("client")
    return client[0] if client else "unknown"


def _too_many_requests() -> JSONResponse:
    return JSONResponse(
        status_code=429,
        content={
            "error": {"code": "rate_limited", "message": "Too many requests", "details": {}}
        },
        headers={"Cache-Control": "no-store", "Retry-After": "60"},
    )


class RateLimitMiddleware:
    """Pure ASGI so a rejected request never allocates a response body buffer.

    Two buckets per client IP on /api/v1: a general one and a much stricter one
    for POST /login, which is the brute-force target.
    """

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return

        path = scope.get("path", "")
        if path != API_PREFIX and not path.startswith(API_PREFIX + "/"):
            await self.app(scope, receive, send)
            return

        settings = get_settings()
        window = settings.rate_limit_window_seconds
        key = _client_ip(scope)

        if scope.get("method") == "POST" and path == LOGIN_PATH:
            if not LOGIN_LIMITER.allow(key, settings.login_rate_limit_max, window):
                await _too_many_requests()(scope, receive, send)
                return

        if not GLOBAL_LIMITER.allow(key, settings.rate_limit_max, window):
            await _too_many_requests()(scope, receive, send)
            return

        await self.app(scope, receive, send)


SECURITY_HEADERS = {
    "X-Content-Type-Options": "nosniff",
    "X-Frame-Options": "DENY",
    "Referrer-Policy": "no-referrer",
}


class SecurityHeadersMiddleware:
    """helmet equivalent. Pure ASGI: sets headers on response start without
    touching the body, so streaming FileResponses pass through untouched."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return

        async def send_wrapper(message):
            if message["type"] == "http.response.start":
                headers = MutableHeaders(scope=message)
                for name, value in SECURITY_HEADERS.items():
                    headers.setdefault(name, value)
            await send(message)

        await self.app(scope, receive, send_wrapper)
