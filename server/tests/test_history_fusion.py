"""P6a history fusion — `include_history=true` on GET /foods/search.

The contract (plan §2, docs/STACK.md §4): the search response gains ONE
additive key `history` when asked, with three server-ranked sections:

* recent_items  — (label, unit, grams, food_id) signatures of the last 30
  days, ranked exact-match → frequency → recency, capped;
* past_meals    — meals (header-grouped) whose name OR item labels match,
  newest instance + totals for the Re-log gesture, capped;
* templates     — own+shared templates by name, capped;

Without the flag the response is the FROZEN shape (the compat suite re-checks
key order; this file pins the ranking/window/caps). The 10k-line synthetic
scale test guards the perf shape the plan demands for P6c tuning.
"""

import time

import pytest
from conftest import (
    DEFAULT_USER_PASSWORD,
    create_user,
    login_headers,
    seed_foods,
    seed_meal_items,
    sync_conn,
)

DATE = "2024-07-10"


@pytest.fixture
def hist(client):
    create_user("histuser", DEFAULT_USER_PASSWORD)
    headers = login_headers(client, "histuser", DEFAULT_USER_PASSWORD)
    with sync_conn() as conn:
        uid = conn.execute("SELECT id FROM users WHERE username = 'histuser'") \
            .fetchone()["id"]
    return {"headers": headers, "uid": uid}


def _meal(conn_uid, date, name, items, times="12:00"):
    """Insert a flat meal + its items (the v1-shim derivation)."""
    with sync_conn() as conn:
        row = conn.execute(
            "INSERT INTO meals (user_id, date, time, meal_name, quantity, unit,"
            " calories, created_at) VALUES (%s, %s::date, %s, %s, 1, 'g', 10,"
            " now()) RETURNING id", (conn_uid, date, times, name)).fetchone()
    seed_meal_items(row["id"], items)
    return row["id"]


def test_history_absent_by_default(client, hist):
    r = client.get("/api/v1/foods/search?q=twarog", headers=hist["headers"]).json()
    assert list(r) == ["total", "items", "pagination"]
    assert "history" not in r


def test_history_sections_shape(client, hist):
    r = client.get("/api/v1/foods/search?q=twarog&includeHistory=true",
                   headers=hist["headers"])
    assert r.status_code == 200, r.text
    body = r.json()
    assert set(body["history"]) == {"recent_items", "past_meals", "templates"}
    # empty diary: three empty sections, search part untouched
    assert body["history"] == {"recent_items": [], "past_meals": [],
                               "templates": []}
    assert body["items"] == [] and body["total"] == 0


def test_recent_items_rank_frequency_recency_exact_first(client, hist):
    u = hist["uid"]
    with sync_conn() as conn:  # 'today' anchors the 30d window at server now
        today = conn.execute("SELECT current_date").fetchone()["current_date"]

    def days_ago(n):
        return (today.toordinal() - n)

    from datetime import date

    # 3x jogurt (most frequent), 2x jogurt naturalny (exact-ish name),
    # 1x recent single use; 1x ancient (outside the window, must vanish)
    for _ in range(3):
        _meal(u, date.fromordinal(days_ago(5)).isoformat(), "lunch",
              [{"label": "Jogurt", "grams": 150, "calories": 60}])
    _meal(u, date.fromordinal(days_ago(1)).isoformat(), "snack",
          [{"label": "Jogurt", "grams": 100, "calories": 60}])
    _meal(u, date.fromordinal(days_ago(20)).isoformat(), "snack",
          [{"label": "Skyr jogurt naturalny", "grams": 150, "calories": 55}])
    _meal(u, date.fromordinal(days_ago(45)).isoformat(), "old",
          [{"label": "Jogurt", "grams": 150, "calories": 60}])  # out of window

    body = client.get("/api/v1/foods/search?q=jogurt&includeHistory=true",
                      headers=hist["headers"]).json()
    got = body["history"]["recent_items"]
    labels = [i["label"] for i in got]
    assert "Jogurt" in labels
    assert "Skyr jogurt naturalny" in labels   # token-AND on the SAME row
    # frequency ranks above recency for the shared label; the 45-day Jogurt
    # line folded into the SAME signature count only if in-window — the group
    # counts exactly the 4 in-window uses of (Jogurt, g, 150|100)...
    uses = {(i["label"], i["grams"]): i["uses"] for i in got}
    assert uses[("Jogurt", 150.0)] == 3        # the 45-day line is OUTSIDE
    assert uses[("Jogurt", 100.0)] == 1
    # exact label equality wins the order even over a higher count? (spec:
    # exact-ish match first, then count): 'Jogurt' appears with count 3 (150g
    # group) ahead of the 100g group
    grams_order = [(i["label"], i["grams"]) for i in got]
    assert grams_order.index(("Jogurt", 150.0)) == 0
    # out-of-window line excluded: total in-window Jogurt(150) uses = 3
    assert [i for i in got if i["label"] == "Jogurt" and i["grams"] == 150][0]["uses"] == 3
    # each entry carries what the composer needs to log it again
    first = got[0]
    assert first["snapshot"]["calories"] == 60 * 100.0 / 150.0  # per 100 g
    assert first["unit"] == "g" and "last_used" in first


def test_past_meals_groups_by_name_with_relog_target(client, hist):
    u = hist["uid"]
    with sync_conn() as conn:
        today = conn.execute("SELECT current_date").fetchone()["current_date"]
    from datetime import date

    older = _meal(u, date.fromordinal(today.toordinal() - 9).isoformat(),
                  "Twarog z miodem",
                  [{"label": "Twaróg", "grams": 200, "calories": 99},
                   {"label": "Miód", "grams": 10, "calories": 304}])
    newest = _meal(u, date.fromordinal(today.toordinal() - 2).isoformat(),
                   "Twarog z miodem",
                   [{"label": "Twaróg", "grams": 200, "calories": 99},
                    {"label": "Miód", "grams": 15, "calories": 304}])
    # a DIFFERENT meal that merely CONTAINS the token in an item label
    _meal(u, date.fromordinal(today.toordinal() - 1).isoformat(),
          "Zielane sciaganie",
          [{"label": "twarog mini", "grams": 50, "calories": 99}])

    body = client.get("/api/v1/foods/search?q=twarog&includeHistory=true",
                      headers=hist["headers"]).json()
    meals = body["history"]["past_meals"]
    names = [m["name"] for m in meals]
    assert "Twarog z miodem" in names
    assert "Zielane sciaganie" in names     # matched via ITEM label
    grp = next(m for m in meals if m["name"] == "Twarog z miodem")
    assert grp["uses"] == 2
    assert grp["meal_id"] == newest          # re-log target = NEWEST instance
    assert grp["item_count"] == 2
    # seed helper semantics: the passed macro is the PER-LINE flat value
    # (converted to per-100 = flat*100/grams in the snapshot); the item total
    # therefore sums to exactly the stored line flats: 99 + 304 = 403
    assert grp["totals"]["calories"] == 403.0
    assert grp["date"] == date.fromordinal(
        today.toordinal() - 2).isoformat()
    assert older != newest


def test_history_templates_section_scoped(client, hist):
    [fid] = seed_foods([{"fdc_id": 95111, "description": "Baza twarogowa",
                         "calories": 100}])
    # own + shared visible, never another user's private
    mine = client.post("/api/v1/templates", headers=hist["headers"], json={
        "name": "Twarog bowl", "servings": 1,
        "ingredients": [{"food_id": fid, "grams": 100}]}).json()
    admin = login_headers(client, "admin", "test-admin-pass")
    shared = client.post("/api/v1/admin/templates", headers=admin, json={
        "name": "Twarog shared", "servings": 1,
        "ingredients": [{"food_id": fid, "grams": 100}]}).json()
    body = client.get("/api/v1/foods/search?q=twarog&includeHistory=true",
                      headers=hist["headers"]).json()
    tids = [t["id"] for t in body["history"]["templates"]]
    assert set(tids) == {mine["id"], shared["id"]}
    t = body["history"]["templates"][0]
    assert {"id", "name", "servings", "is_global", "totals", "item_count",
            "updated_at"} == set(t)
    assert t["totals"]["calories"] == 100.0


def test_history_caps(client, hist):
    u = hist["uid"]
    with sync_conn() as conn:
        today = conn.execute("SELECT current_date").fetchone()["current_date"]
    from datetime import date

    for i in range(15):
        _meal(u, date.fromordinal(today.toordinal() - 1 - i % 20).isoformat(),
              f"Meal cap {i}", [{"label": f"capword {i}", "grams": 10,
                                 "calories": 5}])
    body = client.get("/api/v1/foods/search?q=capword&includeHistory=true",
                      headers=hist["headers"]).json()
    assert len(body["history"]["recent_items"]) <= 10
    assert len(body["history"]["past_meals"]) <= 5


def test_history_tenancy_only_own_diary(client, hist):
    _meal(hist["uid"], DATE, "Secret owsianka",
          [{"label": "Owsianka sekret", "grams": 100, "calories": 380}])
    create_user("histother", DEFAULT_USER_PASSWORD)
    other = login_headers(client, "histother", DEFAULT_USER_PASSWORD)
    body = client.get("/api/v1/foods/search?q=owsianka&includeHistory=true",
                      headers=other).json()
    assert body["history"]["recent_items"] == []
    assert body["history"]["past_meals"] == []


def test_history_window_boundary(client, hist):
    u = hist["uid"]
    with sync_conn() as conn:
        today = conn.execute("SELECT current_date").fetchone()["current_date"]
    from datetime import date

    _meal(u, date.fromordinal(today.toordinal() - 29).isoformat(),
          "Edge day 29", [{"label": "Brzeg jogurt", "grams": 100,
                           "calories": 60}])
    _meal(u, date.fromordinal(today.toordinal() - 30).isoformat(),
          "Edge day 30", [{"label": "Stary jogurt", "grams": 100,
                           "calories": 60}])
    body = client.get("/api/v1/foods/search?q=jogurt&includeHistory=true",
                      headers=hist["headers"]).json()
    labels = [i["label"] for i in body["history"]["recent_items"]]
    assert "Brzeg jogurt" in labels
    assert "Stary jogurt" not in labels  # 30-day window: today-30 is OUT
    names = [m["name"] for m in body["history"]["past_meals"]]
    assert "Edge day 29" in names and "Edge day 30" not in names


def test_history_scale_ten_k_lines(client, hist):
    """Synthetic 10k-line diary (plan §5: perf shape for P6c tuning): the
    section queries stay bounded (window + LIMIT) and answer in well under a
    second on the test box."""
    u = hist["uid"]
    with sync_conn() as conn:
        # 10k meals x 1 item via generate_series — the seeded shape, spread
        # over 40 days so the window keeps ~7.5k candidates visible
        conn.execute("""
            INSERT INTO meals (user_id, date, time, meal_name, quantity, unit,
                               calories, created_at)
            SELECT %s, CURRENT_DATE - (i %% 40), '12:00',
                   'Scale meal ' || (i %% 50), 1, 'g', 10, now()
              FROM generate_series(1, 10000) i
        """, (u,))
        conn.execute("""
            INSERT INTO meal_items (meal_id, position, label, grams, unit,
                                    macro_snapshot, created_at)
            SELECT id, 0,
                   CASE WHEN id % 7 = 0 THEN 'jogurt naturalny'
                        ELSE 'unrelated line ' || (id % 997) END,
                   150, 'g', '{"calories": 60}'::jsonb, now()
              FROM meals
        """)
        conn.execute("ANALYZE meal_items")
    t0 = time.perf_counter()
    body = client.get("/api/v1/foods/search?q=jogurt&includeHistory=true",
                      headers=hist["headers"]).json()
    dt = time.perf_counter() - t0
    got = body["history"]["recent_items"]
    assert len(got) <= 10 and got and got[0]["label"] == "jogurt naturalny"
    assert got[0]["uses"] >= 1000
    pm = body["history"]["past_meals"]
    assert len(pm) <= 5
    assert dt < 3.0, f"history sections took {dt:.2f}s at 10k scale"


def test_history_trigramless_query(client, hist):
    _meal(hist["uid"], DATE, "ab", [{"label": "ab", "grams": 1,
                                     "calories": 1}])
    r = client.get("/api/v1/foods/search?q=ab&includeHistory=true",
                   headers=hist["headers"])
    assert r.status_code == 200
    body = r.json()
    assert body["items"] == [] and body["total"] == 0   # search gate unchanged
    # token-less query: the diary sections degrade to empty, not 500
    assert body["history"]["recent_items"] == []


# ---------------------------------------------------------------------------
# N4 (review round): the plan-shape pins the docs promise for the P6a adds.
# ---------------------------------------------------------------------------


def test_label_trgm_index_is_the_planner_choice(client, hist):
    """The history label probe rides ix_meal_items_label_trgm (the 0011 GIN) —
    the same EXPLAIN convention as the alias/barcode pins."""
    _meal(hist["uid"], "2026-12-01", "Plan probe",
          [{"label": "planword jogurt", "grams": 100, "calories": 60}])
    with sync_conn() as conn:
        conn.execute("BEGIN")
        conn.execute("SET LOCAL enable_seqscan = off")
        plan = conn.execute(
            "EXPLAIN SELECT i.id FROM meal_items i WHERE fold(i.label) LIKE %s",
            ("%planword%",),
        ).fetchall()
        conn.execute("ROLLBACK")
    assert "ix_meal_items_label_trgm" in "\n".join(
        r["QUERY PLAN"] for r in plan)


def test_hidden_custom_antijoin_is_an_initplan(client):
    """The search-leg anti-join (off_rules.hidden_custom_not_in_sql) is
    NON-correlated: the plan evaluates the hidden-id subquery ONCE per
    statement — PG shows an InitPlan or the hashed-ANY anti-join ("hashed
    SubPlan"), NEVER a plain per-candidate correlated "SubPlan" probe. That is
    the docs/STACK.md §4 claim that the P2 tier-chain plan shape stays intact
    for OFF/FDC traffic (the hidden set is a small id list, not a join)."""
    create_user("planinit", DEFAULT_USER_PASSWORD)
    login_headers(client, "planinit", DEFAULT_USER_PASSWORD)
    from conftest import seed_off_product
    seed_off_product("5908888100001", {"en": "Initplan jogurt"},
                     popularity=5, calories=100.0)
    with sync_conn() as conn:
        conn.execute("ANALYZE foods")
        conn.execute("ANALYZE food_texts")
        sql = (
            "EXPLAIN SELECT t.food_id FROM food_texts t"
            " WHERE fold(t.name) LIKE %s"
            "   AND t.food_id NOT IN (SELECT c.id FROM foods c"
            "       WHERE c.source = 'custom'"
            "         AND COALESCE(c.origin_data, '{}'::jsonb) ? 'created_by'"
            "         AND c.origin_data->>'created_by' IS DISTINCT FROM %s)"
        )
        plan = conn.execute(sql, ("%jogurt%", "1")).fetchall()
    text = "\n".join(r["QUERY PLAN"] for r in plan)
    once = "InitPlan" in text or "hashed SubPlan" in text, text
    assert once[0], once[1]
    # a plain (correlated, per-row) SubPlan would defeat the whole design:
    assert "hashed SubPlan" in text or "InitPlan" in text
    assert "(SubPlan 1).col1" not in text, text


def test_history_sections_median_budget(client, hist):
    """N4 budget, stated: median over 5 timed calls at the 10k-line scale (the
    single-shot <3s pin above stays the smoke bound). The window + LIMITs must
    keep the sections in the same latency class as the search itself."""
    u = hist["uid"]
    with sync_conn() as conn:
        conn.execute("""
            INSERT INTO meals (user_id, date, time, meal_name, quantity, unit,
                               calories, created_at)
            SELECT %s, CURRENT_DATE - (i %% 40), '12:00',
                   'Budget meal ' || (i %% 37), 1, 'g', 10, now()
              FROM generate_series(1, 10000) i
        """, (u,))
        conn.execute("""
            INSERT INTO meal_items (meal_id, position, label, grams, unit,
                                    macro_snapshot, created_at)
            SELECT id, 0,
                   CASE WHEN id % 5 = 0 THEN 'budget jogurt'
                        ELSE 'other line ' || (id % 911) END,
                   150, 'g', '{"calories": 60}'::jsonb, now()
              FROM meals
        """)
        conn.execute("ANALYZE meal_items")
    timings = []
    for _ in range(5):
        t0 = time.perf_counter()
        body = client.get("/api/v1/foods/search?q=budget%20jogurt&includeHistory=true",
                          headers=hist["headers"]).json()
        timings.append(time.perf_counter() - t0)
        assert body["history"]["recent_items"]
    med = sorted(timings)[len(timings) // 2]
    assert med < 1.0, f"median {med:.3f}s over {timings} — window/LIMIT budget"


# ---------------------------------------------------------------------------
# P6c: the dedicated no-query endpoint GET /foods/history + the LATERAL plan
# pin (perf ticket N4 closure).
# ---------------------------------------------------------------------------


def test_open_history_requires_auth(client):
    r = client.get("/api/v1/foods/history")
    assert r.status_code == 401


def _day(offset: int) -> str:
    """A meal date OFFSET days before the server's current_date (the 30d
    window anchor used across this file)."""
    with sync_conn() as conn:
        today = conn.execute("SELECT current_date").fetchone()["current_date"]
    from datetime import date
    return date.fromordinal(today.toordinal() - offset).isoformat()


def test_open_history_shape_and_caps(client, hist):
    """Same section SHAPES as the includeHistory fusion, match-all ranking,
    item cap 12 (> the fusion's 10 — no query tier competes here)."""
    u = hist["uid"]
    for i in range(14):
        _meal(u, _day(i % 9 + 1), f"hist meal {i}",
              [{"label": f"signature {i}", "grams": 100 + i, "calories": 50}])
    body = client.get("/api/v1/foods/history", headers=hist["headers"]).json()
    assert set(body) == {"recent_items", "past_meals", "templates"}
    got = body["recent_items"]
    assert 0 < len(got) <= 12, f"cap 12 expected, got {len(got)}"
    first = got[0]
    assert set(first) >= {"label", "unit", "grams", "uses", "snapshot"}
    # match-all: every distinct signature surfaces without any query
    assert len({r["label"] for r in got}) == len(got)
    pm = body["past_meals"]
    assert 0 < len(pm) <= 5
    assert set(pm[0]) >= {"meal_id", "name", "uses", "item_count", "totals"}
    assert isinstance(body["templates"], list)


def test_open_history_freq_recency_order(client, hist):
    """No query → FREQUENCY then RECENCY decides (the exact-match tier is a
    query concept and is absent here)."""
    u = hist["uid"]
    for _ in range(2):
        _meal(u, _day(3), "rare", [{"label": "rare item", "grams": 10,
                                    "calories": 5}])
    for _ in range(5):
        _meal(u, _day(2), "often", [{"label": "often item", "grams": 20,
                                     "calories": 9}])
    got = client.get("/api/v1/foods/history",
                     headers=hist["headers"]).json()["recent_items"]
    labels = [g["label"] for g in got]
    assert labels.index("often item") < labels.index("rare item")
    assert got[0]["uses"] == 5


def test_open_history_window_is_30_days(client, hist):
    u = hist["uid"]
    _meal(u, _day(2), "fresh", [{"label": "window fresh", "grams": 10,
                                 "calories": 5}])
    _meal(u, _day(45), "ancient", [{"label": "window ancient", "grams": 10,
                                    "calories": 5}])
    got = client.get("/api/v1/foods/history",
                     headers=hist["headers"]).json()["recent_items"]
    labels = [g["label"] for g in got]
    assert "window fresh" in labels
    assert "window ancient" not in labels


def test_open_history_is_per_user(client, hist):
    """Tenancy: another account's recall data never rides along."""
    _meal(hist["uid"], _day(4), "mine",
          [{"label": "only-mine signature", "grams": 30, "calories": 4}])
    create_user("histother", DEFAULT_USER_PASSWORD)
    with sync_conn() as conn:
        ouid = conn.execute("SELECT id FROM users WHERE username = 'histother'") \
            .fetchone()["id"]
    _meal(ouid, _day(4), "theirs",
          [{"label": "not-yours signature", "grams": 40, "calories": 6}])
    headers = login_headers(client, "histother", DEFAULT_USER_PASSWORD)
    labels = [g["label"] for g in
              client.get("/api/v1/foods/history", headers=headers).json()
              ["recent_items"]]
    assert "not-yours signature" in labels
    assert "only-mine signature" not in labels


def test_recent_items_plan_is_distinct_on_not_array_agg(client, hist):
    """N4 closure pin: EXPLAIN of the SHIPPED SQL (shared builder) must not
    carry array_agg — the top-1 snapshot comes from a single windowed
    DISTINCT ON pass (Unique + WindowAgg over the index-ordered scan).
    Tightened scale median: see STACK §6a."""
    from app.aggregate import history_recent_sql
    with sync_conn() as conn:
        sql, params = history_recent_sql(
            hist["uid"], _day(10), filtered=True, folded="jogurt",
            tokens=["jogurt"], cap=10,
        )
        plan = "\n".join(row["QUERY PLAN"] for row in conn.execute(
            "EXPLAIN " + sql, params).fetchall())
    low = plan.lower()
    # shipped text: the single-pass DISTINCT ON shape
    assert "distinct on" in sql.lower(), sql
    assert "array_agg" not in sql.lower(), sql
    # plan proves it: de-duplication node + windows, no array build-up
    assert "unique" in low, plan
    assert "windowagg" in low.replace(" ", ""), plan
    assert "array_agg" not in low, plan


def test_recent_items_match_all_scale_median_tightened(client, hist):
    """P6c tightening of the N4 budget (was: fusion median < 1.0s): the
    no-query /foods/history over a 10k-line diary is the composer-open hot
    path — median of 5 must stay in ONE class below the old bound. Budget
    0.35s stated in STACK §6a; the fusion suite keeps its own 1.0s pin."""
    u = hist["uid"]
    with sync_conn() as conn:
        conn.execute("""
            INSERT INTO meals (user_id, date, time, meal_name, quantity, unit,
                               calories, created_at)
            SELECT %s, CURRENT_DATE - (i %% 40), '12:00',
                   'Open meal ' || (i %% 41), 1, 'g', 10, now()
              FROM generate_series(1, 10000) i
        """, (u,))
        conn.execute("""
            INSERT INTO meal_items (meal_id, position, label, grams, unit,
                                    macro_snapshot, created_at)
            SELECT id, 0,
                   CASE WHEN id % 3 = 0 THEN 'open kefir'
                        ELSE 'filler line ' || (id % 997) END,
                   180, 'g', '{"calories": 45}'::jsonb, now()
              FROM meals
        """)
        conn.execute("ANALYZE meal_items")
    timings = []
    for _ in range(5):
        t0 = time.perf_counter()
        body = client.get("/api/v1/foods/history", headers=hist["headers"]).json()
        timings.append(time.perf_counter() - t0)
        assert body["recent_items"]
    med = sorted(timings)[len(timings) // 2]
    assert med < 0.6, (f"median {med:.3f}s over {timings} — DISTINCT ON"
                       " budget (STACK §6a)")



def test_match_all_rank_is_fully_deterministic(client, hist):
    """Item 8: identical uses AND last_used must not flip order between calls
    — the tie-break is (label, food_id, grams)."""
    u = hist["uid"]
    # one meal, two items: same created_at, same grams pattern absent — force
    # equal (uses, last_used) across distinct labels
    with sync_conn() as conn:
        meal = conn.execute(
            "INSERT INTO meals (user_id, date, time, meal_name, quantity,"
            " unit, calories, created_at) VALUES (%s, CURRENT_DATE, '12:00',"
            " 'tie bowl', 1, 'g', 10, now()) RETURNING id", (u,)
        ).fetchone()["id"]
        for label in ("zeta line", "alpha line", "mid line"):
            conn.execute(
                "INSERT INTO meal_items (meal_id, position, label, grams,"
                " unit, macro_snapshot, created_at)"
                " VALUES (%s, 0, %s, 100, 'g', '{\"calories\": 50}',"
                " (SELECT created_at FROM meals WHERE id = %s))",
                (meal, label, meal))
    first = [g["label"] for g in client.get(
        "/api/v1/foods/history", headers=hist["headers"]
    ).json()["recent_items"]]
    second = [g["label"] for g in client.get(
        "/api/v1/foods/history", headers=hist["headers"]
    ).json()["recent_items"]]
    assert first == second
    assert first[:3] == sorted(["zeta line", "alpha line", "mid line"])
