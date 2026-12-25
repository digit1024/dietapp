import math

import pytest
from conftest import sample_meal, seed_meals, strict_json

from app import aggregate as agg

DATE = "2024-01-15"


def test_list_empty(client, auth):
    r = client.get("/api/v1/meals", headers=auth)
    assert r.status_code == 200
    body = r.json()
    assert body["total"] == 0
    assert body["items"] == []
    assert body["pagination"]["total_pages"] == 0


def test_list_all(client, auth):
    seed_meals([
        sample_meal(meal_name="Breakfast", calories=300, time="08:00"),
        sample_meal(meal_name="Lunch", calories=500, time="13:00"),
    ])
    body = client.get("/api/v1/meals", headers=auth).json()
    assert body["total"] == 2
    assert len(body["items"]) == 2
    # date DESC, time ASC within a date
    assert [m["meal_name"] for m in body["items"]] == ["Breakfast", "Lunch"]


def test_list_date_today_alias(client, auth):
    today = agg.today()
    seed_meals([sample_meal(date=today), sample_meal(date="2024-01-15")])
    body = client.get("/api/v1/meals?date=today", headers=auth).json()
    assert body["total"] == 1
    assert body["items"][0]["date"] == today


def test_list_filters_by_date(client, auth):
    seed_meals([
        sample_meal(date="2024-01-15", time="08:00"),
        sample_meal(date="2024-01-16", time="08:00"),
    ])
    body = client.get("/api/v1/meals?date=2024-01-16", headers=auth).json()
    assert body["total"] == 1
    assert body["items"][0]["date"] == "2024-01-16"


def test_get_by_id(client, auth):
    created = seed_meals([sample_meal()])[0]
    r = client.get(f"/api/v1/meals/{created['id']}", headers=auth)
    assert r.status_code == 200
    assert r.json()["meal_name"] == "Test Meal"
    assert r.json()["calories"] == 400


def test_get_missing_is_404(client, auth):
    r = client.get("/api/v1/meals/9999", headers=auth)
    assert r.status_code == 404
    assert r.json()["error"] == {
        "code": "not_found", "message": "Meal not found", "details": {},
    }


def test_get_non_integer_id_is_4xx(client, auth):
    assert client.get("/api/v1/meals/abc", headers=auth).status_code == 422


def test_create_valid(client, auth):
    payload = sample_meal(meal_name="Chicken Salad", calories=350)
    r = client.post("/api/v1/meals", headers=auth, json=payload)
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["id"]
    assert body["meal_name"] == "Chicken Salad"
    assert body["calories"] == 350
    assert body["meal_type"] == "lunch"  # derived from time, never stored
    assert body["created_at"]


def test_create_accepts_legacy_camel_case_name(client, auth):
    payload = sample_meal()
    payload["mealName"] = payload.pop("meal_name")
    r = client.post("/api/v1/meals", headers=auth, json=payload)
    assert r.status_code == 201
    assert r.json()["meal_name"] == "Test Meal"


@pytest.mark.parametrize(
    "override",
    [
        {"meal_name": ""},
        {"meal_name": "   "},
        {"date": "15-01-2024"},
        {"date": "2024-02-30"},
        {"date": "2024-1-5"},
        {"time": "25:00"},
        {"time": "12:60"},
        {"time": "1230"},
        {"quantity": 0},
        {"quantity": -1},
        {"calories": -1},
        {"unit": ""},
        {"protein": -0.5},
    ],
)
def test_create_rejects_invalid_field(client, auth, override):
    r = client.post("/api/v1/meals", headers=auth, json=sample_meal(**override))
    assert r.status_code == 422, (override, r.text)
    assert r.json()["error"]["code"] == "validation_error"


@pytest.mark.parametrize("missing", ["meal_name", "date", "time", "quantity", "unit", "calories"])
def test_create_rejects_missing_required_field(client, auth, missing):
    payload = sample_meal()
    del payload[missing]
    r = client.post("/api/v1/meals", headers=auth, json=payload)
    assert r.status_code == 422, (missing, r.text)


def test_update(client, auth):
    created = seed_meals([sample_meal(time="08:00")])[0]
    r = client.put(
        f"/api/v1/meals/{created['id']}",
        headers=auth,
        json={"calories": 500, "time": "13:15"},
    )
    assert r.status_code == 200
    body = r.json()
    assert body["calories"] == 500
    assert body["time"] == "13:15"
    assert body["meal_type"] == "lunch"  # recalculated from the new time
    assert body["meal_name"] == "Test Meal"  # untouched field preserved


def test_update_validates_payload(client, auth):
    # PUT had no validation at all in the Express backend; it does now.
    # (P6a N1: quantity 0 is now the v1-client SENTINEL meaning "recompute
    # from items" — the negative case keeps the strictness pin here.)
    created = seed_meals([sample_meal()])[0]
    assert client.put(
        f"/api/v1/meals/{created['id']}", headers=auth, json={"date": "nope"}
    ).status_code == 422
    assert client.put(
        f"/api/v1/meals/{created['id']}", headers=auth, json={"quantity": -1}
    ).status_code == 422


def test_update_rejects_explicit_null_for_required_column(client, auth):
    created = seed_meals([sample_meal()])[0]
    r = client.put(f"/api/v1/meals/{created['id']}", headers=auth, json={"date": None})
    assert r.status_code == 422


def test_update_missing_is_404(client, auth):
    r = client.put("/api/v1/meals/9999", headers=auth, json={"calories": 1})
    assert r.status_code == 404
    assert r.json()["error"]["code"] == "not_found"


def test_delete(client, auth):
    created = seed_meals([sample_meal()])[0]
    r = client.delete(f"/api/v1/meals/{created['id']}", headers=auth)
    assert r.status_code == 204
    assert r.content == b""
    assert client.get("/api/v1/meals", headers=auth).json()["total"] == 0


def test_delete_missing_is_404(client, auth):
    r = client.delete("/api/v1/meals/9999", headers=auth)
    assert r.status_code == 404
    assert r.json()["error"]["code"] == "not_found"


def test_daily_summary_totals(client, auth):
    seed_meals([
        sample_meal(meal_name="Breakfast", calories=300, protein=20, carbs=40, fat=10,
                    fiber=4, sugar=5, time="08:00"),
        sample_meal(meal_name="Lunch", calories=500, protein=30, carbs=60, fat=20,
                    fiber=6, sugar=8, time="12:30"),
    ])
    body = client.get(f"/api/v1/meals/summary/{DATE}", headers=auth).json()
    assert body["date"] == DATE
    assert body["total_calories"] == 800
    assert body["total_protein"] == 50
    assert body["total_carbs"] == 100
    assert body["total_fat"] == 30
    # fiber/sugar were documented by the old Swagger spec but never totalled
    assert body["total_fiber"] == 10
    assert body["total_sugar"] == 13
    assert body["meal_count"] == 2
    assert [m["meal_name"] for m in body["meals"]] == ["Breakfast", "Lunch"]
    assert body["meals"][0]["meal_type"] == "breakfast"


def test_daily_summary_for_empty_day(client, auth):
    body = client.get("/api/v1/meals/summary/2024-01-01", headers=auth).json()
    assert body["total_calories"] == 0
    assert body["meal_count"] == 0
    assert body["meals"] == []


def test_summaries_never_500_on_extreme_stored_data(client, auth):
    """Rows stored before the input bounds existed (1e308 is finite, so the old
    FiniteFloat accepted it) would overflow SUM(double precision) and turn every
    later summary into a 500. The SQL clamp must keep the response 200 and its
    body strictly finite JSON."""
    seed_meals([
        sample_meal(meal_name="a", calories=1e308, protein=1e308, time="08:00"),
        sample_meal(meal_name="b", calories=1e308, protein=1e308, time="12:30"),
    ])
    daily = client.get(f"/api/v1/meals/summary/{DATE}", headers=auth)
    assert daily.status_code == 200, daily.text[:300]
    body = strict_json(daily.text)  # rejects bare Infinity/NaN tokens
    assert math.isfinite(body["total_calories"])
    assert body["total_calories"] == 2 * agg.SUM_CAP  # clamped per row

    weekly = client.get(
        f"/api/v1/meals/summary/weekly?end={DATE}&days=7", headers=auth
    )
    assert weekly.status_code == 200, weekly.text[:300]
    wbody = strict_json(weekly.text)
    assert math.isfinite(wbody["averages"]["calories"])
    # One day at the clamped total, averaged over the 7-day window.
    assert wbody["averages"]["calories"] == pytest.approx(2 * agg.SUM_CAP / 7)


def test_round_never_returns_a_non_finite_number():
    # Last line of defence independent of the SQL clamp: a single inf/nan here
    # would 500 every summary via JSONResponse(allow_nan=False).
    assert agg._round(float("inf")) == agg.SUM_CAP
    assert agg._round(float("-inf")) == 0.0
    assert agg._round(float("nan")) == 0.0
    assert agg._round(None) == 0.0
    assert agg._round(object()) == 0.0  # not float()-convertible
    assert agg._round(12.345) == 12.35


def test_daily_summary_rejects_bad_date(client, auth):
    r = client.get("/api/v1/meals/summary/2024-02-30", headers=auth)
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "invalid_date"


def test_weekly_summary_is_not_shadowed_by_daily_route(client, auth):
    seed_meals([sample_meal(date=DATE, calories=400)])
    r = client.get(f"/api/v1/meals/summary/weekly?end={DATE}&days=7", headers=auth)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["end_date"] == DATE
    assert body["days"] == 7
    assert len(body["summaries"]) == 7
    assert body["summaries"][-1]["date"] == DATE
    assert sum(s["total_calories"] for s in body["summaries"]) == 400
    assert body["averages"]["calories"] == pytest.approx(400 / 7, abs=0.01)
    assert body["averages"]["protein"] == pytest.approx(30 / 7, abs=0.01)


def test_weekly_summary_fills_missing_days_with_zeros(client, auth):
    seed_meals([sample_meal(date="2024-01-15", calories=700)])
    body = client.get("/api/v1/meals/summary/weekly?end=2024-01-17&days=3", headers=auth).json()
    assert [s["date"] for s in body["summaries"]] == ["2024-01-15", "2024-01-16", "2024-01-17"]
    assert [s["meal_count"] for s in body["summaries"]] == [1, 0, 0]
    assert body["averages"]["calories"] == pytest.approx(700 / 3, abs=0.01)


def test_weekly_summary_clamps_days(client, auth):
    # A falsy `days` falls back to the 7-day default, as the Express backend did.
    assert client.get("/api/v1/meals/summary/weekly?end=2024-01-15&days=0",
                      headers=auth).json()["days"] == 7
    assert client.get("/api/v1/meals/summary/weekly?end=2024-01-15&days=-5",
                      headers=auth).json()["days"] == 1
    assert client.get("/api/v1/meals/summary/weekly?end=2024-01-15&days=999",
                      headers=auth).json()["days"] == 31


def test_weekly_summary_defaults_to_today(client, auth):
    body = client.get("/api/v1/meals/summary/weekly", headers=auth).json()
    assert body["end_date"] == agg.today()
    assert body["days"] == 7
    assert len(body["summaries"]) == 7


def test_weekly_summary_rejects_bad_end(client, auth):
    r = client.get("/api/v1/meals/summary/weekly?end=banana", headers=auth)
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "invalid_date"


@pytest.mark.parametrize(
    "time_str,expected",
    [
        ("00:30", "other"),
        ("05:59", "other"),
        ("06:00", "breakfast"),
        ("09:00", "breakfast"),
        ("10:59", "breakfast"),
        ("11:00", "lunch"),
        ("13:59", "lunch"),
        ("14:00", "snack"),
        ("16:59", "snack"),
        ("17:00", "dinner"),
        ("20:59", "dinner"),
        ("21:00", "other"),
        ("23:45", "other"),
    ],
)
def test_meal_type_is_derived_from_time(client, auth, time_str, expected):
    created = seed_meals([sample_meal(time=time_str)])[0]
    assert created["meal_type"] == expected
    assert client.get(f"/api/v1/meals/{created['id']}", headers=auth).json()["meal_type"] == expected


def test_meal_type_for_time_tolerates_garbage():
    assert agg.meal_type_for_time(None) == "other"
    assert agg.meal_type_for_time("") == "other"
    assert agg.meal_type_for_time("nonsense") == "other"


def test_pagination_metadata(client, auth):
    seed_meals([sample_meal(meal_name=f"M{i}", calories=100 + i) for i in range(25)])
    body = client.get("/api/v1/meals?page=2&limit=10", headers=auth).json()
    assert body["total"] == 25
    assert len(body["items"]) == 10
    assert body["pagination"] == {
        "page": 2, "limit": 10, "total": 25, "total_pages": 3,
        "has_next": True, "has_prev": True,
    }


def test_pagination_clamps_limit(client, auth):
    seed_meals([sample_meal() for _ in range(3)])
    body = client.get("/api/v1/meals?limit=5000", headers=auth).json()
    assert body["pagination"]["limit"] == agg.MAX_LIMIT


def test_pagination_clamps_page_instead_of_overflowing(client, auth):
    """OFFSET is computed as (page - 1) * limit, so an unbounded `page`
    overflowed Postgres' bigint and escaped as a 500. It clamps like `limit`
    and `days` already do, and the endpoint still answers an empty page."""
    seed_meals([sample_meal() for _ in range(3)])
    for page in (agg.MAX_PAGE + 1, 2**31, 2**63, 10**30):
        r = client.get(f"/api/v1/meals?page={page}", headers=auth)
        assert r.status_code == 200, (page, r.text[:200])
        body = r.json()
        assert body["pagination"]["page"] == agg.MAX_PAGE, page
        assert body["items"] == []
        assert body["total"] == 3  # the total still counts the whole filtered set
        for forbidden in ("psycopg", "bigint out of range", "Traceback"):
            assert forbidden not in r.text

    # Below the cap nothing changes: a real out-of-range page is still an empty
    # page echoing the page that was asked for.
    body = client.get("/api/v1/meals?page=99", headers=auth).json()
    assert body["pagination"]["page"] == 99
    assert body["items"] == []


def test_cursor_pagination(client, auth):
    created = seed_meals([sample_meal(meal_name=f"M{i}") for i in range(3)])
    first_id = created[0]["id"]
    body = client.get(f"/api/v1/meals?after={first_id}", headers=auth).json()
    assert {m["id"] for m in body["items"]} == {m["id"] for m in created[1:]}


def test_unknown_api_route_is_404(client, auth):
    r = client.get("/api/v1/nonexistent", headers=auth)
    assert r.status_code == 404
    assert "error" in r.json()


def test_dropped_endpoints_are_gone(client, auth):
    # API keys / pairing / swagger-jsdoc were removed with the Express backend.
    # The POST path is still matched by the SPA catch-all, hence 405 not 404.
    assert client.post("/api/v1/auth/pair", json={"code": "000000"}).status_code == 405
    assert client.get("/api-docs").status_code == 404
    assert client.get("/api-docs.json").status_code == 404
    assert client.get("/health").status_code == 404


def test_unparseable_date_filter_matches_nothing_rather_than_failing(client, auth):
    # aggregate.list_meals binds NULL for a date it cannot parse, reproducing the
    # sqlite TEXT-column behaviour where an impossible filter simply matched no
    # row. A cast error surfacing as a 500 would be the regression.
    seed_meals([sample_meal(date="2024-01-15", meal_name="Real")])

    for bad in ("2024-02-30", "not-a-date", "2024-13-01", "15-01-2024", "2024-01-15 OR 1=1"):
        r = client.get(f"/api/v1/meals?date={bad}", headers=auth)
        assert r.status_code == 200, (bad, r.status_code, r.text[:120])
        body = r.json()
        assert body["total"] == 0, bad
        assert body["items"] == [], bad
        for forbidden in ("psycopg", "syntax error", "invalid input syntax", "SELECT "):
            assert forbidden not in r.text, (bad, forbidden)

    # Sanity: a REAL filter still finds the row, so the empties above come from
    # the unparseable value and not from a broken query.
    ok = client.get("/api/v1/meals?date=2024-01-15", headers=auth).json()
    assert ok["total"] == 1


def test_clamp_pagination_bounds_both_arguments():
    """The single funnel every paged endpoint goes through (meals list, foods
    search, admin user list, audit log) — bounding it here bounds all four."""
    assert agg.clamp_pagination(0, 0) == (1, agg.DEFAULT_LIMIT)
    assert agg.clamp_pagination(-5, -1) == (1, 1)
    assert agg.clamp_pagination(None, None) == (1, agg.DEFAULT_LIMIT)
    assert agg.clamp_pagination(3, 10) == (3, 10)
    assert agg.clamp_pagination(10**30, 10**30) == (agg.MAX_PAGE, agg.MAX_LIMIT)
    # The OFFSET arithmetic every caller performs on the clamped result must
    # stay inside Postgres' bigint, which is the whole point of MAX_PAGE.
    assert (agg.MAX_PAGE - 1) * agg.MAX_LIMIT < 2**63


@pytest.mark.parametrize(
    "content",
    [b"", b"date=2026-12-24", b"@meal.json", b'{"date":', b"\xff\xfe\xff"],
)
def test_create_rejects_malformed_body(client, auth, content):
    resp = client.post(
        "/api/v1/meals",
        content=content,
        headers={**auth, "Content-Type": "application/json"},
    )
    assert resp.status_code == 422
    assert resp.json() == {
        "error": {
            "code": "validation_error",
            "message": "Request body is not valid JSON",
            "details": {},
        }
    }


def _refs(node):
    if isinstance(node, dict):
        if "$ref" in node:
            yield node["$ref"]
        for value in node.values():
            yield from _refs(value)
    elif isinstance(node, list):
        for value in node:
            yield from _refs(value)


def test_openapi_documents_create_meal_body(client):
    spec = client.app.openapi()
    body = spec["paths"]["/api/v1/meals"]["post"]["requestBody"]
    schema = body["content"]["application/json"]["schema"]
    assert body["required"] is True
    assert {"date", "items"} <= set(schema["properties"])
    assert "$defs" not in schema
    assert "#/components/schemas/MealItemIn" in set(_refs(schema))
    for ref in _refs(spec):
        assert ref.startswith("#/"), ref
        node = spec
        for part in ref[2:].split("/"):
            assert part in node, ref
            node = node[part]
