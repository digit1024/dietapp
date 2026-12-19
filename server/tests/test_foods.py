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
    """P2 contract change (documented in docs/STACK.md §6a): the OFF-aware
    search matches PRODUCT NAMES only — food_category/scientific_name are no
    longer searched surfaces (they stay on the wire as display fields). The
    legacy OR-branch over origin_data strings died with the foods_legacy view
    (0008, P3b); its partial GINs went with it."""
    body = client.get("/api/v1/foods/search?q=Poultry", headers=auth).json()
    assert body["total"] == 0
    # And the name it used to surface only via the category is still found
    # through its own text:
    assert client.get("/api/v1/foods/search?q=chicken",
                     headers=auth).json()["total"] == 1


def test_search_matches_multiple_terms(client, auth, foods):
    body = client.get("/api/v1/foods/search?q=raw", headers=auth).json()
    assert body["total"] == 3
    assert len(body["items"]) == 3


def test_search_keeps_relevance_order(client, auth, foods):
    # The Express version re-sorted the page by id ASC and threw the ranking
    # away; the API must return the domain's relevance order. Since P2 that
    # order is: language tier, (market), popularity, then trigram similarity
    # of the folded NAME, then id (docs/STACK.md §6a). Over an all-FDC seed
    # read by an 'en' user every other key collapses (all tier 'en', no
    # market, popularity NULL), and the mirror below — evaluated against the
    # same food_texts rows the domain reads — proves the endpoint did not
    # silently re-sort.
    q = "raw"
    with sync_conn() as conn:
        folded = conn.execute("SELECT fold(%s) AS f", (q,)).fetchone()["f"]
        pattern = f"%{folded}%"
        expected = [
            r["food_id"]
            for r in conn.execute(
                "SELECT t.food_id, MAX(similarity(fold(t.name), %s)) AS sim"
                " FROM food_texts t JOIN foods f ON f.id = t.food_id"
                " WHERE fold(t.name) LIKE %s"
                " GROUP BY t.food_id"
                " ORDER BY sim DESC, t.food_id ASC",
                (folded, pattern),
            ).fetchall()
        ]
    body = client.get("/api/v1/foods/search?q=raw", headers=auth).json()
    assert [f["id"] for f in body["items"]] == expected
    assert len(expected) == 3


def test_search_by_scientific_name(client, auth, foods):
    # Pre-0007 the FTS5 index covered scientific_name; since P2 the OFF-aware
    # search surface is the product NAME only (the field stays a wire column,
    # not a match expression — docs/STACK.md §6a). "Malus domestica" is found
    # via its name again the moment one carries the token.
    assert client.get("/api/v1/foods/search?q=malus", headers=auth).json()["total"] == 0
    body = client.get("/api/v1/foods/search?q=apple", headers=auth).json()
    assert body["items"][0]["description"] == "Apple, raw"
    assert body["items"][0]["scientific_name"] == "Malus domestica"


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
    # P4b token-AND changed the wildcard story structurally: %/_ can no
    # longer REACH a LIKE pattern — fold+split makes them token separators,
    # and escape_like still guards every conjunct (defense in depth).
    # Fragments with no trigram-capable token short-circuit to empty (A):
    for q in ("%", "_", "ra%", "%_", "%a w%"):
        body = client.get("/api/v1/foods/search", headers=auth, params={"q": q}).json()
        assert body["total"] == 0, q
    # A wildcard-WRAPPED word behaves as the word itself ('raw' matches):
    assert client.get("/api/v1/foods/search?q=%raw%", headers=auth).json()["total"] == 3
    # Sanity: the plain substring still matches (3-char trigram fine now).
    assert client.get("/api/v1/foods/search?q=raw", headers=auth).json()["total"] == 3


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


def test_search_past_last_page(client, auth, foods):
    """A page far past the end: items empty, total TRUE (test_meals page=99
    style). The ranked query comes back with no rows, so the window-count
    never materialises and the total falls through to _count_candidates —
    the NONZERO-total path the no-match tests (total=0) never exercise. A
    broken fallback would silently report 0 and make the UI collapse."""
    body = client.get("/api/v1/foods/search?q=raw&page=9999", headers=auth).json()
    assert body["items"] == []
    assert body["total"] == 3  # the whole candidate set still counts
    assert body["pagination"] == {
        "page": 9999, "limit": 20, "total": 3, "total_pages": 1,
        "has_next": False, "has_prev": True,
    }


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
    # was a syntax error; as literal text it used to hit the two "… and …"
    # food_category strings — since P2 search matches NAMES only, it now
    # matches nothing, which this test also pins.)
    for weird in ('"', "*", "NEAR(a b)", "OR", "!", "%%%", "  x  "):
        r = client.get("/api/v1/foods/search", headers=auth, params={"q": weird})
        assert r.status_code == 200, (weird, r.text)
    body = client.get("/api/v1/foods/search?q=AND", headers=auth).json()
    assert body["total"] == 0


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
