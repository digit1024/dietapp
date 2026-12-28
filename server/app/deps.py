import ipaddress
import math
import threading
import time
from collections import deque

import jwt
from fastapi import Depends, Header, HTTPException
from starlette.datastructures import MutableHeaders
from starlette.responses import JSONResponse

from . import tokens, users
from .config import get_settings
from .db import get_pool
from .security import decode_token, is_pat
from .users import User

API_PREFIX = "/api/v1"
LOGIN_PATH = "/api/v1/login"
REGISTER_PATH = "/api/v1/register"


def _unauthorized(message: str) -> HTTPException:
    return HTTPException(
        status_code=401,
        detail={"code": "unauthorized", "message": message, "details": {}},
    )


async def db_conn():
    """Yield a pooled async connection. The pool's context manager always
    returns the connection, including when the handler raises."""
    async with get_pool().connection() as conn:
        yield conn


async def current_user(
    conn=Depends(db_conn), authorization: str = Header(default="")
) -> User:
    """Resolve the bearer AND re-verify the account against the database.

    Two credential types share `Authorization: Bearer`:

    * a JWT (starts `eyJ`), decoded for identity hints only; and
    * a Personal Access Token (starts `pat_`), resolved by
      ``tokens.authenticate_pat``.

    Both paths end in the SAME per-request DB reload. PATs are opaque and carry
    no claims, but they too resolve to a user row that is reloaded and checked
    here — so suspension, demotion, and token revocation all take effect on the
    next request, exactly like a JWT. The token's `uid`/`role` claims (JWT) are
    identity hints, never authorisation: JWTs are stateless and live up to 7
    days, so trusting the claims would let a suspended or demoted user keep
    working access until expiry. Instead every request performs one indexed
    lookup (PK when `uid` is present) via users.load_for_auth and enforces the
    CURRENT status and role from the DB. The lookup is deliberately not cached —
    any cache TTL would reintroduce exactly the staleness bug this design
    avoids, and a PK read on the request's own pooled connection is cheap.

    Anything invalid — a bad/expired JWT or an invalid/revoked/expired/malformed
    PAT — is the same generic 401 (`Invalid or expired token`), so no oracle
    distinguishes the failure modes.
    """
    settings = get_settings()
    if not authorization.lower().startswith("bearer "):
        raise _unauthorized("Missing bearer token")
    token = authorization.split(" ", 1)[1].strip()
    if is_pat(token):
        user = await tokens.authenticate_pat(
            conn, token, last_used_throttle_seconds=settings.pat_last_used_throttle_seconds
        )
    else:
        try:
            payload = decode_token(token, settings)
        except jwt.PyJWTError:
            raise _unauthorized("Invalid or expired token")
        user = await users.load_for_auth(
            conn, uid=payload.get("uid"), username=payload.get("sub"),
            epoch=payload.get("ver", 0),
        )
    if user is None:
        # Account deleted since the token/PAT was minted — same generic 401 as
        # a bad signature; do not reveal which.
        raise _unauthorized("Invalid or expired token")
    if user.status != "active":
        # Distinct codes (account_suspended / account_pending) so a client can
        # explain the forced sign-out. Only a holder of a validly signed token
        # for THIS account ever sees them, so they leak nothing to attackers.
        code = "account_suspended" if user.status == "suspended" else "account_pending"
        message = "Account suspended" if user.status == "suspended" else (
            "Account pending approval"
        )
        raise HTTPException(
            status_code=401,
            detail={"code": code, "message": message, "details": {}},
        )
    return user


def require_admin(user: User = Depends(current_user)) -> User:
    """403 gate for admin-only routes. `user.role` is the value
    current_user just read from the database — never the token claim — so a
    demoted admin loses access on their very next request."""
    if user.role != "admin":
        raise HTTPException(
            status_code=403,
            detail={
                "code": "forbidden",
                "message": "Admin access required",
                "details": {},
            },
        )
    return user


class SlidingWindowLimiter:
    """Sliding-window request counter keyed by an arbitrary string (client IP).

    State lives in this process only. That is deliberate: the deployment is a
    single uvicorn container (see docker-compose.yml), so an in-memory counter
    is exact. Scaling out to replicas needs a shared store first.

    P2 close-out: a key whose deque has emptied out (every stamp older than
    the window) is evicted from the dict inside the same lock-held pruning
    step. Without it, one-shot keys — attacker IPs on the global/login
    buckets, brute-forced usernames on LOGIN_FAIL, scanned-once users on
    SCAN_MISS — leaked a deque entry each, forever (the dict only shrank via
    clear_key/reset). Eviction-on-prune bounds it to keys active within one
    window.
    """

    def __init__(self) -> None:
        self._hits: dict[str, deque[float]] = {}
        self._lock = threading.Lock()

    def _evict_empty_locked(self, key: str, hits: deque) -> None:
        """Drop a key whose deque has just been pruned empty. Caller holds the
        lock (name says so); `hits` is the deque currently stored for `key`."""
        if not hits:
            self._hits.pop(key, None)

    def allow(self, key: str, limit: int, window: float, now: float | None = None) -> bool:
        """Record a hit and report whether it is within the limit."""
        stamp = time.monotonic() if now is None else now
        cutoff = stamp - window
        with self._lock:
            hits = self._hits.setdefault(key, deque())
            while hits and hits[0] <= cutoff:
                hits.popleft()
            if len(hits) >= limit:
                # Only reachable with a non-empty deque for limit >= 1, but a
                # configured limit of 0 blocks everything and would otherwise
                # park an empty deque under this key forever.
                self._evict_empty_locked(key, hits)
                return False
            hits.append(stamp)
            return True

    def blocked(self, key: str, limit: int, window: float, now: float | None = None) -> bool:
        """Report whether the key has already used its budget, WITHOUT
        recording a hit. Paired with record() for failure-counting limiters
        (only failures should consume the budget)."""
        stamp = time.monotonic() if now is None else now
        cutoff = stamp - window
        with self._lock:
            hits = self._hits.get(key)
            if not hits:
                # Missing key or an empty deque left by an older caller:
                # nothing to report AND nothing worth keeping.
                if hits is not None:
                    self._evict_empty_locked(key, hits)
                return False
            while hits and hits[0] <= cutoff:
                hits.popleft()
            if not hits:
                self._evict_empty_locked(key, hits)
                return False
            return len(hits) >= limit

    def record(self, key: str, window: float, now: float | None = None) -> None:
        """Record one hit unconditionally (the failure half of blocked())."""
        stamp = time.monotonic() if now is None else now
        cutoff = stamp - window
        with self._lock:
            hits = self._hits.setdefault(key, deque())
            while hits and hits[0] <= cutoff:
                hits.popleft()
            hits.append(stamp)
            # The append makes the deque non-empty, so an empty-key eviction
            # is impossible on this path — pruning stale stamps in place IS
            # the record-side half of the leak fix (LOGIN_FAIL keys touched
            # only via record()+blocked() pairs are freed by blocked()).

    def retry_after(self, key: str, window: float, now: float | None = None) -> int:
        """Seconds until this key's OLDEST retained hit leaves the window —
        the honest moment a blocked caller can succeed again. Falls back to
        the full (rounded-up) window when nothing is retained (a racing
        eviction just freed the key). Advisory and monotonic-safe: it never
        returns < 1. This is the Retry-After source for the P2 scan-miss
        limiter; the pre-P2 login/global responses keep their documented
        constant (close-out rule: no behaviour churn there)."""
        stamp = time.monotonic() if now is None else now
        cutoff = stamp - window
        with self._lock:
            hits = self._hits.get(key)
            if hits is not None:
                while hits and hits[0] <= cutoff:
                    hits.popleft()
                if not hits:
                    self._hits.pop(key, None)
                else:
                    return max(1, math.ceil(hits[0] - cutoff))
        return max(1, math.ceil(window))

    def refund(self, key: str) -> None:
        """Take back the newest hit of an allow() that turned out not to count,
        so a failure-only budget can still be reserved up front."""
        with self._lock:
            hits = self._hits.get(key)
            if hits:
                hits.pop()
                self._evict_empty_locked(key, hits)

    def clear_key(self, key: str) -> None:
        with self._lock:
            self._hits.pop(key, None)

    def reset(self) -> None:
        with self._lock:
            self._hits.clear()


GLOBAL_LIMITER = SlidingWindowLimiter()
LOGIN_LIMITER = SlidingWindowLimiter()
# Per-USERNAME failed-login budget (in addition to LOGIN_LIMITER's per-IP
# budget), so one account cannot be brute-forced from many IPs. Counts
# failures only; a successful login clears the user's counter, so an honest
# user is never locked out by someone else's attack for longer than the
# sliding window. In-process like the other limiters (see class docstring).
LOGIN_FAIL_LIMITER = SlidingWindowLimiter()
# Per-USER token-mint budget (B8a): minting a PAT runs a full PBKDF2 password
# verification and writes a persistent credential, so even an authenticated
# session cannot hammer it. Keyed by user id, not IP (an authenticated caller
# is identified by the account). In-process like the other limiters.
PAT_CREATE_LIMITER = SlidingWindowLimiter()
# Per-USER account-deletion budget: the same password re-auth as the PAT mint,
# but its own counter so failed deletions never lock token creation.
ACCOUNT_DELETE_LIMITER = SlidingWindowLimiter()
# Accounts CREATED per client address (REGISTER_PER_IP_MAX a day), on top of the
# attempt budget in RateLimitMiddleware.
SIGNUP_LIMITER = SlidingWindowLimiter()
# Requests that make the server send a mail, per client address or signed-in user
# (MAIL_PER_IP_MAX a day). The caps on mails themselves are in account_email.py.
MAIL_LIMITER = SlidingWindowLimiter()
# Per-USER scan-miss budget (OFF P2 / N2): every capture is an INSERT, so an
# authenticated flood (buggy client loop, scripted PAT abuse) is a write
# amplifier. Keyed by user id like PAT_CREATE_LIMITER; the cap is deliberately
# loose — legit shopping produces dozens of misses per window, and the point
# is stopping loops, not throttling shoppers. In-process like the others.
SCAN_MISS_LIMITER = SlidingWindowLimiter()
# Per-USER custom-food budget (P6a): POST /foods writes a real catalog product
# (foods + food_texts), so an authenticated flood is a write amplifier with a
# growing search surface. Keyed by user id like the others; the cap is the
# scan-miss pattern, the setting is CUSTOM_FOOD_RATE_MAX. In-process like the
# rest.
CUSTOM_FOOD_LIMITER = SlidingWindowLimiter()
# Per-USER template-definition write budget (P6c, closing the adversarial
# probe's informational F-1): POST/PUT /templates recompute totals and can
# churn quota rows; an authenticated loop must not hammer it. Keyed by user
# id like the others; /log is deliberately NOT on this key (diary writes
# ride their own path and legit logging is frequent).
TEMPLATE_WRITE_LIMITER = SlidingWindowLimiter()
# OAuth/MCP budgets (routers/oauth.py), keyed "<endpoint>:<ip>" or "mcp:<user>".
OAUTH_LIMITER = SlidingWindowLimiter()


def reset_rate_limits() -> None:
    """Drop all accumulated counters. Used by the test harness between tests."""
    GLOBAL_LIMITER.reset()
    LOGIN_LIMITER.reset()
    LOGIN_FAIL_LIMITER.reset()
    PAT_CREATE_LIMITER.reset()
    ACCOUNT_DELETE_LIMITER.reset()
    SIGNUP_LIMITER.reset()
    MAIL_LIMITER.reset()
    SCAN_MISS_LIMITER.reset()
    CUSTOM_FOOD_LIMITER.reset()
    TEMPLATE_WRITE_LIMITER.reset()
    OAUTH_LIMITER.reset()


def _login_fail_key(username: str) -> str:
    # Case-folded: rotating the case of a known username must not give an
    # attacker a fresh budget (DB lookups stay exact-match).
    return "login-fail:" + username.casefold()


def login_throttle_blocked(username: str) -> bool:
    settings = get_settings()
    return LOGIN_FAIL_LIMITER.blocked(
        _login_fail_key(username),
        settings.login_fail_throttle_max,
        settings.rate_limit_window_seconds,
    )


def record_login_failure(username: str) -> None:
    LOGIN_FAIL_LIMITER.record(
        _login_fail_key(username), get_settings().rate_limit_window_seconds
    )


def clear_login_failures(username: str) -> None:
    LOGIN_FAIL_LIMITER.clear_key(_login_fail_key(username))


def _client_ip(scope) -> str:
    # The socket peer, never a request header: reading X-Forwarded-For here
    # would let any client pick its own rate-limit bucket.
    #
    # That is only half the story. uvicorn's ProxyHeadersMiddleware rewrites
    # scope["client"] from X-Forwarded-For BEFORE this runs, and its defaults
    # (proxy_headers=True, forwarded_allow_ips=127.0.0.1) would hand a
    # directly-published port a client-chosen address. The trust boundary is
    # therefore set where it can actually be enforced — the server launch:
    # server/docker-entrypoint.sh passes --no-proxy-headers unless the operator
    # opts in with TRUST_PROXY_HEADERS=true AND names the proxy in
    # FORWARDED_ALLOW_IPS. See docs/DEPLOY.md §8 before putting this behind a
    # reverse proxy.
    #
    # An IPv6 visitor usually owns a whole /64 and could take a fresh address per
    # request, so the /64 is the bucket. An IPv4 address written as IPv6 is the
    # IPv4 one.
    client = scope.get("client")
    host = client[0] if client else "unknown"
    try:
        address = ipaddress.ip_address(host.partition("%")[0])
    except ValueError:
        return host  # not an address (a test client, a unix socket)
    if address.version == 4:
        return str(address)
    if address.ipv4_mapped:
        return str(address.ipv4_mapped)
    return str(ipaddress.ip_network((address, 64), strict=False))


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
        # Public registration (when the flag enables it) is an account-factory
        # abuse target, so it shares the login budget under its own key space.
        if scope.get("method") == "POST" and path == REGISTER_PATH:
            if not LOGIN_LIMITER.allow(f"register:{key}", settings.login_rate_limit_max, window):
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
