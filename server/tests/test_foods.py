import json

import pytest
from conftest import seed_foods, sync_conn

FOODS = [
    {
        "fdc_id": 1001,
        "ndb_number": 1001,
        "description": "Chicken breast, raw",
        "food_category": "Poultry Products",
        "calories": 165.0,
        "protein": 31.0,
        "carbs": 0.0,
        "fat": 3.6,
        "all_nutrients": [],
        "food_portions": [],
        "nutrient_conversion_factors": [],
    },
    {
        "fdc_id": 1002,
        "ndb_number": 1002,
        "description": "Apple, raw",
        "food_category": "Fruits and Fruit Juices",
        "scientific_name": "Malus domestica",
        "calories": 52.0,
        "protein": 0.3,
        "carbs": 14.0,
        "fat": 0.2,
        "all_nutrients": [],
        "food_portions": [],
        "nutrient_conversion_factors": [],
    },
    {
        "fdc_id": 1003,
        "ndb_number": 1003,
        "description": "Salmon, raw",
        "food_category": "Finfish and Shellfish Products",
        "calories": 208.0,
        "protein": 20.0,
        "carbs": 0.0,
        "fat": 12.0,
        "all_nutrients": [],
        "food_portions": [],
        "nutrient_conversion_factors": [],
    },
]


@pytest.fixture
def foods(client):
    """Seeds the foods table (trigram indexes maintain themselves).
    Returns a description -> id mapping."""
    return dict(zip([f["description"] for f in FOODS], seed_foods(FOODS)))


def test_search_requires_auth(client):
    assert client.get("/api/v1/foods/search?q=chicken").status_code == 401


def test_search_missing_q(client, auth, foods):
    r = client.get("/api/v1/foods/search", headers=auth)
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "validation_error"


def test_search_empty_q(client, auth, foods):
    assert client.get("/api/v1/foods/search?q=", headers=auth).status_code == 422


def test_search_blank_q(client, auth, foods):
    r = client.get("/api/v1/foods/search?q=%20%20", headers=auth)
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "invalid_query"


def test_search_rejects_nul_in_q(client, auth, foods):
    """A NUL in the search term cannot be stored in Postgres `text`; reject it
    at the boundary with the standard 422 instead of a driver DataError 500."""
    r = client.get(
        "/api/v1/foods/search", headers=auth, params={"q": "chicken\x00"}
    )
    assert r.status_code == 422, r.text
    err = r.json()["error"]
    assert err["code"] == "validation_error"
    assert err["details"]


def test_search_by_description(client, auth, foods):
    body = client.get("/api/v1/foods/search?q=chicken", headers=auth).json()
    assert body["total"] == 1
    assert [f["description"] for f in body["items"]] == ["Chicken breast, raw"]
    assert body["items"][0]["calories"] == 165.0


def test_search_by_category(client, auth, foods):
    body = client.get("/api/v1/foods/search?q=Poultry", headers=auth).json()
    assert body["total"] == 1
    assert body["items"][0]["food_category"] == "Poultry Products"


def test_search_matches_multiple_terms(client, auth, foods):
    body = client.get("/api/v1/foods/search?q=raw", headers=auth).json()
    assert body["total"] == 3
    assert len(body["items"]) == 3


def test_search_keeps_relevance_order(client, auth, foods):
    # The Express version re-sorted the page by id ASC and threw the ranking
    # away; the API must return the domain's relevance order. pg_trgm replaces
    # FTS5 rank: best similarity across the searched fields, id as tiebreak.
    # Mirror the exact expression so a silent re-sort cannot pass.
    q = "raw"
    with sync_conn() as conn:
        folded = conn.execute("SELECT fold(%s) AS f", (q,)).fetchone()["f"]
        pattern = f"%{folded}%"
        expected = [
            r["id"]
            for r in conn.execute(
                "SELECT f.id FROM foods f"
                " WHERE fold(f.description) LIKE %s"
                "    OR fold(COALESCE(f.food_category, '')) LIKE %s"
                "    OR fold(COALESCE(f.scientific_name, '')) LIKE %s"
                " ORDER BY GREATEST("
                "   similarity(fold(f.description), %s),"
                "   similarity(fold(COALESCE(f.food_category, '')), %s),"
                "   similarity(fold(COALESCE(f.scientific_name, '')), %s)"
                " ) DESC, f.id ASC",
                (pattern, pattern, pattern, folded, folded, folded),
            ).fetchall()
        ]
    body = client.get("/api/v1/foods/search?q=raw", headers=auth).json()
    assert [f["id"] for f in body["items"]] == expected
    assert len(expected) == 3


def test_search_by_scientific_name(client, auth, foods):
    # The old FTS5 index covered scientific_name; the trigram search must too.
    body = client.get("/api/v1/foods/search?q=malus", headers=auth).json()
    assert body["total"] == 1
    assert body["items"][0]["description"] == "Apple, raw"


def test_search_is_case_insensitive(client, auth, foods):
    upper = client.get("/api/v1/foods/search?q=CHICKEN", headers=auth).json()
    lower = client.get("/api/v1/foods/search?q=chicken", headers=auth).json()
    assert upper["total"] == lower["total"] == 1
    assert [f["id"] for f in upper["items"]] == [f["id"] for f in lower["items"]]


def test_search_folds_polish_diacritics(client, auth):
    # The headline pg_trgm+unaccent guarantee: queries typed without Polish
    # diacritics (or with them) match the accented descriptions. postgres:17
    # ships no `polish` tsvector config, which is exactly why search is built
    # on fold() = unaccent(lower(x)) instead.
    seed_foods([
        {"fdc_id": 9001, "description": "Mięso mielone wołowe", "calories": 250.0},
        {"fdc_id": 9002, "description": "Łosoś atlantycki", "calories": 208.0},
        {"fdc_id": 9003, "description": "Kurczak, pierś ze skórką", "calories": 165.0},
    ])
    for q, expected in [
        ("mieso", "Mięso mielone wołowe"),
        ("mięso", "Mięso mielone wołowe"),
        ("losos", "Łosoś atlantycki"),
        ("Łosoś", "Łosoś atlantycki"),
        ("piers", "Kurczak, pierś ze skórką"),
    ]:
        body = client.get("/api/v1/foods/search", headers=auth, params={"q": q}).json()
        assert body["total"] >= 1, q
        assert body["items"][0]["description"] == expected, q


def test_search_treats_like_wildcards_literally(client, auth, foods):
    # % and _ are LIKE metacharacters; user input must be escaped so a
    # wildcard query matches literally (nothing here) instead of everything.
    for q in ("%", "_", "ra%", "%aw%"):
        body = client.get("/api/v1/foods/search", headers=auth, params={"q": q}).json()
        assert body["total"] == 0, q
    # Sanity: the un-wildcarded substring still matches.
    assert client.get("/api/v1/foods/search?q=aw", headers=auth).json()["total"] == 3


def test_search_pagination_metadata(client, auth, foods):
    body = client.get("/api/v1/foods/search?q=raw&page=1&limit=2", headers=auth).json()
    assert body["total"] == 3
    assert len(body["items"]) == 2
    assert body["pagination"] == {
        "page": 1, "limit": 2, "total": 3, "total_pages": 2,
        "has_next": True, "has_prev": False,
    }
    page2 = client.get("/api/v1/foods/search?q=raw&page=2&limit=2", headers=auth).json()
    assert len(page2["items"]) == 1
    assert page2["pagination"]["has_prev"] is True
    assert page2["pagination"]["has_next"] is False


def test_search_min_calories(client, auth, foods):
    body = client.get("/api/v1/foods/search?q=raw&minCalories=100", headers=auth).json()
    assert body["total"] == 2
    assert all(f["calories"] >= 100 for f in body["items"])


def test_search_max_calories(client, auth, foods):
    body = client.get("/api/v1/foods/search?q=raw&maxCalories=100", headers=auth).json()
    assert body["total"] == 1
    assert all(f["calories"] <= 100 for f in body["items"])


def test_search_calorie_range(client, auth, foods):
    body = client.get(
        "/api/v1/foods/search?q=raw&minCalories=100&maxCalories=200", headers=auth
    ).json()
    assert [f["description"] for f in body["items"]] == ["Chicken breast, raw"]


def test_search_min_above_max(client, auth, foods):
    r = client.get("/api/v1/foods/search?q=raw&minCalories=200&maxCalories=100", headers=auth)
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "invalid_range"


def test_search_non_numeric_calories(client, auth, foods):
    assert client.get("/api/v1/foods/search?q=raw&minCalories=abc", headers=auth).status_code == 422
    assert client.get("/api/v1/foods/search?q=raw&maxCalories=abc", headers=auth).status_code == 422


def test_search_special_syntax_queries_never_500(client, auth, foods):
    # FTS5 had a query syntax that could be malformed; trigram LIKE has none —
    # every string is literal text. Weird input must yield 200 with whatever
    # it literally matches (usually nothing), never a 500. (Under FTS5 "AND"
    # was a syntax error; as literal text it now matches "Fruits *and* Fruit
    # Juices" — substring semantics, not a regression.)
    for weird in ('"', "*", "NEAR(a b)", "OR", "!", "%%%", "  x  "):
        r = client.get("/api/v1/foods/search", headers=auth, params={"q": weird})
        assert r.status_code == 200, (weird, r.text)
    body = client.get("/api/v1/foods/search?q=AND", headers=auth).json()
    # 'and' literally matches two categories: "Fruits and Fruit Juices" and
    # "Finfish and Shellfish Products".
    assert body["total"] == 2
    assert {f["food_category"] for f in body["items"]} == {
        "Fruits and Fruit Juices", "Finfish and Shellfish Products",
    }


def test_search_query_is_bound_not_interpolated(client, auth, foods):
    # Hostile input must be treated as LIKE text via bound parameters, never
    # spliced into SQL.
    for hostile in ('apple" OR "x', "'; DROP TABLE foods; --", '" OR 1=1 --', 'a"b',
                    "%' OR '1'='1"):
        r = client.get("/api/v1/foods/search", headers=auth, params={"q": hostile})
        assert r.status_code == 200, (hostile, r.text)
    # The table survived untouched.
    assert client.get("/api/v1/foods/search?q=raw", headers=auth).json()["total"] == 3


def test_search_omits_nutrient_blob_by_default(client, auth, foods):
    item = client.get("/api/v1/foods/search?q=chicken", headers=auth).json()["items"][0]
    assert "all_nutrients" not in item
    assert "description" in item


def test_search_include_nutrients(client, auth, foods):
    item = client.get(
        "/api/v1/foods/search?q=chicken&includeNutrients=true", headers=auth
    ).json()["items"][0]
    assert item["all_nutrients"] == []


def test_get_by_id(client, auth, foods):
    r = client.get(f"/api/v1/foods/{foods['Apple, raw']}", headers=auth)
    assert r.status_code == 200
    body = r.json()
    assert body["description"] == "Apple, raw"
    assert body["calories"] == 52.0
    assert body["food_portions"] == []
    assert body["scientific_name"] == "Malus domestica"
    assert body["is_historical_reference"] is False
    assert "all_nutrients" not in body


def test_get_by_id_include_nutrients(client, auth, foods):
    body = client.get(
        f"/api/v1/foods/{foods['Apple, raw']}?includeNutrients=1", headers=auth
    ).json()
    assert body["all_nutrients"] == []


def test_get_double_encoded_json_columns(client, auth):
    # The import script double-stringified some rows; reading must tolerate it.
    double = json.dumps(json.dumps([{"id": 1, "amount": 1, "gramWeight": 100}]))
    food_id = seed_foods([{
        "fdc_id": 999001,
        "description": "Double-encoded portions test",
        "calories": 100.0,
        "food_portions": double,
        "nutrient_conversion_factors": double,
        "all_nutrients": double,
    }])[0]

    body = client.get(f"/api/v1/foods/{food_id}?includeNutrients=true", headers=auth).json()
    assert isinstance(body["food_portions"], list)
    assert body["food_portions"][0]["gramWeight"] == 100
    assert body["nutrient_conversion_factors"][0]["amount"] == 1
    assert body["all_nutrients"][0]["id"] == 1


def test_get_unparseable_json_column_is_null(client, auth):
    food_id = seed_foods([{
        "fdc_id": 999002,
        "description": "Broken JSON test",
        "calories": 10.0,
        "food_portions": "{not json",
    }])[0]
    body = client.get(f"/api/v1/foods/{food_id}", headers=auth).json()
    assert body["food_portions"] is None


def test_get_missing_is_404(client, auth, foods):
    r = client.get("/api/v1/foods/99999", headers=auth)
    assert r.status_code == 404
    assert r.json()["error"] == {
        "code": "not_found", "message": "Food not found", "details": {},
    }


def test_get_non_integer_id_is_4xx(client, auth, foods):
    r = client.get("/api/v1/foods/abc", headers=auth)
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "validation_error"
