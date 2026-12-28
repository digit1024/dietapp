"""Flag-gated self-registration (docs/REGISTRATION.md).

Self-registration is controlled by a RUNTIME switch persisted in
``app_runtime_flags`` (app/runtime_flags.py): the ``REGISTRATION_ENABLED`` env
variable is only the startup seed, and an admin toggle (POST
/api/v1/admin/registration) wins across restarts. While the switch is off the
route must be indistinguishable from an unknown path, and the ONLY disclosure of
the state is the public GET /api/v1/registration/status probe.

With the switch on, registration creates a `pending` account that cannot log in
until an admin approves it, and the captcha extension point is provably wired
into the flow (a rejecting verify_captcha blocks account creation).
"""

import pytest
from conftest import (
    ADMIN_PASSWORD,
    ADMIN_USER,
    create_user,
    login_headers,
    reset_db,
    sync_conn,
)

from app import runtime_flags
from app.config import get_settings
from app.main import app

REGISTER = {"username": "signup", "password": "signup-pass-1", "email": "signup@example.com"}
STATUS = "/api/v1/registration/status"
ADMIN_FLAG = "/api/v1/admin/registration"
# What the public answer adds; both are off without mail settings.
PUBLIC = {"email_verification": False, "password_reset": False}


def _enable_registration(monkeypatch, enabled: bool = True) -> None:
    """Flip the runtime switch that the router actually resolves.

    Production only changes it through POST /api/v1/admin/registration (which
    persists the row, audits, and refreshes this cache); a test that just needs
    the enabled route sets the in-process override directly — exactly the state
    the admin endpoint leaves behind. `monkeypatch.setitem` removes it again at
    teardown.
    """
    monkeypatch.setitem(
        runtime_flags._overrides, runtime_flags.REGISTRATION_ENABLED, enabled
    )


@pytest.fixture(autouse=True)
def _pristine_runtime_flags():
    """No process-global override or memoised OpenAPI spec leaks between tests.

    Both are process-wide, not per-app-instance: the `client` lifespan reloads
    the override from the database (which `reset_db` empties through TRUNCATE
    users CASCADE), but a test that never starts the lifespan would otherwise
    inherit a neighbour's value. The schema cache is likewise global — in
    production the admin toggle is what drops it, so tests must not inherit a
    spec generated while the switch was on.
    """
    runtime_flags.reset_runtime_flags()
    app.openapi_schema = None
    yield
    runtime_flags.reset_runtime_flags()
    app.openapi_schema = None


# ---------------------------------------------------------------------------
# Disabled: indistinguishable from an unknown path, absent from OpenAPI.
# ---------------------------------------------------------------------------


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


def test_enabled_register_is_advertised_again(client, auth):
    # The switch is a RUNTIME value, not process config: FastAPI snapshots
    # route inclusion when it flattens the included routers, and the admin
    # toggle invalidates that snapshot (routers/admin.py). The next generated
    # spec therefore advertises the route without an app restart.
    assert "/api/v1/register" not in client.get("/openapi.json").json()["paths"]
    r = client.post(ADMIN_FLAG, headers=auth, json={"enabled": True})
    assert r.status_code == 200
    assert "/api/v1/register" in client.get("/openapi.json").json()["paths"]


# ---------------------------------------------------------------------------
# Public status probe: always exists, reveals only the boolean.
# ---------------------------------------------------------------------------


def test_status_endpoint_is_public_and_disabled_by_default(client):
    r = client.get(STATUS)
    assert r.status_code == 200
    # The switch and the approval mode: no actor, timestamp, or reason leaks.
    assert r.json() == {**PUBLIC, "enabled": False, "approval": "manual"}
    assert r.headers["cache-control"] == "no-store"


def test_status_endpoint_reports_enabled_without_authentication(client, monkeypatch):
    _enable_registration(monkeypatch)
    r = client.get(STATUS)
    assert r.status_code == 200
    assert r.json() == {**PUBLIC, "enabled": True, "approval": "manual"}
    assert r.headers["cache-control"] == "no-store"


# ---------------------------------------------------------------------------
# Admin control: protected, reflects/persists state, drives every reader.
# ---------------------------------------------------------------------------


def test_non_admin_cannot_read_or_write_the_registration_flag(client, auth):
    create_user("plain", "plain-pass-123")
    headers = login_headers(client, "plain", "plain-pass-123")
    for method, kwargs in (("get", {}), ("post", {"json": {"enabled": True}})):
        r = getattr(client, method)(ADMIN_FLAG, headers=headers, **kwargs)
        assert r.status_code == 403, (method, r.text)
        assert r.json()["error"] == {
            "code": "forbidden", "message": "Admin access required", "details": {},
        }
    # The rejected write changed nothing anywhere.
    assert client.get(ADMIN_FLAG, headers=auth).json() == {"enabled": False, "approval": "manual"}
    assert client.get(STATUS).json() == {**PUBLIC, "enabled": False, "approval": "manual"}


def test_admin_get_reflects_the_resolved_state(client, auth):
    r = client.get(ADMIN_FLAG, headers=auth)
    assert r.status_code == 200
    assert r.json() == {"enabled": False, "approval": "manual"}


def test_admin_toggle_takes_effect_immediately_everywhere(client, auth):
    # Enable: admin GET, public status, OpenAPI advertisement and the register
    # route must all follow on the very next request (no restart).
    r = client.post(ADMIN_FLAG, headers=auth, json={"enabled": True})
    assert r.status_code == 200
    assert r.json() == {"enabled": True, "approval": "manual"}
    assert client.get(ADMIN_FLAG, headers=auth).json() == {"enabled": True, "approval": "manual"}
    assert client.get(STATUS).json() == {**PUBLIC, "enabled": True, "approval": "manual"}
    assert "/api/v1/register" in client.get("/openapi.json").json()["paths"]
    enabled_signup = client.post("/api/v1/register", json=REGISTER)
    assert enabled_signup.status_code == 201, enabled_signup.text
    assert enabled_signup.json()["status"] == "pending"

    # Disable: same readers follow, and the register route becomes an unknown
    # path again (same status + body as a path that never existed).
    r = client.post(ADMIN_FLAG, headers=auth, json={"enabled": False})
    assert r.status_code == 200
    assert r.json() == {"enabled": False, "approval": "manual"}
    assert client.get(ADMIN_FLAG, headers=auth).json() == {"enabled": False, "approval": "manual"}
    assert client.get(STATUS).json() == {**PUBLIC, "enabled": False, "approval": "manual"}
    assert "/api/v1/register" not in client.get("/openapi.json").json()["paths"]
    disabled = client.post("/api/v1/register", json={**REGISTER, "username": "second"})
    unknown = client.post(
        "/api/v1/definitely-not-a-route", json={**REGISTER, "username": "second"}
    )
    assert disabled.status_code == unknown.status_code
    assert disabled.json() == unknown.json()


def test_admin_toggle_persists_the_row_with_the_acting_admin(client, auth):
    client.post(ADMIN_FLAG, headers=auth, json={"enabled": True})
    with sync_conn() as conn:
        actor = conn.execute(
            "SELECT id FROM users WHERE username = %s", (ADMIN_USER,)
        ).fetchone()["id"]
        row = conn.execute(
            "SELECT key, value, updated_by_user_id FROM app_runtime_flags"
            " WHERE key = 'registration_enabled'"
        ).fetchone()
    assert row == {
        "key": "registration_enabled", "value": True, "updated_by_user_id": actor,
    }


def test_admin_toggle_writes_one_audit_row_per_change_with_no_target(client, auth):
    client.post(ADMIN_FLAG, headers=auth, json={"enabled": True})
    client.post(ADMIN_FLAG, headers=auth, json={"enabled": False})

    with sync_conn() as conn:
        actor = conn.execute(
            "SELECT id FROM users WHERE username = %s", (ADMIN_USER,)
        ).fetchone()["id"]
        rows = conn.execute(
            "SELECT actor_user_id, action, target_user_id, detail"
            " FROM admin_audit_log ORDER BY id"
        ).fetchall()

    assert [(r["action"], r["detail"]) for r in rows] == [
        ("registration.enable", "enabled=true"),
        ("registration.disable", "enabled=false"),
    ]
    for row in rows:
        assert row["actor_user_id"] == actor
        # A deployment switch affects no account.
        assert row["target_user_id"] is None

    # The audit feed exposes the same two rows, still target-less and without
    # any user content.
    feed = client.get("/api/v1/admin/audit-log", headers=auth)
    assert feed.status_code == 200
    items = feed.json()["items"]
    assert {(i["action"], i["detail"]) for i in items} == {
        ("registration.enable", "enabled=true"),
        ("registration.disable", "enabled=false"),
    }
    assert all(i["target_user_id"] is None and i["target_username"] is None for i in items)
    for forbidden in ("signup-pass-1", "password_hash", "pbkdf2"):
        assert forbidden not in feed.text


def test_resolver_prefers_a_stored_override_over_the_env_default(monkeypatch):
    # The env value is only the fallback. Here the env says ENABLED, but a
    # stored override says disabled — the override must win.
    enabled_settings = get_settings().model_copy(update={"registration_enabled": True})
    monkeypatch.setattr(runtime_flags, "get_settings", lambda: enabled_settings)
    runtime_flags.reset_runtime_flags()
    assert runtime_flags.registration_enabled() is True  # env default
    runtime_flags._overrides[runtime_flags.REGISTRATION_ENABLED] = False
    assert runtime_flags.registration_enabled() is False  # stored override wins


@pytest.mark.anyio
async def test_persisted_toggle_wins_over_the_env_default_after_a_restart():
    """An admin's stored override survives a restart, beating the env seed.

    No `client` fixture here: a restart means reopening the lifespan WITHOUT
    truncating the database in between, which is the one thing the fixture
    cannot express. The test drives the real ASGI app twice, exactly like two
    consecutive process startups.
    """
    import httpx

    from app.deps import reset_rate_limits

    runtime_flags.reset_runtime_flags()
    reset_rate_limits()
    reset_db()
    transport = httpx.ASGITransport(app=app)

    async with app.router.lifespan_context(app):
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as ac:
            login = await ac.post(
                "/api/v1/login",
                json={"username": ADMIN_USER, "password": ADMIN_PASSWORD},
            )
            assert login.status_code == 200, login.text
            headers = {"Authorization": "Bearer " + login.json()["access_token"]}
            toggled = await ac.post(ADMIN_FLAG, headers=headers, json={"enabled": True})
            assert toggled.status_code == 200
            assert toggled.json() == {"enabled": True, "approval": "manual"}

    # "Restart": the process-local cache is gone, so only the persisted row
    # and the (disabled) env default remain.
    runtime_flags.reset_runtime_flags()
    assert runtime_flags.registration_enabled() is False
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT value FROM app_runtime_flags WHERE key = 'registration_enabled'"
        ).fetchone()
    assert row["value"] is True

    async with app.router.lifespan_context(app):
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as ac:
            assert (await ac.get(STATUS)).json() == {**PUBLIC, "enabled": True, "approval": "manual"}
            # The advertised surface follows the override too: a restart must
            # not leave /register callable but missing from /openapi.json.
            assert "/api/v1/register" in app.openapi()["paths"]
            registered = await ac.post("/api/v1/register", json=REGISTER)
            assert registered.status_code == 201, registered.text
            assert registered.json()["status"] == "pending"


# ---------------------------------------------------------------------------
# Enabled behaviours (registration creates a pending account).
# ---------------------------------------------------------------------------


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


@pytest.mark.anyio
async def test_registration_race_on_same_username_is_one_409_not_a_500(client, monkeypatch):
    # Two concurrent signups for one username: exactly one 201, the other a
    # clean 409 — the unique violation is translated, never a raw DB 500.
    import asyncio

    import httpx

    from app.deps import reset_rate_limits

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
