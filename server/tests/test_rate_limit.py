from conftest import ADMIN_PASSWORD, ADMIN_USER

from app.config import get_settings
from app.deps import SlidingWindowLimiter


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
