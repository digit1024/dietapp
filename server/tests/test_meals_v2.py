"""P6a meals v2 — composite logging contract (plan §2, docs/STACK.md §4).

Pinned here:

* POST /meals v2: header + items[]; per-100 snapshots RE-READ from foods (the
  snapshot-not-trusted rule), free-text lines flagged origin='manual', totals
  computed server-side with the frozen rounding (unrounded per line, round
  once), flat mirrors written, `name`/`time` defaults;
* PATCH = full positional items[] replace (reorder, replace, delete-all
  refused); history FROZEN across catalog refreshes (header-only edits never
  re-snapshot);
* POST /meals/{id}/relog: server-side copy, snapshots carried, header time =
  now (meal_type re-derives), notes not copied;
* tenancy 404-not-403 everywhere, including another tenant's meal items and
  invisible (foreign custom) food ids;
* item deletion semantics: a deleted food keeps history via label+snapshot
  (FK SET NULL) with byte-stable totals.
"""

import re

import pytest
from app import aggregate as agg
from conftest import (
    DEFAULT_USER_PASSWORD,
    create_user,
    login_headers,
    sample_item,
    sample_meal,
    sample_meal_v2,
    seed_foods,
    seed_meals,
    sync_conn,
)

DATE = "2024-01-15"


@pytest.fixture
def people(client):
    create_user("v2alice", DEFAULT_USER_PASSWORD)
    create_user("v2bob", DEFAULT_USER_PASSWORD)
    return {
        "alice": login_headers(client, "v2alice", DEFAULT_USER_PASSWORD),
        "bob": login_headers(client, "v2bob", DEFAULT_USER_PASSWORD),
    }


@pytest.fixture
def foods():
    """Chicken 100/10/20/5 (fiber 2, sugar 1) and oil 200/0/0/20 per 100 g.
    fiber/sugar are post-0007 columns the legacy-shape seeder does not carry,
    so they land via SQL (still plain fdc rows: no created_by stamp)."""
    ids = seed_foods([
        {"fdc_id": 8101, "description": "Chicken breast", "calories": 100,
         "protein": 10, "carbs": 20, "fat": 5},
        {"fdc_id": 8102, "description": "Olive oil", "calories": 200,
         "protein": 0, "carbs": 0, "fat": 20},
    ])
    with sync_conn() as conn:
        conn.execute("UPDATE foods SET fiber = 2, sugar = 1 WHERE id = %s",
                     (ids[0],))
    return ids


# ---------------------------------------------------------------------------
# create
# ---------------------------------------------------------------------------


def test_v2_create_composite_totals_and_mirrors(client, people, foods):
    chicken, oil = foods
    r = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(
            time="12:30",
            items=[{"food_id": chicken, "grams": 150},
                   {"food_id": oil, "grams": 50}],
        ),
    )
    assert r.status_code == 201, r.text
    body = r.json()
    # v2 surface
    assert [i["position"] for i in body["items"]] == [0, 1]
    assert [i["food_id"] for i in body["items"]] == [chicken, oil]
    assert [i["label"] for i in body["items"]] == ["Chicken breast", "Olive oil"]
    assert body["items"][0]["macro_snapshot"]["calories"] == 100.0  # per 100 g
    assert body["items"][0]["macros"] == {
        "calories": 150.0, "protein": 15.0, "carbs": 30.0, "fat": 7.5,
        "fiber": 3.0, "sugar": 1.5,
    }
    assert body["totals"] == {
        "calories": 250.0, "protein": 15.0, "carbs": 30.0, "fat": 17.5,
        "fiber": 3.0, "sugar": 1.5,
    }
    # header defaults: name = first item label; type derived from sent time
    assert body["name"] == "Chicken breast"
    assert body["meal_name"] == body["name"]  # deprecated mirror kept filled
    assert body["meal_type"] == "lunch"
    # deprecated flat mirrors for the OLD clients: composite headers carry the
    # totals but no single quantity/unit identity.
    assert (body["calories"], body["protein"], body["carbs"], body["fat"],
            body["fiber"], body["sugar"]) == (250.0, 15.0, 30.0, 17.5, 3.0, 1.5)
    assert body["quantity"] is None and body["unit"] is None
    # snapshot meta
    snap = body["items"][0]["macro_snapshot"]
    assert snap["source"] == "food" and snap["origin"] == "catalog"
    assert snap["food_source_id"] == "8101"
    assert "user_id" not in body and "meal_id" not in body["items"][0]


def test_v2_single_item_mirrors_quantity_and_unit(client, people, foods):
    body = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": foods[0], "grams": 250,
                                    "unit": "ml"}]),
    ).json()
    assert body["quantity"] == 250.0
    assert body["unit"] == "ml"
    assert body["items"][0]["unit"] == "ml"


def test_v2_snapshot_never_trusts_client_macros(client, people, foods):
    """The core history rule: macros for a CATALOG item come from the foods
    row. An absurd client snapshot must not reach storage — nor may a client
    label override the product's display name (same trust rule)."""
    r = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{
            "food_id": foods[0], "grams": 100, "label": "Lie",
            "calories": 999999, "protein": 999999, "carbs": 0, "fat": 0,
        }]),
    )
    assert r.status_code == 201, r.text
    item = r.json()["items"][0]
    assert item["macro_snapshot"]["calories"] == 100.0
    assert item["macro_snapshot"]["protein"] == 10.0
    assert item["label"] == "Chicken breast"
    assert r.json()["totals"]["calories"] == 100.0


def test_v2_free_text_item_keeps_client_macros_flagged_manual(client, people):
    r = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(name="Home bowl", items=[
            sample_item(grams=300, label="Grandma's soup", calories=80,
                        protein=3, carbs=10, fat=2),
        ]),
    )
    assert r.status_code == 201, r.text
    body = r.json()
    snap = body["items"][0]["macro_snapshot"]
    assert snap["calories"] == 80.0 and snap["source"] == "manual"
    assert snap["origin"] == "manual"
    assert body["totals"]["calories"] == 240.0  # 80 * 300/100, raw-then-round
    assert body["name"] == "Home bowl" and body["meal_name"] == "Home bowl"
    assert body["quantity"] == 300.0 and body["unit"] == "g"  # default unit


def test_v2_totals_round_once_on_the_unrounded_sum(client, people):
    """100.005+100.005 per the line math → 200.01 raw; rounding EACH line
    first (100.0+100.0) would say 200.00 — the plan's rounding rule, made
    observable."""
    [fid] = seed_foods([{"fdc_id": 8199, "description": "Odd macro",
                         "calories": 100.005}])
    body = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": fid, "grams": 100},
                                   {"food_id": fid, "grams": 100}]),
    ).json()
    assert body["items"][0]["macros"]["calories"] == 100.0  # line rounds DOWN
    assert body["totals"]["calories"] == 200.01  # sum of RAW lines rounds UP


def test_v2_time_defaults_to_server_now_and_rederives_type(client, people):
    from app import aggregate

    payload = sample_meal_v2(items=[sample_item(label="Late", calories=10)])
    del payload["time"]
    body = client.post("/api/v1/meals", headers=people["alice"], json=payload)
    assert body.status_code == 201
    meal = body.json()
    assert re.fullmatch(r"\d{2}:\d{2}", meal["time"])
    # server clock: within a minute of now (UTC wall time)
    now = aggregate.now_utc()
    hh, mm = (int(x) for x in meal["time"].split(":"))
    delta = (now.hour * 60 + now.minute) - (hh * 60 + mm)
    assert -2 <= delta <= 2
    assert meal["meal_type"] == aggregate.meal_type_for_time(meal["time"])


# ---------------------------------------------------------------------------
# validation
# ---------------------------------------------------------------------------


@pytest.mark.parametrize("item", [
    {"grams": 0, "label": "x", "calories": 1},
    {"grams": -5, "label": "x", "calories": 1},
    {"grams": 5000.1, "label": "x", "calories": 1},
    {"grams": 100, "label": "x"},                      # free text w/o calories
    {"grams": 100, "calories": 50},                    # free text w/o label
    {"grams": 100, "label": "  ", "calories": 50},     # blank label
    {"grams": 100, "label": "x", "calories": -1},
    {"grams": 100, "label": "x" * 201, "calories": 1},
    {"grams": 100, "label": "bad\x00value", "calories": 1},
    {"food_id": 0, "grams": 10},
])
def test_v2_item_rejected(client, people, item):
    r = client.post("/api/v1/meals", headers=people["alice"],
                    json=sample_meal_v2(items=[item]))
    assert r.status_code == 422, (item, r.text)
    assert r.json()["error"]["code"] == "validation_error"


@pytest.mark.parametrize("items", [[], [{"food_id": 1, "grams": 1}] * 51])
def test_v2_items_count_bounds(client, people, items):
    """A meal with ZERO items is forbidden (the pre-P6 NOT NULL single-line
    semantics expressed on the new shape); 51 exceeds the composer cap."""
    r = client.post("/api/v1/meals", headers=people["alice"],
                    json={"date": DATE, "items": items})
    assert r.status_code == 422, r.text
    assert r.json()["error"]["code"] == "validation_error"


def test_v2_item_rejects_non_finite_literal(client, people):
    """The wire may carry the bare NaN literal; MealItemGrams rejects it at
    the boundary (422), the row never reaches storage, and the 422 echo is
    JSON-safe (no bare NaN token in the response)."""
    raw = ('{"date": "2024-01-15", "time": "12:30", "items":'
           ' [{"grams": NaN, "label": "x", "calories": 1}]}')
    r = client.post("/api/v1/meals", headers=people["alice"],
                    content=raw,
                    headers_=None) if False else client.post(
        "/api/v1/meals", headers={"Content-Type": "application/json",
                                  **people["alice"]}, content=raw.encode())
    assert r.status_code == 422, r.text
    from conftest import strict_json
    strict_json(r.text)  # response is RFC-8259 clean despite the NaN echo


def test_v2_unknown_food_id_is_clean_invalid_food(client, people):
    r = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": 987654321, "grams": 10}]),
    )
    assert r.status_code == 422, r.text
    err = r.json()["error"]
    assert err["code"] == "invalid_food"
    assert err["details"]["food_ids"] == [987654321]
    assert client.get("/api/v1/meals", headers=people["alice"]).json()["total"] == 0


def test_v2_body_mixing_shapes_is_422(client, people, foods):
    """A body may not smuggle BOTH the v1 flat markers and items — the router
    dispatches v2 on the `items` key and MealCreateV2 forbids the v1 fields."""
    r = client.post(
        "/api/v1/meals", headers=people["alice"],
        json={"date": DATE, "meal_name": "mix", "quantity": 1, "unit": "g",
              "calories": 10, "items": [{"food_id": foods[0], "grams": 10}]},
    )
    assert r.status_code == 422, r.text
    assert r.json()["error"]["code"] == "validation_error"


def test_v2_rejects_unknown_top_level_keys(client, people, foods):
    r = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(user_id=99, items=[{"food_id": foods[0],
                                                "grams": 10}]),
    )
    assert r.status_code == 422, r.text


def test_tenancy_v2_write_never_visible_and_404_not_403(client, people, foods):
    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(name="Alice secret bowl",
                            items=[{"food_id": foods[0], "grams": 100}]),
    ).json()
    foreign = f"/api/v1/meals/{created['id']}"
    missing = "/api/v1/meals/999999999"

    got = client.get(foreign, headers=people["bob"])
    miss = client.get(missing, headers=people["bob"])
    assert got.status_code == miss.status_code == 404
    assert got.json() == miss.json()  # the ITEMS of Alice's meal stay invisible

    patch = client.request("PATCH", foreign, headers=people["bob"],
                           json={"items": [{"label": "x", "grams": 1,
                                            "calories": 1}]})
    assert patch.status_code == 404
    assert patch.json() == miss.json()
    # Bob's day stays empty; Alice's items are intact and hers alone.
    assert client.get(f"/api/v1/meals/summary/{DATE}",
                      headers=people["bob"]).json()["meal_count"] == 0
    mine = client.get(foreign, headers=people["alice"]).json()
    assert [i["label"] for i in mine["items"]] == ["Chicken breast"]


def test_bob_cannot_log_alices_custom_food(client, people):
    """A foreign STAMPED custom product is indistinguishable from a missing
    one on the v2 item path (fail closed, same invalid_food envelope)."""
    r = client.post("/api/v1/foods", headers=people["alice"],
                    json={"name": "Alice private mix", "calories": 10})
    assert r.status_code == 201, r.text
    food_id = r.json()["id"]

    blocked = client.post(
        "/api/v1/meals", headers=people["bob"],
        json=sample_meal_v2(items=[{"food_id": food_id, "grams": 10}]),
    )
    assert blocked.status_code == 422, blocked.text
    assert blocked.json()["error"]["code"] == "invalid_food"
    assert blocked.json()["error"]["details"]["food_ids"] == [food_id]

    ok = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": food_id, "grams": 10}]),
    )
    assert ok.status_code == 201, ok.text


# ---------------------------------------------------------------------------
# PATCH: full items[] replace
# ---------------------------------------------------------------------------


def test_patch_replaces_items_positionally_and_resnapshots(client, people, foods):
    chicken, oil = foods
    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": chicken, "grams": 100},
                                   {"food_id": oil, "grams": 100}]),
    ).json()
    r = client.request(
        "PATCH", f"/api/v1/meals/{created['id']}", headers=people["alice"],
        json={"items": [{"food_id": oil, "grams": 50},
                        {"food_id": chicken, "grams": 200}]},
    )
    assert r.status_code == 200, r.text
    body = r.json()
    assert [i["food_id"] for i in body["items"]] == [oil, chicken]  # reorder
    assert [i["position"] for i in body["items"]] == [0, 1]
    assert body["totals"]["calories"] == 300.0  # 50*2 + 200*1
    assert body["calories"] == 300.0            # mirror rewritten
    assert body["quantity"] is None             # multi again
    # item rows were REPLACED (no ghosts of the old lines)
    with sync_conn() as conn:
        n = conn.execute(
            "SELECT count(*) AS c FROM meal_items WHERE meal_id = %s",
            (created["id"],),
        ).fetchone()["c"]
    assert n == 2


def test_patch_shrinking_to_one_item_remirrors_quantity(client, people, foods):
    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(name="Two lines",
                            items=[{"food_id": foods[0], "grams": 100},
                                   {"food_id": foods[1], "grams": 100}]),
    ).json()
    assert created["quantity"] is None
    body = client.request(
        "PATCH", f"/api/v1/meals/{created['id']}", headers=people["alice"],
        json={"items": [{"food_id": foods[0], "grams": 300, "unit": "ml"}]},
    ).json()
    assert body["quantity"] == 300.0 and body["unit"] == "ml"
    assert body["calories"] == 300.0


def test_patch_header_edit_never_resnapshots_history(client, people, foods):
    """History is frozen THROUGH refreshes: a food-macro correction changes
    future logs only — an existing meal's snapshot (and totals) stay, and a
    header-only PATCH never touches the items."""
    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": foods[0], "grams": 100}]),
    ).json()
    with sync_conn() as conn:
        conn.execute("UPDATE foods SET calories = 500 WHERE id = %s",
                     (foods[0],))
    body = client.request(
        "PATCH", f"/api/v1/meals/{created['id']}", headers=people["alice"],
        json={"date": "2024-01-16", "notes": "moved day"},
    ).json()
    assert body["date"] == "2024-01-16"
    assert body["items"][0]["macro_snapshot"]["calories"] == 100.0  # frozen
    assert body["totals"]["calories"] == 100.0
    assert body["calories"] == 100.0  # mirrors untouched by header edits

    # and an explicit replace DOES take the corrected food (re-log semantics)
    body2 = client.request(
        "PATCH", f"/api/v1/meals/{created['id']}", headers=people["alice"],
        json={"items": [{"food_id": foods[0], "grams": 100}]},
    ).json()
    assert body2["items"][0]["macro_snapshot"]["calories"] == 500.0


def test_patch_delete_all_items_refused(client, people, foods):
    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": foods[0], "grams": 100}]),
    ).json()
    r = client.request("PATCH", f"/api/v1/meals/{created['id']}",
                       headers=people["alice"], json={"items": []})
    assert r.status_code == 422, r.text
    # The meal keeps exactly its one line (the replace never half-applied).
    after = client.get(f"/api/v1/meals/{created['id']}",
                       headers=people["alice"]).json()
    assert len(after["items"]) == 1


def test_patch_notes_null_and_semis(client, people, foods):
    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(notes="before",
                            items=[{"food_id": foods[0], "grams": 100}]),
    ).json()
    assert created["notes"] == "before"
    body = client.request("PATCH", f"/api/v1/meals/{created['id']}",
                          headers=people["alice"], json={"notes": None}).json()
    assert body["notes"] is None
    for bad in ({"name": None}, {"date": None}, {"items": None}):
        assert client.request("PATCH", f"/api/v1/meals/{created['id']}",
                              headers=people["alice"], json=bad).status_code == 422
    assert client.request("PATCH", f"/api/v1/meals/{created['id']}",
                          headers=people["alice"], json={}).status_code == 200


# ---------------------------------------------------------------------------
# relog
# ---------------------------------------------------------------------------


def test_relog_copies_items_server_side_and_rederives_type(client, people, foods):
    original = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(time="08:00", notes="yesterday",
                            items=[{"food_id": foods[0], "grams": 200},
                                   sample_item(grams=100, label="Shot",
                                               calories=200)]),
    ).json()
    r = client.post(f"/api/v1/meals/{original['id']}/relog",
                    headers=people["alice"], json={"date": "2024-02-01"})
    assert r.status_code == 201, r.text
    copy = r.json()
    assert copy["id"] != original["id"]
    assert copy["date"] == "2024-02-01"
    assert copy["meal_name"] == original["meal_name"]
    assert copy["notes"] is None            # per-day context, not copied
    # snapshots carried VERBATIM (not re-read): the free-text line survives
    assert [i["label"] for i in copy["items"]] == [
        "Chicken breast", "Shot",
    ]
    assert copy["items"][1]["macro_snapshot"]["source"] == "manual"
    assert copy["totals"] == original["totals"] == {"calories": 400.0,
                                                    "protein": 20.0,
                                                    "carbs": 40.0, "fat": 10.0,
                                                    "fiber": 4.0,
                                                    "sugar": 2.0}
    # NEW header time = server now → the type re-derives from it
    assert copy["meal_type"] == __import__(
        "app.aggregate", fromlist=["x"]
    ).meal_type_for_time(copy["time"])


def test_relog_defaults_to_today_and_refuses_itemless(client, people, foods):
    from app import aggregate

    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": foods[0], "grams": 100}]),
    ).json()
    body = client.post(f"/api/v1/meals/{created['id']}/relog",
                       headers=people["alice"], json={}).json()
    assert body["date"] == aggregate.today()

    with sync_conn() as conn:
        alice_id = conn.execute(
            "SELECT id FROM users WHERE username = 'v2alice'").fetchone()["id"]
    legacy = seed_meals([sample_meal(meal_name="no items row")],
                        owner_id=alice_id)[0]
    r = client.post(f"/api/v1/meals/{legacy['id']}/relog",
                    headers=people["alice"], json={})
    assert r.status_code == 422, r.text
    assert r.json()["error"]["details"] == {"field": "items"}

    foreign = client.post(f"/api/v1/meals/{created['id']}/relog",
                          headers=people["bob"], json={})
    missing = client.post("/api/v1/meals/999999999/relog",
                          headers=people["bob"], json={})
    assert foreign.status_code == missing.status_code == 404
    assert foreign.json() == missing.json()


def test_relog_rejects_bad_date(client, people, foods):
    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": foods[0], "grams": 100}]),
    ).json()
    r = client.post(f"/api/v1/meals/{created['id']}/relog",
                    headers=people["alice"], json={"date": "2024-02-30"})
    assert r.status_code == 422, r.text


# ---------------------------------------------------------------------------
# deletion of products keeps history
# ---------------------------------------------------------------------------


def test_food_deletion_keeps_item_history_via_snapshot(client, people, foods):
    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": foods[0], "grams": 100}]),
    ).json()
    before = created["totals"]
    with sync_conn() as conn:
        conn.execute("DELETE FROM foods WHERE id = %s", (foods[0],))
        conn.execute("DELETE FROM food_texts WHERE food_id = %s", (foods[0],))
    after = client.get(f"/api/v1/meals/{created['id']}",
                       headers=people["alice"]).json()
    assert after["items"][0]["food_id"] is None
    assert after["items"][0]["label"] == "Chicken breast"
    assert after["totals"] == before
    day = client.get(f"/api/v1/meals/summary/{DATE}", headers=people["alice"])
    assert day.json()["total_calories"] == before["calories"]


def test_v2_repeat_items_allowed_no_merge(client, people, foods):
    """Locked decision: the same food logged twice = two lines (no merge)."""
    body = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": foods[0], "grams": 50},
                                   {"food_id": foods[0], "grams": 50}]),
    ).json()
    assert [i["position"] for i in body["items"]] == [0, 1]
    assert body["totals"]["calories"] == 100.0


def test_v2_off_item_snapshot_carries_image_base(client, people):
    from conftest import seed_off_product

    fid = seed_off_product("5906666700007", {"en": "Granola OFF"},
                           popularity=10, calories=400.0, image_keys=["front"])
    body = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": fid, "grams": 100}]),
    ).json()
    snap = body["items"][0]["macro_snapshot"]
    assert snap["source"] == "food" and snap["food_source_id"] == "5906666700007"
    assert snap["image_base"].startswith("https://images.openfoodfacts.org/")


def test_patch_invalid_items_keeps_state_atomic(client, people, foods):
    """A replace rejected mid-flight leaves header AND items untouched (the
    write runs inside one transaction — a partial swap is the failure class)."""
    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(name="Stable",
                            items=[{"food_id": foods[0], "grams": 100}]),
    ).json()
    r = client.request(
        "PATCH", f"/api/v1/meals/{created['id']}", headers=people["alice"],
        json={"name": "Changed", "items": [{"food_id": 999999999,
                                            "grams": 100}]},
    )
    assert r.status_code == 422, r.text
    after = client.get(f"/api/v1/meals/{created['id']}",
                       headers=people["alice"]).json()
    assert after["meal_name"] == "Stable"          # header NOT rewritten
    assert [i["food_id"] for i in after["items"]] == [foods[0]]


# ---------------------------------------------------------------------------
# B2 (review round): unit contract — catalog lines are mass/volume ONLY
# ---------------------------------------------------------------------------


@pytest.mark.parametrize("unit", ["szt.", "cup", "piece", "  g", "gram"])
def test_v2_catalog_item_rejects_non_mass_unit(client, people, foods, unit):
    r = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[{"food_id": foods[0], "grams": 100,
                                    "unit": unit}]),
    )
    assert r.status_code == 422, (unit, r.text)
    err = r.json()["error"]
    assert err["code"] == "validation_error"
    # worded, locatable on the unit field (the client can explain the chip)
    assert any(e["loc"][-1] == "unit" for e in err["details"]["errors"]), unit
    assert "per 100 g/ml" in json_text(err)
    assert client.get("/api/v1/meals", headers=people["alice"]).json()["total"] == 0


def test_v2_catalog_units_g_and_ml_allowed(client, people, foods):
    for unit in (None, "g", "ml"):
        item = {"food_id": foods[0], "grams": 100}
        if unit:
            item["unit"] = unit
        r = client.post("/api/v1/meals", headers=people["alice"],
                        json=sample_meal_v2(items=[item]))
        assert r.status_code == 201, (unit, r.text)
        assert r.json()["items"][0]["unit"] == (unit or "g")


def test_v2_free_text_units_stay_free(client, people):
    """The caller defines a free-text line's unit, so per-100-of-IT is an
    honest snapshot — arbitrary unit text stays legal (B2's other arm)."""
    r = client.post(
        "/api/v1/meals", headers=people["alice"],
        json=sample_meal_v2(items=[sample_item(label="Kefir", grams=2,
                                               unit="szt.", calories=50)]),
    )
    assert r.status_code == 201, r.text
    item = r.json()["items"][0]
    assert item["unit"] == "szt." and item["food_id"] is None
    assert item["macro_snapshot"]["calories"] == 50.0
    assert r.json()["totals"]["calories"] == 1.0  # 50 × 2/100


def test_backfilled_units_survive_read_and_relog(client, people):
    """food_id-NULL lines (v1 shim + 0011 backfill shape) keep arbitrary unit
    text through every read: the B2 gate is a WRITE rule on catalog refs only."""
    created = client.post("/api/v1/meals", headers=people["alice"],
                          json=sample_meal(quantity=3, unit="sztuka",
                                           calories=300)).json()
    got = client.get(f"/api/v1/meals/{created['id']}",
                     headers=people["alice"]).json()
    assert got["items"][0]["unit"] == "sztuka"
    assert got["items"][0]["food_id"] is None
    copy = client.post(f"/api/v1/meals/{created['id']}/relog",
                       headers=people["alice"], json={}).json()
    assert copy["items"][0]["unit"] == "sztuka"
    assert copy["items"][0]["macro_snapshot"]["calories"] == 300 * 100.0 / 3


def json_text(obj) -> str:
    import json as _json
    return _json.dumps(obj)


# ---------------------------------------------------------------------------
# N6 (review round): the bounds-pin test the docs cited — write it for real
# ---------------------------------------------------------------------------


def test_v2_bounds_pinned_equal_across_layers():
    """models == domain == the LIVE 0011 CHECK text (and the template bounds
    too): the docs promise this pin; here it is."""
    import pathlib
    import re as _re

    from app import models

    assert models.MEAL_ITEM_GRAMS_MAX == agg.MEAL_ITEM_GRAMS_MAX == 5000.0
    assert models.MAX_MEAL_ITEMS == agg.MAX_MEAL_ITEMS
    assert models.MEAL_ITEM_LABEL_MAX == agg.MEAL_ITEM_LABEL_MAX
    assert models.MEAL_ITEM_UNIT_MAX == agg.MEAL_ITEM_UNIT_MAX
    assert models.CATALOG_UNITS == agg.CATALOG_UNITS == ("g", "ml")

    # the migration's constant matches the wire constants
    mig = (pathlib.Path(__file__).resolve().parents[1] / "alembic" /
           "versions" / "0011_meal_items.py").read_text()
    assert _re.search(r"GRAMS_MAX = 5000\.0", mig)

    # and the LIVE database CHECK text says the same numbers
    with sync_conn() as conn:
        condef = conn.execute(
            "SELECT pg_get_constraintdef(oid) AS d FROM pg_constraint"
            " WHERE conname = 'ck_meal_items_grams'").fetchone()["d"]
    assert re.search(r"grams\s*>\s*\(?0", condef), condef
    assert re.search(r"grams\s*<=\s*\(?(5000|5000\.0+)", condef), condef

    # template bounds keep the pre-existing cross-layer pin (models↔domain)
    from app import templates as templates_domain
    assert models.TEMPLATE_NAME_MAX == templates_domain.NAME_MAX
    assert models.MEAL_NUMERIC_MAX == templates_domain.MEAL_NUMERIC_MAX
