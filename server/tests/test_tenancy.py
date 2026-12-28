"""The B2 tenancy isolation matrix — the security deliverable of this phase.

Proves, per requirement:

1. User A cannot read/update/delete user B's meals — direct id access answers
   **404, never 403** (a 403 would leak that the record exists).
2. Every list/summary endpoint returns ONLY the requester's meals — list,
   daily summary (totals AND meal rows), weekly summary (totals AND averages).
3. A meal created as A never becomes visible to B.
4. **An admin can never see user data**: the admin's own /meals traffic is
   scoped to the admin's own meals like anyone else's; no admin endpoint
   returns another user's meal content or settings; and the admin route
   surface is ENUMERATED against an allowlist, so a future careless addition
   fails this suite loudly.
5. A non-admin hitting any /admin/* route gets 403 in the standard envelope.
6. A demoted admin loses admin powers immediately with an existing token.
"""

import pytest
from conftest import (
    ADMIN_PASSWORD,
    ADMIN_USER,
    create_user,
    login_headers,
    sample_meal,
    seed_meals,
    set_user_field,
    sync_conn,
)

from app import aggregate as agg

ALICE_PASS = "alice-pass-123"
BOB_PASS = "bob-pass-1234"
DAY = "2024-03-01"


@pytest.fixture
def tenants(client):
    """Two plain users + the bootstrap admin, each with meals on the same
    day, each authenticated through the real login endpoint."""
    alice_id = create_user("alice", ALICE_PASS)
    bob_id = create_user("bob", BOB_PASS)
    with sync_conn() as conn:
        admin = conn.execute(
            "SELECT id FROM users WHERE username = %s", (ADMIN_USER,)
        ).fetchone()
    seed_meals([sample_meal(date=DAY, meal_name="AliceSecret", calories=111)], owner_id=alice_id)
    seed_meals([sample_meal(date=DAY, meal_name="BobSecret", calories=999)], owner_id=bob_id)
    seed_meals([sample_meal(date=DAY, meal_name="AdminOwn", calories=50)], owner_id=admin["id"])
    return {
        "alice_id": alice_id,
        "bob_id": bob_id,
        "admin_id": admin["id"],
        "alice": login_headers(client, "alice", ALICE_PASS),
        "bob": login_headers(client, "bob", BOB_PASS),
        "admin": login_headers(client, ADMIN_USER, ADMIN_PASSWORD),
    }


def _meal_id_by_name(name: str) -> int:
    with sync_conn() as conn:
        return conn.execute(
            "SELECT id FROM meals WHERE meal_name = %s", (name,)
        ).fetchone()["id"]


# ---------------------------------------------------------------------------
# 1. Direct id access across tenants: 404, never 403.
# ---------------------------------------------------------------------------

def test_cross_tenant_get_is_404(client, tenants):
    r = client.get(f"/api/v1/meals/{_meal_id_by_name('BobSecret')}", headers=tenants["alice"])
    assert r.status_code == 404
    assert r.json()["error"] == {
        "code": "not_found", "message": "Meal not found", "details": {},
    }


def test_cross_tenant_update_is_404_and_changes_nothing(client, tenants):
    meal_id = _meal_id_by_name("BobSecret")
    r = client.put(
        f"/api/v1/meals/{meal_id}", headers=tenants["alice"], json={"calories": 1}
    )
    assert r.status_code == 404
    assert r.json()["error"]["code"] == "not_found"
    # Bob's row is untouched — read it back AS BOB.
    bob_view = client.get(f"/api/v1/meals/{meal_id}", headers=tenants["bob"])
    assert bob_view.status_code == 200
    assert bob_view.json()["calories"] == 999


def test_cross_tenant_delete_is_404_and_deletes_nothing(client, tenants):
    meal_id = _meal_id_by_name("BobSecret")
    r = client.delete(f"/api/v1/meals/{meal_id}", headers=tenants["alice"])
    assert r.status_code == 404
    assert client.get(f"/api/v1/meals/{meal_id}", headers=tenants["bob"]).status_code == 200


def test_owner_can_still_access_the_same_meal(client, tenants):
    # Sanity: the 404s above come from the tenancy filter, not from a broken id.
    meal_id = _meal_id_by_name("BobSecret")
    assert client.get(f"/api/v1/meals/{meal_id}", headers=tenants["bob"]).status_code == 200


# ---------------------------------------------------------------------------
# 2. Lists and summaries are scoped to the requester.
# ---------------------------------------------------------------------------

def test_list_returns_only_own_meals(client, tenants):
    for who, own, foreign in (("alice", "AliceSecret", "BobSecret"),
                              ("bob", "BobSecret", "AliceSecret")):
        body = client.get("/api/v1/meals?limit=100", headers=tenants[who]).json()
        names = [m["meal_name"] for m in body["items"]]
        assert names == [own]
        assert body["total"] == 1
        assert foreign not in names


def test_list_date_filter_is_scoped(client, tenants):
    body = client.get(f"/api/v1/meals?date={DAY}", headers=tenants["alice"]).json()
    assert body["total"] == 1
    assert body["items"][0]["meal_name"] == "AliceSecret"


def test_daily_summary_is_scoped(client, tenants):
    body = client.get(f"/api/v1/meals/summary/{DAY}", headers=tenants["alice"]).json()
    assert body["meal_count"] == 1
    assert body["total_calories"] == 111
    assert [m["meal_name"] for m in body["meals"]] == ["AliceSecret"]
    bob = client.get(f"/api/v1/meals/summary/{DAY}", headers=tenants["bob"]).json()
    assert bob["total_calories"] == 999


def test_weekly_summary_is_scoped(client, tenants):
    body = client.get(
        f"/api/v1/meals/summary/weekly?end={DAY}&days=7", headers=tenants["alice"]
    ).json()
    day = next(s for s in body["summaries"] if s["date"] == DAY)
    assert day["meal_count"] == 1
    assert day["total_calories"] == 111
    # The weekly average is 111/7 for alice — bob's 999 must not inflate it.
    assert body["averages"]["calories"] == round(111 / 7, 2)


# ---------------------------------------------------------------------------
# 3. Writes never cross tenants.
# ---------------------------------------------------------------------------

def test_created_meal_is_invisible_to_other_users(client, tenants):
    r = client.post(
        "/api/v1/meals", headers=tenants["alice"],
        json=sample_meal(meal_name="AliceNew", calories=10),
    )
    assert r.status_code == 201
    new_id = r.json()["id"]

    assert client.get(f"/api/v1/meals/{new_id}", headers=tenants["bob"]).status_code == 404
    bob_list = client.get("/api/v1/meals?limit=100", headers=tenants["bob"]).json()
    assert all(m["meal_name"] != "AliceNew" for m in bob_list["items"])
    # Attribution landed on alice's id.
    with sync_conn() as conn:
        row = conn.execute("SELECT user_id FROM meals WHERE id = %s", (new_id,)).fetchone()
    assert row["user_id"] == tenants["alice_id"]


# ---------------------------------------------------------------------------
# 4. The admin-never-sees-user-data invariant.
# ---------------------------------------------------------------------------

# The COMPLETE admin route surface, pinned. Any new /api/v1/admin route makes
# this test fail until it is reviewed and added here on purpose — that is the
# point: a careless "admin can fetch a user's meals" endpoint cannot slip in
# silently.
#
# B4 adds the shared-library surface deliberately (P6a: /admin/templates,
# aliased from the retired /admin/recipes for one release): these routes
# manage the GLOBAL (shared) template library only — every handler filters on
# `owner_id IS NULL`, so the admin cannot read or mutate any user's private
# template. A private id answers 404 exactly like a missing one. This is
# content the admin is MEANT to own; it is not user data.
EXPECTED_ADMIN_ROUTES = {
    ("GET", "/api/v1/admin/users"),
    ("POST", "/api/v1/admin/users"),
    ("POST", "/api/v1/admin/users/{user_id}/approve"),
    ("POST", "/api/v1/admin/users/{user_id}/suspend"),
    ("POST", "/api/v1/admin/users/{user_id}/reactivate"),
    ("POST", "/api/v1/admin/users/{user_id}/role"),
    ("POST", "/api/v1/admin/users/{user_id}/quota"),
    ("POST", "/api/v1/admin/users/{user_id}/password"),
    ("GET", "/api/v1/admin/audit-log"),
    ("GET", "/api/v1/admin/registration"),
    ("POST", "/api/v1/admin/registration"),
    # Outgoing mail: state, counts and an error class; a test to the admin only.
    ("GET", "/api/v1/admin/mail"),
    ("POST", "/api/v1/admin/mail/test"),
    # B4 shared-library surface, renamed to /admin/templates by P6a…
    ("GET", "/api/v1/admin/templates"),
    ("POST", "/api/v1/admin/templates"),
    ("PUT", "/api/v1/admin/templates/{template_id}"),
    ("DELETE", "/api/v1/admin/templates/{template_id}"),
    # …with the retired /admin/recipes paths aliased ON THE SAME HANDLERS for
    # one release (Deprecation header): still accounts/content-admin surface
    # only — owner_id IS NULL everywhere, never user data. Removal is tracked
    # by the compat matrix (docs/STACK.md §4).
    ("GET", "/api/v1/admin/recipes"),
    ("POST", "/api/v1/admin/recipes"),
    ("PUT", "/api/v1/admin/recipes/{template_id}"),
    ("DELETE", "/api/v1/admin/recipes/{template_id}"),
}


def _admin_routes():
    """The live admin route surface, straight from the generated OpenAPI spec
    (this FastAPI nests included routers under app.routes, and the spec is
    what clients can actually call — the right thing to pin)."""
    from app.main import app

    spec = app.openapi()
    return {
        (method.upper(), path)
        for path, ops in spec["paths"].items()
        for method in ops
        if path.startswith("/api/v1/admin")
    }


def test_admin_route_surface_is_exactly_the_account_management_allowlist():
    assert _admin_routes() == EXPECTED_ADMIN_ROUTES


def test_no_admin_route_can_address_user_content():
    # Structural guard on top of the allowlist: no admin path may even NAME a
    # user-data resource. An admin edits ACCOUNTS; meal/setting/food content
    # has no address under /admin at all. `/admin/templates` (and its
    # deprecated `/admin/recipes` alias) address the SHARED library (owner_id
    # IS NULL), never a user's private template.
    for _, path in _admin_routes():
        lowered = path.lower()
        assert "meal" not in lowered, path
        assert "setting" not in lowered, path
        assert "food" not in lowered, path


def test_admin_meals_endpoints_show_only_the_admins_own_data(client, tenants):
    # The admin uses the SAME /meals endpoints as everyone else and is scoped
    # exactly like everyone else — there is no privileged view.
    body = client.get("/api/v1/meals?limit=100", headers=tenants["admin"]).json()
    assert [m["meal_name"] for m in body["items"]] == ["AdminOwn"]

    for name in ("AliceSecret", "BobSecret"):
        meal_id = _meal_id_by_name(name)
        assert client.get(
            f"/api/v1/meals/{meal_id}", headers=tenants["admin"]
        ).status_code == 404
        assert client.put(
            f"/api/v1/meals/{meal_id}", headers=tenants["admin"], json={"calories": 1}
        ).status_code == 404
        assert client.delete(
            f"/api/v1/meals/{meal_id}", headers=tenants["admin"]
        ).status_code == 404
        # Still intact for the owner.
        owner = tenants["alice"] if name == "AliceSecret" else tenants["bob"]
        assert client.get(f"/api/v1/meals/{meal_id}", headers=owner).status_code == 200

    summary = client.get(f"/api/v1/meals/summary/{DAY}", headers=tenants["admin"]).json()
    assert summary["meal_count"] == 1
    assert summary["total_calories"] == 50


def test_admin_user_list_exposes_account_metadata_only(client, tenants):
    r = client.get("/api/v1/admin/users", headers=tenants["admin"])
    assert r.status_code == 200
    items = {i["username"]: i for i in r.json()["items"]}
    assert set(items) == {ADMIN_USER, "alice", "bob"}

    allowed_keys = {
        "id", "username", "email", "role", "status", "created_at",
        "approved_at", "suspended_at", "max_private_recipes", "meal_count",
        "setup", "email_verified",
    }
    for username, item in items.items():
        assert set(item) == allowed_keys, username
        # A non-content aggregate is allowed (and correct):
        assert item["meal_count"] == 1
    # No meal content, no names, no dates, no settings, no secrets anywhere.
    body = r.text
    for forbidden in ("AliceSecret", "BobSecret", "AdminOwn", "password_hash",
                      "pbkdf2", "calories", "notes", "preferences", DAY):
        assert forbidden not in body, forbidden


def test_admin_audit_log_contains_no_user_data(client, tenants):
    client.post(
        f"/api/v1/admin/users/{tenants['alice_id']}/suspend",
        headers=tenants["admin"], json={"reason": "testing"},
    )
    r = client.get("/api/v1/admin/audit-log", headers=tenants["admin"])
    assert r.status_code == 200
    body = r.text
    for forbidden in ("AliceSecret", "password_hash", "pbkdf2", "preferences"):
        assert forbidden not in body, forbidden


def test_admin_cannot_reach_user_settings(client, tenants):
    # B3: settings live ONLY under /api/v1/me/settings — no route addresses
    # another user's row, and the admin surface has none either. Foreign
    # shapes must 404, and the admin's own settings must never show alice's.
    assert client.get("/api/v1/settings", headers=tenants["admin"]).status_code == 404
    assert client.get(
        f"/api/v1/admin/users/{tenants['alice_id']}/settings", headers=tenants["admin"]
    ).status_code == 404

    marked = client.put(
        "/api/v1/me/settings", headers=tenants["alice"],
        json={"goals": {"calorie_goal": 4321}},
    )
    assert marked.status_code == 200
    admin_own = client.get("/api/v1/me/settings", headers=tenants["admin"])
    assert admin_own.status_code == 200
    assert "4321" not in admin_own.text


# ---------------------------------------------------------------------------
# 5. Non-admins are locked out of every admin route — 403 + standard envelope.
# ---------------------------------------------------------------------------

# (method, path, body) — one request per admin route, driven by the live
# route table so a new route is automatically probed (and the allowlist test
# above forces it to be reviewed at the same time).
_PROBE_BODY = {
    "/api/v1/admin/users/{user_id}/suspend": {"reason": "probe"},
    "/api/v1/admin/users/{user_id}/role": {"role": "user"},
    "/api/v1/admin/users/{user_id}/quota": {"max_private_recipes": 1},
    "/api/v1/admin/users/{user_id}/password": {"password": "probe-pass-123"},
    "/api/v1/admin/users": None,  # GET needs no body; POST below is special-cased
    "/api/v1/admin/templates": None,  # GET needs no body; POST below is special-cased
    "/api/v1/admin/recipes": None,  # deprecated alias (same handlers)
    "/api/v1/admin/templates/{template_id}": {"name": "probe"},
    "/api/v1/admin/recipes/{template_id}": {"name": "probe"},
}
_PROBE_TEMPLATE_CREATE = {
    "name": "probe",
    "servings": 1,
    "ingredients": [{"food_id": 1, "grams": 100}],
}


def test_non_admin_gets_403_on_every_admin_route(client, tenants):
    alice = tenants["alice"]
    for method, path in sorted(_admin_routes()):
        url = (
            path.replace("{user_id}", str(tenants["bob_id"]))
            .replace("{template_id}", "1")
        )
        body = _PROBE_BODY.get(path)
        if method == "POST" and path == "/api/v1/admin/users":
            body = {"username": "probe1", "password": "probe-pass-123"}
        elif method == "POST" and path in (
            "/api/v1/admin/templates", "/api/v1/admin/recipes"
        ):
            body = _PROBE_TEMPLATE_CREATE
        request = getattr(client, method.lower())
        send_body = method in ("POST", "PUT") and body is not None
        r = request(url, headers=alice, json=body) if send_body else request(
            url, headers=alice
        )
        assert r.status_code == 403, f"{method} {path} -> {r.status_code}"
        assert r.json()["error"] == {
            "code": "forbidden", "message": "Admin access required", "details": {},
        }, f"{method} {path}"
        assert "pbkdf2" not in r.text and "password_hash" not in r.text


# ---------------------------------------------------------------------------
# 6. Demotion takes effect on the very next request (existing token).
# ---------------------------------------------------------------------------

def test_demoted_admin_loses_admin_access_immediately(client, tenants):
    create_user("deputy", "deputy-pass-123", role="admin")
    deputy = login_headers(client, "deputy", "deputy-pass-123")
    assert client.get("/api/v1/admin/users", headers=deputy).status_code == 200

    set_user_field("deputy", role="user")

    r = client.get("/api/v1/admin/users", headers=deputy)
    assert r.status_code == 403
    assert r.json()["error"]["code"] == "forbidden"
    # The token still works for the user's own data — only the admin power
    # is gone.
    assert client.get("/api/v1/meals", headers=deputy).status_code == 200


def test_suspended_admin_loses_everything_immediately(client, tenants):
    create_user("deputy2", "deputy2-pass-12", role="admin")
    deputy = login_headers(client, "deputy2", "deputy2-pass-12")
    assert client.get("/api/v1/admin/users", headers=deputy).status_code == 200
    set_user_field("deputy2", status="suspended")
    assert client.get("/api/v1/admin/users", headers=deputy).status_code == 401
    assert client.get("/api/v1/meals", headers=deputy).status_code == 401


# ---------------------------------------------------------------------------
# Cross-tenant probing of ids must not behave differently from missing ids.
# ---------------------------------------------------------------------------

def test_foreign_id_and_missing_id_are_indistinguishable(client, tenants):
    foreign = client.get(
        f"/api/v1/meals/{_meal_id_by_name('BobSecret')}", headers=tenants["alice"]
    )
    missing = client.get("/api/v1/meals/999999999", headers=tenants["alice"])
    assert foreign.status_code == missing.status_code == 404
    assert foreign.json() == missing.json()


def test_meal_wire_shape_never_contains_user_id(client, tenants):
    for who in ("alice", "bob", "admin"):
        body = client.get("/api/v1/meals", headers=tenants[who]).json()
        for meal in body["items"]:
            assert "user_id" not in meal
    r = client.post(
        "/api/v1/meals", headers=tenants["alice"], json=sample_meal(meal_name="ShapeProbe")
    )
    assert "user_id" not in r.json()


def test_daily_summary_helper_still_derives_meal_type(client, tenants):
    # Guard the derived column survives scoping unchanged (contract stability).
    body = client.get(f"/api/v1/meals/summary/{DAY}", headers=tenants["alice"]).json()
    assert body["meals"][0]["meal_type"] == agg.meal_type_for_time("12:30")
