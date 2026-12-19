"""Recipes (B4): private/shared meal templates.

Covers the behaviour the API promises:

* macros computed from `foods` (multi-ingredient, servings scaling, NULL food
  macros, 2-dp rounding);
* tenant isolation — A sees own private + global, never B's, and a foreign id
  is a byte-identical 404 for GET/PUT/DELETE;
* the admin global library — only owner_id IS NULL rows are reachable, a
  private recipe id is a 404, and every global change is audited;
* the private-recipe quota, including the per-user override and a lowered
  override not deleting rows;
* validation of foods, grams, servings, ingredient counts, name and
  description.
"""

import pathlib
import re

import pytest
from conftest import (
    ADMIN_PASSWORD,
    ADMIN_USER,
    DB_SCHEMA,
    TEST_DATABASE_URL,
    create_user,
    login_headers,
    seed_foods,
    strict_json,
    sync_conn,
)

from app import aggregate as agg
from app import off_rules
from app import recipes as domain
from app.routers import recipes as recipes_router

API = "/api/v1/recipes"
ADMIN_API = "/api/v1/admin/recipes"

ALICE_PASS = "alice-pass-123"
BOB_PASS = "bob-pass-1234"


def _recipe(food_ids, *, name="Test Recipe", description="desc", servings=2,
            ingredients=None):
    return {
        "name": name,
        "description": description,
        "servings": servings,
        "ingredients": ingredients if ingredients is not None else [
            {"food_id": food_ids[0], "grams": 150},
            {"food_id": food_ids[1], "grams": 50},
        ],
    }


def _macros(**over):
    base = {"calories": 0.0, "protein": 0.0, "carbs": 0.0, "fat": 0.0}
    base.update(over)
    return base


@pytest.fixture
def food_ids():
    """Chicken (100/10/20/5 per 100 g), oil (200/0/0/20), and water with NULL
    macros. Ids are returned in that order."""
    return seed_foods([
        {"fdc_id": 101, "description": "Chicken breast", "calories": 100,
         "protein": 10, "carbs": 20, "fat": 5},
        {"fdc_id": 102, "description": "Olive oil", "calories": 200,
         "protein": 0, "carbs": 0, "fat": 20},
        {"fdc_id": 103, "description": "Water", "calories": None,
         "protein": None, "carbs": None, "fat": None},
    ])


@pytest.fixture
def people(client):
    alice_id = create_user("alice", ALICE_PASS)
    bob_id = create_user("bob", BOB_PASS)
    with sync_conn() as conn:
        admin_id = conn.execute(
            "SELECT id FROM users WHERE username = %s", (ADMIN_USER,)
        ).fetchone()["id"]
    return {
        "alice_id": alice_id,
        "bob_id": bob_id,
        "admin_id": admin_id,
        "alice": login_headers(client, "alice", ALICE_PASS),
        "bob": login_headers(client, "bob", BOB_PASS),
        "admin": login_headers(client, ADMIN_USER, ADMIN_PASSWORD),
    }


def _create(client, headers, body, status=201):
    r = client.post(API, headers=headers, json=body)
    assert r.status_code == status, r.text
    return r.json()


def _create_global(client, admin, body, status=201):
    r = client.post(ADMIN_API, headers=admin, json=body)
    assert r.status_code == status, r.text
    return r.json()


def _set_quota(client, admin, user_id, value):
    r = client.post(
        f"/api/v1/admin/users/{user_id}/quota",
        headers=admin,
        json={"max_private_recipes": value},
    )
    assert r.status_code == 200, r.text


# ---------------------------------------------------------------------------
# Macro computation
# ---------------------------------------------------------------------------


def test_create_private_recipe_computes_totals_and_per_serving(client, people, food_ids):
    body = _create(client, people["alice"], _recipe(food_ids))

    # 150 g chicken + 50 g oil, divided into 2 servings.
    assert body["is_global"] is False
    assert [i["position"] for i in body["ingredients"]] == [0, 1]
    assert body["totals"] == _macros(
        calories=250.0, protein=15.0, carbs=30.0, fat=17.5
    )
    assert body["per_serving"] == _macros(
        calories=125.0, protein=7.5, carbs=15.0, fat=8.75
    )
    # Persisted ownership/attribution is the caller; no owner leaks on the wire.
    assert "owner_id" not in body and "user_id" not in body
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT owner_id, created_by FROM recipes WHERE id = %s", (body["id"],)
        ).fetchone()
    assert row["owner_id"] == people["alice_id"]
    assert row["created_by"] == people["alice_id"]


def test_ingredients_carry_per_100g_and_contribution_macros(client, people, food_ids):
    """A client edit screen gets everything it needs without an N+1
    `/foods/{id}` fetch: per-ingredient `per_100g` plus this line's `macros`."""
    body = _create(client, people["alice"], _recipe(food_ids))
    chicken, oil = body["ingredients"]
    assert chicken["per_100g"] == _macros(
        calories=100.0, protein=10.0, carbs=20.0, fat=5.0
    )
    # 150 g of chicken → 1.5× the per-100g values.
    assert chicken["macros"] == _macros(
        calories=150.0, protein=15.0, carbs=30.0, fat=7.5
    )
    assert oil["per_100g"] == _macros(
        calories=200.0, protein=0.0, carbs=0.0, fat=20.0
    )
    # 50 g of oil → 0.5×.
    assert oil["macros"] == _macros(
        calories=100.0, protein=0.0, carbs=0.0, fat=10.0
    )
    # The per-line contributions add up to the recipe totals.
    for field in ("calories", "protein", "carbs", "fat"):
        assert round(chicken["macros"][field] + oil["macros"][field], 2) == (
            body["totals"][field]
        )


def test_ingredient_display_name_follows_the_survivor_rule(client, auth, people):
    """The ingredient `food_description` must resolve with the SAME
    deterministic display rule as the (now retired — 0008) foods_legacy view
    and the 0007 downgrade backfill: prefer 'en', else lowest lang. That rule
    exists today in the fragment `off_rules.legacy_display_order_sql` plus
    its immutable migration copies (0007's view LATERAL/_display_text_subquery
    /ix_food_texts_display_pick, recreated verbatim by 0008's downgrade);
    this is the behaviour pin for the recipes.py copy — if it drifts, recipe
    lines would silently display a different text than search/detail show for
    one product. P3b re-pin: the old cross-check read the view; the view is
    gone, so the SQL side runs the FRAGMENT against food_texts (the exact
    subquery shape recipes.py embeds), and the wire side cross-checks the
    P2 detail endpoint — which resolves through the per-user chain but must
    land on the same row for these products (an 'en' caller on an
    en-present product: tier 0; on an en-less product: lowest real lang)."""
    # seed_foods returns one id per TEXT row; the two distinct products keep
    # first-appearance order (multi was seeded first).
    multi, no_en = dict.fromkeys(seed_foods([
        # en inserted LAST: insertion order must not beat the rule.
        {"fdc_id": 730001, "description": "Zupa pomidorowa", "language": "pl",
         "calories": 40.0},
        {"fdc_id": 730001, "description": "Korma curry", "language": "de",
         "calories": 40.0},
        {"fdc_id": 730001, "description": "Tomato soup", "calories": 40.0},
        # No English text at all: the lowest lang ('de' < 'pl') wins.
        {"fdc_id": 730002, "description": "Kefir, zwykły", "language": "pl",
         "calories": 60.0},
        {"fdc_id": 730002, "description": "Kefir, classic", "language": "de",
         "calories": 60.0},
    ]))
    assert multi != no_en
    body = _create(client, people["alice"], _recipe(
        [multi, no_en], servings=1,
        ingredients=[{"food_id": multi, "grams": 100},
                     {"food_id": no_en, "grams": 100}],
    ))
    assert [i["food_description"] for i in body["ingredients"]] == [
        "Tomato soup",     # 'en' preferred despite being inserted last
        "Kefir, classic",  # fallback: lowest lang, deterministic
    ]
    # Cross-check against the surviving rule text: the same fragment
    # evaluated in SQL must agree on the same two texts — recipe lines,
    # search and detail never disagree.
    with sync_conn() as conn:
        picked = {}
        for fid in (multi, no_en):
            row = conn.execute(
                "SELECT t.name FROM food_texts t"
                " WHERE t.food_id = %s"
                f"   ORDER BY {off_rules.legacy_display_order_sql('t')} LIMIT 1",
                (fid,),
            ).fetchone()
            picked[fid] = row["name"]
    assert picked == {multi: "Tomato soup", no_en: "Kefir, classic"}
    # …and the P2 wire path shows the same display for an 'en' request.
    assert client.get(f"/api/v1/foods/{multi}", headers=auth).json()[
        "description"] == "Tomato soup"
    assert client.get(f"/api/v1/foods/{no_en}", headers=auth).json()[
        "description"] == "Kefir, classic"


def test_per_serving_divides_unrounded_raw_total():
    """Pin the documented choice: `per_serving = round(raw_total / servings)`.

    raw 125.2215 / 4 = 31.305375 → 31.31. Rounding the total FIRST would give
    125.22 / 4 = 31.305 → 31.30 (Python binary float), so this distinguishes
    the two rules on an edge case.
    """
    rows = [{"grams": 100, "calories": 125.2215, "protein": 0,
             "carbs": 0, "fat": 0}]
    totals, per_serving = domain._macros(rows, 4)
    assert totals["calories"] == 125.22
    assert per_serving["calories"] == 31.31


def test_null_food_macros_count_as_zero(client, people, food_ids):
    body = _create(
        client,
        people["alice"],
        _recipe(food_ids, servings=1,
                ingredients=[{"food_id": food_ids[2], "grams": 250}]),
    )
    assert body["totals"] == _macros()
    assert body["per_serving"] == _macros()


def test_per_serving_scales_with_servings(client, people, food_ids):
    two = _create(client, people["alice"], _recipe(food_ids, servings=2))
    four = _create(client, people["alice"], _recipe(food_ids, servings=4))
    assert two["totals"] == four["totals"]  # same ingredients
    assert four["per_serving"]["calories"] == two["totals"]["calories"] / 4
    assert four["per_serving"]["fat"] == round(two["totals"]["fat"] / 4, 2)


def test_macros_are_rounded_to_two_decimals(client, people):
    [food_id] = seed_foods([{
        "fdc_id": 104, "description": "Odd values",
        "calories": 33.333, "protein": 1.111, "carbs": 2.222, "fat": 3.333,
    }])
    body = _create(
        client,
        people["alice"],
        _recipe([food_id], servings=3,
                ingredients=[{"food_id": food_id, "grams": 50}]),
    )
    # 33.333 * 50 / 100 = 16.6665 → 16.67; /3 = 5.5555 → 5.56.
    assert body["totals"] == _macros(
        calories=16.67, protein=0.56, carbs=1.11, fat=1.67
    )
    assert body["per_serving"] == _macros(
        calories=5.56, protein=0.19, carbs=0.37, fat=0.56
    )


# ---------------------------------------------------------------------------
# Visibility and tenant isolation
# ---------------------------------------------------------------------------


def test_list_is_own_private_plus_global_never_other_users(client, people, food_ids):
    alice_private = _create(client, people["alice"], _recipe(food_ids, name="Alice private"))
    bob_private = _create(client, people["bob"], _recipe(food_ids, name="Bob private"))
    shared = _create_global(client, people["admin"], _recipe(food_ids, name="Shared"))

    def names(headers):
        body = client.get(API, headers=headers).json()
        return {item["name"] for item in body["items"]}

    assert names(people["alice"]) == {"Alice private", "Shared"}
    assert names(people["bob"]) == {"Bob private", "Shared"}
    assert names(people["admin"]) == {"Shared"}
    assert alice_private["id"] != bob_private["id"] != shared["id"]


def test_list_scope_private_and_global(client, people, food_ids):
    alice_private = _create(client, people["alice"], _recipe(food_ids, name="Alice private"))
    _create(client, people["bob"], _recipe(food_ids, name="Bob private"))
    shared = _create_global(client, people["admin"], _recipe(food_ids, name="Shared"))

    private = client.get(API, headers=people["alice"], params={"scope": "private"}).json()
    assert [i["id"] for i in private["items"]] == [alice_private["id"]]
    assert private["total"] == 1

    glob = client.get(API, headers=people["alice"], params={"scope": "global"}).json()
    assert [i["id"] for i in glob["items"]] == [shared["id"]]
    assert glob["total"] == 1

    everything = client.get(
        API, headers=people["alice"], params={"scope": "all", "limit": 100}
    ).json()
    assert {i["id"] for i in everything["items"]} == {
        alice_private["id"], shared["id"],
    }
    assert everything["total"] == 2


def test_list_scope_cannot_address_another_users_private_recipes(client, people, food_ids):
    _create(client, people["alice"], _recipe(food_ids, name="Alice private"))
    bob_private = _create(client, people["bob"], _recipe(food_ids, name="Bob private"))
    for scope in ("private", "global", "all"):
        body = client.get(API, headers=people["alice"], params={"scope": scope}).json()
        assert bob_private["id"] not in {i["id"] for i in body["items"]}


def test_list_name_search_is_case_and_accent_insensitive(client, people, food_ids):
    _create(client, people["alice"], _recipe(food_ids, name="Mięso mielone"))
    _create(client, people["alice"], _recipe(food_ids, name="Chicken soup"))
    shared = _create_global(client, people["admin"], _recipe(food_ids, name="MIESO pieczeń"))

    def names(**params):
        body = client.get(API, headers=people["alice"], params=params).json()
        assert body["total"] == len(body["items"])
        return {i["name"] for i in body["items"]}

    assert names(q="mieso") == {"Mięso mielone", "MIESO pieczeń"}
    assert names(q="MIĘSO") == {"Mięso mielone", "MIESO pieczeń"}
    assert names(q="chicken") == {"Chicken soup"}
    # The search also respects scope.
    assert names(q="mieso", scope="private") == {"Mięso mielone"}
    assert names(q="mieso", scope="global") == {"MIESO pieczeń"}
    assert shared["is_global"] is True
    # A term with no match is an empty, correctly-paginated page.
    empty = client.get(API, headers=people["alice"], params={"q": "zzz"}).json()
    assert empty["total"] == 0 and empty["items"] == []
    assert empty["pagination"]["total_pages"] == 0


def test_list_search_pagination_counts_the_filtered_set(client, people, food_ids):
    for i in range(3):
        _create(client, people["alice"], _recipe(food_ids, name=f"Soup {i}"))
    _create(client, people["alice"], _recipe(food_ids, name="Stew"))
    body = client.get(
        API, headers=people["alice"], params={"q": "soup", "page": 2, "limit": 2}
    ).json()
    assert body["total"] == 3
    assert len(body["items"]) == 1
    assert body["pagination"] == {
        "page": 2, "limit": 2, "total": 3, "total_pages": 2,
        "has_next": False, "has_prev": True,
    }


def test_invalid_scope_is_a_clean_4xx(client, people):
    r = client.get(API, headers=people["alice"], params={"scope": "everything"})
    assert r.status_code == 422, r.text
    err = r.json()["error"]
    assert err["code"] == "validation_error"
    assert err["details"]


def test_list_rejects_nul_in_q_with_a_422(client, people):
    """Postgres `text` cannot hold a NUL, so the search term must die at the
    boundary (422) rather than reach the `fold(%s)` query as a driver DataError
    (500)."""
    r = client.get(API, headers=people["alice"], params={"q": "bad\x00term"})
    assert r.status_code == 422, r.text
    err = r.json()["error"]
    assert err["code"] == "validation_error"
    assert err["details"]


def test_cross_tenant_access_is_404_and_byte_identical_to_missing(client, people, food_ids):
    bob_recipe = _create(client, people["bob"], _recipe(food_ids, name="Bob secret"))
    foreign = f"{API}/{bob_recipe['id']}"
    missing = f"{API}/999999999"

    alice = people["alice"]
    foreign_get = client.get(foreign, headers=alice)
    missing_get = client.get(missing, headers=alice)
    assert foreign_get.status_code == missing_get.status_code == 404
    assert foreign_get.json() == missing_get.json()

    foreign_put = client.put(foreign, headers=alice, json={"name": "hijack"})
    missing_put = client.put(missing, headers=alice, json={"name": "hijack"})
    assert foreign_put.status_code == missing_put.status_code == 404
    assert foreign_put.json() == missing_put.json()

    foreign_del = client.delete(foreign, headers=alice)
    missing_del = client.delete(missing, headers=alice)
    assert foreign_del.status_code == missing_del.status_code == 404
    assert foreign_del.json() == missing_del.json()

    # Bob's recipe is untouched and still readable by Bob.
    bob_view = client.get(foreign, headers=people["bob"])
    assert bob_view.status_code == 200
    assert bob_view.json()["name"] == "Bob secret"


def test_cannot_modify_a_global_recipe_through_the_user_surface(client, people, food_ids):
    shared = _create_global(client, people["admin"], _recipe(food_ids, name="Shared"))
    url = f"{API}/{shared['id']}"
    # Readable by all authenticated users…
    assert client.get(url, headers=people["alice"]).status_code == 200
    # …but only the admin library can change it.
    assert client.put(url, headers=people["alice"], json={"name": "nope"}).status_code == 404
    assert client.delete(url, headers=people["alice"]).status_code == 404
    assert client.get(url, headers=people["alice"]).json()["name"] == "Shared"


def test_owner_can_update_and_delete_own_private_recipe(client, people, food_ids):
    created = _create(client, people["alice"], _recipe(food_ids, name="Before"))
    url = f"{API}/{created['id']}"

    updated = client.put(
        url,
        headers=people["alice"],
        json={
            "name": "After",
            "servings": 1,
            "ingredients": [{"food_id": food_ids[1], "grams": 100}],
        },
    )
    assert updated.status_code == 200, updated.text
    body = updated.json()
    assert body["name"] == "After"
    assert len(body["ingredients"]) == 1
    assert body["ingredients"][0]["food_id"] == food_ids[1]
    assert body["ingredients"][0]["grams"] == 100.0
    assert body["ingredients"][0]["position"] == 0
    # 100 g oil at 200 kcal/100 g, one serving.
    assert body["totals"]["calories"] == 200.0
    assert body["per_serving"]["calories"] == 200.0

    assert client.delete(url, headers=people["alice"]).status_code == 204
    assert client.get(url, headers=people["alice"]).status_code == 404


def test_empty_update_is_a_no_op(client, people, food_ids):
    created = _create(client, people["alice"], _recipe(food_ids, name="Steady"))
    r = client.put(f"{API}/{created['id']}", headers=people["alice"], json={})
    assert r.status_code == 200
    assert r.json()["name"] == "Steady"
    assert r.json()["totals"] == created["totals"]


# ---------------------------------------------------------------------------
# Admin global library
# ---------------------------------------------------------------------------


def test_admin_global_mutations_are_audited(client, people, food_ids):
    shared = _create_global(
        client, people["admin"], _recipe(food_ids, name="Shared soup")
    )
    r = client.put(
        f"{ADMIN_API}/{shared['id']}",
        headers=people["admin"],
        json={"name": "Shared soup v2"},
    )
    assert r.status_code == 200, r.text
    assert client.delete(f"{ADMIN_API}/{shared['id']}", headers=people["admin"]).status_code == 204

    with sync_conn() as conn:
        rows = conn.execute(
            "SELECT actor_user_id, action, target_user_id, detail"
            " FROM admin_audit_log ORDER BY id"
        ).fetchall()
    assert [r["action"] for r in rows] == [
        "recipe.create", "recipe.update", "recipe.delete",
    ]
    assert all(r["actor_user_id"] == people["admin_id"] for r in rows)
    assert all(r["target_user_id"] is None for r in rows)  # no target user
    assert f"recipe_id={shared['id']}" in rows[0]["detail"]
    assert "Shared soup" in rows[0]["detail"]


def test_admin_cannot_reach_any_private_recipe(client, people, food_ids):
    private = _create(client, people["alice"], _recipe(food_ids, name="Alice private"))
    private_url = f"/api/v1/recipes/{private['id']}"
    admin_url = f"{ADMIN_API}/{private['id']}"

    # The admin's user-surface view does not include another user's recipe.
    assert client.get(private_url, headers=people["admin"]).status_code == 404
    # The admin library cannot address it either: 404, not a forbidden mutation.
    assert client.put(admin_url, headers=people["admin"], json={"name": "x"}).status_code == 404
    assert client.delete(admin_url, headers=people["admin"]).status_code == 404
    # The admin's global list never includes it.
    listing = client.get(ADMIN_API, headers=people["admin"]).json()
    assert all(item["id"] != private["id"] for item in listing["items"])
    # Still intact for its owner.
    assert client.get(private_url, headers=people["alice"]).json()["name"] == "Alice private"


def test_admin_list_is_global_only(client, people, food_ids):
    _create(client, people["alice"], _recipe(food_ids, name="Private"))
    _create_global(client, people["admin"], _recipe(food_ids, name="Global"))
    body = client.get(ADMIN_API, headers=people["admin"]).json()
    assert [item["name"] for item in body["items"]] == ["Global"]
    assert body["items"][0]["is_global"] is True


def test_admin_noop_update_writes_no_audit_row(client, people, food_ids):
    """An empty PUT changes nothing: no recipe mutation and, crucially, no
    audit row claiming one happened."""
    shared = _create_global(client, people["admin"], _recipe(food_ids, name="Steady"))

    def recipe_audits():
        with sync_conn() as conn:
            return conn.execute(
                "SELECT action, detail FROM admin_audit_log"
                " WHERE action LIKE 'recipe.%' ORDER BY id"
            ).fetchall()

    before = recipe_audits()
    r = client.put(f"{ADMIN_API}/{shared['id']}", headers=people["admin"], json={})
    assert r.status_code == 200, r.text
    assert r.json()["updated_at"] == shared["updated_at"]
    assert recipe_audits() == before


def test_scope_widening_query_params_do_not_widen_visibility(client, people, food_ids):
    """Unknown query parameters (`user_id`, `owner`, `all`, …) are ignored: a
    caller can never address another tenant's private recipe by naming it."""
    alice_private = _create(client, people["alice"], _recipe(food_ids, name="Alice private"))
    bob_private = _create(client, people["bob"], _recipe(food_ids, name="Bob private"))
    shared = _create_global(client, people["admin"], _recipe(food_ids, name="Shared"))

    normal = client.get(API, headers=people["alice"], params={"limit": 100}).json()
    widened = client.get(
        API,
        headers=people["alice"],
        params={
            "limit": 100,
            "user_id": people["bob_id"],
            "owner": people["bob_id"],
            "owner_id": people["bob_id"],
            "all": "true",
        },
    ).json()
    assert [item["id"] for item in widened["items"]] == [
        item["id"] for item in normal["items"]
    ]
    assert {item["id"] for item in widened["items"]} == {
        alice_private["id"], shared["id"],
    }
    assert bob_private["id"] not in {item["id"] for item in widened["items"]}

    admin_widened = client.get(
        ADMIN_API,
        headers=people["admin"],
        params={"limit": 100, "user_id": people["bob_id"], "owner": people["bob_id"]},
    ).json()
    assert all(item["is_global"] for item in admin_widened["items"])
    assert bob_private["id"] not in {item["id"] for item in admin_widened["items"]}


def test_recipe_route_surface_has_no_scope_widening_parameter():
    """Structural guard: no recipe operation may grow a query parameter that
    selects another owner/tenant (e.g. `user_id`, `owner`). The allowed query
    parameters are pagination (`page`, `limit`) and the B5 list ergonomics
    (`scope`, `q`) — neither can address another tenant. Ids are path-only."""
    from app.main import app

    spec = app.openapi()
    permitted = {"page", "limit", "scope", "q"}
    for path, operations in spec["paths"].items():
        if "recipe" not in path.lower():
            continue
        for method, operation in operations.items():
            for param in operation.get("parameters", []):
                if param["in"] == "query":
                    assert param["name"] in permitted, (method, path, param["name"])
                elif param["in"] == "path":
                    assert param["name"] == "recipe_id", (method, path, param["name"])
                else:
                    # The bearer token dependency adds an `Authorization` header.
                    assert param["in"] == "header", (method, path, param)
                    assert param["name"] == "authorization", (method, path, param["name"])


def test_admin_unknown_food_is_a_clean_4xx_and_writes_nothing(client, people, food_ids):
    """The admin create path validates referenced foods too — a bad id is a
    clean `invalid_food`, not an FK 500, and nothing (recipe or audit) is
    written."""
    r = client.post(
        ADMIN_API,
        headers=people["admin"],
        json=_recipe(food_ids, name="Bad", ingredients=[{"food_id": 987654, "grams": 10}]),
    )
    assert r.status_code == 422, r.text
    err = r.json()["error"]
    assert err["code"] == "invalid_food"
    assert err["details"]["food_ids"] == [987654]
    with sync_conn() as conn:
        assert conn.execute("SELECT COUNT(*) AS c FROM recipes").fetchone()["c"] == 0
        assert conn.execute(
            "SELECT COUNT(*) AS c FROM admin_audit_log WHERE action LIKE 'recipe.%'"
        ).fetchone()["c"] == 0


# ---------------------------------------------------------------------------
# Quota
# ---------------------------------------------------------------------------


def test_quota_enforced_and_raised_lowered_by_override(client, people, food_ids):
    _set_quota(client, people["admin"], people["alice_id"], 2)
    _create(client, people["alice"], _recipe(food_ids, name="r1"))
    _create(client, people["alice"], _recipe(food_ids, name="r2"))

    blocked = client.post(API, headers=people["alice"], json=_recipe(food_ids, name="r3"))
    assert blocked.status_code == 409, blocked.text
    err = blocked.json()["error"]
    assert err["code"] == "quota_exceeded"
    assert err["details"] == {"limit": 2}

    # Raising the per-user override lifts it.
    _set_quota(client, people["admin"], people["alice_id"], 3)
    _create(client, people["alice"], _recipe(food_ids, name="r3"))

    # Lowering it below the current count does NOT delete rows; it only blocks
    # further creates.
    _set_quota(client, people["admin"], people["alice_id"], 1)
    body = client.get(API, headers=people["alice"]).json()
    assert body["total"] == 3
    blocked_again = client.post(
        API, headers=people["alice"], json=_recipe(food_ids, name="r4")
    )
    assert blocked_again.status_code == 409
    assert blocked_again.json()["error"]["details"] == {"limit": 1}


def test_default_quota_applies_without_an_override(client, people, food_ids, monkeypatch):
    monkeypatch.setattr(
        recipes_router, "get_settings", lambda: type("S", (), {"max_private_recipes_default": 1})()
    )
    _create(client, people["alice"], _recipe(food_ids, name="only"))
    r = client.post(API, headers=people["alice"], json=_recipe(food_ids, name="extra"))
    assert r.status_code == 409
    assert r.json()["error"]["details"] == {"limit": 1}


def test_global_recipes_do_not_count_toward_a_users_quota(client, people, food_ids):
    _set_quota(client, people["admin"], people["alice_id"], 1)
    _create_global(client, people["admin"], _recipe(food_ids, name="g1"))
    _create_global(client, people["admin"], _recipe(food_ids, name="g2"))
    _create(client, people["alice"], _recipe(food_ids, name="private"))
    # Alice still has her full private budget: the globals are not hers.
    body = client.get(API, headers=people["alice"]).json()
    assert body["total"] == 3
    assert client.post(
        API, headers=people["alice"], json=_recipe(food_ids, name="blocked")
    ).status_code == 409


# ---------------------------------------------------------------------------
# Validation
# ---------------------------------------------------------------------------


def _post_invalid(client, headers, body):
    r = client.post(API, headers=headers, json=body)
    assert r.status_code == 422, r.text
    return r.json()["error"]


def test_unknown_food_is_a_clean_4xx_not_a_500(client, people, food_ids):
    err = _post_invalid(client, people["alice"], _recipe(
        food_ids, ingredients=[{"food_id": 987654, "grams": 100}]
    ))
    assert err["code"] == "invalid_food"
    assert err["details"]["food_ids"] == [987654]
    assert "psycopg" not in str(err).lower() and "foreign key" not in str(err).lower()


def test_unknown_food_on_update_is_a_clean_4xx(client, people, food_ids):
    created = _create(client, people["alice"], _recipe(food_ids))
    r = client.put(
        f"{API}/{created['id']}",
        headers=people["alice"],
        json={"ingredients": [{"food_id": 987654, "grams": 10}]},
    )
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "invalid_food"
    # The original ingredient list survives a rejected update.
    after = client.get(f"{API}/{created['id']}", headers=people["alice"]).json()
    assert len(after["ingredients"]) == 2


@pytest.mark.parametrize("grams", [0, -1, 100_000.5, 1_000_000])
def test_ingredient_grams_bounds(client, people, food_ids, grams):
    err = _post_invalid(client, people["alice"], _recipe(
        food_ids, ingredients=[{"food_id": food_ids[0], "grams": grams}]
    ))
    assert err["code"] == "validation_error"
    assert any(e["loc"][-1] == "grams" for e in err["details"]["errors"])


@pytest.mark.parametrize("servings", [0, -2, 1000.5, 1_000_000])
def test_servings_bounds(client, people, food_ids, servings):
    err = _post_invalid(
        client, people["alice"], _recipe(food_ids, servings=servings)
    )
    assert err["code"] == "validation_error"
    assert any(e["loc"][-1] == "servings" for e in err["details"]["errors"])


@pytest.mark.parametrize("ingredients", [[], [{"food_id": 1, "grams": 1}] * 101])
def test_ingredient_count_bounds(client, people, food_ids, ingredients):
    err = _post_invalid(
        client, people["alice"], _recipe(food_ids, ingredients=ingredients)
    )
    assert err["code"] == "validation_error"
    assert any(e["loc"][-1] == "ingredients" for e in err["details"]["errors"])


def test_name_must_be_non_empty_and_bounded(client, people, food_ids):
    for name in ("", "   ", "x" * 201):
        err = _post_invalid(client, people["alice"], _recipe(food_ids, name=name))
        assert err["code"] == "validation_error"
        assert any(e["loc"][-1] == "name" for e in err["details"]["errors"])


def test_description_is_bounded(client, people, food_ids):
    err = _post_invalid(
        client, people["alice"], _recipe(food_ids, description="x" * 2001)
    )
    assert err["code"] == "validation_error"
    assert any(e["loc"][-1] == "description" for e in err["details"]["errors"])


def test_update_rejects_explicit_null_for_required_fields(client, people, food_ids):
    created = _create(client, people["alice"], _recipe(food_ids))
    for field in ("name", "servings", "ingredients"):
        r = client.put(
            f"{API}/{created['id']}", headers=people["alice"], json={field: None}
        )
        assert r.status_code == 422, (field, r.text)
    # description CAN be explicitly cleared.
    r = client.put(
        f"{API}/{created['id']}", headers=people["alice"], json={"description": None}
    )
    assert r.status_code == 200
    assert r.json()["description"] is None


@pytest.mark.parametrize("field", ["name", "description"])
def test_nul_bytes_are_rejected_on_create_and_update(client, people, food_ids, field):
    err = _post_invalid(client, people["alice"], _recipe(food_ids, **{field: "bad\x00value"}))
    assert err["code"] == "validation_error"
    assert any(e["loc"][-1] == field for e in err["details"]["errors"])

    created = _create(client, people["alice"], _recipe(food_ids))
    r = client.put(
        f"{API}/{created['id']}", headers=people["alice"], json={field: "bad\x00value"}
    )
    assert r.status_code == 422, r.text
    assert r.json()["error"]["code"] == "validation_error"
    assert any(e["loc"][-1] == field for e in r.json()["error"]["details"]["errors"])
    # The stored recipe (and its read) is untouched and still serialisable.
    after = client.get(f"{API}/{created['id']}", headers=people["alice"])
    assert after.status_code == 200
    assert after.json()["name"] == "Test Recipe"


def test_domain_validator_rejects_nul_for_direct_callers():
    with pytest.raises(domain.InvalidRecipe):
        domain._validate_payload(
            {"name": "x\x00y", "servings": 1,
             "ingredients": [{"food_id": 1, "grams": 1}]},
            create=True,
        )
    with pytest.raises(domain.InvalidRecipe):
        domain._validate_payload({"description": "x\x00y"}, create=False)


def test_recipe_bounds_are_pinned_equal_across_layers():
    """The HTTP model bounds and the domain constants are duplicated; a test
    pins them so drift fails loudly (STACK's "pinned equal" rule)."""
    from app import models

    assert models.RECIPE_NAME_MAX == domain.NAME_MAX
    assert models.RECIPE_DESCRIPTION_MAX == domain.DESCRIPTION_MAX
    assert models.RECIPE_SERVINGS_MAX == domain.SERVINGS_MAX
    assert models.INGREDIENT_GRAMS_MAX == domain.GRAMS_MAX
    assert models.MAX_RECIPE_INGREDIENTS == domain.MAX_INGREDIENTS
    assert models.INT32_MAX == domain.FOOD_ID_MAX
    assert models.MEAL_NUMERIC_MAX == domain.MEAL_NUMERIC_MAX

    # The client's admin deep-link lookup pages the shared library with its own
    # page-size constant; it must not exceed the server clamp or rows would be
    # skipped between pages.
    admin_providers = (
        pathlib.Path(__file__).resolve().parents[2]
        / "app"
        / "lib"
        / "features"
        / "admin"
        / "admin_providers.dart"
    ).read_text()
    match = re.search(
        r"const _adminRecipeLookupPageSize = (\d+);", admin_providers
    )
    assert match, "admin recipe lookup page-size constant not found"
    assert int(match.group(1)) == agg.MAX_LIMIT


def test_recipe_audit_vocabulary_is_pinned():
    # The global-recipe writers and this test share one vocabulary; the audit
    # reader treats it as authoritative.
    assert domain.RECIPE_AUDIT_ACTIONS == (
        "recipe.create", "recipe.update", "recipe.delete",
    )


def test_corrupted_non_finite_row_still_reads_as_finite_json(client, people, food_ids):
    """Defence-in-depth: a stored NaN/Infinity (impossible through the API) must
    not turn every read into a 500."""
    recipe = _create(client, people["alice"], _recipe(food_ids))
    with sync_conn() as conn:
        # Direct SQL can store these; the API cannot. NaN/Infinity compare
        # greater than 0, so the CHECK constraints accept them.
        conn.execute(
            "UPDATE recipes SET servings = 'NaN'::double precision WHERE id = %s",
            (recipe["id"],),
        )
        conn.execute(
            "UPDATE recipe_ingredients SET grams = 'Infinity'::double precision"
            " WHERE recipe_id = %s",
            (recipe["id"],),
        )

    r = client.get(f"{API}/{recipe['id']}", headers=people["alice"])
    assert r.status_code == 200, r.text
    body = strict_json(r.text)
    assert body["servings"] == 1.0  # non-finite -> finite default, same as _macros
    assert all(i["grams"] == 0.0 for i in body["ingredients"])
    for section in ("totals", "per_serving"):
        assert all(
            isinstance(body[section][f], (int, float)) for f in
            ("calories", "protein", "carbs", "fat")
        )

    listing = client.get(API, headers=people["alice"])
    assert listing.status_code == 200
    strict_json(listing.text)  # a strict JSON client can parse it


def test_recipe_routes_require_authentication(client):
    body = {"name": "x", "servings": 1, "ingredients": [{"food_id": 1, "grams": 1}]}
    assert client.get(API).status_code == 401
    assert client.post(API, json=body).status_code == 401
    assert client.get(ADMIN_API).status_code == 401


# ---------------------------------------------------------------------------
# Logging a recipe into the diary (B5 client enabler)
# ---------------------------------------------------------------------------


def _log(client, headers, recipe_id, body, status=201):
    r = client.post(f"{API}/{recipe_id}/log", headers=headers, json=body)
    assert r.status_code == status, r.text
    return r.json()


def test_log_own_private_recipe_creates_a_meal_snapshot(client, people, food_ids):
    recipe = _create(client, people["alice"], _recipe(food_ids, name="Chicken bowl"))
    meal = _log(
        client,
        people["alice"],
        recipe["id"],
        {"date": "2024-03-01", "time": "12:30", "servings": 2},
    )
    # Exactly the POST /meals shape, with the recipe's per-serving macros × 2.
    assert meal["meal_name"] == "Chicken bowl"
    assert meal["quantity"] == 2.0
    assert meal["unit"] == "serving"
    assert meal["date"] == "2024-03-01"
    assert meal["time"] == "12:30"
    assert meal["meal_type"] == "lunch"
    assert (meal["calories"], meal["protein"], meal["carbs"], meal["fat"]) == (
        250.0, 15.0, 30.0, 17.5,
    )
    assert "user_id" not in meal

    # The diary now holds it, owned by the caller.
    diary = client.get(
        "/api/v1/meals", headers=people["alice"], params={"date": "2024-03-01"}
    ).json()
    assert [m["id"] for m in diary["items"]] == [meal["id"]]
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT user_id FROM meals WHERE id = %s", (meal["id"],)
        ).fetchone()
    assert row["user_id"] == people["alice_id"]


def test_log_global_recipe_creates_a_snapshot_for_the_caller(client, people, food_ids):
    shared = _create_global(client, people["admin"], _recipe(food_ids, name="Shared stew"))
    meal = _log(
        client,
        people["alice"],
        shared["id"],
        {"date": "2024-03-02", "time": "18:45", "servings": 1},
    )
    assert meal["meal_name"] == "Shared stew"
    # Recipe totals are 250 kcal over 2 servings; logging 1 serving = 125 kcal.
    assert meal["calories"] == 125.0
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT user_id FROM meals WHERE id = %s", (meal["id"],)
        ).fetchone()
    assert row["user_id"] == people["alice_id"]  # never the admin/global owner


def test_log_foreign_private_recipe_is_404_like_a_missing_one(client, people, food_ids):
    bob_recipe = _create(client, people["bob"], _recipe(food_ids, name="Bob secret"))
    body = {"date": "2024-03-01", "time": "12:30", "servings": 1}
    foreign = client.post(f"{API}/{bob_recipe['id']}/log", headers=people["alice"], json=body)
    missing = client.post(f"{API}/999999999/log", headers=people["alice"], json=body)
    assert foreign.status_code == missing.status_code == 404
    assert foreign.json() == missing.json()
    # Nothing was written into Alice's diary.
    assert client.get("/api/v1/meals", headers=people["alice"]).json()["total"] == 0


@pytest.mark.parametrize("servings", [0, -1, 1000.5, 1_000_000])
def test_log_rejects_invalid_servings(client, people, food_ids, servings):
    recipe = _create(client, people["alice"], _recipe(food_ids))
    r = client.post(
        f"{API}/{recipe['id']}/log",
        headers=people["alice"],
        json={"date": "2024-03-01", "time": "12:30", "servings": servings},
    )
    assert r.status_code == 422, r.text
    err = r.json()["error"]
    assert err["code"] == "validation_error"
    assert any(e["loc"][-1] == "servings" for e in err["details"]["errors"])
    assert client.get("/api/v1/meals", headers=people["alice"]).json()["total"] == 0


@pytest.mark.parametrize("field,value", [
    ("date", "2024-02-30"),
    ("date", "not-a-date"),
    ("time", "24:00"),
    ("time", "12:60"),
])
def test_log_rejects_invalid_date_or_time(client, people, food_ids, field, value):
    recipe = _create(client, people["alice"], _recipe(food_ids))
    body = {"date": "2024-03-01", "time": "12:30", "servings": 1, field: value}
    r = client.post(f"{API}/{recipe['id']}/log", headers=people["alice"], json=body)
    assert r.status_code == 422, r.text
    assert any(
        e["loc"][-1] == field for e in r.json()["error"]["details"]["errors"]
    )
    assert client.get("/api/v1/meals", headers=people["alice"]).json()["total"] == 0


def test_log_pathological_recipe_is_rejected_not_stored(client, people, food_ids):
    """A tiny `servings` with large `grams` blows the derived per-serving macros
    far past models.MEAL_NUMERIC_MAX. The snapshot bypasses MealCreate, so the
    domain must enforce the same bound POST /meals does. It rejects (rather
    than clamping) — the same outcome a direct POST /meals with those values
    would get — and nothing is written to the diary."""
    recipe = _create(
        client,
        people["alice"],
        _recipe(
            food_ids,
            servings=0.01,
            ingredients=[{"food_id": food_ids[0], "grams": 100_000}],
        ),
    )
    # Chicken is 100 kcal / 100 g: 100 000 g → 100 000 kcal total, / 0.01
    # servings → 10 000 000 kcal per serving, ten times the meal ceiling.
    assert recipe["per_serving"]["calories"] == 10_000_000.0

    r = client.post(
        f"{API}/{recipe['id']}/log",
        headers=people["alice"],
        json={"date": "2024-03-01", "time": "12:30", "servings": 1},
    )
    assert r.status_code == 422, r.text
    err = r.json()["error"]
    assert err["code"] == "validation_error"
    assert err["details"] == {"field": "calories"}
    assert client.get("/api/v1/meals", headers=people["alice"]).json()["total"] == 0


def test_log_rejects_unknown_fields(client, people, food_ids):
    recipe = _create(client, people["alice"], _recipe(food_ids))
    r = client.post(
        f"{API}/{recipe['id']}/log",
        headers=people["alice"],
        json={
            "date": "2024-03-01",
            "time": "12:30",
            "servings": 1,
            "unexpected": "x",
        },
    )
    assert r.status_code == 422, r.text
    err = r.json()["error"]
    assert err["code"] == "validation_error"
    assert any(
        e["type"] == "extra_forbidden" for e in err["details"]["errors"]
    )
    assert client.get("/api/v1/meals", headers=people["alice"]).json()["total"] == 0


def test_log_requires_authentication(client):
    r = client.post(
        f"{API}/1/log", json={"date": "2024-03-01", "time": "12:30", "servings": 1}
    )
    assert r.status_code == 401


# ---------------------------------------------------------------------------
# Domain helpers and defensive branches (validation for direct callers, the
# FK race, and non-finite food macros). The HTTP tests above are the primary
# contract; these pin the last lines of defence.
# ---------------------------------------------------------------------------


@pytest.fixture
async def aconn():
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


def test_round_and_finite_helpers_never_emit_non_finite():
    assert domain._round_macro(float("inf")) == domain.SUM_CAP
    assert domain._round_macro(float("-inf")) == 0.0
    assert domain._round_macro(float("nan")) == 0.0
    assert domain._round_macro(1.234) == 1.23
    assert domain._finite(None) == 0.0
    assert domain._finite("not a number") == 0.0
    assert domain._finite(float("nan")) == 0.0
    assert domain._finite("2.5") == 2.5


@pytest.mark.parametrize("data", [
    {"servings": 1, "ingredients": [{"food_id": 1, "grams": 1}]},  # no name
    {"name": "", "servings": 1, "ingredients": [{"food_id": 1, "grams": 1}]},
    {"name": "x" * 201, "servings": 1,
     "ingredients": [{"food_id": 1, "grams": 1}]},
    {"name": "x", "description": "y" * 2001, "servings": 1,
     "ingredients": [{"food_id": 1, "grams": 1}]},
    {"name": "x", "servings": 0, "ingredients": [{"food_id": 1, "grams": 1}]},
    {"name": "x", "servings": 1, "ingredients": []},
    {"name": "x", "servings": 1, "ingredients": [{"food_id": 0, "grams": 1}]},
    {"name": "x", "servings": 1,
     "ingredients": [{"food_id": 2**31, "grams": 1}]},  # above INT32_MAX
    {"name": "x", "servings": 1, "ingredients": [{"food_id": 1, "grams": 0}]},
    {"name": "x", "servings": 1,
     "ingredients": [{"food_id": 1, "grams": 100_000.5}]},
])
def test_domain_validation_rejects_bad_payloads(data):
    with pytest.raises(domain.InvalidRecipe):
        domain._validate_payload(data, create=True)


def test_domain_partial_validation_accepts_an_empty_patch():
    domain._validate_payload({}, create=False)


@pytest.mark.anyio
async def test_empty_helper_inputs(aconn):
    assert await domain._ingredients_by_recipe(aconn, []) == {}
    await domain._ensure_foods_exist(aconn, [])  # no ids → no query, no raise
    totals, per_serving = domain._macros([], 0)  # invalid servings is guarded
    assert totals == _macros()
    assert per_serving == _macros()


@pytest.mark.anyio
async def test_get_global_recipe_missing_returns_none(aconn):
    assert await domain.get_global_recipe(aconn, 999999999) is None


def test_absurd_food_macros_do_not_break_the_computation():
    rows = [{"grams": 100_000, "calories": 1e308, "protein": None,
             "carbs": float("inf"), "fat": 0}]
    totals, _ = domain._macros(rows, 1)
    # 1e308 * 1000 overflows; clamped to SUM_CAP. Non-finite food macros are 0.
    assert totals["calories"] == domain.SUM_CAP
    assert totals["carbs"] == 0.0
    assert totals["protein"] == 0.0


def _noop_ensure():
    async def noop(*args, **kwargs):
        return None

    return noop


def test_create_food_fk_race_is_a_clean_4xx(client, people, food_ids, monkeypatch):
    # Simulate the food being deleted between the existence check and the
    # insert: the FK violation must be translated, and the transaction rollback
    # must leave no orphan recipe behind.
    monkeypatch.setattr(domain, "_ensure_foods_exist", _noop_ensure())
    r = client.post(
        API,
        headers=people["alice"],
        json=_recipe(food_ids, ingredients=[{"food_id": 987654, "grams": 10}]),
    )
    assert r.status_code == 422, r.text
    assert r.json()["error"]["code"] == "invalid_food"
    assert r.json()["error"]["details"]["food_ids"] == [987654]
    with sync_conn() as conn:
        assert conn.execute("SELECT COUNT(*) AS c FROM recipes").fetchone()["c"] == 0


def test_update_food_fk_race_is_a_clean_4xx(client, people, food_ids, monkeypatch):
    created = _create(client, people["alice"], _recipe(food_ids))
    monkeypatch.setattr(domain, "_ensure_foods_exist", _noop_ensure())
    r = client.put(
        f"{API}/{created['id']}",
        headers=people["alice"],
        json={"ingredients": [{"food_id": 987654, "grams": 10}]},
    )
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "invalid_food"
    # The rollback kept the original ingredient list intact.
    after = client.get(f"{API}/{created['id']}", headers=people["alice"]).json()
    assert len(after["ingredients"]) == 2


def test_admin_create_food_fk_race_is_a_clean_4xx(client, people, food_ids, monkeypatch):
    monkeypatch.setattr(domain, "_ensure_foods_exist", _noop_ensure())
    r = client.post(
        ADMIN_API,
        headers=people["admin"],
        json=_recipe(food_ids, ingredients=[{"food_id": 987654, "grams": 10}]),
    )
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "invalid_food"
    with sync_conn() as conn:
        assert conn.execute("SELECT COUNT(*) AS c FROM recipes").fetchone()["c"] == 0


def test_admin_update_food_fk_race_is_a_clean_4xx(client, people, food_ids, monkeypatch):
    shared = _create_global(client, people["admin"], _recipe(food_ids))
    monkeypatch.setattr(domain, "_ensure_foods_exist", _noop_ensure())
    r = client.put(
        f"{ADMIN_API}/{shared['id']}",
        headers=people["admin"],
        json={"ingredients": [{"food_id": 987654, "grams": 10}]},
    )
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "invalid_food"
    after = client.get(f"{API}/{shared['id']}", headers=people["alice"]).json()
    assert len(after["ingredients"]) == 2


def test_update_can_replace_only_the_ingredients(client, people, food_ids):
    created = _create(client, people["alice"], _recipe(food_ids))
    r = client.put(
        f"{API}/{created['id']}",
        headers=people["alice"],
        json={"ingredients": [{"food_id": food_ids[1], "grams": 100}]},
    )
    assert r.status_code == 200, r.text
    assert r.json()["totals"]["calories"] == 200.0


def test_admin_update_empty_and_ingredients_only(client, people, food_ids):
    shared = _create_global(client, people["admin"], _recipe(food_ids))
    url = f"{ADMIN_API}/{shared['id']}"
    # An empty patch is a no-op (audited? no change → no audit row).
    assert client.put(url, headers=people["admin"], json={}).status_code == 200
    # Ingredients-only replaces the list and bumps updated_at.
    r = client.put(
        url,
        headers=people["admin"],
        json={"ingredients": [{"food_id": food_ids[1], "grams": 50}]},
    )
    assert r.status_code == 200, r.text
    assert r.json()["totals"]["calories"] == 100.0


def test_invalid_recipe_error_translates_to_a_422_envelope():
    from app.routers.errors import translate_recipe_error

    http_exc = translate_recipe_error(domain.InvalidRecipe("name", "bad name"))
    assert http_exc.status_code == 422
    assert http_exc.detail["code"] == "validation_error"
    assert http_exc.detail["details"] == {"field": "name"}


@pytest.mark.anyio
async def test_domain_guards_for_direct_callers(aconn, client, people, food_ids):
    """The direct-caller guards (bad scope/servings/audit action) are not
    reachable over HTTP, where pydantic catches them first — but they protect
    scripts and future internal code, so pin them."""
    recipe = _create(client, people["alice"], _recipe(food_ids))
    with pytest.raises(domain.InvalidRecipe):
        await domain.list_recipes(aconn, people["alice_id"], scope="everything")
    with pytest.raises(domain.InvalidRecipe):
        await domain.log_recipe(
            aconn, people["alice_id"], recipe["id"],
            {"date": "2024-03-01", "time": "12:30", "servings": 0},
        )
    with pytest.raises(ValueError):
        await domain._record_recipe_audit(aconn, 1, "not.a.recipe.action", 1, "x")


def test_unknown_domain_errors_fall_back_to_a_generic_500():
    from app import users
    from app.routers.errors import translate_recipe_error, translate_user_error

    for http_exc in (
        translate_recipe_error(domain.RecipeError("boom")),
        translate_user_error(users.UserError("boom")),
    ):
        assert http_exc.status_code == 500
        assert http_exc.detail == {
            "code": "internal_error",
            "message": "Internal server error",
            "details": {},
        }


@pytest.mark.anyio
async def test_empty_food_search_short_circuits(aconn):
    from app import foods as foods_domain

    # P2 signature: search_page(conn, user_id, q, ...). The id is a ghost on
    # this bare connection — user_context must degrade to the default
    # language (missing settings row) and the nothing-foldable query must
    # still be ([], 0), never a 500.
    assert await foods_domain.search_page(aconn, 1, "") == ([], 0)
    # The page fetch keeps its own empty guard (no statement at all).
    assert await foods_domain._fetch_items(aconn, [], False, "en") == []
    # The barcode path shares the short-circuit vocabulary: no match -> None.
    assert await foods_domain.find_barcode_product(aconn, "4000000000000") is None
