"""Admin account-management endpoints and the audit log.

Covers the accounts-only admin surface: create / approve / suspend /
reactivate / role / quota / password-reset, the audit row each one must
write, and the clean-4xx translation of database-level failures (unique
violations must never leak raw Postgres error text or SQL).
"""

import pytest
from conftest import (
    ADMIN_USER,
    DB_SCHEMA,
    TEST_DATABASE_URL,
    create_user,
    login_headers,
    sample_meal,
    seed_meals,
    sync_conn,
)

from app import users

NEW_USER = {"username": "newbie", "password": "newbie-pass-1", "email": "newbie@example.com"}


@pytest.fixture
def admin(client, auth):
    """The bootstrap admin's headers plus a helper for admin calls."""
    return auth


def _audit_rows(action: str | None = None):
    with sync_conn() as conn:
        if action:
            return conn.execute(
                "SELECT * FROM admin_audit_log WHERE action = %s ORDER BY id", (action,)
            ).fetchall()
        return conn.execute("SELECT * FROM admin_audit_log ORDER BY id").fetchall()


def test_admin_create_user(client, admin):
    r = client.post("/api/v1/admin/users", headers=admin, json=NEW_USER)
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["username"] == "newbie"
    assert body["email"] == "newbie@example.com"
    assert body["role"] == "user"
    assert body["status"] == "active"  # admin-created accounts skip approval
    assert body["approved_at"] is not None
    assert "password" not in r.text and "pbkdf2" not in r.text

    # The account works, and owns an (empty) settings row from birth.
    login_headers(client, "newbie", "newbie-pass-1")
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT user_id FROM user_settings WHERE user_id = %s", (body["id"],)
        ).fetchone()
    assert row is not None


def test_admin_create_admin_user(client, admin):
    r = client.post(
        "/api/v1/admin/users", headers=admin,
        json={**NEW_USER, "username": "deputy", "role": "admin"},
    )
    assert r.status_code == 201
    assert r.json()["role"] == "admin"
    deputy = login_headers(client, "deputy", "newbie-pass-1")
    assert client.get("/api/v1/admin/users", headers=deputy).status_code == 200


def test_create_user_duplicate_username_is_a_clean_409(client, admin):
    client.post("/api/v1/admin/users", headers=admin, json=NEW_USER)
    r = client.post("/api/v1/admin/users", headers=admin, json=NEW_USER)
    assert r.status_code == 409
    body = r.json()["error"]
    assert body["code"] == "conflict"
    assert body["message"] == "Username already exists"
    assert body["details"] == {"field": "username"}
    # The raw Postgres error must never reach the client.
    assert "duplicate key" not in r.text
    assert "uq_users_username" not in r.text
    assert "INSERT" not in r.text


def test_create_user_duplicate_email_is_a_clean_409(client, admin):
    client.post("/api/v1/admin/users", headers=admin, json=NEW_USER)
    r = client.post(
        "/api/v1/admin/users", headers=admin,
        json={**NEW_USER, "username": "other", "email": "newbie@example.com"},
    )
    assert r.status_code == 409
    assert r.json()["error"]["details"] == {"field": "email"}
    assert "duplicate key" not in r.text


def test_create_user_rejects_weak_password(client, admin):
    r = client.post(
        "/api/v1/admin/users", headers=admin, json={**NEW_USER, "password": "short"}
    )
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "weak_password"


def test_create_user_validates_input(client, admin):
    r = client.post(
        "/api/v1/admin/users", headers=admin, json={**NEW_USER, "role": "superuser"}
    )
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "validation_error"
    r = client.post(
        "/api/v1/admin/users", headers=admin, json={**NEW_USER, "username": "x"}
    )
    assert r.status_code == 422


def test_approve_pending_user(client, admin):
    uid = create_user("penny", "penny-pass-123", status="pending")
    r = client.post(f"/api/v1/admin/users/{uid}/approve", headers=admin)
    assert r.status_code == 200
    body = r.json()
    assert body["status"] == "active"
    assert body["approved_at"] is not None
    with sync_conn() as conn:
        admin_id = conn.execute(
            "SELECT id FROM users WHERE username = %s", (ADMIN_USER,)
        ).fetchone()["id"]
        row = conn.execute("SELECT approved_by FROM users WHERE id = %s", (uid,)).fetchone()
    assert row["approved_by"] == admin_id
    login_headers(client, "penny", "penny-pass-123")


def test_approve_non_pending_user_is_a_409(client, admin):
    uid = create_user("activeguy", "active-pass-123")
    r = client.post(f"/api/v1/admin/users/{uid}/approve", headers=admin)
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "invalid_state"


def test_suspend_and_reactivate(client, admin):
    uid = create_user("sue", "sue-pass-12345")
    headers = login_headers(client, "sue", "sue-pass-12345")

    r = client.post(
        f"/api/v1/admin/users/{uid}/suspend", headers=admin, json={"reason": "abuse"}
    )
    assert r.status_code == 200
    assert r.json()["status"] == "suspended"
    assert r.json()["suspended_at"] is not None
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT suspension_reason FROM users WHERE id = %s", (uid,)
        ).fetchone()
    assert row["suspension_reason"] == "abuse"
    # The live token dies on the next request.
    assert client.get("/api/v1/meals", headers=headers).status_code == 401

    r = client.post(f"/api/v1/admin/users/{uid}/reactivate", headers=admin)
    assert r.status_code == 200
    assert r.json()["status"] == "active"
    assert client.get("/api/v1/meals", headers=headers).status_code == 200
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT suspended_at, suspension_reason FROM users WHERE id = %s", (uid,)
        ).fetchone()
    assert row["suspended_at"] is None and row["suspension_reason"] is None


def test_suspend_requires_a_reason(client, admin):
    uid = create_user("noreason", "noreason-pass1")
    r = client.post(f"/api/v1/admin/users/{uid}/suspend", headers=admin, json={})
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "validation_error"
    r = client.post(f"/api/v1/admin/users/{uid}/suspend", headers=admin, json={"reason": ""})
    assert r.status_code == 422
    # The account is untouched by the rejected calls.
    with sync_conn() as conn:
        row = conn.execute("SELECT status FROM users WHERE id = %s", (uid,)).fetchone()
    assert row["status"] == "active"


def test_suspend_twice_is_a_409(client, admin):
    uid = create_user("twice", "twice-pass-123")
    client.post(f"/api/v1/admin/users/{uid}/suspend", headers=admin, json={"reason": "one"})
    r = client.post(f"/api/v1/admin/users/{uid}/suspend", headers=admin, json={"reason": "two"})
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "invalid_state"


def test_admin_cannot_suspend_self(client, admin):
    with sync_conn() as conn:
        admin_id = conn.execute(
            "SELECT id FROM users WHERE username = %s", (ADMIN_USER,)
        ).fetchone()["id"]
    r = client.post(
        f"/api/v1/admin/users/{admin_id}/suspend", headers=admin, json={"reason": "oops"}
    )
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "invalid_operation"
    assert client.get("/api/v1/admin/users", headers=admin).status_code == 200


def test_admin_cannot_demote_self(client, admin):
    with sync_conn() as conn:
        admin_id = conn.execute(
            "SELECT id FROM users WHERE username = %s", (ADMIN_USER,)
        ).fetchone()["id"]
    r = client.post(
        f"/api/v1/admin/users/{admin_id}/role", headers=admin, json={"role": "user"}
    )
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "invalid_operation"


def test_reactivate_non_suspended_is_a_409(client, admin):
    uid = create_user("notsuspended", "notsus-pass-123")
    r = client.post(f"/api/v1/admin/users/{uid}/reactivate", headers=admin)
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "invalid_state"


def test_change_role(client, admin):
    uid = create_user("climber", "climber-pass-1")
    assert client.post(
        f"/api/v1/admin/users/{uid}/role", headers=admin, json={"role": "admin"}
    ).json()["role"] == "admin"
    deputy = login_headers(client, "climber", "climber-pass-1")
    assert client.get("/api/v1/admin/users", headers=deputy).status_code == 200

    assert client.post(
        f"/api/v1/admin/users/{uid}/role", headers=admin, json={"role": "user"}
    ).json()["role"] == "user"
    assert client.get("/api/v1/admin/users", headers=deputy).status_code == 403


def test_set_quota(client, admin):
    uid = create_user("chef", "chef-pass-1234")
    r = client.post(
        f"/api/v1/admin/users/{uid}/quota", headers=admin, json={"max_private_recipes": 25}
    )
    assert r.status_code == 200
    assert r.json()["max_private_recipes"] == 25
    # Explicit null resets to the instance default.
    r = client.post(
        f"/api/v1/admin/users/{uid}/quota", headers=admin, json={"max_private_recipes": None}
    )
    assert r.status_code == 200
    assert r.json()["max_private_recipes"] is None
    # The field is required — omitting it is a validation error, not a reset.
    assert client.post(
        f"/api/v1/admin/users/{uid}/quota", headers=admin, json={}
    ).status_code == 422
    assert client.post(
        f"/api/v1/admin/users/{uid}/quota", headers=admin, json={"max_private_recipes": -1}
    ).status_code == 422


@pytest.mark.parametrize("value", [2**31, 2**31 + 1, 2**63, 10**20])
def test_quota_above_int32_is_a_422_not_a_500(client, admin, value):
    """`users.max_private_recipes` is a Postgres `integer`: an unbounded int
    overflows the column as NumericValueOutOfRange and used to escape as a
    bare 500. The bound belongs at the pydantic boundary, next to every other
    numeric field (see models.NonNegativeInt32)."""
    uid = create_user("hoarder", "hoarder-pass-1")
    r = client.post(
        f"/api/v1/admin/users/{uid}/quota", headers=admin,
        json={"max_private_recipes": value},
    )
    assert r.status_code == 422, (value, r.text[:200])
    err = r.json()["error"]
    assert err["code"] == "validation_error"
    assert isinstance(err["details"], dict) and err["details"]
    for forbidden in ("psycopg", "NumericValueOutOfRange", "integer out of range", "Traceback"):
        assert forbidden not in r.text
    # Nothing was written and no audit row was invented for a rejected quota.
    with sync_conn() as conn:
        assert conn.execute(
            "SELECT max_private_recipes FROM users WHERE id = %s", (uid,)
        ).fetchone()["max_private_recipes"] is None
        assert conn.execute(
            "SELECT COUNT(*) AS c FROM admin_audit_log WHERE target_user_id = %s", (uid,)
        ).fetchone()["c"] == 0


def test_quota_at_the_int32_boundary_is_accepted(client, admin):
    # The bound must be the column's width, not something tighter: the largest
    # value Postgres can store is still a legal quota.
    from app.models import INT32_MAX

    with sync_conn() as conn:
        assert conn.execute(
            "SELECT numeric_precision FROM information_schema.columns"
            " WHERE table_schema = %s AND table_name = 'users'"
            "   AND column_name = 'max_private_recipes'", (DB_SCHEMA,)
        ).fetchone()["numeric_precision"] == 32

    uid = create_user("maximalist", "maximalist-pw1")
    r = client.post(
        f"/api/v1/admin/users/{uid}/quota", headers=admin,
        json={"max_private_recipes": INT32_MAX},
    )
    assert r.status_code == 200, r.text
    assert r.json()["max_private_recipes"] == INT32_MAX == 2147483647


def test_reset_password(client, admin):
    uid = create_user("forgetful", "forgetful-pass1")
    r = client.post(
        f"/api/v1/admin/users/{uid}/password", headers=admin,
        json={"password": "reset-pass-123"},
    )
    assert r.status_code == 200
    assert "password_hash" not in r.text and "pbkdf2" not in r.text
    assert client.post(
        "/api/v1/login", json={"username": "forgetful", "password": "forgetful-pass1"}
    ).status_code == 401
    login_headers(client, "forgetful", "reset-pass-123")


def test_reset_password_rejects_weak(client, admin):
    uid = create_user("weakling", "weakling-pass1")
    r = client.post(
        f"/api/v1/admin/users/{uid}/password", headers=admin, json={"password": "abc"}
    )
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "weak_password"


def test_unknown_target_is_404(client, admin):
    for path in ("approve", "reactivate"):
        r = client.post(f"/api/v1/admin/users/999999/{path}", headers=admin)
        assert r.status_code == 404, path
        assert r.json()["error"]["code"] == "not_found"
    r = client.post(
        "/api/v1/admin/users/999999/suspend", headers=admin, json={"reason": "x"}
    )
    assert r.status_code == 404


def test_list_users_pagination_and_counts(client, admin):
    uid = create_user("counter", "counter-pass-1")
    seed_meals([sample_meal(meal_name=f"M{i}") for i in range(3)], owner_id=uid)

    body = client.get("/api/v1/admin/users?page=1&limit=2", headers=admin).json()
    assert body["total"] == 2
    assert len(body["items"]) == 2
    assert body["pagination"] == {
        "page": 1, "limit": 2, "total": 2, "total_pages": 1,
        "has_next": False, "has_prev": False,
    }
    counts = {i["username"]: i["meal_count"] for i in body["items"]}
    assert counts["counter"] == 3


def test_every_account_change_writes_an_audit_row(client, admin):
    with sync_conn() as conn:
        actor_id = conn.execute(
            "SELECT id FROM users WHERE username = %s", (ADMIN_USER,)
        ).fetchone()["id"]

    created = client.post("/api/v1/admin/users", headers=admin, json=NEW_USER).json()
    uid = created["id"]
    # pending signup -> approve -> suspend -> reactivate -> role -> quota -> reset
    pend = create_user("pend", "pend-pass-1234", status="pending")
    client.post(f"/api/v1/admin/users/{pend}/approve", headers=admin)
    client.post(f"/api/v1/admin/users/{uid}/suspend", headers=admin, json={"reason": "spam"})
    client.post(f"/api/v1/admin/users/{uid}/reactivate", headers=admin)
    client.post(f"/api/v1/admin/users/{uid}/role", headers=admin, json={"role": "admin"})
    client.post(
        f"/api/v1/admin/users/{uid}/quota", headers=admin, json={"max_private_recipes": 7}
    )
    client.post(
        f"/api/v1/admin/users/{uid}/password", headers=admin, json={"password": "another-pass1"}
    )

    rows = _audit_rows()
    assert [r["action"] for r in rows] == [
        "user.create",   # newbie
        "user.approve",  # pend
        "user.suspend",
        "user.reactivate",
        "user.set_role",
        "user.set_quota",
        "user.reset_password",
    ]
    assert all(r["actor_user_id"] == actor_id for r in rows)
    approve_row = next(r for r in rows if r["action"] == "user.approve")
    assert approve_row["target_user_id"] == pend
    suspend_row = next(r for r in rows if r["action"] == "user.suspend")
    assert suspend_row["target_user_id"] == uid
    assert suspend_row["detail"] == "spam"
    # Secrets never touch the audit log: the reset row has no detail at all,
    # and no row ever contains password material.
    assert rows[-1]["action"] == "user.reset_password"
    assert rows[-1]["detail"] is None
    assert all("pbkdf2" not in (r["detail"] or "") for r in rows)
    assert all("another-pass1" not in (r["detail"] or "") for r in rows)


def test_audit_log_endpoint_shape_and_ordering(client, admin):
    uid = create_user("audited", "audited-pass-1")
    client.post(f"/api/v1/admin/users/{uid}/suspend", headers=admin, json={"reason": "r1"})
    client.post(f"/api/v1/admin/users/{uid}/reactivate", headers=admin)

    r = client.get("/api/v1/admin/audit-log", headers=admin)
    assert r.status_code == 200
    body = r.json()
    assert body["total"] == 2
    assert set(body["items"][0]) == {
        "id", "actor_user_id", "actor_username", "action",
        "target_user_id", "target_username", "detail", "created_at",
    }
    # Newest first.
    assert [i["action"] for i in body["items"]] == ["user.reactivate", "user.suspend"]
    assert all(i["actor_username"] == ADMIN_USER for i in body["items"])
    assert all(i["target_username"] == "audited" for i in body["items"])
    assert "pagination" in body


def test_failed_admin_actions_write_no_audit_row(client, admin):
    uid = create_user("nochange", "nochange-pass1")
    client.post(f"/api/v1/admin/users/{uid}/approve", headers=admin)  # 409
    client.post(f"/api/v1/admin/users/{uid}/reactivate", headers=admin)  # 409
    assert _audit_rows() == []


def test_audit_vocabulary_is_pinned():
    # The migration, the writers, and the docs share this exact vocabulary.
    assert users.AUDIT_ACTIONS == (
        "user.create",
        "user.approve",
        "user.suspend",
        "user.reactivate",
        "user.set_role",
        "user.set_quota",
        "user.reset_password",
        "user.delete",  # P6c manage_users delete CLI (also pinned complete
                        # by tests/test_manage_users.py)
        "registration.enable",
        "registration.disable",
        "registration.approval",
    )


# ---------------------------------------------------------------------------
# Business-layer guards. The HTTP boundary (pydantic Literal) already blocks a
# bad role/status with a 422, so these guards are unreachable through the API —
# but they protect direct callers (scripts/manage_users.py, future internal
# code). These tests prove they are defense-in-depth, not dead code.
# ---------------------------------------------------------------------------


@pytest.fixture
async def aconn():
    """A direct async connection pinned to the app schema, for calling the
    users domain functions without going through HTTP."""
    import psycopg
    from psycopg import sql as pg_sql
    from psycopg.rows import dict_row

    conn = await psycopg.AsyncConnection.connect(
        TEST_DATABASE_URL, autocommit=True, row_factory=dict_row
    )
    await conn.execute(
        pg_sql.SQL("SET search_path TO {}, public").format(pg_sql.Identifier(DB_SCHEMA))
    )
    try:
        yield conn
    finally:
        await conn.close()


@pytest.mark.anyio
async def test_create_user_rejects_bad_role_and_status_at_the_domain_layer(client, aconn):
    with pytest.raises(users.InvalidUserState):
        await users.create_user(
            aconn, username="guard1", password="guard-pass-1", role="superuser"
        )
    with pytest.raises(users.InvalidUserState):
        await users.create_user(
            aconn, username="guard2", password="guard-pass-1", status="banned"
        )
    # Nothing was written by the rejected calls.
    with sync_conn() as conn:
        assert conn.execute(
            "SELECT 1 FROM users WHERE username IN ('guard1','guard2')"
        ).fetchone() is None


@pytest.mark.anyio
async def test_set_role_rejects_bad_role_at_the_domain_layer(client, aconn):
    uid = create_user("guard3", "guard-pass-1")
    with pytest.raises(users.InvalidUserState):
        await users.set_role(aconn, None, uid, "owner")


def test_quota_for_a_missing_user_is_a_clean_404(client, admin):
    # Covers the quota route's UserError translation branch: users.set_quota
    # resolves the target first, so a nonexistent id must be a 404 in the
    # standard envelope — never a raw database error, never a 500.
    r = client.post(
        "/api/v1/admin/users/999999/quota", headers=admin,
        json={"max_private_recipes": 5},
    )
    assert r.status_code == 404
    assert r.json()["error"] == {
        "code": "not_found", "message": "User not found", "details": {},
    }
    # Nothing was written and no audit row was invented for a ghost target.
    with sync_conn() as conn:
        assert conn.execute(
            "SELECT COUNT(*) AS c FROM admin_audit_log WHERE target_user_id = 999999"
        ).fetchone()["c"] == 0
