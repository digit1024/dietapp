"""B8a: Personal Access Tokens — mint, list, revoke, authenticate, tenancy.

The implementation shipped without a suite (only smoke coverage), so these
tests pin the LOCKED design in docs/STACK.md §4/§5 adversarially:

* a PAT is shown exactly once, stored only as ``sha256`` hex + display prefix,
  never expires, carries ``scopes ["*"]`` and is revocable;
* minting requires the CURRENT password (403 ``bad_current_password``) and is
  throttled per user;
* every request resolves a PAT to its owner and then performs the SAME
  per-request DB reload as a JWT — so revocation, suspension and demotion are
  immediate and a PAT can never exceed its owner;
* the surface is user-only (``/me/tokens``): no admin token route, foreign ids
  are a byte-identical 404, and no response leaks the hash or plaintext.

The mint throttle deliberately counts ATTEMPTS, not failures: ``allow()`` runs
before the password is checked, so a wrong password consumes the budget. That is
asserted below rather than left implicit.
"""

import hashlib
import json

import pytest
from conftest import (
    ADMIN_PASSWORD,
    ADMIN_USER,
    create_user,
    login_headers,
    reset_db,
    sample_meal,
    sync_conn,
    user_id_of,
)

from app import security
from app import tokens as token_domain
from app.config import get_settings
from app.deps import PAT_CREATE_LIMITER, reset_rate_limits
from app.main import app

TOKENS = "/api/v1/me/tokens"
ALICE_PASS = "alice-pass-123"
BOB_PASS = "bob-pass-1234"
DEPUTY_PASS = "deputy-pass-123"

EXPECTED_PAT_KEYS = {
    "id",
    "name",
    "token_prefix",
    "scopes",
    "created_at",
    "last_used_at",
    "expires_at",
    "revoked_at",
    "active",
}


# ---------------------------------------------------------------------------
# Helpers / fixtures
# ---------------------------------------------------------------------------

@pytest.fixture
def alice(client):
    create_user("alice", ALICE_PASS)
    return login_headers(client, "alice", ALICE_PASS)


@pytest.fixture
def bob(client):
    create_user("bob", BOB_PASS)
    return login_headers(client, "bob", BOB_PASS)


def mint(client, headers, password, name="laptop"):
    r = client.post(
        TOKENS, headers=headers, json={"name": name, "current_password": password}
    )
    assert r.status_code == 201, r.text
    return r.json()


def pat_headers(created):
    return {"Authorization": "Bearer " + created["token"]}


def token_rows(username):
    with sync_conn() as conn:
        return conn.execute(
            "SELECT * FROM personal_access_tokens WHERE user_id ="
            " (SELECT id FROM users WHERE username = %s) ORDER BY id",
            (username,),
        ).fetchall()


def _patch_token_router_settings(monkeypatch, **overrides):
    """Point the tokens router at a patched Settings copy (it imports
    get_settings by name, so patching the module attribute is what works)."""
    import app.routers.tokens as token_router

    patched = get_settings().model_copy(update=overrides)
    monkeypatch.setattr(token_router, "get_settings", lambda: patched)
    return patched


def _assert_error(resp, status, code):
    assert resp.status_code == status, resp.text
    body = resp.json()["error"]
    assert body["code"] == code
    assert set(body) == {"code", "message", "details"}
    return body


# ---------------------------------------------------------------------------
# 1. Mint
# ---------------------------------------------------------------------------

def test_mint_happy_path_shows_the_token_once_and_stores_only_a_hash(client, alice):
    created = mint(client, alice, ALICE_PASS, name="laptop script")
    token = created["token"]

    # Response: the documented metadata PLUS the one-time plaintext.
    assert set(created) == EXPECTED_PAT_KEYS | {"token"}
    assert token.startswith("pat_")
    assert len(token) > len("pat_") + 32
    assert created["scopes"] == ["*"]
    assert created["active"] is True
    assert created["expires_at"] is None
    assert created["revoked_at"] is None
    assert created["last_used_at"] is None
    assert created["token_prefix"] == token[: security.PAT_DISPLAY_PREFIX_LEN]
    assert token.startswith(created["token_prefix"])
    # The full secret appears exactly once in the create response and never in
    # the list, which exposes only the display prefix.
    assert client.get(TOKENS, headers=alice).text.count(token) == 0
    assert json.dumps(created).count(token) == 1

    rows = token_rows("alice")
    assert len(rows) == 1
    row = rows[0]
    assert row["token_hash"] == hashlib.sha256(token.encode()).hexdigest()
    assert row["token_prefix"] == created["token_prefix"]
    assert row["scopes"] == '["*"]'
    assert row["expires_at"] is None
    assert row["revoked_at"] is None
    # The plaintext is nowhere in the row — not in any text column.
    assert token not in repr(dict(row))


def test_mint_with_wrong_password_is_403_and_creates_nothing(client, alice):
    r = client.post(
        TOKENS,
        headers=alice,
        json={"name": "nope", "current_password": "wrong-password"},
    )
    body = _assert_error(r, 403, "bad_current_password")
    assert body["message"] == "Current password is incorrect"
    assert "token" not in r.text and r.text.count("pat_") == 0
    assert token_rows("alice") == []
    # A wrong password must not be echoed either.
    assert "wrong-password" not in r.text


@pytest.mark.parametrize(
    "name",
    ["", "   ", "x" * 101, "bad\x00name"],
    ids=["empty", "blank", "too-long", "nul-byte"],
)
def test_mint_name_validation_is_422_and_stores_nothing(client, alice, name):
    r = client.post(
        TOKENS, headers=alice, json={"name": name, "current_password": ALICE_PASS}
    )
    body = _assert_error(r, 422, "validation_error")
    assert body["details"]["errors"]
    assert token_rows("alice") == []


@pytest.mark.parametrize(
    "payload",
    [
        {"name": "n", "current_password": ALICE_PASS, "user_id": 1},
        {"name": "n", "current_password": ALICE_PASS, "scopes": ["admin"]},
        {"name": "n", "current_password": ALICE_PASS, "expires_at": "2099-01-01"},
        {"name": "n"},
        {"current_password": ALICE_PASS},
    ],
    ids=["extra-user-id", "extra-scopes", "extra-expiry", "missing-password", "missing-name"],
)
def test_mint_rejects_unknown_or_missing_fields(client, alice, payload):
    r = client.post(TOKENS, headers=alice, json=payload)
    _assert_error(r, 422, "validation_error")
    assert token_rows("alice") == []


def test_mint_requires_a_bearer_token(client):
    r = client.post(
        TOKENS, json={"name": "n", "current_password": ALICE_PASS}
    )
    _assert_error(r, 401, "unauthorized")


# ---------------------------------------------------------------------------
# 2. List
# ---------------------------------------------------------------------------

def test_list_returns_only_callers_tokens_newest_first_without_secrets(client, alice, bob):
    a1 = mint(client, alice, ALICE_PASS, name="a1")
    b1 = mint(client, bob, BOB_PASS, name="b1")
    a2 = mint(client, alice, ALICE_PASS, name="a2")

    r = client.get(TOKENS, headers=alice)
    assert r.status_code == 200
    body = r.json()
    assert set(body) == {"total", "items", "pagination"}
    assert body["total"] == 2
    assert body["pagination"] == {
        "page": 1,
        "limit": 50,
        "total": 2,
        "total_pages": 1,
        "has_next": False,
        "has_prev": False,
    }
    items = body["items"]
    assert [item["id"] for item in items] == [a2["id"], a1["id"]]  # newest first
    assert {item["id"] for item in items}.isdisjoint({b1["id"]})

    for item, created in zip(items, [a2, a1]):
        assert set(item) == EXPECTED_PAT_KEYS
        assert item["name"] == created["name"]
        assert item["token_prefix"] == created["token_prefix"]
        assert item["scopes"] == ["*"]
        assert item["expires_at"] is None
        assert item["revoked_at"] is None
        assert item["active"] is True
        assert isinstance(item["created_at"], str)
        assert item["last_used_at"] is None
        assert created["token"] not in r.text
    # The hash is not exposed in any form.
    with sync_conn() as conn:
        hashes = {
            row["token_hash"]
            for row in conn.execute(
                "SELECT token_hash FROM personal_access_tokens"
            ).fetchall()
        }
    assert hashes
    assert all(h not in r.text for h in hashes)
    assert "token_hash" not in r.text


def test_list_is_paginated_and_counts_revoked_rows(client, alice):
    created = [mint(client, alice, ALICE_PASS, name=f"t{i}") for i in range(3)]
    # Revoke the middle token: revoked rows are retained and must still show up
    # (with active:false) and count toward total.
    assert client.delete(f"{TOKENS}/{created[1]['id']}", headers=alice).status_code == 204

    first = client.get(f"{TOKENS}?page=1&limit=2", headers=alice).json()
    assert first["total"] == 3
    assert [item["id"] for item in first["items"]] == [created[2]["id"], created[1]["id"]]
    by_id = {item["id"]: item for item in first["items"]}
    assert by_id[created[2]["id"]]["active"] is True
    assert by_id[created[1]["id"]]["active"] is False
    assert by_id[created[1]["id"]]["revoked_at"] is not None
    assert first["pagination"] == {
        "page": 1,
        "limit": 2,
        "total": 3,
        "total_pages": 2,
        "has_next": True,
        "has_prev": False,
    }

    second = client.get(f"{TOKENS}?page=2&limit=2", headers=alice).json()
    assert second["total"] == 3
    assert [item["id"] for item in second["items"]] == [created[0]["id"]]
    assert second["pagination"] == {
        "page": 2,
        "limit": 2,
        "total": 3,
        "total_pages": 2,
        "has_next": False,
        "has_prev": True,
    }


def test_list_page_and_limit_are_clamped(client, alice):
    mint(client, alice, ALICE_PASS)
    body = client.get(f"{TOKENS}?page=0&limit=999", headers=alice).json()
    # clamp_pagination floors page at 1 and caps limit at MAX_LIMIT (100).
    assert body["pagination"]["page"] == 1
    assert body["pagination"]["limit"] == 100


def test_list_requires_auth(client):
    _assert_error(client.get(TOKENS), 401, "unauthorized")


# ---------------------------------------------------------------------------
# 3. A PAT acts as its owner on the rest of the API
# ---------------------------------------------------------------------------

def test_pat_has_full_access_as_its_owner(client, alice):
    uid = user_id_of(sync_conn(), "alice")
    created = mint(client, alice, ALICE_PASS)
    h = pat_headers(created)

    me = client.get("/api/v1/me", headers=h)
    assert me.status_code == 200, me.text
    assert me.json()["id"] == uid
    assert me.json()["username"] == "alice"

    meal = sample_meal(meal_name="PAT lunch", date="2024-01-15", time="12:00")
    r = client.post("/api/v1/meals", headers=h, json=meal)
    assert r.status_code == 201, r.text
    meal_id = r.json()["id"]

    assert client.get("/api/v1/meals", headers=h).json()["total"] == 1
    assert client.get(f"/api/v1/meals/{meal_id}", headers=h).json()["meal_name"] == "PAT lunch"
    summary = client.get("/api/v1/meals/summary/2024-01-15", headers=h)
    assert summary.status_code == 200
    assert summary.json()["meal_count"] == 1
    assert summary.json()["meals"][0]["id"] == meal_id

    assert client.get("/api/v1/me/settings", headers=h).status_code == 200
    updated = client.put(
        "/api/v1/me/settings", headers=h, json={"goals": {"calorie_goal": 2100}}
    )
    assert updated.status_code == 200
    assert updated.json()["goals"]["calorie_goal"] == 2100
    with sync_conn() as conn:
        stored = conn.execute(
            "SELECT calorie_goal FROM user_settings WHERE user_id = %s", (uid,)
        ).fetchone()
    assert stored["calorie_goal"] == 2100


def test_a_pat_can_mint_and_list_its_own_tokens(client, alice):
    """The documented /me/tokens surface accepts JWT OR PAT, so a script can
    bootstrap with a login JWT and thereafter only carry its PAT."""
    first = mint(client, alice, ALICE_PASS, name="bootstrap")
    h = pat_headers(first)

    second = mint(client, h, ALICE_PASS, name="from-pat")
    items = client.get(TOKENS, headers=h).json()["items"]
    assert {item["id"] for item in items} == {first["id"], second["id"]}


# ---------------------------------------------------------------------------
# 4. Tenancy with a PAT
# ---------------------------------------------------------------------------

def test_pat_tenancy_meals_404_is_byte_identical_and_lists_stay_isolated(
    client, alice, bob
):
    a = mint(client, alice, ALICE_PASS)
    b = mint(client, bob, BOB_PASS)
    ha, hb = pat_headers(a), pat_headers(b)

    alice_meal = client.post(
        "/api/v1/meals", headers=ha,
        json=sample_meal(meal_name="Alice meal", date="2024-02-01", calories=100),
    ).json()
    bob_meal = client.post(
        "/api/v1/meals", headers=hb,
        json=sample_meal(meal_name="Bob meal", date="2024-02-01", calories=900),
    ).json()

    # GET / PUT / DELETE on a foreign id == the same verb on a nonexistent id.
    for method, path, body in [
        ("get", f"/api/v1/meals/{bob_meal['id']}", None),
        ("put", f"/api/v1/meals/{bob_meal['id']}", {"calories": 1}),
        ("delete", f"/api/v1/meals/{bob_meal['id']}", None),
    ]:
        foreign = getattr(client, method)(path, headers=ha, **({"json": body} if body else {}))
        missing_path = path.replace(str(bob_meal["id"]), "999999")
        missing = getattr(client, method)(
            missing_path, headers=ha, **({"json": body} if body else {})
        )
        assert foreign.status_code == 404
        assert foreign.content == missing.content
        assert foreign.status_code == missing.status_code

    # The failed cross-tenant DELETE above did not remove Bob's meal.
    assert client.get(f"/api/v1/meals/{bob_meal['id']}", headers=hb).status_code == 200

    alice_list = client.get("/api/v1/meals", headers=ha).json()
    assert [m["id"] for m in alice_list["items"]] == [alice_meal["id"]]
    assert "Bob meal" not in [m["meal_name"] for m in alice_list["items"]]

    alice_summary = client.get("/api/v1/meals/summary/2024-02-01", headers=ha).json()
    assert alice_summary["meal_count"] == 1
    assert [m["meal_name"] for m in alice_summary["meals"]] == ["Alice meal"]
    assert alice_summary["total_calories"] == 100

    bob_list = client.get("/api/v1/meals", headers=hb).json()
    assert [m["id"] for m in bob_list["items"]] == [bob_meal["id"]]


# ---------------------------------------------------------------------------
# 5. Revocation is immediate
# ---------------------------------------------------------------------------

def test_revoke_one_is_immediate_and_idempotent(client, alice):
    created = mint(client, alice, ALICE_PASS)
    h = pat_headers(created)
    assert client.get("/api/v1/me", headers=h).status_code == 200

    r = client.delete(f"{TOKENS}/{created['id']}", headers=alice)
    assert r.status_code == 204
    assert r.content == b""

    # The very next request with the SAME PAT is a generic 401.
    dead = client.get("/api/v1/me", headers=h)
    _assert_error(dead, 401, "unauthorized")

    # Revoking again is idempotent and keeps the original timestamp.
    again = client.delete(f"{TOKENS}/{created['id']}", headers=alice)
    assert again.status_code == 204
    with sync_conn() as conn:
        rows = conn.execute(
            "SELECT revoked_at FROM personal_access_tokens WHERE id = %s",
            (created["id"],),
        ).fetchall()
    assert len(rows) == 1 and rows[0]["revoked_at"] is not None


def test_revoke_all_returns_count_revokes_everything_and_is_immediate(client, alice):
    one = mint(client, alice, ALICE_PASS, name="one")
    two = mint(client, alice, ALICE_PASS, name="two")
    revoked = client.delete(f"{TOKENS}/{one['id']}", headers=alice)
    assert revoked.status_code == 204

    r = client.post(f"{TOKENS}/revoke-all", headers=alice)
    assert r.status_code == 200
    assert r.json() == {"revoked": 1}  # `one` was already revoked

    assert client.get("/api/v1/me", headers=pat_headers(two)).status_code == 401
    assert client.get("/api/v1/me", headers=pat_headers(one)).status_code == 401
    # Second call has nothing left to revoke.
    assert client.post(f"{TOKENS}/revoke-all", headers=alice).json() == {"revoked": 0}


def test_cross_user_token_id_is_a_byte_identical_404(client, alice, bob):
    a = mint(client, alice, ALICE_PASS)
    b = mint(client, bob, BOB_PASS)
    foreign = client.delete(f"{TOKENS}/{b['id']}", headers=alice)
    missing = client.delete(f"{TOKENS}/999999", headers=alice)
    assert foreign.status_code == 404
    assert foreign.content == missing.content
    # Alice's own token is untouched and Bob's token still works.
    assert client.get("/api/v1/me", headers=pat_headers(a)).status_code == 200
    assert client.get("/api/v1/me", headers=pat_headers(b)).status_code == 200


# ---------------------------------------------------------------------------
# 6. Suspension is immediate (no waiting for an expiry that never comes)
# ---------------------------------------------------------------------------

def test_suspension_kills_a_live_pat_and_reactivation_restores_it(client, auth, alice):
    uid = user_id_of(sync_conn(), "alice")
    created = mint(client, alice, ALICE_PASS)
    h = pat_headers(created)
    assert client.get("/api/v1/me", headers=h).status_code == 200

    r = client.post(
        f"/api/v1/admin/users/{uid}/suspend", headers=auth, json={"reason": "probe"}
    )
    assert r.status_code == 200, r.text
    dead = client.get("/api/v1/me", headers=h)
    body = _assert_error(dead, 401, "account_suspended")
    assert body["message"] == "Account suspended"

    r = client.post(f"/api/v1/admin/users/{uid}/reactivate", headers=auth)
    assert r.status_code == 200
    assert client.get("/api/v1/me", headers=h).status_code == 200


def test_suspended_owner_does_not_advance_last_used_but_reactivation_does(
    client, auth, alice
):
    """last_used_at tracks real USE. A suspended owner's PAT is rejected by the
    shared status gate, so its requests must not bump the stamp; a success
    after reactivation must."""
    uid = user_id_of(sync_conn(), "alice")
    created = mint(client, alice, ALICE_PASS)
    h = pat_headers(created)

    def last_used():
        with sync_conn() as conn:
            return conn.execute(
                "SELECT last_used_at FROM personal_access_tokens WHERE id = %s",
                (created["id"],),
            ).fetchone()["last_used_at"]

    assert client.get("/api/v1/me", headers=h).status_code == 200
    assert last_used() is not None
    # Age the stamp past the throttle so a successful use WOULD refresh it.
    with sync_conn() as conn:
        conn.execute(
            "UPDATE personal_access_tokens SET last_used_at = now() - interval '1 hour'"
            " WHERE id = %s",
            (created["id"],),
        )
    stale = last_used()

    assert client.post(
        f"/api/v1/admin/users/{uid}/suspend", headers=auth, json={"reason": "probe"}
    ).status_code == 200
    dead = client.get("/api/v1/me", headers=h)
    _assert_error(dead, 401, "account_suspended")
    assert last_used() == stale  # the rejected request did not count as a use

    assert client.post(f"/api/v1/admin/users/{uid}/reactivate", headers=auth).status_code == 200
    assert client.get("/api/v1/me", headers=h).status_code == 200
    assert last_used() > stale


# ---------------------------------------------------------------------------
# 7. Admin role comes from the DB row, never from the token
# ---------------------------------------------------------------------------

def test_admin_pat_has_admin_power_until_the_owner_is_demoted(client, auth):
    admin_uid = user_id_of(sync_conn(), ADMIN_USER)
    created = mint(client, auth, ADMIN_PASSWORD, name="admin pat")
    h = pat_headers(created)
    assert client.get("/api/v1/admin/users", headers=h).status_code == 200

    # A second admin demotes the first (self-demotion is rejected by design).
    create_user("deputy", DEPUTY_PASS, role="admin")
    deputy = login_headers(client, "deputy", DEPUTY_PASS)
    r = client.post(
        f"/api/v1/admin/users/{admin_uid}/role", headers=deputy, json={"role": "user"}
    )
    assert r.status_code == 200, r.text

    # The SAME PAT loses admin on the very next request; the token itself never
    # carried a role, so there is nothing stale to trust.
    denied = client.get("/api/v1/admin/users", headers=h)
    _assert_error(denied, 403, "forbidden")


# ---------------------------------------------------------------------------
# 8. Invalid tokens are one indistinguishable 401
# ---------------------------------------------------------------------------

def test_revoked_expired_wrong_hash_and_missing_pats_are_the_same_generic_401(
    client, alice
):
    live = mint(client, alice, ALICE_PASS)
    good = pat_headers(live)
    assert client.get("/api/v1/me", headers=good).status_code == 200

    # Revoked.
    assert client.delete(f"{TOKENS}/{live['id']}", headers=alice).status_code == 204
    revoked = client.get("/api/v1/me", headers=good)

    # A token that never existed (same prefix shape).
    missing = client.get(
        "/api/v1/me", headers={"Authorization": "Bearer pat_" + "A" * 43}
    )
    # Malformed: just the prefix.
    malformed = client.get("/api/v1/me", headers={"Authorization": "Bearer pat_"})

    # Wrong hash with the SAME valid prefix (mutate the secret tail).
    other = mint(client, alice, ALICE_PASS, name="other")
    tampered = other["token"][:-1] + ("A" if other["token"][-1] != "A" else "B")
    wrong_hash = client.get(
        "/api/v1/me", headers={"Authorization": "Bearer " + tampered}
    )

    # Expired rows are excluded by the SQL even though v1 never sets one.
    expired = mint(client, alice, ALICE_PASS, name="expired")
    with sync_conn() as conn:
        conn.execute(
            "UPDATE personal_access_tokens SET expires_at = now() - interval '1 second'"
            " WHERE id = %s",
            (expired["id"],),
        )
    expired_resp = client.get("/api/v1/me", headers=pat_headers(expired))

    expected = {
        "error": {
            "code": "unauthorized",
            "message": "Invalid or expired token",
            "details": {},
        }
    }
    for resp in (revoked, missing, malformed, wrong_hash, expired_resp):
        assert resp.status_code == 401
        assert resp.json() == expected
        assert resp.content == revoked.content


def test_expired_row_lists_as_inactive_while_auth_already_rejects(client, alice):
    """Forward-compat: even though v1 never sets expires_at, a row that HAS
    expired must never be labelled active — and the auth path already refuses
    it, so the list and auth agree."""
    created = mint(client, alice, ALICE_PASS)
    with sync_conn() as conn:
        conn.execute(
            "UPDATE personal_access_tokens SET expires_at = now() - interval '1 second'"
            " WHERE id = %s",
            (created["id"],),
        )

    assert client.get("/api/v1/me", headers=pat_headers(created)).status_code == 401

    item = client.get(TOKENS, headers=alice).json()["items"][0]
    assert item["id"] == created["id"]
    assert item["revoked_at"] is None
    assert item["expires_at"] is not None
    assert item["active"] is False


def test_prefix_collision_compares_every_candidate_and_wrong_hash_is_401(client, alice):
    """A display prefix is not unique: ``authenticate_pat`` must compare every
    candidate's hash in constant time. Insert a decoy with the SAME prefix and
    a different hash, then prove the real token still authenticates and a
    non-matching token with that prefix is a generic 401."""
    created = mint(client, alice, ALICE_PASS, name="real")
    uid = user_id_of(sync_conn(), "alice")
    decoy_token = "pat_" + "Z" * 43
    decoy_hash = hashlib.sha256(decoy_token.encode()).hexdigest()
    with sync_conn() as conn:
        conn.execute(
            "INSERT INTO personal_access_tokens"
            " (user_id, name, token_prefix, token_hash, scopes)"
            " VALUES (%s, %s, %s, %s, %s)",
            (uid, "decoy", created["token_prefix"], decoy_hash, '["*"]'),
        )
    rows = token_rows("alice")
    assert len(rows) == 2
    assert len({row["token_prefix"] for row in rows}) == 1
    assert len({row["token_hash"] for row in rows}) == 2

    # The real token still matches its own row despite the prefix collision.
    assert client.get("/api/v1/me", headers=pat_headers(created)).status_code == 200

    # Same prefix, no matching hash anywhere → the same generic 401.
    collision = created["token"][:-1] + ("A" if created["token"][-1] != "A" else "B")
    wrong = client.get(
        "/api/v1/me", headers={"Authorization": "Bearer " + collision}
    )
    _assert_error(wrong, 401, "unauthorized")


def test_jwt_and_pat_are_disambiguated_by_prefix_not_treated_as_each_other(
    client, alice
):
    jwt = alice["Authorization"].split(" ", 1)[1]
    assert not security.is_pat(jwt)
    assert security.is_pat(mint(client, alice, ALICE_PASS)["token"])

    # A JWT keeps authenticating, and a PAT is not decodable as a JWT.
    assert client.get("/api/v1/me", headers=alice).status_code == 200
    import jwt as pyjwt

    with pytest.raises(pyjwt.PyJWTError):
        security.decode_token(mint(client, alice, ALICE_PASS)["token"], get_settings())


def test_bearer_scheme_handling_matches_existing_behaviour(client, alice):
    jwt = alice["Authorization"].split(" ", 1)[1]
    # Lower/upper case scheme is accepted consistently.
    for header in (f"bearer {jwt}", f"BEARER {jwt}", f"Bearer {jwt}"):
        assert client.get("/api/v1/me", headers={"Authorization": header}).status_code == 200

    # A different scheme is not a bearer token at all.
    basic = client.get("/api/v1/me", headers={"Authorization": "Basic dXNlcjpwYXNz"})
    missing = client.get("/api/v1/me")
    bare_scheme = client.get("/api/v1/me", headers={"Authorization": "Bearer"})
    empty_token = client.get("/api/v1/me", headers={"Authorization": "Bearer "})
    assert basic.status_code == 401
    assert basic.json()["error"]["code"] == "unauthorized"
    assert basic.json()["error"]["message"] == "Missing bearer token"
    assert missing.status_code == 401
    assert missing.json()["error"]["message"] == "Missing bearer token"
    assert bare_scheme.status_code == 401
    assert bare_scheme.json()["error"]["message"] == "Missing bearer token"
    assert empty_token.status_code == 401
    assert empty_token.json()["error"]["message"] == "Invalid or expired token"


@pytest.mark.anyio
async def test_authenticate_pat_rejects_non_pats_and_deleted_owners(monkeypatch):
    """Domain edge cases the HTTP path cannot reach: a non-PAT value never
    enters the PAT lookup, and a matched row whose owner row is gone (a race
    with account deletion) resolves to None instead of leaking a half-user."""
    from app.db import close_pool, init_pool

    reset_db()
    create_user("ghost", "ghost-pass-123")
    uid = user_id_of(sync_conn(), "ghost")
    pool = await init_pool()
    try:
        async with pool.connection() as conn:
            assert await token_domain.authenticate_pat(
                conn, "eyJhbGciOiJIUzI1NiJ9.x.y", last_used_throttle_seconds=0
            ) is None
            _, full = await token_domain.create_token(conn, uid, "ghost", 5)
            assert await token_domain.authenticate_pat(
                conn, full, last_used_throttle_seconds=0
            ) is not None

            async def _missing(*args, **kwargs):
                return None

            monkeypatch.setattr(token_domain.users, "load_for_auth", _missing)
            assert await token_domain.authenticate_pat(
                conn, full, last_used_throttle_seconds=0
            ) is None
    finally:
        await close_pool()


def test_unknown_token_domain_error_translates_to_a_generic_500():
    from fastapi import HTTPException

    from app.routers.errors import translate_token_error

    http = translate_token_error(token_domain.TokenError("boom"))
    assert isinstance(http, HTTPException)
    assert http.status_code == 500
    assert http.detail == {
        "code": "internal_error",
        "message": "Internal server error",
        "details": {},
    }
    assert "boom" not in str(http.detail)


# ---------------------------------------------------------------------------
# 9. Active-token cap
# ---------------------------------------------------------------------------

def test_active_token_cap_trips_409_with_limit_and_revoking_frees_a_slot(
    client, alice, monkeypatch
):
    patched = _patch_token_router_settings(
        monkeypatch, pat_max_per_user=3, pat_create_rate_max=1000
    )
    assert patched.pat_max_per_user == 3

    created = [mint(client, alice, ALICE_PASS, name=f"t{i}") for i in range(3)]
    r = client.post(
        TOKENS,
        headers=alice,
        json={"name": "too many", "current_password": ALICE_PASS},
    )
    body = _assert_error(r, 409, "token_limit_exceeded")
    assert body["details"] == {"limit": 3}

    # Revoking one active token frees exactly one slot.
    assert client.delete(f"{TOKENS}/{created[0]['id']}", headers=alice).status_code == 204
    mint(client, alice, ALICE_PASS, name="freed")
    assert len([r for r in token_rows("alice") if r["revoked_at"] is None]) == 3


def test_token_cap_counts_only_the_callers_active_tokens(client, alice, bob, monkeypatch):
    _patch_token_router_settings(monkeypatch, pat_max_per_user=2, pat_create_rate_max=1000)
    # Bob's tokens (held before the cap applies to anyone) never count for Alice.
    mint(client, bob, BOB_PASS, name="b1")
    mint(client, bob, BOB_PASS, name="b2")
    mint(client, alice, ALICE_PASS, name="a1")
    mint(client, alice, ALICE_PASS, name="a2")
    r = client.post(
        TOKENS, headers=alice, json={"name": "a3", "current_password": ALICE_PASS}
    )
    _assert_error(r, 409, "token_limit_exceeded")


# ---------------------------------------------------------------------------
# 10. Mint throttle
# ---------------------------------------------------------------------------

def test_mint_throttle_counts_attempts_even_wrong_passwords_and_recovers(
    client, alice, monkeypatch
):
    _patch_token_router_settings(
        monkeypatch,
        pat_create_rate_max=2,
        rate_limit_window_seconds=900,
    )
    reset_rate_limits()

    # Both wrong-password attempts consume the per-user mint budget.
    for _ in range(2):
        r = client.post(
            TOKENS, headers=alice, json={"name": "x", "current_password": "wrong"}
        )
        assert r.status_code == 403
    # The third attempt is throttled even with the RIGHT password and creates
    # nothing (the limiter is checked before re-auth).
    blocked = client.post(
        TOKENS, headers=alice, json={"name": "x", "current_password": ALICE_PASS}
    )
    _assert_error(blocked, 429, "rate_limited")
    assert blocked.headers["cache-control"] == "no-store"
    assert "retry-after" in blocked.headers
    assert token_rows("alice") == []

    # Age the recorded hits past the window: the budget comes back.
    window = 900
    with PAT_CREATE_LIMITER._lock:
        for hits in PAT_CREATE_LIMITER._hits.values():
            for _ in range(len(hits)):
                hits[0] -= window + 1
    assert client.post(
        TOKENS, headers=alice, json={"name": "x", "current_password": ALICE_PASS}
    ).status_code == 201


# ---------------------------------------------------------------------------
# 11. last_used_at updates, but is throttled
# ---------------------------------------------------------------------------

def test_last_used_at_updates_on_use_and_is_throttled(client, alice):
    created = mint(client, alice, ALICE_PASS)
    h = pat_headers(created)

    def last_used():
        with sync_conn() as conn:
            return conn.execute(
                "SELECT last_used_at FROM personal_access_tokens WHERE id = %s",
                (created["id"],),
            ).fetchone()["last_used_at"]

    assert last_used() is None
    assert client.get("/api/v1/me", headers=h).status_code == 200
    first = last_used()
    assert first is not None

    # Within the throttle window a second request leaves the stamp untouched.
    assert client.get("/api/v1/me", headers=h).status_code == 200
    assert last_used() == first

    # Once the stamp is older than the window, a use refreshes it.
    with sync_conn() as conn:
        conn.execute(
            "UPDATE personal_access_tokens SET last_used_at = now() - interval '1 hour'"
            " WHERE id = %s",
            (created["id"],),
        )
    assert client.get("/api/v1/me", headers=h).status_code == 200
    refreshed = last_used()
    assert refreshed > first

    # The list exposes the refreshed value as a wire string.
    item = client.get(TOKENS, headers=alice).json()["items"][0]
    assert isinstance(item["last_used_at"], str)


# ---------------------------------------------------------------------------
# 12. No admin token surface
# ---------------------------------------------------------------------------

def test_no_admin_token_route_exists_and_the_whole_token_surface_is_me_only(client):
    spec = app.openapi()
    paths = set(spec["paths"])
    token_paths = {p for p in paths if "token" in p.lower()}
    assert token_paths == {
        "/api/v1/me/tokens",
        "/api/v1/me/tokens/{token_id}",
        "/api/v1/me/tokens/revoke-all",
    }
    assert not any(p.startswith("/api/v1/admin") for p in token_paths)
    # The admin allowlist is still exactly the accounts/recipes surface.
    admin_paths = {p for p in paths if p.startswith("/api/v1/admin")}
    assert not any("token" in p.lower() for p in admin_paths)


def test_admin_cannot_list_or_revoke_another_users_tokens(client, auth, alice):
    a = mint(client, alice, ALICE_PASS, name="alice secret")
    admin_token = mint(client, auth, ADMIN_PASSWORD, name="admin own")

    listing = client.get(TOKENS, headers=auth)
    assert listing.status_code == 200
    assert [item["id"] for item in listing.json()["items"]] == [admin_token["id"]]

    foreign = client.delete(f"{TOKENS}/{a['id']}", headers=auth)
    missing = client.delete(f"{TOKENS}/999999", headers=auth)
    assert foreign.status_code == 404
    assert foreign.content == missing.content
    assert client.get("/api/v1/me", headers=pat_headers(a)).status_code == 200


# ---------------------------------------------------------------------------
# 13. No leakage
# ---------------------------------------------------------------------------

def test_token_endpoints_never_leak_hashes_plaintext_or_internals(client, alice):
    created = mint(client, alice, ALICE_PASS)
    token = created["token"]
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT token_hash FROM personal_access_tokens WHERE id = %s",
            (created["id"],),
        ).fetchone()
    token_hash = row["token_hash"]

    responses = [
        client.get(TOKENS, headers=alice),
        client.delete(f"{TOKENS}/999999", headers=alice),
        client.get("/api/v1/me", headers=pat_headers(created)),
        client.get("/api/v1/me", headers={"Authorization": "Bearer pat_"}),
        client.post(TOKENS, headers=alice, json={"name": "x", "current_password": "bad"}),
    ]
    forbidden = (
        token,
        token_hash,
        "token_hash",
        "password_hash",
        "pbkdf2_sha256",
        "Traceback",
        "psycopg",
        "SELECT ",
        "INSERT ",
        "UPDATE ",
        "/home/",
        "sqlalchemy",
    )
    for resp in responses:
        text = resp.text
        for needle in forbidden:
            assert needle not in text, (needle, text[:200])
        if resp.status_code >= 400:
            assert "details" in resp.json()["error"]

    # The one-time create response is the ONLY place the plaintext appears.
    assert json.dumps(created).count(token) == 1
