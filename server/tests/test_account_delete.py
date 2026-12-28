"""Self-service account deletion — POST /api/v1/me/delete (docs/STACK.md §5).

The operator path (manage_users `delete`) is covered by test_manage_users.py;
this file covers what the HTTP surface adds: re-auth, throttling, dead
credentials, no blocking by other people's templates, and an audit trail that
no longer names the person who asked to be erased.
"""

import threading
import time

import psycopg
import pytest
from conftest import (
    ADMIN_PASSWORD,
    ADMIN_USER,
    DB_SCHEMA,
    TEST_DATABASE_URL,
    create_user,
    grant_health_consent,
    login_headers,
    sample_meal,
    sync_conn,
    user_id_of,
)

from app import deps
from app.config import get_settings
from app.deps import ACCOUNT_DELETE_LIMITER

DELETE = "/api/v1/me/delete"
ALICE = "alice-erase-me"
ALICE_PASS = "alice-pass-123"
ALICE_EMAIL = "alice.erase@example.com"


@pytest.fixture
def alice(client):
    create_user(ALICE, ALICE_PASS, email=ALICE_EMAIL)
    return login_headers(client, ALICE, ALICE_PASS)


def delete_account(client, headers, password=ALICE_PASS):
    return client.post(DELETE, headers=headers, json={"current_password": password})


def exists(username) -> bool:
    with sync_conn() as conn:
        return conn.execute(
            "SELECT 1 FROM users WHERE username = %s", (username,)
        ).fetchone() is not None


def last_delete_audit():
    with sync_conn() as conn:
        return conn.execute(
            "SELECT * FROM admin_audit_log WHERE action = 'user.delete'"
            " ORDER BY id DESC LIMIT 1"
        ).fetchone()


def custom_food(client, headers, name):
    r = client.post("/api/v1/foods", headers=headers, json={"name": name, "calories": 250})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def seed_everything(client, headers):
    """One of everything an account can own, created through the real API."""
    assert client.post(
        "/api/v1/meals", headers=headers,
        json=sample_meal(meal_name="Alice secret soup", notes="alice private note"),
    ).status_code == 201
    food = custom_food(client, headers, "Alice secret bread")
    assert client.post(
        "/api/v1/templates", headers=headers,
        json={"name": "Alice secret bowl", "servings": 1,
              "ingredients": [{"food_id": food, "grams": 50}]},
    ).status_code == 201
    grant_health_consent(client, headers)
    assert client.post(
        "/api/v1/me/onboarding", headers=headers,
        json={"sex": "female", "age": 34, "height_cm": 171.5, "weight_kg": 66.5,
              "activity_level": "light", "goal_type": "maintain",
              "diet_style": "balanced", "safety_flags": []},
    ).status_code == 200
    pat = client.post(
        "/api/v1/me/tokens", headers=headers,
        json={"name": "alice laptop", "current_password": ALICE_PASS},
    )
    assert pat.status_code == 201, pat.text
    return food, {"Authorization": "Bearer " + pat.json()["token"]}


def rows_mentioning(*needles) -> list[str]:
    """Search every column of every table in the app schema as text, so a table
    added later is covered without editing this test."""
    hits = []
    with sync_conn() as conn:
        tables = [r["table_name"] for r in conn.execute(
            "SELECT table_name FROM information_schema.tables"
            " WHERE table_schema = %s AND table_type = 'BASE TABLE'", (DB_SCHEMA,)
        ).fetchall()]
        assert "users" in tables and "admin_audit_log" in tables
        for table in tables:
            for needle in needles:
                n = conn.execute(
                    f'SELECT count(*) AS n FROM "{table}" t'
                    " WHERE strpos(lower(t::text), lower(%s)) > 0", (needle,)
                ).fetchone()["n"]
                if n:
                    hits.append(f"{table}:{needle}")
    return hits


def test_deletes_everything_and_kills_every_credential(client, auth, alice):
    _food, pat = seed_everything(client, alice)
    uid = None
    with sync_conn() as conn:
        uid = user_id_of(conn, ALICE)
    # Earlier audit rows about this account carry free text about the person.
    assert client.post(
        f"/api/v1/admin/users/{uid}/suspend", headers=auth,
        json={"reason": f"asked by {ALICE}"},
    ).status_code == 200
    assert client.post(
        f"/api/v1/admin/users/{uid}/reactivate", headers=auth
    ).status_code == 200
    needles = (ALICE, ALICE_EMAIL, "alice secret", "alice private", "alice laptop", "171.5")
    before = rows_mentioning(*needles)
    # The probe can see each kind of data, so an empty result below means gone.
    for needle in needles:
        assert any(hit.endswith(":" + needle) for hit in before), (needle, before)

    r = delete_account(client, alice)
    assert r.status_code == 204, r.text
    assert r.content == b""

    assert rows_mentioning(*needles) == []
    with sync_conn() as conn:
        for table, column in (("meals", "user_id"), ("user_settings", "user_id"),
                              ("user_profile", "user_id"), ("templates", "owner_id"),
                              ("health_consents", "user_id"),
                              ("personal_access_tokens", "user_id")):
            assert conn.execute(
                f"SELECT count(*) AS n FROM {table} WHERE {column} = %s", (uid,)
            ).fetchone()["n"] == 0, table

    for headers in (alice, pat):
        assert client.get("/api/v1/me", headers=headers).status_code == 401
        assert client.get("/api/v1/meals", headers=headers).status_code == 401
    assert client.post(
        "/api/v1/login", json={"username": ALICE, "password": ALICE_PASS}
    ).status_code == 401


def test_audit_entry_has_id_and_counts_but_no_name(client, alice):
    seed_everything(client, alice)
    with sync_conn() as conn:
        uid = user_id_of(conn, ALICE)
    assert delete_account(client, alice).status_code == 204
    row = last_delete_audit()
    assert row["detail"] == (
        f"self-service user_id={uid} meals=1 templates=1 tokens=1"
        " custom_foods=1 approvals_cleared=0 detached_lines=0"
    )
    assert row["actor_user_id"] is None and row["target_user_id"] is None


def test_old_token_cannot_reach_a_reregistered_username(client, alice):
    assert delete_account(client, alice).status_code == 204
    create_user(ALICE, "someone-else-1")
    assert client.get("/api/v1/me", headers=alice).status_code == 401


def test_wrong_password_deletes_nothing(client, alice):
    r = delete_account(client, alice, "not-the-password")
    assert r.status_code == 403
    assert r.json()["error"]["code"] == "bad_current_password"
    assert exists(ALICE)
    assert client.get("/api/v1/me", headers=alice).status_code == 200


@pytest.mark.parametrize("body", [{}, {"current_password": ""},
                                  {"current_password": ALICE_PASS, "user_id": 1}])
def test_bad_bodies_are_422(client, alice, body):
    assert client.post(DELETE, headers=alice, json=body).status_code == 422
    assert exists(ALICE)


def test_requires_authentication(client):
    assert client.post(DELETE, json={"current_password": "x"}).status_code == 401


def test_attempts_are_throttled_per_user(client, alice, monkeypatch):
    patched = get_settings().model_copy(update={"account_delete_rate_max": 2})
    monkeypatch.setattr("app.routers.auth.get_settings", lambda: patched)
    for _ in range(2):
        assert delete_account(client, alice, "wrong-guess").status_code == 403
    r = delete_account(client, alice)  # right password, but the budget is spent
    assert r.status_code == 429
    assert r.json()["error"]["code"] == "rate_limited"
    assert r.headers["Retry-After"]
    assert exists(ALICE)
    # Another account has its own budget.
    create_user("bob", "bob-pass-1234")
    bob = login_headers(client, "bob", "bob-pass-1234")
    assert delete_account(client, bob, "bob-pass-1234").status_code == 204
    # The shared reset hook covers this limiter as well.
    deps.reset_rate_limits()
    assert not ACCOUNT_DELETE_LIMITER._hits


def test_last_active_admin_is_refused(client, auth):
    r = delete_account(client, auth, ADMIN_PASSWORD)
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "invalid_state"
    assert exists(ADMIN_USER)


def test_admin_with_a_successor_can_delete_themselves(client, auth, alice):
    """Also covers the NO ACTION approved_by reference and the actor FK."""
    create_user("admin2", "admin2-pass-1", role="admin")
    with sync_conn() as conn:
        conn.execute("UPDATE users SET approved_by = %s WHERE username = %s",
                     (user_id_of(conn, ADMIN_USER), ALICE))
    assert delete_account(client, auth, ADMIN_PASSWORD).status_code == 204
    assert not exists(ADMIN_USER)
    assert exists(ALICE)


def test_two_admins_deleting_at_once_cannot_leave_none(client, auth):
    """The other admin's deletion is in flight, uncommitted, when this one
    starts: it must wait for the outcome instead of counting a survivor."""
    create_user("admin2", "admin2-pass-1", role="admin")
    result = {}
    other = psycopg.connect(TEST_DATABASE_URL)
    try:
        other.execute(f'DELETE FROM "{DB_SCHEMA}".users WHERE username = %s', ("admin2",))
        worker = threading.Thread(
            target=lambda: result.update(r=delete_account(client, auth, ADMIN_PASSWORD))
        )
        worker.start()
        time.sleep(1.0)
        other.commit()
        worker.join(timeout=20)
    finally:
        other.close()
    assert result["r"].status_code == 409, result["r"].text
    assert exists(ADMIN_USER)


def test_other_peoples_templates_do_not_block_the_deletion(client, auth, alice):
    """The API cannot create these references for a normal user, so they are
    written directly (rows older than the visibility check). The dead line
    goes; the templates, their other lines and their totals stay."""
    food = custom_food(client, alice, "Alice shared bread")
    create_user("bob", "bob-pass-1234")
    bob = login_headers(client, "bob", "bob-pass-1234")
    bobs_food = custom_food(client, bob, "Bob rice")
    with sync_conn() as conn:
        ids = {}
        for key, owner in (("bob", user_id_of(conn, "bob")), ("global", None)):
            ids[key] = conn.execute(
                "INSERT INTO templates (owner_id, name, servings, created_at, updated_at)"
                " VALUES (%s, 'Shared bowl', 1, now(), now()) RETURNING id", (owner,)
            ).fetchone()["id"]
            for position, line in enumerate((food, bobs_food)):
                conn.execute(
                    "INSERT INTO template_items (template_id, position, food_id, grams)"
                    " VALUES (%s, %s, %s, 100)", (ids[key], position, line))

    before = client.get(f"/api/v1/templates/{ids['bob']}", headers=bob).json()
    assert before["ingredients"][0]["food_description"] == "(removed food)"
    log = {"date": "2026-12-28", "time": "12:00", "servings": 1}
    assert client.post(
        f"/api/v1/templates/{ids['bob']}/log", headers=bob, json=log
    ).status_code == 422

    assert delete_account(client, alice).status_code == 204

    after = client.get(f"/api/v1/templates/{ids['bob']}", headers=bob).json()
    assert [i["food_id"] for i in after["ingredients"]] == [bobs_food]
    assert after["totals"] == before["totals"]
    assert client.post(
        f"/api/v1/templates/{ids['bob']}/log", headers=bob, json=log
    ).status_code == 201
    shared = client.get(f"/api/v1/templates/{ids['global']}", headers=bob).json()
    assert [i["food_id"] for i in shared["ingredients"]] == [bobs_food]
    assert "detached_lines=2" in last_delete_audit()["detail"]


def test_deletion_leaves_other_accounts_alone(client, alice):
    create_user("bob", "bob-pass-1234", email="bob@example.com")
    bob = login_headers(client, "bob", "bob-pass-1234")
    assert client.post(
        "/api/v1/meals", headers=bob, json=sample_meal(meal_name="Bob soup")
    ).status_code == 201
    assert delete_account(client, alice).status_code == 204
    assert client.get("/api/v1/meals", headers=bob).json()["total"] == 1
    assert client.get("/api/v1/me", headers=bob).json()["email"] == "bob@example.com"
