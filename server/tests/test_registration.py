"""Flag-gated self-registration (docs/REGISTRATION.md).

REGISTRATION_ENABLED=false is the default and the route must be
indistinguishable from an unknown path (404). With the flag on, registration
creates a `pending` account that cannot log in until an admin approves it,
and the captcha extension point is provably wired into the flow (a rejecting
verify_captcha blocks account creation).
"""

import pytest
from conftest import create_user, login_headers, sync_conn

from app.config import get_settings
from app.main import app

REGISTER = {"username": "signup", "password": "signup-pass-1", "email": "signup@example.com"}


def _enable_registration(monkeypatch):
    """Request-time flag flip: the router reads get_settings() per request, so
    patching the auth router's reference is enough (no app rebuild)."""
    import app.routers.auth as auth_router

    monkeypatch.setattr(
        auth_router,
        "get_settings",
        lambda: get_settings().model_copy(update={"registration_enabled": True}),
    )


def test_registration_disabled_is_indistinguishable_from_an_unknown_route(client):
    assert get_settings().registration_enabled is False
    # A disabled feature must not be an existence oracle. Compare it against a
    # path that was never registered: both status AND body must match, for the
    # POST (the registration verb) and the GET (a method nobody serves), so a
    # caller cannot tell /register from a typo either way.
    for method in ("post", "get"):
        kwargs = {"json": REGISTER} if method == "post" else {}
        disabled = getattr(client, method)("/api/v1/register", **kwargs)
        unknown = getattr(client, method)("/api/v1/definitely-not-a-route", **kwargs)
        assert disabled.status_code == unknown.status_code, method
        assert disabled.json() == unknown.json(), method
    with sync_conn() as conn:
        assert conn.execute(
            "SELECT 1 FROM users WHERE username = %s", (REGISTER["username"],)
        ).fetchone() is None


def test_disabled_register_is_absent_from_the_openapi_schema(client):
    # /openapi.json is unauthenticated on the default deployment, so a route
    # listed there is publicly advertised. A DISABLED feature must not be.
    assert "/api/v1/register" not in app.openapi()["paths"]
    # And it stays absent from the served document.
    assert "/api/v1/register" not in client.get("/openapi.json").json()["paths"]


def test_enabled_register_is_advertised_again(monkeypatch):
    # The flag is process config: FastAPI snapshots route inclusion when the
    # app is built. A deployment started with REGISTRATION_ENABLED=true must
    # advertise the route, so build a fresh app under that flag.
    import app.main as main_module
    import app.routers.auth as auth_router

    enabled = get_settings().model_copy(update={"registration_enabled": True})
    monkeypatch.setattr(auth_router, "get_settings", lambda: enabled)
    monkeypatch.setattr(main_module, "get_settings", lambda: enabled)
    fresh = main_module.create_app()
    assert "/api/v1/register" in fresh.openapi()["paths"]


def test_registration_enabled_creates_a_pending_user(client, monkeypatch):
    _enable_registration(monkeypatch)
    r = client.post("/api/v1/register", json=REGISTER)
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["username"] == REGISTER["username"]
    assert body["status"] == "pending"
    assert body["role"] == "user"  # self-registration can never mint admins
    assert body["approved_at"] is None
    assert "pbkdf2" not in r.text and "password" not in r.json()

    # The account owns a settings row from birth.
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT user_id FROM user_settings WHERE user_id = %s", (body["id"],)
        ).fetchone()
    assert row is not None


def test_pending_signup_cannot_log_in_until_approved(client, monkeypatch, auth):
    _enable_registration(monkeypatch)
    client.post("/api/v1/register", json=REGISTER)

    r = client.post("/api/v1/login", json={k: REGISTER[k] for k in ("username", "password")})
    assert r.status_code == 403
    assert r.json()["error"]["code"] == "account_pending"

    # Admin approval flips the state machine to active.
    with sync_conn() as conn:
        uid = conn.execute(
            "SELECT id FROM users WHERE username = %s", (REGISTER["username"],)
        ).fetchone()["id"]
    r = client.post(f"/api/v1/admin/users/{uid}/approve", headers=auth)
    assert r.status_code == 200
    assert r.json()["status"] == "active"

    login_headers(client, REGISTER["username"], REGISTER["password"])


def test_registration_duplicate_username_is_a_clean_409(client, monkeypatch):
    _enable_registration(monkeypatch)
    create_user("signup", "existing-pass-1")
    r = client.post("/api/v1/register", json=REGISTER)
    assert r.status_code == 409
    assert r.json()["error"] == {
        "code": "conflict",
        "message": "Username already exists",
        "details": {"field": "username"},
    }
    assert "duplicate key" not in r.text and "INSERT" not in r.text


def test_registration_duplicate_email_is_a_clean_409(client, monkeypatch):
    _enable_registration(monkeypatch)
    create_user("other", "other-pass-1234", email=REGISTER["email"])
    r = client.post("/api/v1/register", json=REGISTER)
    assert r.status_code == 409
    assert r.json()["error"]["details"] == {"field": "email"}


def test_registration_validates_input(client, monkeypatch):
    _enable_registration(monkeypatch)
    bad = [
        {**REGISTER, "username": "x"},                # too short
        {**REGISTER, "username": "-starts-wrong"},    # must start alphanumeric
        {**REGISTER, "username": "has space"},        # illegal char
        {**REGISTER, "email": "not-an-email"},        # email shape
    ]
    for payload in bad:
        r = client.post("/api/v1/register", json=payload)
        assert r.status_code == 422, payload
        assert r.json()["error"]["code"] == "validation_error"

    r = client.post("/api/v1/register", json={**REGISTER, "password": "short"})
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "weak_password"


def test_registration_email_is_optional(client, monkeypatch):
    _enable_registration(monkeypatch)
    payload = {k: v for k, v in REGISTER.items() if k != "email"}
    r = client.post("/api/v1/register", json=payload)
    assert r.status_code == 201
    assert r.json()["email"] is None


def test_captcha_extension_point_gates_account_creation(client, monkeypatch):
    # The stub verifier accepts everything; prove the hook is actually wired
    # by making it reject — the account must NOT be created.
    _enable_registration(monkeypatch)
    import app.users as users_module

    monkeypatch.setattr(users_module, "verify_captcha", lambda token, settings: False)
    r = client.post("/api/v1/register", json={**REGISTER, "captcha_token": "bad-token"})
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "captcha_rejected"
    with sync_conn() as conn:
        assert conn.execute(
            "SELECT 1 FROM users WHERE username = %s", (REGISTER["username"],)
        ).fetchone() is None


def test_captcha_stub_accepts_by_default():
    from app import users as users_module

    assert users_module.verify_captcha(None, None) is True
    assert users_module.verify_captcha("anything", None) is True
    # The email-confirmation stub is a documented no-op that must not raise.
    assert users_module.queue_email_confirmation({"username": "x"}) is None


@pytest.mark.anyio
async def test_registration_race_on_same_username_is_one_409_not_a_500(client, monkeypatch):
    # Two concurrent signups for one username: exactly one 201, the other a
    # clean 409 — the unique violation is translated, never a raw DB 500.
    import asyncio

    import httpx

    from app.deps import reset_rate_limits
    from app.main import app

    _enable_registration(monkeypatch)
    reset_rate_limits()
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as ac:
        results = await asyncio.gather(*(
            ac.post("/api/v1/register", json=REGISTER) for _ in range(2)
        ))
    assert sorted(r.status_code for r in results) == [201, 409]
    with sync_conn() as conn:
        n = conn.execute(
            "SELECT COUNT(*) AS c FROM users WHERE username = %s", (REGISTER["username"],)
        ).fetchone()["c"]
    assert n == 1
