"""The MCP tools (app/mcp_tools.py), driven through POST /mcp."""

import pytest
from conftest import (
    DEFAULT_USER_PASSWORD,
    create_user,
    seed_off_product,
    sync_conn,
)
from mcp_support import call, connect, mcp_client, parallel, rpc

DAY = "2024-03-05"


@pytest.fixture
def mcp(monkeypatch):
    with mcp_client(monkeypatch) as client:
        create_user("alice")
        create_user("bob")
        yield client


@pytest.fixture
def alice(mcp):
    return connect(mcp, username="alice", password=DEFAULT_USER_PASSWORD)[1]["access_token"]


@pytest.fixture
def bob(mcp):
    return connect(mcp, username="bob", password=DEFAULT_USER_PASSWORD)[1]["access_token"]


def ok(result):
    is_error, value = result
    assert not is_error, value
    return value


def error(result) -> str:
    is_error, value = result
    assert is_error, value
    return value


def meal_count() -> int:
    with sync_conn() as conn:
        return conn.execute("SELECT count(*) AS n FROM meals").fetchone()["n"]


SOUP = {"label": "Tomato soup", "calories": 250, "protein": 7, "carbs": 33, "fat": 9}


def test_tool_list(mcp, alice):
    r = rpc(mcp, alice, "initialize", {
        "protocolVersion": "2025-11-25", "capabilities": {},
        "clientInfo": {"name": "t", "version": "1"}})
    assert r.status_code == 200, r.text
    assert r.json()["result"]["serverInfo"]["name"] == "Diet Tracker"
    tools = {t["name"]: t for t in
             rpc(mcp, alice, "tools/list").json()["result"]["tools"]}
    assert set(tools) == {"search_food", "log_meal", "get_day"}
    assert "TOTAL" in str(tools["log_meal"]["inputSchema"])
    assert tools["get_day"]["annotations"]["readOnlyHint"] is True


def test_catalog_search_and_log(mcp, alice):
    food_id = seed_off_product(
        "5900000000015", {"en": "Greek yoghurt"}, calories=60, protein=10,
        carbs=4, fat=0.4)
    found = ok(call(mcp, alice, "search_food", {"query": "yoghurt"}))
    assert found["foods"][0]["food_id"] == food_id
    assert found["foods"][0]["per_100"]["calories"] == 60

    meal = ok(call(mcp, alice, "log_meal", {
        "date": DAY, "time": "08:15", "items": [{"food_id": food_id, "grams": 150}]}))
    assert meal["meal_type"] == "breakfast"
    assert meal["totals"]["calories"] == 90 and meal["totals"]["protein"] == 15
    assert meal["items"][0]["label"] == "Greek yoghurt"


@pytest.mark.parametrize("grams,unit,amount", [(350, "g", 350), (None, "portion", 1),
                                               (37, "g", 37)])
def test_free_text_totals_are_stored_per_100(mcp, alice, grams, unit, amount):
    item = dict(SOUP) if grams is None else {**SOUP, "grams": grams}
    meal = ok(call(mcp, alice, "log_meal", {"date": DAY, "items": [item]}))
    assert meal["totals"] == {"calories": 250, "protein": 7, "carbs": 33, "fat": 9,
                              "fiber": 0, "sugar": 0}
    assert (meal["items"][0]["unit"], meal["items"][0]["amount"]) == (unit, amount)
    with sync_conn() as conn:
        snapshot = conn.execute("SELECT macro_snapshot FROM meal_items").fetchone()
    assert snapshot["macro_snapshot"]["calories"] == pytest.approx(25000 / amount)


def test_get_day(mcp, alice):
    for time in ("08:00", "13:00"):
        ok(call(mcp, alice, "log_meal", {"date": DAY, "time": time, "items": [SOUP]}))
    day = ok(call(mcp, alice, "get_day", {"date": DAY}))
    assert day["meal_count"] == 2 and day["totals"]["calories"] == 500
    assert [m["meal_type"] for m in day["meals"]] == ["breakfast", "lunch"]
    assert ok(call(mcp, alice, "get_day", {"date": "2024-03-06"}))["meals"] == []


@pytest.mark.parametrize("item,needle", [
    ({"food_id": 999999, "grams": 10}, "Unknown food_id"),
    ({"food_id": 1}, "grams is required"),
    ({"food_id": 1, "grams": 5, "calories": 1}, "only food_id and grams"),
    ({"label": "x"}, "label + calories"),
    ({"label": "x", "calories": -1}, "calories"),
    ({"label": "x", "calories": 1, "grams": 0}, "grams"),
    ({"label": "x", "calories": 100000, "grams": 0.001}, "calories"),
    ({"label": "x", "calories": 1, "kcal": 2}, "kcal"),
])
def test_useful_errors_log_nothing(mcp, alice, item, needle):
    assert needle in error(call(mcp, alice, "log_meal", {"date": DAY, "items": [item]}))
    assert meal_count() == 0


def test_bad_dates(mcp, alice):
    assert "date" in error(call(mcp, alice, "get_day", {"date": "2024-02-30"}))
    assert "date" in error(call(mcp, alice, "log_meal", {"date": "soon", "items": [SOUP]}))


def test_request_id_makes_retries_safe(mcp, alice, bob):
    args = {"date": DAY, "items": [SOUP], "request_id": "r-1"}
    first = ok(call(mcp, alice, "log_meal", args))
    second = ok(call(mcp, alice, "log_meal", args))
    assert (first["already_logged"], second["already_logged"]) == (False, True)
    assert first["meal_id"] == second["meal_id"] and meal_count() == 1
    assert "different meal" in error(
        call(mcp, alice, "log_meal", {**args, "date": "2024-03-06"}))
    # keys are per user
    assert not ok(call(mcp, bob, "log_meal", args))["already_logged"]
    with sync_conn() as conn:
        conn.execute("DELETE FROM meals WHERE id = %s", (first["meal_id"],))
    assert "deleted" in error(call(mcp, alice, "log_meal", args))
    assert meal_count() == 1


def test_failed_log_does_not_burn_the_request_id(mcp, alice):
    bad = {"date": DAY, "request_id": "r-2", "items": [{"food_id": 999999, "grams": 1}]}
    error(call(mcp, alice, "log_meal", bad))
    ok(call(mcp, alice, "log_meal", {**bad, "items": [SOUP]}))


def test_tenancy(mcp, alice, bob):
    ok(call(mcp, alice, "log_meal", {"date": DAY, "items": [SOUP]}))
    assert ok(call(mcp, bob, "get_day", {"date": DAY}))["meal_count"] == 0
    # alice's private product is invisible and unloggable for bob
    with sync_conn() as conn:
        uid = conn.execute("SELECT id FROM users WHERE username='alice'").fetchone()["id"]
        food_id = conn.execute(
            "INSERT INTO foods (source, source_id, calories, origin_data) VALUES"
            " ('custom', 'c-1', 100, jsonb_build_object('created_by', %s::text))"
            " RETURNING id", (str(uid),)).fetchone()["id"]
        conn.execute("INSERT INTO food_texts (food_id, lang, name)"
                     " VALUES (%s, 'en', 'Secret granola')", (food_id,))
    assert ok(call(mcp, alice, "search_food", {"query": "granola"}))["total"] == 1
    assert ok(call(mcp, bob, "search_food", {"query": "granola"}))["total"] == 0
    assert "Unknown food_id" in error(call(mcp, bob, "log_meal", {
        "date": DAY, "items": [{"food_id": food_id, "grams": 10}]}))


def test_rate_limit_is_per_user(monkeypatch):
    with mcp_client(monkeypatch, RATE_LIMIT_MAX="12") as c:
        create_user("alice")
        create_user("bob")
        a = connect(c, username="alice", password=DEFAULT_USER_PASSWORD)[1]
        b = connect(c, username="bob", password=DEFAULT_USER_PASSWORD)[1]
        codes = [rpc(c, a["access_token"], "tools/list").status_code for _ in range(13)]
        assert codes[-1] == 429 and codes[:12] == [200] * 12
        assert rpc(c, b["access_token"], "tools/list").status_code == 200


def test_oversized_free_text_message(mcp, alice):
    def message(**item):
        return error(call(mcp, alice, "log_meal", {
            "date": DAY, "items": [{"label": "feast", **item}]}))

    no_grams = message(calories=12000)
    assert "12000 kcal" in no_grams and "limit 10000 kcal" in no_grams
    assert "pass grams" in no_grams
    assert "check grams=0.001" in message(calories=100000, grams=0.001)
    assert meal_count() == 0
    ok(call(mcp, alice, "log_meal", {
        "date": DAY, "items": [{"label": "feast", "calories": 12000, "grams": 4000}]}))


def test_parallel_log_meal_with_one_request_id(mcp, alice):
    args = {"date": DAY, "items": [SOUP], "request_id": "same"}
    results = parallel(*[lambda: ok(call(mcp, alice, "log_meal", args))] * 6)
    assert len({r["meal_id"] for r in results}) == 1 and meal_count() == 1
    assert sorted(r["already_logged"] for r in results) == [False] + [True] * 5


def test_parallel_calls_by_two_users_stay_separate(mcp, alice, bob):
    def log(token, who, n):
        return lambda: ok(call(mcp, token, "log_meal", {
            "date": DAY, "items": [{"label": f"{who}-{n}", "calories": 10}]}))

    parallel(*[log(t, w, n) for n in range(6)
               for t, w in ((alice, "alice"), (bob, "bob"))])
    days = parallel(*[
        lambda t=t: ok(call(mcp, t, "get_day", {"date": DAY})) for t in (alice, bob) * 3])
    for day, who in zip(days, ("alice", "bob") * 3):
        assert day["meal_count"] == 6
        assert {m["name"] for m in day["meals"]} == {f"{who}-{n}" for n in range(6)}
