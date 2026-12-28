"""Open sign-up (automatic approval) and the limits that make it bearable."""

import pathlib
import re
from concurrent.futures import ThreadPoolExecutor

import pytest
from conftest import create_user, login_headers, sample_meal, sample_meal_v2, sync_conn
from fastapi.testclient import TestClient

from app import runtime_flags, users
from app.config import get_settings
from app.deps import _client_ip
from app.main import app
from app.routers.admin import _invalidate_openapi_schema

ADMIN_FLAG = "/api/v1/admin/registration"
STATUS = "/api/v1/registration/status"
REGISTER = "/api/v1/register"
PASSWORD = "signup-pass-1"


@pytest.fixture(autouse=True)
def _pristine_flags():
    runtime_flags.reset_runtime_flags()
    _invalidate_openapi_schema(app)
    yield
    # FastAPI caches which routes are published; other files expect it closed.
    runtime_flags.reset_runtime_flags()
    _invalidate_openapi_schema(app)


@pytest.fixture
def open_signup(client, auth):
    r = client.post(ADMIN_FLAG, headers=auth, json={"enabled": True, "approval": "automatic"})
    assert r.json() == {"enabled": True, "approval": "automatic"}
    return client


@pytest.fixture
def limits(monkeypatch):
    def patch(**values):
        patched = get_settings().model_copy(update=values)
        for module in ("app.routers.auth", "app.deps", "app.aggregate"):
            monkeypatch.setattr(f"{module}.get_settings", lambda: patched)
    return patch


def signup(client, name, **extra):
    return client.post(REGISTER, json={"username": name, "password": PASSWORD, **extra})


def visitor(ip):
    """The same running app, seen from another address."""
    return TestClient(app, client=(ip, 5555))


# --- approval mode ------------------------------------------------------------


def test_automatic_approval_gives_a_working_account(open_signup):
    assert open_signup.get(STATUS).json() == {
        "enabled": True, "approval": "automatic",
        "email_verification": False, "password_reset": False,
    }
    r = signup(open_signup, "newbie")
    assert r.status_code == 201 and r.json()["status"] == "active"
    assert r.json()["role"] == "user" and "access_token" not in r.json()
    headers = login_headers(open_signup, "newbie", PASSWORD)
    assert open_signup.get("/api/v1/meals", headers=headers).status_code == 200


def test_switching_modes_leaves_pending_accounts_pending(client, auth):
    client.post(ADMIN_FLAG, headers=auth, json={"enabled": True})
    assert signup(client, "waiting").json()["status"] == "pending"
    client.post(ADMIN_FLAG, headers=auth, json={"enabled": True, "approval": "automatic"})
    assert signup(client, "instant").json()["status"] == "active"
    r = client.post("/api/v1/login", json={"username": "waiting", "password": PASSWORD})
    assert r.json()["error"]["code"] == "account_pending"
    # Back to manual, at once.
    client.post(ADMIN_FLAG, headers=auth, json={"enabled": True, "approval": "manual"})
    assert signup(client, "waiting2").json()["status"] == "pending"


def test_an_older_admin_client_does_not_reset_the_mode(client, auth):
    client.post(ADMIN_FLAG, headers=auth, json={"enabled": True, "approval": "automatic"})
    r = client.post(ADMIN_FLAG, headers=auth, json={"enabled": False})
    assert r.json() == {"enabled": False, "approval": "automatic"}
    assert client.post(
        ADMIN_FLAG, headers=auth, json={"enabled": True, "approval": "maybe"}
    ).status_code == 422


def test_mode_changes_are_stored_and_audited_once(client, auth):
    for _ in range(2):
        client.post(ADMIN_FLAG, headers=auth, json={"enabled": False, "approval": "automatic"})
    with sync_conn() as conn:
        rows = conn.execute("SELECT action, detail FROM admin_audit_log").fetchall()
        stored = conn.execute("SELECT value FROM app_runtime_flags"
                              " WHERE key = 'registration_auto_approve'").fetchone()
    assert [(r["action"], r["detail"]) for r in rows] == [
        ("registration.approval", "approval=automatic")]
    assert stored["value"] is True


def test_env_is_only_the_default_mode():
    env = get_settings().model_copy(update={"registration_approval": "automatic"})
    assert get_settings().registration_approval == "manual"
    assert runtime_flags.registration_approval(env) == "automatic"
    runtime_flags._overrides[runtime_flags.REGISTRATION_AUTO_APPROVE] = False
    assert runtime_flags.registration_approval(env) == "manual"


# --- sign-up limits -----------------------------------------------------------


def test_per_address_limit_counts_created_accounts_only(open_signup, limits):
    limits(register_per_ip_max=2, login_rate_limit_max=1000)
    ann = visitor("203.0.113.5")
    for _ in range(4):
        assert signup(ann, "admin").status_code == 409  # refused names cost nothing
    assert signup(ann, "ann1").status_code == 201
    assert signup(ann, "ann2").status_code == 201
    r = signup(ann, "ann3")
    assert r.status_code == 429
    assert r.json()["error"]["code"] == "signup_limit_reached"
    assert "try again" in r.json()["error"]["message"]
    assert r.headers["Retry-After"]
    assert signup(visitor("203.0.113.6"), "ben1").status_code == 201


def test_daily_cap_covers_the_whole_server(open_signup, limits):
    limits(register_daily_max=3)  # the bootstrap admin is one of them
    assert signup(visitor("203.0.113.1"), "one").status_code == 201
    assert signup(visitor("203.0.113.2"), "two").status_code == 201
    r = signup(visitor("203.0.113.3"), "three")
    assert r.status_code == 429 and r.json()["error"]["code"] == "signup_limit_reached"
    # Existing users are not affected, and yesterday's accounts do not count.
    login_headers(open_signup, "one", PASSWORD)
    with sync_conn() as conn:
        conn.execute("UPDATE users SET created_at = now() - interval '25 hours'")
    assert signup(visitor("203.0.113.3"), "three").status_code == 201


def test_parallel_signups_cannot_pass_the_daily_cap(open_signup, limits):
    limits(register_daily_max=4, register_per_ip_max=50, login_rate_limit_max=1000)
    with ThreadPoolExecutor(8) as pool:
        codes = list(pool.map(
            lambda i: signup(open_signup, f"racer{i}").status_code, range(8)))
    assert sorted(codes) == [201] * 3 + [429] * 5


@pytest.mark.parametrize("name", ["admin", "Admin", "SUPPORT", "diettracker", "root"])
def test_reserved_names(open_signup, name):
    r = signup(open_signup, name)
    assert r.status_code == 409
    assert r.json()["error"]["details"] == {"field": "username"}


def test_no_lookalike_by_case(open_signup):
    create_user("Alice", "alice-pass-123")
    assert signup(open_signup, "alice").status_code == 409


def test_reserved_names_are_valid_lowercase_usernames():
    assert all(n == n.lower() for n in users.RESERVED_USERNAMES)


# --- client address -----------------------------------------------------------


@pytest.mark.parametrize("host,key", [
    ("203.0.113.7", "203.0.113.7"),
    ("::ffff:203.0.113.7", "203.0.113.7"),
    ("2001:db8:1:2:aaaa::1", "2001:db8:1:2::/64"),
    ("2001:db8:1:2:bbbb::9", "2001:db8:1:2::/64"),
    ("fe80::1%eth0", "fe80::/64"),
    ("testclient", "testclient"),
])
def test_an_ipv6_visitor_is_one_bucket(host, key):
    assert _client_ip({"client": (host, 1)}) == key


# --- storage per account ------------------------------------------------------


def test_every_way_to_add_a_meal_respects_the_quota(client, limits):
    create_user("bob", "bob-pass-1234")
    bob = login_headers(client, "bob", "bob-pass-1234")
    meal = client.post("/api/v1/meals", headers=bob, json=sample_meal()).json()
    food = client.post("/api/v1/foods", headers=bob,
                       json={"name": "Rice", "calories": 130}).json()["id"]
    template = client.post("/api/v1/templates", headers=bob, json={
        "name": "Bowl", "servings": 1, "ingredients": [{"food_id": food, "grams": 50}],
    }).json()["id"]
    limits(max_meals_per_user=1)
    for path, body in (
        ("/api/v1/meals", sample_meal()),
        ("/api/v1/meals", sample_meal_v2()),
        (f"/api/v1/meals/{meal['id']}/relog", {}),
        (f"/api/v1/templates/{template}/log",
         {"date": "2026-12-28", "time": "12:00", "servings": 1}),
    ):
        r = client.post(path, headers=bob, json=body)
        assert r.status_code == 409, (path, r.text)
        assert r.json()["error"]["code"] == "quota_exceeded"
        assert r.json()["error"]["details"] == {"limit": 1}
    # Editing and deleting still work, and deleting makes room.
    assert client.delete(f"/api/v1/meals/{meal['id']}", headers=bob).status_code == 204
    assert client.post("/api/v1/meals", headers=bob, json=sample_meal()).status_code == 201


def test_no_meal_insert_forgets_the_quota():
    root = pathlib.Path(__file__).resolve().parents[1] / "app"
    inserts = 0
    for path in root.rglob("*.py"):
        parts = re.split(r"\n(?=async def |def )", path.read_text())
        for part in parts:
            if "INSERT INTO meals " in part and '"INSERT INTO meals' in part:
                inserts += 1
                assert "await enforce_meal_quota(" in part, (path.name, part[:60])
    assert inserts == 4


@pytest.mark.parametrize("make", [
    lambda: sample_meal(notes="x" * 2001),
    lambda: sample_meal(meal_name="x" * 201),
    lambda: sample_meal(unit="x" * 201),
    lambda: sample_meal_v2(notes="x" * 2001),
])
def test_meal_text_is_bounded(client, auth, make):
    assert client.post("/api/v1/meals", headers=auth, json=make()).status_code == 422


def test_revoked_token_history_is_bounded(client, monkeypatch):
    monkeypatch.setattr("app.tokens.REVOKED_HISTORY_MAX", 2)
    create_user("bob", "bob-pass-1234")
    bob = login_headers(client, "bob", "bob-pass-1234")
    for i in range(5):
        made = client.post("/api/v1/me/tokens", headers=bob,
                           json={"name": f"t{i}", "current_password": "bob-pass-1234"})
        client.delete(f"/api/v1/me/tokens/{made.json()['id']}", headers=bob)
    names = [t["name"] for t in client.get("/api/v1/me/tokens", headers=bob).json()["items"]]
    assert names == ["t4", "t3", "t2"]  # newest kept; trimmed on each mint
