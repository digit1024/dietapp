import time
from types import SimpleNamespace

import jwt
import pytest
from conftest import (
    ADMIN_PASSWORD,
    ADMIN_USER,
    admin_id,
    create_user,
    login_headers,
    set_user_field,
    sync_conn,
)
from fastapi.testclient import TestClient

from app.config import get_settings
from app.main import app
from app.security import (
    REQUIRED_CLAIMS,
    create_token,
    decode_token,
    effective_admin_hash,
    hash_password,
    verify_password,
)

# Fields every account object on the wire carries (users.account_dict).
ACCOUNT_FIELDS = {
    "id", "username", "email", "email_verified", "role", "status",
    "created_at", "approved_at", "suspended_at", "max_private_recipes",
}


def test_login_ok(client):
    r = client.post(
        "/api/v1/login", json={"username": ADMIN_USER, "password": ADMIN_PASSWORD}
    )
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["token_type"] == "bearer"
    assert body["expires_in"] == get_settings().jwt_ttl_seconds
    assert body["access_token"]
    # B2: `user` is the account object — metadata only, never the hash.
    assert set(body["user"]) == ACCOUNT_FIELDS
    assert body["user"]["username"] == ADMIN_USER
    assert body["user"]["role"] == "admin"
    assert body["user"]["status"] == "active"
    assert isinstance(body["user"]["id"], int)
    assert "password" not in r.text and "pbkdf2" not in r.text


def test_login_bad_password(client):
    r = client.post("/api/v1/login", json={"username": ADMIN_USER, "password": "nope"})
    assert r.status_code == 401
    assert r.json()["error"]["code"] == "unauthorized"


def test_login_bad_username(client):
    r = client.post("/api/v1/login", json={"username": "root", "password": ADMIN_PASSWORD})
    assert r.status_code == 401
    assert r.json()["error"]["code"] == "unauthorized"


def test_login_unknown_user_and_wrong_password_are_indistinguishable(client):
    # The username-enumeration contract (see the ENUMERATION DECISION note in
    # routers/auth.py): identical status AND identical body for both failures.
    unknown = client.post(
        "/api/v1/login", json={"username": "definitely-nobody", "password": "whatever1"}
    )
    wrong = client.post(
        "/api/v1/login", json={"username": ADMIN_USER, "password": "definitely-wrong"}
    )
    assert unknown.status_code == wrong.status_code == 401
    assert unknown.json() == wrong.json()


def test_login_authenticates_against_the_users_table_not_env(client):
    # A non-admin account with its own password proves login is DB-backed.
    create_user("alice", "alice-pass-123")
    headers = login_headers(client, "alice", "alice-pass-123")
    r = client.get("/api/v1/me", headers=headers)
    assert r.status_code == 200
    body = r.json()
    assert body["username"] == "alice"
    assert body["role"] == "user"
    assert body["status"] == "active"
    assert set(body) == ACCOUNT_FIELDS
    assert "pbkdf2" not in r.text


def test_pending_user_cannot_log_in_until_approved(client):
    create_user("penny", "penny-pass-123", status="pending")
    r = client.post("/api/v1/login", json={"username": "penny", "password": "penny-pass-123"})
    # Distinct 403 — but only reachable with the CORRECT password, so it is no
    # enumeration oracle (a wrong password still yields the generic 401).
    assert r.status_code == 403
    assert r.json()["error"]["code"] == "account_pending"
    wrong = client.post("/api/v1/login", json={"username": "penny", "password": "nope"})
    assert wrong.status_code == 401

    set_user_field("penny", status="active")
    headers = login_headers(client, "penny", "penny-pass-123")
    assert client.get("/api/v1/me", headers=headers).status_code == 200


def test_suspended_user_cannot_log_in(client):
    create_user("sue", "sue-pass-1234", status="suspended")
    r = client.post("/api/v1/login", json={"username": "sue", "password": "sue-pass-1234"})
    assert r.status_code == 403
    assert r.json()["error"]["code"] == "account_suspended"
    assert r.json()["error"]["details"] == {}


def test_suspension_kills_an_already_issued_token_immediately(client):
    # The per-request DB verification: the token is still cryptographically
    # valid and nowhere near expiry, yet the very next request after the
    # suspension must fail. No cache, no grace period.
    create_user("carol", "carol-pass-123")
    headers = login_headers(client, "carol", "carol-pass-123")
    assert client.get("/api/v1/meals", headers=headers).status_code == 200

    set_user_field("carol", status="suspended")

    r = client.get("/api/v1/meals", headers=headers)
    assert r.status_code == 401
    assert r.json()["error"]["code"] == "account_suspended"
    assert r.json()["error"]["message"] == "Account suspended"
    assert client.get("/api/v1/me", headers=headers).status_code == 401


def test_reactivation_restores_the_same_token(client):
    create_user("carol", "carol-pass-123")
    headers = login_headers(client, "carol", "carol-pass-123")
    set_user_field("carol", status="suspended")
    assert client.get("/api/v1/meals", headers=headers).status_code == 401
    set_user_field("carol", status="active")
    assert client.get("/api/v1/meals", headers=headers).status_code == 200


def test_token_without_uid_claim_falls_back_to_username(client):
    # Tokens minted before B2 carried only `sub`; they resolve by username.
    token = create_token(ADMIN_USER, get_settings())
    r = client.get("/api/v1/me", headers={"Authorization": f"Bearer {token}"})
    assert r.status_code == 200
    assert r.json()["username"] == ADMIN_USER


def test_token_for_nonexistent_user_is_rejected(client):
    token = create_token("ghost", get_settings(), uid=424242, role="admin")
    r = client.get("/api/v1/me", headers={"Authorization": f"Bearer {token}"})
    # Same generic 401 as a forged token — no hint about why.
    assert r.status_code == 401
    assert r.json()["error"]["message"] == "Invalid or expired token"


def test_token_role_claim_is_not_trusted(client):
    # A token claiming role=admin for a plain user must not unlock admin
    # routes: authorisation reads the role from the DB, never the claim.
    uid = create_user("mallory", "mallory-pass-1")
    token = create_token("mallory", get_settings(), uid=uid, role="admin")
    r = client.get("/api/v1/admin/users", headers={"Authorization": f"Bearer {token}"})
    assert r.status_code == 403
    assert r.json()["error"]["code"] == "forbidden"


# ---------------------------------------------------------------------------
# Token claim hygiene.
#
# Authorisation never trusts `uid`/`role` (see the tests above), but `uid` IS
# what picks the row to re-verify — so the two identity claims in a token must
# AGREE, and the claims the server always issues must be REQUIRED. Both need
# the signing key, so neither is remotely exploitable today; both contradict
# the documented contract (docs/STACK.md §5) if left open, and both become
# exploitable the moment a key leaks.
# ---------------------------------------------------------------------------

ALICE_PASS = "alice-pass-123"


def _mint(claims: dict) -> str:
    """A token carrying EXACTLY these claims, signed with the real key."""
    settings = get_settings()
    return jwt.encode(claims, settings.jwt_secret, algorithm=settings.jwt_alg)


def _valid_claims(username: str, uid) -> dict:
    now = int(time.time())
    return {"sub": username, "uid": uid, "role": "user", "iat": now, "exp": now + 600}


def test_a_present_uid_that_resolves_to_no_row_fails_closed(client):
    """A `uid` this server would never have written must not fall back to
    `sub`: that fallback would let a token minted for a since-deleted username
    re-authenticate against a later account re-created under the same name."""
    create_user("recycled", ALICE_PASS)
    claims = _valid_claims("recycled", 999_999)
    headers = {"Authorization": f"Bearer {_mint(claims)}"}
    r = client.get("/api/v1/me", headers=headers)
    assert r.status_code == 401, r.text[:200]
    assert r.json()["error"]["message"] == "Invalid or expired token"
    # The admin surface and meals reject it identically — no silent fallback.
    assert client.get("/api/v1/admin/users", headers=headers).status_code == 401
    assert client.get("/api/v1/meals", headers=headers).status_code == 401


def test_uid_claim_cannot_impersonate_a_different_sub(client):
    with sync_conn() as conn:
        admin_uid = admin_id(conn)
    alice_uid = create_user("alice", ALICE_PASS)

    for claims, label in (
        ({**_valid_claims("alice", admin_uid), "role": "admin"}, "sub=user, uid=admin"),
        ({**_valid_claims(ADMIN_USER, alice_uid), "role": "user"}, "sub=admin, uid=user"),
    ):
        headers = {"Authorization": f"Bearer {_mint(claims)}"}
        r = client.get("/api/v1/me", headers=headers)
        assert r.status_code == 401, (label, r.status_code, r.text[:200])
        # Same generic message as a bad signature — no hint about why.
        assert r.json()["error"]["message"] == "Invalid or expired token"
        assert client.get("/api/v1/admin/users", headers=headers).status_code == 401
        assert client.get("/api/v1/meals", headers=headers).status_code == 401


def test_agreeing_identity_claims_still_work(client):
    # The cross-check must not break the normal token this server issues.
    alice_uid = create_user("alice", ALICE_PASS)
    headers = {"Authorization": f"Bearer {_mint(_valid_claims('alice', alice_uid))}"}
    r = client.get("/api/v1/me", headers=headers)
    assert r.status_code == 200, r.text
    assert r.json()["username"] == "alice"
    assert r.json()["id"] == alice_uid


@pytest.mark.parametrize("bad", ["not-an-int", "", [1], {"id": 1}, True])
def test_a_malformed_uid_claim_fails_closed(client, bad):
    """An ABSENT uid is the documented pre-B2 case (pinned above); a PRESENT
    one that is not this server's integer is not a claim it ever minted."""
    alice_uid = create_user("alice", ALICE_PASS)
    claims = {**_valid_claims("alice", alice_uid), "uid": bad}
    r = client.get("/api/v1/me", headers={"Authorization": f"Bearer {_mint(claims)}"})
    # `True` int-converts to 1, which is a DIFFERENT account than `sub` says:
    # either path (unusable uid, or uid/sub disagreement) must end in a 401.
    assert r.status_code == 401, (bad, r.text[:200])
    assert r.json()["error"]["message"] == "Invalid or expired token"


@pytest.mark.parametrize("missing", list(REQUIRED_CLAIMS))
def test_a_token_missing_a_required_claim_is_rejected(client, missing):
    """Without `require`, a token with no `exp` is immortal — which directly
    contradicts "tokens live up to 7 days" and leaves no way to age a leaked
    credential out."""
    with sync_conn() as conn:
        admin_uid = admin_id(conn)
    claims = _valid_claims(ADMIN_USER, admin_uid)
    claims["role"] = "admin"
    del claims[missing]
    headers = {"Authorization": f"Bearer {_mint(claims)}"}
    r = client.get("/api/v1/me", headers=headers)
    assert r.status_code == 401, (missing, r.text[:200])
    assert r.json()["error"]["message"] == "Invalid or expired token"
    assert client.get("/api/v1/admin/users", headers=headers).status_code == 401


def test_decode_token_requires_exactly_the_claims_create_token_issues():
    """Pin the two halves of security.py together: REQUIRED_CLAIMS must be a
    subset of what create_token writes, or every issued token would be
    undecodable by its own server."""
    settings = get_settings()
    payload = decode_token(create_token("admin", settings, uid=1, role="admin"), settings)
    assert set(REQUIRED_CLAIMS) <= set(payload)
    assert set(payload) == set(REQUIRED_CLAIMS) | {"uid", "role"}

    for claim in REQUIRED_CLAIMS:
        stripped = {k: v for k, v in payload.items() if k != claim}
        token = jwt.encode(stripped, settings.jwt_secret, algorithm=settings.jwt_alg)
        with pytest.raises(jwt.MissingRequiredClaimError):
            decode_token(token, settings)


def test_signature_and_algorithm_verification_survive_the_required_claims():
    """Adding `options={"require": ...}` must not loosen anything else: the
    algorithm is still pinned to the configured one, and the signature is
    still verified."""
    settings = get_settings()
    claims = _valid_claims(ADMIN_USER, 1)
    good = jwt.encode(claims, settings.jwt_secret, algorithm=settings.jwt_alg)
    assert decode_token(good, settings)["sub"] == ADMIN_USER

    # alg=none (unsigned) must not be accepted just because the claims are right.
    unsigned = jwt.encode(claims, key="", algorithm="none")
    with pytest.raises(jwt.PyJWTError):
        decode_token(unsigned, settings)

    # A different secret, and a tampered signature, both fail.
    with pytest.raises(jwt.PyJWTError):
        decode_token(jwt.encode(claims, "another-secret-0123456789abcdef-0",
                                algorithm=settings.jwt_alg), settings)
    with pytest.raises(jwt.PyJWTError):
        decode_token(good[:-3] + "aaa", settings)

    # An expired token fails on `exp`, not merely on its absence.
    expired = _valid_claims(ADMIN_USER, 1)
    expired["exp"] = int(time.time()) - 60
    with pytest.raises(jwt.ExpiredSignatureError):
        decode_token(jwt.encode(expired, settings.jwt_secret, algorithm=settings.jwt_alg),
                     settings)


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
    body = r.json()
    # Additive contract change (B2): the account object replaces the bare
    # {"username"}; `username` itself is unchanged and never goes away.
    assert set(body) == ACCOUNT_FIELDS
    assert body["username"] == ADMIN_USER
    assert body["role"] == "admin"
    assert body["status"] == "active"
    assert "pbkdf2" not in r.text


def test_change_password_round_trip(client, auth):
    r = client.post(
        "/api/v1/me/password",
        headers=auth,
        json={"current_password": ADMIN_PASSWORD, "new_password": "brand-new-pass"},
    )
    assert r.status_code == 200
    assert r.json() == {"password_changed": True}

    # Old password stops working at login, new one works.
    assert client.post(
        "/api/v1/login", json={"username": ADMIN_USER, "password": ADMIN_PASSWORD}
    ).status_code == 401
    login_headers(client, ADMIN_USER, "brand-new-pass")

    # The already-issued token KEEPS working (stateless JWT — documented in
    # STACK.md §5; suspension, not a password change, is the kill switch).
    assert client.get("/api/v1/me", headers=auth).status_code == 200


def test_change_password_rejects_wrong_current_password(client, auth):
    r = client.post(
        "/api/v1/me/password",
        headers=auth,
        json={"current_password": "not-the-password", "new_password": "brand-new-pass"},
    )
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "invalid_password"
    # Unchanged: the real password still works.
    login_headers(client, ADMIN_USER, ADMIN_PASSWORD)


def test_change_password_enforces_minimum_length(client, auth):
    r = client.post(
        "/api/v1/me/password",
        headers=auth,
        json={"current_password": ADMIN_PASSWORD, "new_password": "short"},
    )
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "weak_password"
    assert "8" in r.json()["error"]["message"]


def test_change_password_requires_auth(client):
    r = client.post(
        "/api/v1/me/password",
        json={"current_password": "x", "new_password": "long-enough-1"},
    )
    assert r.status_code == 401


def test_per_username_throttle_blocks_across_ips(client):
    # The per-IP login budget (5 in conftest) cannot slow an attacker who
    # rotates source IPs; the per-username failure budget (also 5) can.
    # 3 failures from the default client IP + 2 from a second IP exhaust the
    # username budget without exhausting either IP budget.
    for _ in range(3):
        assert client.post(
            "/api/v1/login", json={"username": ADMIN_USER, "password": "wrong-1"}
        ).status_code == 401
    other_ip = TestClient(app, client=("203.0.113.9", 5555))
    for _ in range(2):
        assert other_ip.post(
            "/api/v1/login", json={"username": ADMIN_USER, "password": "wrong-2"}
        ).status_code == 401

    # Sixth attempt for THIS username — from a third, untouched IP, with the
    # CORRECT password — is throttled.
    third_ip = TestClient(app, client=("203.0.113.10", 5555))
    r = third_ip.post(
        "/api/v1/login", json={"username": ADMIN_USER, "password": ADMIN_PASSWORD}
    )
    assert r.status_code == 429
    assert r.json()["error"] == {
        "code": "rate_limited", "message": "Too many requests", "details": {},
    }

    # A different username from the same IP is unaffected: the budget is
    # per-account, not global.
    create_user("fresh", "fresh-pass-123")
    r = third_ip.post(
        "/api/v1/login", json={"username": "fresh", "password": "fresh-pass-123"}
    )
    assert r.status_code == 200


def test_successful_login_clears_the_username_failure_budget(client):
    # Honest users are not locked out by someone else's failed guesses: a
    # successful login clears their counter. The later failures come from a
    # second IP so the per-IP budget (also 5 in conftest) stays out of the way.
    for _ in range(4):
        client.post("/api/v1/login", json={"username": ADMIN_USER, "password": "wrong-3"})
    assert login_headers(client, ADMIN_USER, ADMIN_PASSWORD)
    other_ip = TestClient(app, client=("203.0.113.11", 5555))
    for _ in range(4):
        # Without the clear-on-success these would 429 (4 old + 1 new >= 5).
        assert other_ip.post(
            "/api/v1/login", json={"username": ADMIN_USER, "password": "wrong-4"}
        ).status_code == 401


def test_token_round_trip():
    settings = get_settings()
    token = create_token("admin", settings, uid=7, role="admin")
    payload = decode_token(token, settings)
    assert payload["sub"] == "admin"
    assert payload["uid"] == 7
    assert payload["role"] == "admin"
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
