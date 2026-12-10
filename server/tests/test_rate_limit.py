"""Rate limiting: the per-IP budgets, the per-username failure budget, and the
sliding-window mechanics underneath them.

conftest relaxes RATE_LIMIT_MAX to 100 000 so an ordinary suite run never trips
the *global* budget by accident — which means the global limiter and the
registration limiter need tests of their own (below), otherwise two of the three
429 paths in deps.RateLimitMiddleware would ship unverified. Both are driven by
patching the settings object the middleware reads per request, never by editing
the process-wide environment.
"""

from conftest import ADMIN_PASSWORD, ADMIN_USER, create_user, login_headers

from fastapi.testclient import TestClient

from app.config import get_settings
from app.deps import SlidingWindowLimiter, _client_ip, reset_rate_limits
from app.main import app


def test_limiter_allows_up_to_the_limit():
    limiter = SlidingWindowLimiter()
    assert [limiter.allow("k", 3, 60, now=t) for t in (0, 1, 2, 3)] == [
        True, True, True, False,
    ]


def test_limiter_recovers_after_the_window():
    limiter = SlidingWindowLimiter()
    assert limiter.allow("k", 1, 60, now=0) is True
    assert limiter.allow("k", 1, 60, now=30) is False
    assert limiter.allow("k", 1, 60, now=61) is True


def test_limiter_keys_are_independent():
    limiter = SlidingWindowLimiter()
    assert limiter.allow("a", 1, 60, now=0) is True
    assert limiter.allow("b", 1, 60, now=0) is True
    assert limiter.allow("a", 1, 60, now=1) is False


def test_limiter_reset_clears_every_key():
    limiter = SlidingWindowLimiter()
    limiter.allow("a", 1, 60, now=0)
    limiter.reset()
    assert limiter.allow("a", 1, 60, now=1) is True


def test_login_is_rate_limited(client):
    limit = get_settings().login_rate_limit_max
    for _ in range(limit):
        assert client.post(
            "/api/v1/login", json={"username": ADMIN_USER, "password": "wrong"}
        ).status_code == 401

    r = client.post("/api/v1/login", json={"username": ADMIN_USER, "password": "wrong"})
    assert r.status_code == 429
    assert r.json()["error"] == {
        "code": "rate_limited", "message": "Too many requests", "details": {},
    }
    assert r.headers["cache-control"] == "no-store"
    assert "retry-after" in r.headers


def test_login_limit_blocks_valid_credentials_too(client):
    # The budget counts attempts, not failures — that is the point of a
    # brute-force limit.
    limit = get_settings().login_rate_limit_max
    for _ in range(limit):
        client.post("/api/v1/login", json={"username": ADMIN_USER, "password": "wrong"})

    r = client.post(
        "/api/v1/login", json={"username": ADMIN_USER, "password": ADMIN_PASSWORD}
    )
    assert r.status_code == 429


def test_login_limit_does_not_block_other_api_routes(client, auth):
    limit = get_settings().login_rate_limit_max
    for _ in range(limit + 1):
        client.post("/api/v1/login", json={"username": ADMIN_USER, "password": "wrong"})

    # The token was issued before the bucket tripped; reads keep working.
    assert client.get("/api/v1/meals", headers=auth).status_code == 200


def test_successful_logins_consume_the_budget(client):
    limit = get_settings().login_rate_limit_max
    for _ in range(limit):
        r = client.post(
            "/api/v1/login", json={"username": ADMIN_USER, "password": ADMIN_PASSWORD}
        )
        assert r.status_code == 200
    assert client.post(
        "/api/v1/login", json={"username": ADMIN_USER, "password": ADMIN_PASSWORD}
    ).status_code == 429


def test_healthz_is_not_rate_limited(client):
    limit = get_settings().login_rate_limit_max
    for _ in range(limit + 5):
        client.post("/api/v1/login", json={"username": ADMIN_USER, "password": "wrong"})
    assert client.get("/healthz").status_code == 200


# ---------------------------------------------------------------------------
# The GLOBAL per-IP budget. conftest raises RATE_LIMIT_MAX so the rest of the
# suite never trips it, so without this test the middleware's third 429 path
# (deps.py, the GLOBAL_LIMITER branch) would be completely unverified — and it
# is the only limit protecting every non-login endpoint.
# ---------------------------------------------------------------------------

def _with_settings(monkeypatch, **overrides):
    """Point the modules that read config per-request at a patched copy."""
    import app.deps as deps
    import app.routers.auth as auth_router

    patched = get_settings().model_copy(update=overrides)
    monkeypatch.setattr(deps, "get_settings", lambda: patched)
    monkeypatch.setattr(auth_router, "get_settings", lambda: patched)
    return patched


def test_global_per_ip_budget_trips_on_non_login_routes(client, auth, monkeypatch):
    _with_settings(monkeypatch, rate_limit_max=3)
    reset_rate_limits()  # the auth fixture already consumed a hit

    for _ in range(3):
        assert client.get("/api/v1/meals", headers=auth).status_code == 200

    r = client.get("/api/v1/meals", headers=auth)
    assert r.status_code == 429
    assert r.json()["error"] == {
        "code": "rate_limited", "message": "Too many requests", "details": {},
    }
    assert r.headers["cache-control"] == "no-store"
    assert "retry-after" in r.headers
    # A throttled API must not take the unauthenticated health probe with it:
    # that is what the load balancer uses to decide whether to restart us.
    assert client.get("/healthz").status_code == 200


def test_global_budget_recovers_when_the_window_rolls_over(client, auth, monkeypatch):
    _with_settings(monkeypatch, rate_limit_max=2, rate_limit_window_seconds=900)
    reset_rate_limits()
    assert client.get("/api/v1/meals", headers=auth).status_code == 200
    assert client.get("/api/v1/meals", headers=auth).status_code == 200
    assert client.get("/api/v1/meals", headers=auth).status_code == 429

    # Age every recorded hit past the window; the same IP is allowed again.
    from app.deps import GLOBAL_LIMITER

    with GLOBAL_LIMITER._lock:
        for hits in GLOBAL_LIMITER._hits.values():
            for _ in range(len(hits)):
                hits[0] -= 10_000
    assert client.get("/api/v1/meals", headers=auth).status_code == 200


def test_registration_shares_the_login_budget_under_its_own_key(client, monkeypatch):
    # deps.RateLimitMiddleware gives POST /register the login budget under a
    # "register:<ip>" key, so an account-factory flood cannot eat the real
    # login budget and vice versa.
    _with_settings(monkeypatch, registration_enabled=True, login_rate_limit_max=2)
    reset_rate_limits()

    for i in range(2):
        r = client.post("/api/v1/register", json={
            "username": f"signup{i}", "password": "signup-pass-1",
        })
        assert r.status_code == 201, r.text

    r = client.post("/api/v1/register", json={
        "username": "signup2", "password": "signup-pass-1",
    })
    assert r.status_code == 429
    assert r.json()["error"]["code"] == "rate_limited"

    # Separate key space: the same client can still log in.
    assert login_headers(client, ADMIN_USER, ADMIN_PASSWORD)


# ---------------------------------------------------------------------------
# Sliding-window expiry. blocked()/record() prune stale hits before deciding;
# without exercising that, "an honest user is not locked out forever" rests on
# an untested branch.
# ---------------------------------------------------------------------------

def test_blocked_prunes_hits_that_fell_out_of_the_window():
    limiter = SlidingWindowLimiter()
    limiter.record("k", 60, now=0)
    limiter.record("k", 60, now=1)
    assert limiter.blocked("k", 2, 60, now=2) is True
    # Both hits are now older than the window: the budget is back.
    assert limiter.blocked("k", 2, 60, now=62) is False


def test_record_prunes_hits_that_fell_out_of_the_window():
    limiter = SlidingWindowLimiter()
    limiter.record("k", 60, now=0)
    limiter.record("k", 60, now=100)  # cutoff 40 evicts the stamp at t=0
    assert limiter.blocked("k", 1, 60, now=100) is True
    # If the stale hit had survived there would be two, so this would be True.
    assert limiter.blocked("k", 2, 60, now=100) is False


def test_failed_login_throttle_lets_the_user_back_in_after_the_window(client):
    create_user("windowed", "windowed-pass-1")
    limit = get_settings().login_fail_throttle_max
    # Each failure from a DIFFERENT client IP: only the per-username budget can
    # trip, which is exactly the guarantee under test.
    for i in range(limit):
        ip = TestClient(app, client=(f"203.0.113.{i + 20}", 5555))
        assert ip.post(
            "/api/v1/login", json={"username": "windowed", "password": "wrong"}
        ).status_code == 401
    fresh = TestClient(app, client=("203.0.113.250", 5555))
    assert fresh.post(
        "/api/v1/login", json={"username": "windowed", "password": "wrong"}
    ).status_code == 429

    from app.deps import LOGIN_FAIL_LIMITER

    window = get_settings().rate_limit_window_seconds
    with LOGIN_FAIL_LIMITER._lock:
        for hits in LOGIN_FAIL_LIMITER._hits.values():
            for _ in range(len(hits)):
                hits[0] -= window + 1
    late = TestClient(app, client=("203.0.113.251", 5555))
    r = late.post(
        "/api/v1/login", json={"username": "windowed", "password": "windowed-pass-1"}
    )
    assert r.status_code == 200, r.text


# ---------------------------------------------------------------------------
# The bucket key must come from the socket peer, never from a client-supplied
# header — otherwise any caller could rotate X-Forwarded-For for a fresh budget.
# NOTE: this pins deps._client_ip only. Whether uvicorn has already rewritten
# scope["client"] from X-Forwarded-For is a server-configuration concern
# (--proxy-headers / --forwarded-allow-ips), not something this unit can see.
# ---------------------------------------------------------------------------

def test_client_ip_is_the_socket_peer_not_a_forwarded_header():
    scope = {
        "client": ("203.0.113.7", 5555),
        "headers": [(b"x-forwarded-for", b"8.8.8.8"), (b"x-real-ip", b"9.9.9.9")],
    }
    assert _client_ip(scope) == "203.0.113.7"


def test_client_ip_falls_back_when_there_is_no_peer():
    assert _client_ip({}) == "unknown"
    assert _client_ip({"client": None}) == "unknown"
