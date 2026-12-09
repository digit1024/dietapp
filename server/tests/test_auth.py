from types import SimpleNamespace

from conftest import ADMIN_PASSWORD, ADMIN_USER

from app.config import get_settings
from app.security import (
    create_token,
    decode_token,
    effective_admin_hash,
    hash_password,
    verify_password,
)


def test_login_ok(client):
    r = client.post(
        "/api/v1/login", json={"username": ADMIN_USER, "password": ADMIN_PASSWORD}
    )
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["token_type"] == "bearer"
    assert body["expires_in"] == get_settings().jwt_ttl_seconds
    assert body["user"] == {"username": ADMIN_USER}
    assert body["access_token"]


def test_login_bad_password(client):
    r = client.post("/api/v1/login", json={"username": ADMIN_USER, "password": "nope"})
    assert r.status_code == 401
    assert r.json()["error"]["code"] == "unauthorized"


def test_login_bad_username(client):
    r = client.post("/api/v1/login", json={"username": "root", "password": ADMIN_PASSWORD})
    assert r.status_code == 401
    assert r.json()["error"]["code"] == "unauthorized"


def test_protected_requires_token(client):
    for path in ("/api/v1/meals", "/api/v1/me", "/api/v1/foods/1"):
        r = client.get(path)
        assert r.status_code == 401, path
        assert r.json()["error"]["code"] == "unauthorized"


def test_protected_rejects_bad_token(client):
    r = client.get("/api/v1/meals", headers={"Authorization": "Bearer not-a-jwt"})
    assert r.status_code == 401
    assert r.json()["error"]["message"] == "Invalid or expired token"


def test_protected_rejects_non_bearer_scheme(client):
    # The Express backend accepted "ApiKey <key>"; only bearer is valid now.
    token = create_token(ADMIN_USER, get_settings())
    r = client.get("/api/v1/meals", headers={"Authorization": f"ApiKey {token}"})
    assert r.status_code == 401
    assert r.json()["error"]["message"] == "Missing bearer token"


def test_healthz_is_open(client):
    r = client.get("/healthz")
    assert r.status_code == 200
    assert r.json()["ok"] is True
    assert r.json()["version"] == get_settings().version


def test_me(client, auth):
    r = client.get("/api/v1/me", headers=auth)
    assert r.status_code == 200
    assert r.json() == {"username": ADMIN_USER}


def test_token_round_trip():
    settings = get_settings()
    token = create_token("admin", settings)
    payload = decode_token(token, settings)
    assert payload["sub"] == "admin"
    assert payload["exp"] - payload["iat"] == settings.jwt_ttl_seconds


def test_password_hash_round_trip():
    stored = hash_password("s3cret")
    assert stored.startswith("pbkdf2_sha256$240000$")
    assert verify_password("s3cret", stored)
    assert not verify_password("wrong", stored)


def test_password_hash_rejects_malformed():
    assert not verify_password("s3cret", "not-a-hash")


def test_effective_admin_hash_prefers_precomputed_hash():
    precomputed = hash_password("hash-from-env")
    settings = SimpleNamespace(admin_password_hash=precomputed, admin_password="ignored")
    assert effective_admin_hash(settings) == precomputed
    assert verify_password("hash-from-env", effective_admin_hash(settings))


def test_effective_admin_hash_falls_back_to_plain_password():
    settings = SimpleNamespace(admin_password_hash="", admin_password="plain-from-env")
    assert verify_password("plain-from-env", effective_admin_hash(settings))
