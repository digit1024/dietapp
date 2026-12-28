"""Rate limiting: the per-IP budgets, the per-username failure budget, and the
sliding-window mechanics underneath them.

conftest relaxes RATE_LIMIT_MAX to 100 000 so an ordinary suite run never trips
the *global* budget by accident — which means the global limiter and the
registration limiter need tests of their own (below), otherwise two of the three
429 paths in deps.RateLimitMiddleware would ship unverified. Both are driven by
patching the settings object the middleware reads per request, never by editing
the process-wide environment.
"""

import pathlib
import re
import subprocess
import tempfile

from conftest import ADMIN_PASSWORD, ADMIN_USER, create_user, login_headers

from fastapi.testclient import TestClient

from app import runtime_flags
from app.config import get_settings
from app.deps import SlidingWindowLimiter, _client_ip, reset_rate_limits
from app.main import app


def _enable_registration(monkeypatch, enabled: bool = True) -> None:
    """Turn on the runtime switch the /register route resolves per request.

    Registration is gated by app.runtime_flags now (the env value is only the
    startup seed), so patching a settings object no longer creates the route.
    `monkeypatch.setitem` removes the override at teardown.
    """
    monkeypatch.setitem(
        runtime_flags._overrides, runtime_flags.REGISTRATION_ENABLED, enabled
    )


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
    _with_settings(monkeypatch, login_rate_limit_max=2)
    _enable_registration(monkeypatch)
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


# ---------------------------------------------------------------------------
# P2 close-out: a key whose deque pruned empty must also leave the dict —
# one-shot keys (attacker IPs, brute-forced usernames, scanned-once users)
# would otherwise accumulate a deque entry each forever.
# ---------------------------------------------------------------------------

def test_blocked_evicts_the_key_when_its_window_empties():
    limiter = SlidingWindowLimiter()
    limiter.record("user:7", 60, now=0)
    assert "user:7" in limiter._hits
    assert limiter.blocked("user:7", 5, 60, now=61) is False
    # The stale stamp was pruned AND the emptied key was freed (under the lock):
    assert limiter._hits == {}
    # blocked() on an unknown key must not CREATE one (the LOGIN_FAIL hot path
    # calls blocked() for every login attempt):
    limiter.blocked("never-seen", 5, 60, now=100)
    assert limiter._hits == {}


def test_allow_evicts_empty_key_on_zero_limit_and_keeps_live_deques():
    limiter = SlidingWindowLimiter()
    limiter.record("k", 60, now=0)
    # limit 0 blocks with an EMPTY deque after pruning — the empty key must
    # not stay parked:
    assert limiter.allow("k", 0, 60, now=61) is False
    assert limiter._hits == {}
    # While hits are live, allow() keeps the key (success path re-appends):
    assert limiter.allow("live", 2, 60, now=100) is True
    assert list(limiter._hits) == ["live"]


def test_retry_after_tracks_the_oldest_hit_and_falls_back_to_window():
    limiter = SlidingWindowLimiter()
    limiter.record("k", 100, now=0)
    limiter.record("k", 100, now=10)
    # Blocked: the first free slot is when the OLDEST hit leaves the window.
    assert limiter.blocked("k", 2, 100, now=20) is True
    assert limiter.retry_after("k", 100, now=20) == 80      # 0 + 100 - 20
    assert limiter.retry_after("k", 100, now=99) == 1       # never below 1
    # No (fresh) hits: the full window is the honest upper bound.
    assert limiter.retry_after("nobody", 100, now=200) == 100
    assert limiter.retry_after("k", 100, now=101) == 9      # hit at 10, cutoff 1
    assert limiter.retry_after("k", 100, now=111) == 100    # pruned -> fallback
    assert limiter._hits == {}  # retry_after prunes + frees like the rest
    # Fractional stamps round UP (a client told 79.5s would retry too early):
    limiter.record("f", 900, now=100.4)
    assert limiter.retry_after("f", 900, now=100.9) == 900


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


def test_per_username_throttle_429_carries_retry_after(client):
    """The per-username 429 is raised as an HTTPException by the login handler
    (not the middleware), so it only keeps its Retry-After if the shared
    exception handler forwards `exc.headers`."""
    create_user("throttled", "throttled-pass-1")
    limit = get_settings().login_fail_throttle_max
    last = None
    # A distinct client IP per attempt, so only the per-username budget can trip.
    for i in range(limit + 1):
        attempt = TestClient(app, client=(f"198.51.100.{i + 10}", 5555))
        last = attempt.post(
            "/api/v1/login", json={"username": "throttled", "password": "wrong"}
        )
    assert last is not None
    assert last.status_code == 429
    assert last.json()["error"]["code"] == "rate_limited"
    assert last.headers.get("Retry-After") == "60"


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


# ---------------------------------------------------------------------------
# The container's proxy-header trust boundary. Pinning _client_ip above is only
# HALF the control: uvicorn's ProxyHeadersMiddleware rewrites scope["client"]
# from X-Forwarded-For BEFORE the application runs, and uvicorn's default
# trusts 127.0.0.1 — so on a directly published port every limiter would be
# keyed on a client-chosen address no matter what _client_ip does. The decision
# is made where it can actually be enforced, in server/docker-entrypoint.sh, so
# that script is what these tests run (for real, with `uvicorn` stubbed out).
# ---------------------------------------------------------------------------

SERVER_DIR = pathlib.Path(__file__).resolve().parents[1]
ENTRYPOINT = SERVER_DIR / "docker-entrypoint.sh"


def _run_entrypoint(**env):
    """Execute docker-entrypoint.sh with a stub `uvicorn` first on PATH, and
    return the CompletedProcess — stdout is the argv uvicorn would have got."""
    with tempfile.TemporaryDirectory() as bindir:
        stub = pathlib.Path(bindir) / "uvicorn"
        stub.write_text('#!/bin/sh\nfor a in "$@"; do printf "%s\\n" "$a"; done\n')
        stub.chmod(0o755)
        return subprocess.run(
            ["/bin/sh", str(ENTRYPOINT)],
            env={"PATH": f"{bindir}:/usr/bin:/bin", **env},
            capture_output=True,
            text=True,
            timeout=30,
        )


def test_container_ignores_forwarded_headers_by_default():
    result = _run_entrypoint()
    assert result.returncode == 0, result.stderr
    args = result.stdout.split()
    assert "--no-proxy-headers" in args
    assert "--proxy-headers" not in args
    assert "--forwarded-allow-ips" not in args
    # Still serves the documented address.
    assert args[args.index("--host") + 1] == "0.0.0.0"
    assert args[args.index("--port") + 1] == "8000"


def test_container_opts_into_proxy_headers_only_with_a_named_proxy():
    result = _run_entrypoint(TRUST_PROXY_HEADERS="true", FORWARDED_ALLOW_IPS="172.18.0.1")
    assert result.returncode == 0, result.stderr
    args = result.stdout.split()
    assert "--proxy-headers" in args
    assert "--no-proxy-headers" not in args
    assert args[args.index("--forwarded-allow-ips") + 1] == "172.18.0.1"


def test_trusting_a_proxy_without_naming_one_refuses_to_start():
    # An EMPTY --forwarded-allow-ips means uvicorn's own spoofable default, so
    # the entrypoint fails loudly instead of quietly enabling the bypass.
    result = _run_entrypoint(TRUST_PROXY_HEADERS="true")
    assert result.returncode == 1
    assert "FORWARDED_ALLOW_IPS" in result.stderr
    assert result.stdout == ""  # uvicorn was never launched


def test_trusting_everyone_refuses_to_start():
    # With "*" uvicorn takes the leftmost X-Forwarded-For entry: the client's own.
    for value in ("*", "172.18.0.1, *", "0.0.0.0/0", "::/0"):
        result = _run_entrypoint(TRUST_PROXY_HEADERS="true", FORWARDED_ALLOW_IPS=value)
        assert result.returncode == 1, value
        assert result.stdout == "", value
    ok = _run_entrypoint(TRUST_PROXY_HEADERS="true", FORWARDED_ALLOW_IPS="172.18.0.0/16")
    assert ok.returncode == 0


GATEWAY = "172.18.0.1"


def _behind_tunnel(peer):
    """The app exactly as the entrypoint runs it for a Cloudflare Tunnel: uvicorn's
    own middleware, trusting only the docker gateway cloudflared arrives from."""
    from uvicorn.middleware.proxy_headers import ProxyHeadersMiddleware

    return TestClient(ProxyHeadersMiddleware(app, trusted_hosts=GATEWAY),
                      client=(peer, 40000))


def _failed_login(peer, forwarded):
    return _behind_tunnel(peer).post(
        "/api/v1/login", json={"username": "nobody-here", "password": "x"},
        headers={"X-Forwarded-For": forwarded},
    ).status_code


def test_visitors_behind_the_tunnel_have_their_own_budget(client, monkeypatch):
    _with_settings(monkeypatch, login_fail_throttle_max=1000)
    limit = get_settings().login_rate_limit_max
    for _ in range(limit):
        assert _failed_login(GATEWAY, "203.0.113.9") == 401
    assert _failed_login(GATEWAY, "203.0.113.9") == 429
    assert _failed_login(GATEWAY, "198.51.100.4") == 401  # someone else is fine
    # Cloudflare appends the real address, so a header the visitor sent stays left
    # of it and buys nothing.
    assert _failed_login(GATEWAY, "8.8.8.8, 203.0.113.9") == 429


def test_forwarded_headers_from_anyone_else_are_ignored(client, monkeypatch):
    """A LAN device that reaches the published port directly."""
    _with_settings(monkeypatch, login_fail_throttle_max=1000)
    limit = get_settings().login_rate_limit_max
    codes = [_failed_login("192.168.1.50", f"203.0.113.{i}") for i in range(limit + 1)]
    assert codes == [401] * limit + [429]


def test_trust_proxy_headers_accepts_only_the_literal_true():
    # Anything else (including the plausible "1" and "yes") keeps the safe
    # default, so a typo in .env cannot silently open the bypass.
    for value in ("1", "yes", "TRUE", ""):
        args = _run_entrypoint(TRUST_PROXY_HEADERS=value).stdout.split()
        assert "--no-proxy-headers" in args, value


def test_bind_address_and_port_are_overridable():
    args = _run_entrypoint(UVICORN_HOST="127.0.0.1", UVICORN_PORT="9001").stdout.split()
    assert args[args.index("--host") + 1] == "127.0.0.1"
    assert args[args.index("--port") + 1] == "9001"


def test_dockerfile_launches_through_the_entrypoint():
    """The script must not be orphaned: a bare `CMD ["uvicorn", ...]` would
    come straight back with uvicorn's spoofable proxy-header defaults."""
    dockerfile = (SERVER_DIR / "Dockerfile").read_text()
    assert 'CMD ["/srv/docker-entrypoint.sh"]' in dockerfile
    assert not re.search(r'^\s*CMD \["uvicorn"', dockerfile, re.MULTILINE)
