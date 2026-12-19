"""P6a custom foods — POST /foods, the quota/rate-limit pair, and the
creator-only visibility rule across EVERY surface (docs/STACK.md §4/§6a).

The matrix the task froze:

* creator: sees own custom in search / detail / barcode-shaped reads and may
  log it (v2 items) or template it;
* non-creator: NOT FOUND everywhere — search misses it, detail 404 byte-equal
  to a missing id, barcode cannot resolve it, v2 meal items and template
  lines get the SAME invalid_food as a nonexistent product (fail closed);
* UNSTAMPED custom rows (the 0010 legacy-Sample cohort shape — the production
  dump carries 12 of them, referenced by a SHARED template) stay visible to
  everyone: the predicate hides only rows stamped by POST /foods, so P6a
  cannot silently un-share pre-existing catalog content;
* quota = the template quota mechanism (override else MAX_CUSTOM_FOODS_
  DEFAULT), rate limit = the scan-miss limiter pattern (429 + derived
  Retry-After);
* ranking: popularity NULL → the custom row lands AFTER OFF hits of the same
  language tier (NULLS LAST rule, unchanged), BEFORE nothing is claimed.
"""

import pytest
from conftest import (
    DEFAULT_USER_PASSWORD,
    create_user,
    login_headers,
    seed_off_product,
    sync_conn,
)


@pytest.fixture
def people(client):
    create_user("custalice", DEFAULT_USER_PASSWORD)
    create_user("custbob", DEFAULT_USER_PASSWORD)
    return {
        "alice": login_headers(client, "custalice", DEFAULT_USER_PASSWORD),
        "bob": login_headers(client, "custbob", DEFAULT_USER_PASSWORD),
    }


def _create(client, headers, base=True, **over):
    body = {"name": "Homemade granola", "calories": 450, "protein": 12,
            "carbs": 60, "fat": 18, "brand": "Kitchen"} if base else {}
    body.update(over)
    return client.post("/api/v1/foods", headers=headers, json=body)


# ---------------------------------------------------------------------------
# create
# ---------------------------------------------------------------------------


def test_create_custom_returns_full_wire_row(client, people):
    r = _create(client, people["alice"])
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["source"] == "custom"
    assert body["description"] == "Homemade granola"
    assert body["brands"] == "Kitchen"
    assert body["fdc_id"] is None
    assert body["calories"] == 450
    assert body["language"] == "en"
    # the frozen food wire has NO top-level fiber/sugar keys (legacy block +
    # P2 additive block, both unchanged) — they live in the food ROW and reach
    # history via the meal-item snapshot.
    assert "fiber" not in body and "sugar" not in body
    # the search-item == detail-row rule holds for custom foods too
    got = client.get(f"/api/v1/foods/{body['id']}", headers=people["alice"])
    assert got.json() == body
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT origin_data FROM foods WHERE id = %s", (body["id"],)
        ).fetchone()
        text = conn.execute(
            "SELECT lang, origin, name FROM food_texts WHERE food_id = %s",
            (body["id"],),
        ).fetchone()
    with sync_conn() as conn:
        uid = conn.execute("SELECT id FROM users WHERE username='custalice'") \
            .fetchone()["id"]
    assert row["origin_data"]["created_by"] == uid
    assert row["origin_data"]["data_type"] == "Custom"
    assert text == {"lang": "en", "origin": "manual", "name": "Homemade granola"}
    # source_id is uuid7-ish: 32 lowercase hex, time-sortable prefix
    assert body["source_id"].isalnum() and len(body["source_id"]) == 32
    assert body["source_id"] < "ffffffffffffffffffffffffffff"


def test_create_custom_portion_option(client, people):
    r = _create(client, people["alice"],
                portion={"label": "1 cup", "grams": 240})
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["portion_options"] == [
        {"key": "serving", "label": "1 cup", "grams": 240.0}
    ]
    # label-only portion is legal (chips render only non-null grams anyway)
    r2 = _create(client, people["alice"], name="No grams", calories=10,
                 portion={"label": "handful"})
    assert r2.json()["portion_options"] == [
        {"key": "serving", "label": "handful", "grams": None}
    ]


@pytest.mark.parametrize("bad", [
    {},                                             # empty
    {"calories": 10},                               # no name
    {"name": "x"},                                  # no calories
    {"name": " ", "calories": 10},                  # blank name
    {"name": "x" * 201, "calories": 10},
    {"name": "x", "calories": -1},
    {"name": "bad\x00name", "calories": 10},
    {"name": "x", "calories": 10, "portion": {"grams": 10}},   # label missing
    {"name": "x", "calories": 10, "portion": {"label": "a", "grams": 0}},
    {"name": "x", "calories": 10, "brand": ""},
    {"name": "x", "calories": 10, "unexpected": 1},
])
def test_create_custom_validation(client, people, bad):
    r = _create(client, people["alice"], base=False, **bad)
    assert r.status_code == 422, (bad, r.text)
    assert r.json()["error"]["code"] == "validation_error"


def test_create_custom_rejects_non_finite_literal(client, people):
    """The wire may carry Infinity; the boundary rejects it and the 422 echo
    is RFC-8259 clean (no bare token escapes)."""
    raw = b'{"name": "inf", "calories": Infinity}'
    r = client.post(
        "/api/v1/foods",
        headers={"Content-Type": "application/json", **people["alice"]},
        content=raw)
    assert r.status_code == 422, r.text
    from conftest import strict_json
    strict_json(r.text)


def test_create_custom_requires_auth(client):
    assert client.post("/api/v1/foods",
                       json={"name": "x", "calories": 1}).status_code == 401


# ---------------------------------------------------------------------------
# quota + rate limit
# ---------------------------------------------------------------------------


def test_custom_food_quota(client, people):
    # reuse the template quota knob: the per-user override caps custom foods
    admin = login_headers(client, "admin", "test-admin-pass")
    with sync_conn() as conn:
        uid = conn.execute("SELECT id FROM users WHERE username='custalice'") \
            .fetchone()["id"]
    r = client.post(f"/api/v1/admin/users/{uid}/quota", headers=admin,
                    json={"max_private_recipes": 2})
    assert r.status_code == 200, r.text

    assert _create(client, people["alice"]).status_code == 201
    assert _create(client, people["alice"], name="second").status_code == 201
    blocked = _create(client, people["alice"], name="third")
    assert blocked.status_code == 409, blocked.text
    err = blocked.json()["error"]
    assert err["code"] == "quota_exceeded"
    assert err["details"] == {"limit": 2}
    # Bob's budget is independent, and legacy unstamped rows never count.
    assert _create(client, people["bob"], name="bob own").status_code == 201


def test_custom_food_rate_limit(client, people, monkeypatch):
    from app.routers import foods as foods_router

    monkeypatch.setattr(
        foods_router, "get_settings",
        lambda: type("S", (), {
            "custom_food_rate_max": 3,
            "rate_limit_window_seconds": 900,
            "max_custom_foods_default": 500,
        })())
    bodies = [{"name": f"f{i}", "calories": 10} for i in range(5)]
    codes = [client.post("/api/v1/foods", headers=people["alice"],
                         json=b).status_code for b in bodies]
    assert codes[:3] == [201, 201, 201]
    assert codes[3] == 429  # per-user budget hit (limit 3)
    r = client.post("/api/v1/foods", headers=people["alice"], json=bodies[4])
    assert r.status_code == 429
    assert r.json()["error"]["code"] == "rate_limited"
    # the scan-miss Retry-After rule (derived from the window, never < 1)
    assert int(r.headers["Retry-After"]) >= 1
    # the limiter is keyed by user: Bob is unaffected
    assert client.post("/api/v1/foods", headers=people["bob"],
                       json={"name": "bob f", "calories": 10}).status_code == 201


# ---------------------------------------------------------------------------
# visibility matrix
# ---------------------------------------------------------------------------


def test_visibility_matrix(client, people):
    mine = _create(client, people["alice"]).json()
    fid = mine["id"]

    # creator finds it by name
    hits = client.get("/api/v1/foods/search?q=granola",
                      headers=people["alice"]).json()
    assert fid in [i["id"] for i in hits["items"]]
    # non-creator does not — search, detail, and (structurally) barcode
    hits = client.get("/api/v1/foods/search?q=granola",
                      headers=people["bob"]).json()
    assert fid not in [i["id"] for i in hits["items"]]
    assert hits["total"] == 0
    foreign = client.get(f"/api/v1/foods/{fid}", headers=people["bob"])
    missing = client.get("/api/v1/foods/999999999", headers=people["bob"])
    assert foreign.status_code == missing.status_code == 404
    assert foreign.json() == missing.json()
    # barcode: custom rows are never source='off', so no code can resolve one
    # (the route is OFF-only by construction — pin the shape anyway)
    assert client.get("/api/v1/foods/barcode/5901234567893",
                      headers=people["bob"]).status_code == 404

    # deep-page reads: even paging past it cannot surface it
    page = client.get("/api/v1/foods/search?q=granola&limit=100&page=1",
                      headers=people["bob"]).json()
    assert all(i["id"] != fid for i in page["items"])


def test_custom_ranks_after_off_in_same_tier(client, people):
    """popularity NULL → NULLS LAST: the creator's custom row lands AFTER the
    OFF hit of the same user language, BEFORE the any-language tail."""
    off = seed_off_product("5907777700001", {"en": "Granola bar"},
                           popularity=50)
    mine = _create(client, people["alice"]).json()["id"]
    hits = client.get("/api/v1/foods/search?q=granola",
                      headers=people["alice"]).json()
    ids = [i["id"] for i in hits["items"]]
    assert ids.index(off) < ids.index(mine)
    # bob never sees it, so his page is just the OFF product
    assert [i["id"] for i in client.get(
        "/api/v1/foods/search?q=granola", headers=people["bob"]).json()["items"]] \
        == [off]


def test_unstamped_custom_stays_shared(client, people):
    """Production-parity arm: rows WITHOUT a created_by stamp (the 0010
    legacy-Sample cohort shape, referenced by a SHARED template) must stay
    visible to everyone — P6a hides only API-stamped custom rows."""
    with sync_conn() as conn:
        fid = conn.execute(
            "INSERT INTO foods (source, source_id, calories, origin_data)"
            " VALUES ('custom', '999000777', 120, '{\"data_type\": \"Sample\"}')"
            " RETURNING id").fetchone()["id"]
        conn.execute("INSERT INTO food_texts (food_id, lang, name)"
                     " VALUES (%s, 'en', 'Legacy sample bread')", (fid,))
    for who in ("alice", "bob"):
        hits = client.get("/api/v1/foods/search?q=sample",
                          headers=people[who]).json()
        assert fid in [i["id"] for i in hits["items"]], who
        assert client.get(f"/api/v1/foods/{fid}",
                          headers=people[who]).status_code == 200


def test_stamped_string_or_number_both_gated(client, people):
    """origin_data->>'created_by' is text either way: a hand-stamped STRING id
    must hide it from others exactly like the number form (no cast error)."""
    with sync_conn() as conn:
        uid = conn.execute("SELECT id FROM users WHERE username='custalice'") \
            .fetchone()["id"]
        fid = conn.execute(
            "INSERT INTO foods (source, source_id, calories, origin_data)"
            " VALUES ('custom', '999000778', 120, %s) RETURNING id",
            (f'{{"created_by": "{uid}"}}',)).fetchone()["id"]
        conn.execute("INSERT INTO food_texts (food_id, lang, name)"
                     " VALUES (%s, 'en', 'String stamped mix')", (fid,))
    assert client.get(f"/api/v1/foods/{fid}", headers=people["alice"]) \
        .status_code == 200
    assert client.get(f"/api/v1/foods/{fid}", headers=people["bob"]) \
        .status_code == 404
    assert fid not in [i["id"] for i in client.get(
        "/api/v1/foods/search?q=stamped", headers=people["bob"]).json()["items"]]


def test_custom_food_survives_deletion_in_history(client, people):
    """FK ON DELETE SET NULL: removing the product keeps logged meals readable
    (label + snapshot), while the product id itself vanishes."""
    mine = _create(client, people["alice"]).json()
    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json={"date": "2024-06-01", "time": "12:00",
              "items": [{"food_id": mine["id"], "grams": 50}]},
    ).json()
    assert created["totals"]["calories"] == 225.0
    with sync_conn() as conn:
        conn.execute("DELETE FROM food_texts WHERE food_id = %s", (mine["id"],))
        conn.execute("DELETE FROM foods WHERE id = %s", (mine["id"],))
    after = client.get(f"/api/v1/meals/{created['id']}",
                       headers=people["alice"]).json()
    assert after["items"][0]["food_id"] is None
    assert after["items"][0]["label"] == "Homemade granola"
    assert after["totals"]["calories"] == 225.0


# ---------------------------------------------------------------------------
# DELETE /foods/{id} (P7d) — the cancel path the negatives audit demanded
# ---------------------------------------------------------------------------


def test_delete_custom_happy_path(client, people):
    mine = _create(client, people["alice"]).json()["id"]
    r = client.delete(f"/api/v1/foods/{mine}", headers=people["alice"])
    assert r.status_code == 204
    assert r.content == b""
    assert client.get(f"/api/v1/foods/{mine}",
                      headers=people["alice"]).status_code == 404
    ids = [i["id"] for i in client.get(
        "/api/v1/foods/search?q=granola",
        headers=people["alice"]).json()["items"]]
    assert mine not in ids


def test_delete_custom_never_confirms_existence(client, people):
    """One 404 shape for: another user's custom, a catalog (OFF) row, the
    unstamped legacy cohort and a plain missing id — the delete predicate is
    'your stamped custom', everything else is indistinguishable."""
    bobs = _create(client, people["bob"]).json()["id"]
    off = seed_off_product("5907777700002", {"en": "Catalog granola"})
    legacy = None
    with sync_conn() as conn:  # the 0010 shape: custom source, NO stamp
        legacy = conn.execute(
            "INSERT INTO foods (source, source_id, calories)"
            " VALUES ('custom', '999000779000', 100) RETURNING id"
        ).fetchone()["id"]
        conn.execute("INSERT INTO food_texts (food_id, lang, name)"
                     " VALUES (%s, 'en', 'Legacy stampless')", (legacy,))
    for fid in (bobs, off, legacy, 999999999):
        r = client.delete(f"/api/v1/foods/{fid}", headers=people["alice"])
        assert r.status_code == 404, (fid, r.text)
        assert r.json()["error"]["code"] == "not_found"
    # and nothing was dropped on the floor:
    assert client.get(f"/api/v1/foods/{off}", headers=people["alice"]) \
        .status_code == 200


def test_delete_custom_requires_auth(client):
    assert client.delete("/api/v1/foods/1").status_code == 401


def test_delete_custom_refused_while_a_my_meal_uses_it(client, people):
    mine = _create(client, people["alice"]).json()["id"]
    tpl = client.post(
        "/api/v1/templates", headers=people["alice"],
        json={"name": "Granola bowl", "servings": 1,
              "ingredients": [{"food_id": mine, "grams": 40}]},
    ).json()
    r = client.delete(f"/api/v1/foods/{mine}", headers=people["alice"])
    assert r.status_code == 409, r.text
    err = r.json()["error"]
    assert err["code"] == "food_in_use"
    assert f"#{tpl['id']}" in err["message"]  # names the blocker
    assert err["details"] == {"template_ids": [tpl["id"]]}
    # the refusal is clean: the food is untouched
    assert client.get(f"/api/v1/foods/{mine}", headers=people["alice"]) \
        .status_code == 200
    # free the line, then the delete succeeds
    assert client.delete(f"/api/v1/templates/{tpl['id']}",
                         headers=people["alice"]).status_code in (200, 204)
    assert client.delete(f"/api/v1/foods/{mine}",
                         headers=people["alice"]).status_code == 204


def test_delete_custom_keeps_history_and_cascades(client, people):
    mine = _create(client, people["alice"]).json()["id"]
    created = client.post(
        "/api/v1/meals", headers=people["alice"],
        json={"date": "2024-06-02", "time": "12:00",
              "items": [{"food_id": mine, "grams": 50}]},
    ).json()
    before = client.get(f"/api/v1/meals/{created['id']}",
                        headers=people["alice"]).json()
    assert client.delete(f"/api/v1/foods/{mine}",
                         headers=people["alice"]).status_code == 204
    after = client.get(f"/api/v1/meals/{created['id']}",
                       headers=people["alice"]).json()
    assert after["items"][0]["food_id"] is None
    assert after["items"][0]["label"] == before["items"][0]["label"]
    assert after["totals"] == before["totals"]  # byte-stable history
    with sync_conn() as conn:
        for table in ("food_texts", "search_aliases", "product_markets"):
            left = conn.execute(
                f"SELECT 1 FROM {table} WHERE food_id = %s", (mine,)
            ).fetchone()
            assert left is None, table


def test_delete_custom_shares_the_write_rate_limit(client, people,
                                                  monkeypatch):
    from app.routers import foods as foods_router

    monkeypatch.setattr(
        foods_router, "get_settings",
        lambda: type("S", (), {
            "custom_food_rate_max": 3,
            "rate_limit_window_seconds": 900,
            "max_custom_foods_default": 500,
        })())
    a = _create(client, people["alice"], name="ra").json()["id"]
    b = _create(client, people["alice"], name="rb").json()["id"]
    assert client.delete(f"/api/v1/foods/{a}",
                         headers=people["alice"]).status_code == 204
    r = client.delete(f"/api/v1/foods/{b}", headers=people["alice"])
    assert r.status_code == 429  # 2 creates + 1 delete = the 3-request budget
    assert r.json()["error"]["code"] == "rate_limited"
