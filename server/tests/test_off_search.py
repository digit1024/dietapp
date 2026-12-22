"""P2 OFF-aware search — the ranking contract (docs/STACK.md §6a).

Golden tests for the replacement query path: OFF products and the FDC
supplement flow through ONE ranked chain (tier 0 first, the any-language
tail only when a page reaches it), ordered within each tier by

    implied-market hit → popularity DESC NULLS LAST →
    trigram substring relevance → id,

under the language-tier fallback chain (user lang → main → any → xx), with
`total` counting PRODUCTS across all tiers (the boost reorders, never
filters). Every scenario seeds through conftest.seed_off_product (the exact
row shape 05_load copies) and reads through the real endpoint as a
per-language user (preferences written directly — the B3 API enum is still
en|pl until P5 opens it; the SERVER rules do not share that vocabulary).
"""

import pytest
from conftest import (
    ADMIN_PASSWORD,
    ADMIN_USER,
    create_user,
    login_headers,
    seed_foods,
    seed_off_product,
    set_preference,
    sync_conn,
)

from app.config import get_settings
from app.security import create_token


def _pl_user(client, username, language):
    """An account whose stored preference says `language` (bypasses the B3
    API enum, which still only offers en|pl until P5 opens markets)."""
    create_user(username)
    set_preference(username, language=language)
    with sync_conn() as conn:
        uid = conn.execute(
            "SELECT id FROM users WHERE username = %s", (username,)
        ).fetchone()["id"]
    # Minted directly: the suite-wide per-IP login budget is 5 and several
    # tests here need more users than that — the token still passes the full
    # per-request DB re-verification (deps.current_user).
    return {"Authorization": "Bearer " + create_token(
        username, get_settings(), uid=uid
    )}


@pytest.fixture
def admin(client):
    return login_headers(client, ADMIN_USER, ADMIN_PASSWORD)


def ids(body):
    return [i["id"] for i in body["items"]]


# ------------------------------------------------------- market-first ranking --


def test_market_first_for_pl_user_world_for_en_user(client):
    """The D4 golden test: same token, same user-language tier, the PL-market
    product outranks the FR one for a pl user DESPITE lower popularity; for
    an en user (no implied market) popularity rules — the boost key simply
    does not exist in that user's SQL."""
    pl = seed_off_product(
        "5901234123457", {"pl": "Aktivnia jogurt naturalny"},
        main_lang="pl", markets=["PL"], popularity=10, calories=65.0,
    )
    fr = seed_off_product(
        "3760001234567", {"pl": "Aktivnia jogurt naturalny FR"},
        main_lang="pl", markets=["FR"], popularity=100000, calories=60.0,
    )
    alicja = _pl_user(client, "marketalicja", "pl")
    body = client.get("/api/v1/foods/search?q=aktivnia", headers=alicja).json()
    assert ids(body) == [pl, fr]  # the boost beats 10,000x popularity
    assert body["total"] == 2      # market reorders, never filters

    bob = _pl_user(client, "marketbob", "en")
    body = client.get("/api/v1/foods/search?q=aktivnia", headers=bob).json()
    assert ids(body) == [fr, pl]   # pure popularity — no boost for en→NONE

    # A mapped market NEITHER product carries (nl) behaves like en too.
    carol = _pl_user(client, "marketcarol", "nl")
    body = client.get("/api/v1/foods/search?q=aktivnia", headers=carol).json()
    assert ids(body) == [fr, pl]


def test_uk_user_boosts_ukraine_not_the_uk(client):
    """D4 table quirk pinned: `uk` is UKRAINIAN -> UA (the United Kingdom is
    'en' language, and en carries NO market). A uk user must see UA products
    first, never GB ones."""
    ua = seed_off_product(
        "4820001234567", {"uk": "Kyslinka zakwas"},
        main_lang="uk", markets=["UA"], popularity=5,
    )
    gb = seed_off_product(
        "5011234567890", {"uk": "Kyslinka zakwas GB"},
        main_lang="uk", markets=["GB"], popularity=50000,
    )
    ivan = _pl_user(client, "ukivan", "uk")
    body = client.get("/api/v1/foods/search?q=kyslinka", headers=ivan).json()
    assert ids(body) == [ua, gb]
    assert body["items"][0]["markets"] == ["UA"]


# ---------------------------------------------------- language fallback chain --


def test_fallback_chain_user_lang_then_main_then_any_then_xx(client):
    pl_only = seed_off_product(
        "5901111111118", {"pl": "Delta twarożek ziarnisty"},
        main_lang="pl", markets=["PL"], popularity=1,
    )
    # The acceptance golden: NO pl row at all — displayed with its de (main)
    # text via description/language, ranked below the user-language match.
    de_main = seed_off_product(
        "4002222222227", {"de": "Delta Speisequark"},
        main_lang="de", markets=["DE"], popularity=999,  # popularity may NOT save it
    )
    # The product's real main language is 'fr' and there is no fr row (the
    # 29,440-products gap from the P1 known-data notes): the 'it' row is
    # tier 2, last among the REAL languages no matter its popularity.
    it_other = seed_off_product(
        "8003333333336", {"it": "Delta ricotta"},
        main_lang="fr", markets=["IT"], popularity=9999,
    )
    # An 'xx' row is OFF's unknown-language placeholder: it EXISTS, ranks
    # LAST, and is never a locale a user could select (xx rule).
    xx_last = seed_off_product(
        "0004444444443", {"xx": "Delta mystery stuff"}, markets=["FR"],
    )
    alicja = _pl_user(client, "chainalicja", "pl")
    body = client.get("/api/v1/foods/search?q=delta", headers=alicja).json()
    assert ids(body) == [pl_only, de_main, it_other, xx_last]
    assert body["total"] == 4

    shown = {i["id"]: i for i in body["items"]}
    assert shown[de_main]["description"] == "Delta Speisequark"
    assert shown[de_main]["language"] == "de"  # the documented fallback field
    assert shown[it_other]["language"] == "it"
    assert shown[xx_last]["language"] == "xx"


def test_display_prefers_product_main_language_over_lower_rows(client):
    """main=de with rows in de+it: the de row displays (its tier beats 'it'),
    NOT the alphabetically-lower it — even though the product also sells in
    the IT market."""
    prod = seed_off_product(
        "4005555555550", {"it": "Epsilon burrata", "de": "Epsilon burrata DE"},
        main_lang="de", markets=["IT", "DE"],
    )
    alicja = _pl_user(client, "mainalicja", "pl")
    body = client.get("/api/v1/foods/search?q=epsilon", headers=alicja).json()
    assert ids(body) == [prod]
    assert (body["items"][0]["description"], body["items"][0]["language"]) == (
        "Epsilon burrata DE", "de",
    )


def test_tier_votes_come_from_matching_rows_display_from_all(client):
    """The product's PL text exists but does NOT contain the query: it must
    not smuggle the product into tier 0. Ranking uses the MATCHING rows
    (here 'en' — tier 2, behind a real tier-0 match), display still prefers
    the user-language row. (LIKE is substring containment; similarity only
    ranks — so both products must literally contain the query token.)"""
    other = seed_off_product(
        "5906666666669", {"pl": "Zeta soj napój"},
        main_lang="pl", markets=["PL"], popularity=1,
    )
    prod = seed_off_product(
        "4007777777774", {"pl": "Zeta ser", "en": "Zeta soj protein bar"},
        main_lang="de", markets=["DE"], popularity=9999,
    )
    alicja = _pl_user(client, "zetaalicja", "pl")
    body = client.get("/api/v1/foods/search?q=zeta+soj", headers=alicja).json()
    assert ids(body) == [other, prod]  # tier beats 10,000x popularity across the chain
    item = next(i for i in body["items"] if i["id"] == prod)
    assert item["description"] == "Zeta ser" and item["language"] == "pl"


# ----------------------------------------------------------------- popularity --


def test_popularity_then_similarity_then_id(client, admin):
    popular = seed_off_product(  # strongest popularity wins its group
        "6209999999001", {"en": "Iota greek yogurt"}, main_lang="en", popularity=5000,
    )
    twin1 = seed_off_product(   # equal popularity + equal sim -> id ASC
        "6209999999002", {"en": "Iota greek yogurt"}, main_lang="en", popularity=500,
    )
    twin2 = seed_off_product(
        "6209999999003", {"en": "Iota greek yogurt"}, main_lang="en", popularity=500,
    )
    weaker = seed_off_product(  # same popularity, longer name -> lower similarity
        "6209999999004", {"en": "Iota greek yogurt z kokosem"},
        main_lang="en", popularity=500,
    )
    assert twin1 < twin2
    body = client.get("/api/v1/foods/search?q=iota+greek+yogurt",
                      headers=admin).json()
    assert ids(body) == [popular, twin1, twin2, weaker]


# ----------------------------------------------------------------- FDC mix-in --


def test_fdc_rows_flow_through_and_rank_below_off_by_popularity(client, admin):
    """FDC rows keep working (same path, int fdc_id) and carry NULL
    popularity, so unless the query IS the row's ingredient word they still
    rank BELOW equally-tiered OFF products — the P2 rule is intact, P8 only
    carves out the plain-ingredient case below."""
    off = seed_off_product(
        "0007778889990", {"en": "Kefir organic whole"},
        main_lang="en", markets=["US"], popularity=1000, calories=60.0,
    )
    [fdc] = seed_foods([
        # First word is "yogurt", not the query → no promotion.
        {"fdc_id": 950001, "description": "Yogurt, kefir, cultured", "calories": 60.0},
    ])
    body = client.get("/api/v1/foods/search?q=kefir", headers=admin).json()
    assert body["total"] == 2
    assert ids(body) == [off, fdc]
    off_item, fdc_item = body["items"]
    assert fdc_item["fdc_id"] == 950001 and fdc_item["source"] == "fdc"
    assert off_item["fdc_id"] is None and off_item["source"] == "off"
    assert off_item["source_id"] == "0007778889990"
    assert fdc_item["language"] == "en"


def test_reference_promotion_lands_the_plain_ingredient_first(client, admin):
    """P8: popularity alone buried the generic layer the import exists to add
    (measured on the clone: "Pomarańcza, surowa" 166th for `pomarańcz`, jabłko
    343rd). At most REFERENCE_PROMOTION reference rows whose FIRST WORD is the
    query head the page; plainest name first (comma-modifier form, then
    shortest), and brand-intent queries are untouched."""
    from app.foods import REFERENCE_PROMOTION

    off = seed_off_product(
        "0007778889992", {"en": "Kefir organic whole"},
        main_lang="en", markets=["US"], popularity=1000, calories=60.0,
    )
    comma_form, with_fruit, third = seed_foods([
        {"fdc_id": 950011, "description": "Kefir, plain", "calories": 60.0},
        {"fdc_id": 950012, "description": "Kefir with fruit", "calories": 90.0},
        {"fdc_id": 950013, "description": "Kefir, lowfat", "calories": 50.0},
    ])
    body = client.get("/api/v1/foods/search?q=kefir", headers=admin).json()
    assert body["total"] == 4
    # 'Kefir, plain' and 'Kefir, lowfat' are comma-forms (the ingredient word
    # then its modifiers); 'Kefir with fruit' is not. Cap is 2, so exactly two
    # land ahead of the branded product and the third stays behind it.
    assert ids(body) == [comma_form, third, off, with_fruit]

    # Brand-intent query (multi-word, no reference row's word matches): the
    # page is exactly what the popularity rule produced before P8.
    body = client.get("/api/v1/foods/search?q=kefir+organic", headers=admin).json()
    assert ids(body)[0] == off
    assert REFERENCE_PROMOTION == 2


def test_reference_promotion_respects_the_calorie_filter(client, admin):
    """The promotion runs in its own leg, so it must inherit the filters the
    candidate scan carries — a reference row outside the calorie window may not
    ride the promotion past the filter (silent contract break)."""
    off = seed_off_product("0007778889994", {"en": "Kefir organic whole"},
                           main_lang="en", markets=["US"], popularity=10,
                           calories=200.0)
    seed_foods([{"fdc_id": 950031, "description": "Kefir, plain", "calories": 60.0}])
    body = client.get("/api/v1/foods/search?q=kefir&minCalories=100",
                      headers=admin).json()
    assert ids(body) == [off]
    assert body["total"] == 1
    # and the filter does not suppress the reference row when it satisfies it
    body = client.get("/api/v1/foods/search?q=kefir&maxCalories=100",
                      headers=admin).json()
    assert ids(body)[0] != off


def test_reference_promotion_survives_paging(client, admin):
    """The promoted head must be STABLE across pages — ORDER BY is total, so
    page 2 continues where page 1 stopped instead of re-showing or skipping
    the reference rows."""
    seed_off_product("0007778889993", {"en": "Kefir organic whole"},
                     main_lang="en", markets=["US"], popularity=1000,
                     calories=60.0)
    [fdc] = seed_foods([
        {"fdc_id": 950021, "description": "Kefir, plain", "calories": 60.0},
    ])
    first = client.get("/api/v1/foods/search?q=kefir&limit=1&page=1",
                       headers=admin).json()
    second = client.get("/api/v1/foods/search?q=kefir&limit=1&page=2",
                        headers=admin).json()
    assert [i["id"] for i in first["items"]] == [fdc]
    assert [i["id"] for i in second["items"]] != [fdc]


# ------------------------------------------------------------------ contracts --


def test_product_appears_once_and_total_counts_products(client):
    prod = seed_off_product(
        "5901010101015",
        {"pl": "Kappa bar mleczny", "en": "Kappa milk bar"},
        main_lang="pl", markets=["PL"], popularity=50,
    )
    other = seed_off_product(
        "5902020202021", {"pl": "Kappa baton"}, main_lang="pl", markets=["PL"],
        popularity=50,
    )
    alicja = _pl_user(client, "kappaalicja", "pl")
    body = client.get("/api/v1/foods/search?q=kappa&limit=50", headers=alicja).json()
    assert sorted(ids(body)) == sorted([prod, other])  # prod counted ONCE
    item = next(i for i in body["items"] if i["id"] == prod)
    assert item["language"] == "pl"  # the user row is what a pl user sees
    assert body["total"] == 2


def test_paging_stable_disjoint_and_past_end_total_kept(client):
    seeded = [
        seed_off_product(
            f"5903030{i:08d}", {"pl": f"Lambda jogurt {i}"},
            main_lang="pl", markets=["PL"], popularity=10 - i,
        ) for i in range(1, 6)
    ]
    alicja = _pl_user(client, "lambdaalicja", "pl")
    page1 = client.get("/api/v1/foods/search?q=lambda&limit=2",
                       headers=alicja).json()
    again = client.get("/api/v1/foods/search?q=lambda&limit=2",
                       headers=alicja).json()
    assert ids(page1) == ids(again)          # deterministic order across calls
    assert ids(page1) == seeded[:2]          # popularity 9, 8 = ids seed order

    page2 = client.get("/api/v1/foods/search?q=lambda&limit=2&page=2",
                       headers=alicja).json()
    page3 = client.get("/api/v1/foods/search?q=lambda&limit=2&page=3",
                       headers=alicja).json()
    seen = ids(page1) + ids(page2) + ids(page3)
    assert sorted(seen) == sorted(seeded)    # disjoint and complete
    assert [len(ids(p)) for p in (page1, page2, page3)] == [2, 2, 1]
    for page in (page1, page2, page3):
        assert page["total"] == 5            # unchanged total semantics

    past = client.get("/api/v1/foods/search?q=lambda&limit=20&page=999",
                      headers=alicja).json()
    assert past["items"] == [] and past["total"] == 5  # window-count fallback


def test_tier_straddle_page_is_disjoint_complete_and_stable(client):
    """T1 (P2 close-out): a page that STRADDLES the tier-0/fallback seam —
    tier 0 holds between limit+1 and 2·limit products, so page 2 = the last
    tier-0 row + the first tail rows. This seam is where wrong rest-position
    math (raw offset instead of offset-n0, or a rest window that re-includes
    tier-0 products) duplicates or drops ids. The chain must still page
    DISJOINTLY and COMPLETELY, report ONE stable total on every page, and
    order the straddled page tier-0-first (plan §3, STACK §6a)."""
    tier0 = [
        seed_off_product(f"5907070{i:08d}", {"pl": f"Sigma jogurt {n}"},
                         main_lang="pl", markets=["PL"], popularity=p)
        for i, (n, p) in enumerate(((1, 30), (2, 20), (3, 10)), start=1)
    ]  # tier 0: 3 products < 2·limit, > limit — the straddle setup
    tail = [
        seed_off_product(f"5907071{i:08d}", {"en": f"Sigma serek {n}"},
                         main_lang="en", popularity=p)
        for i, (n, p) in enumerate((("x", 50), ("y", 40)), start=1)
    ]  # fallback-only: no pl row, no PL market row

    alicja = _pl_user(client, "straddle-alicja", "pl")
    p1 = client.get("/api/v1/foods/search?q=sigma&limit=2", headers=alicja).json()
    p2 = client.get("/api/v1/foods/search?q=sigma&limit=2&page=2",
                    headers=alicja).json()
    p2again = client.get("/api/v1/foods/search?q=sigma&limit=2&page=2",
                         headers=alicja).json()
    p3 = client.get("/api/v1/foods/search?q=sigma&limit=2&page=3",
                    headers=alicja).json()

    assert ids(p2) == ids(p2again)                 # stable across calls
    assert [len(ids(p)) for p in (p1, p2, p3)] == [2, 2, 1]
    assert ids(p1) == [tier0[0], tier0[1]]         # popularity 30, 20
    # THE straddled page: tier-0 remainder first, then the tail head:
    assert ids(p2) == [tier0[2], tail[0]]
    assert ids(p3) == [tail[1]]
    seen = ids(p1) + ids(p2) + ids(p3)
    assert len(set(seen)) == len(seen) == 5        # disjoint
    assert set(seen) == set(tier0 + tail)          # complete
    for page in (p1, p2, p3):
        assert page["total"] == 5                  # one stable chain-wide total


def test_calorie_filters_apply_across_sources(client, admin):
    light = seed_off_product("5904040404001", {"en": "Mu bar light"},
                             main_lang="en", popularity=50, calories=90.0)
    heavy = seed_off_product("5904040404002", {"en": "Mu bar heavy"},
                             main_lang="en", popularity=60, calories=480.0)
    [fdc] = seed_foods([{"fdc_id": 950002, "description": "Mu bar classic",
                         "calories": 250.0}])
    lo = client.get("/api/v1/foods/search?q=mu+bar&minCalories=100",
                    headers=admin).json()
    assert lo["total"] == 2 and set(ids(lo)) == {heavy, fdc}
    hi = client.get("/api/v1/foods/search?q=mu+bar&maxCalories=100",
                    headers=admin).json()
    assert hi["total"] == 1 and ids(hi) == [light]


def test_wildcards_and_hostile_input_stay_literal(client, admin):
    """Token-AND (P4b) makes wildcard injection STRUCTURALLY impossible:
    fold+split leaves only [a-z0-9] runs inside the LIKE patterns — '%', '_'
    and quotes can only ever be token SEPARATORS, never pattern wildcards.
    Sub-trigram junk queries short-circuit to ([], 0) fast (A-gate), and
    injection strings run clean (200) without touching the table."""
    seed_off_product("5905050505001", {"pl": "Nu jogurt % test"},
                     main_lang="pl", markets=["PL"])
    for weird in ("%", "_", "nu%", "%_", "'; DROP TABLE foods; --", '" AND "'):
        r = client.get("/api/v1/foods/search", headers=admin, params={"q": weird})
        assert r.status_code == 200, (weird, r.text)
    # 'u%' keeps the wildcard-injection shape with one trigram-capable token:
    assert client.get("/api/v1/foods/search?q=u%25test",
                      headers=admin).json()["total"] == 1  # '%' split, 'test' hit
    assert client.get("/api/v1/foods/search?q=nu",
                      headers=admin).json()["total"] == 0  # A-gate: <3 chars
    with sync_conn() as conn:  # the table survived the injection attempts
        assert conn.execute(
            "SELECT to_regclass('foods') IS NOT NULL AS ok"
        ).fetchone()["ok"]


# ------------------------------------------------------------- enriched items --


def test_search_item_carries_the_p2_additive_fields(client):
    prod = seed_off_product(
        "5901234500001", {"pl": "Musli z owocami"},
        main_lang="pl", markets=["PL"],
        brands="Kofita", quantity_g=900, quantity_raw="900 g",
        calories=250.0, protein=15.5, carbs=48.0, fat=2.1,
        nutriscore_grade="a", nova_group=4, vegan=True, vegetarian=None,
        allergens=["en:gluten", "en:soybeans"],
        portions=[{"key": "100g", "label": None, "grams": 100.0},
                  {"key": "serving", "label": "1 bar (75 g)", "grams": 75.0,
                   "raw": "1 bar (75 g)"}],
        image_keys=["front_pl", "nutrition_pl"],
        origin={"image_files": [
            {"key": "front_pl", "rev": 231},
            {"key": "nutrition_pl", "rev": 97},
        ]},  # P2 close-out: the pipeline carries the per-image rev here
        popularity=281474976710656,  # > int4: the bigint survives untouched
        source_updated_at="2026-03-14T03:50:09+00:00",
        import_batch="off-x-20261216",
    )
    alicja = _pl_user(client, "musli", "pl")
    item = client.get("/api/v1/foods/search?q=musli", headers=alicja).json()["items"][0]

    assert item["id"] == prod
    assert item["fdc_id"] is None  # OFF rows: null (Flutter int?-verified)
    assert item["ndb_number"] is None and item["food_class"] is None
    assert item["brands"] == "Kofita"
    assert item["quantity_g"] == 900.0 and item["quantity_raw"] == "900 g"
    assert item["nutriscore_grade"] == "a" and item["nova_group"] == 4
    assert item["vegan"] is True and item["vegetarian"] is None
    assert item["allergens"] == ["en:gluten", "en:soybeans"]
    assert item["portion_options"] == [
        {"key": "100g", "label": None, "grams": 100.0},
        {"key": "serving", "label": "1 bar (75 g)", "grams": 75.0,
         "raw": "1 bar (75 g)"},
    ]
    assert item["image_base"] == (
        "https://images.openfoodfacts.org/images/products/590/123/450/0001/"
    )
    assert item["image_keys"] == ["front_pl", "nutrition_pl"]
    # image_urls (P2 close-out): base + <key>.<rev>.<size>; the ingredients
    # slot is null — this product has no ingredients image (contract §4).
    assert item["image_urls"] == {
        "front_400": (
            "https://images.openfoodfacts.org/images/products/590/123/450/0001/"
            "front_pl.231.400.jpg"),
        "front_200": (
            "https://images.openfoodfacts.org/images/products/590/123/450/0001/"
            "front_pl.231.200.jpg"),
        "nutrition_400": (
            "https://images.openfoodfacts.org/images/products/590/123/450/0001/"
            "nutrition_pl.97.400.jpg"),
        "ingredients_400": None,
    }
    assert item["popularity"] == 281474976710656
    assert item["provenance"] == {
        "source": "off",
        "source_updated_at": "2026-03-14T03:50:09",  # repo-wide UTC wire format
        "import_batch": "off-x-20261216",
    }
    assert item["markets"] == ["PL"]
    assert item["description"] == "Musli z owocami" and item["language"] == "pl"
    # Legacy keys still present and FIRST, exactly in the old order.
    assert list(item.keys())[:11] == [
        "id", "fdc_id", "ndb_number", "description", "food_class",
        "food_category", "scientific_name", "calories", "protein", "carbs", "fat",
    ]
    assert "all_nutrients" not in item
    full = client.get(
        f"/api/v1/foods/{prod}?includeNutrients=true", headers=alicja
    ).json()
    assert full["all_nutrients"] is None  # OFF origin_data carries no FDC blob


def test_item_equals_detail_and_wire_is_strict_json(client):
    from conftest import strict_json

    prod = seed_off_product(
        "5906060606001", {"pl": "Xi budyń", "en": "Xi pudding"},
        main_lang="pl", markets=["PL"], popularity=7,
        portions=[{"key": "usda", "label": "1 cup", "grams": 214.0}],
    )  # a 'usda' key in an OFF row is legal passthrough data (P0 note)
    alicja = _pl_user(client, "xialicja", "pl")
    item = client.get("/api/v1/foods/search?q=budyn", headers=alicja).json()["items"][0]
    r = client.get(f"/api/v1/foods/{prod}", headers=alicja)
    assert item == r.json()
    # quantity_g is NULL here; strict_json also proves no Decimal leaked.
    parsed = strict_json(r.text)
    assert parsed["quantity_g"] is None
    assert parsed["portion_options"][0]["key"] == "usda"


def test_corrupt_preferences_degrade_to_default_language(client):
    """The user_context read is defensive: a preferences blob that is not an
    object (only hand-writable — the API cannot produce one) falls back to
    the server default ('en'), never a 500."""
    create_user("brokenprefs")
    with sync_conn() as conn:
        conn.execute(
            "UPDATE user_settings SET preferences = '42'::jsonb"
            " WHERE user_id = (SELECT id FROM users WHERE username = 'brokenprefs')"
        )
    seed_off_product("5907070707001", {"en": "Omicron snack"}, main_lang="en")
    with sync_conn() as conn:
        uid = conn.execute(
            "SELECT id FROM users WHERE username = 'brokenprefs'"
        ).fetchone()["id"]
    headers = {"Authorization": "Bearer " + create_token(
        "brokenprefs", get_settings(), uid=uid)}
    r = client.get("/api/v1/foods/search?q=omicron", headers=headers)
    assert r.status_code == 200 and r.json()["total"] == 1  # en rules apply


# ------------------------------------------- P4b token-AND / gate / filters --


def test_token_and_matches_word_order(client):
    """Lever 5: multi-word queries are per-token ANDs ON THE SAME ROW —
    result SETS are word-order invariant and the old contiguous-phrase
    misses ('naturalny jogurt' for a 'Jogurt naturalny' name) now hit."""
    pl = _pl_user(client, "tok-pl", "pl")
    a = seed_off_product("5940000000001", {"pl": "Jogurt naturalny"},
                         markets=("PL",), popularity=50)
    b = seed_off_product("5940000000002", {"pl": "Naturalny jogurt light"},
                         markets=("PL",), popularity=40)
    seed_off_product("5940000000003", {"pl": "Jogurt"},
                     markets=("PL",), popularity=30)  # lacks 'naturalny'
    d = seed_off_product("5940000000004", {"pl": "Wafle ryżowe pełne"},
                         markets=("PL",), popularity=20)
    e = seed_off_product("5940000000005", {"pl": "Ryżowe wafle"},
                         markets=("PL",), popularity=10)
    got = client.get("/api/v1/foods/search?q=jogurt+naturalny", headers=pl).json()
    assert set(ids(got)) == {a, b} and got["total"] == 2
    rev = client.get("/api/v1/foods/search?q=naturalny+jogurt", headers=pl).json()
    assert [i["id"] for i in rev["items"]] == [i["id"] for i in got["items"]]
    # diacritic-free input folds onto the same surface (ż→z, order-free):
    assert set(ids(client.get("/api/v1/foods/search?q=wafle%20ryzowe",
                              headers=pl).json())) == {d, e}
    assert set(ids(client.get("/api/v1/foods/search?q=ryzowe%20wafle",
                              headers=pl).json())) == {d, e}


def test_cross_row_tokens_do_not_combine(client):
    """Same-ROW semantics (documented): tokens split across two food_texts
    rows of one product must NOT make it match (per-token-against-ANY-row
    was rejected to keep every leg single-row bitmap-combinable)."""
    pl = _pl_user(client, "crossrow-pl", "pl")
    seed_off_product(
        "5941000000001",
        {"pl": "Produkt alpha", "en": "Beta product"},  # 'alpha' pl row,
        markets=("PL",), popularity=5,                  # 'beta' en row
    )
    got = client.get("/api/v1/foods/search?q=alpha+beta", headers=pl)
    assert got.json()["total"] == 0  # no single row holds both tokens
    assert got.json()["items"] == []


def test_sub_trigram_queries_short_circuit(client, admin):
    """A-gate: zero-trigram folded patterns — punctuation runs and <3-char
    queries — return ([], 0) fast instead of seq-scanning 3.7M names.
    (The clone measured 5.7-18.3s per such query pre-gate.)"""
    import time
    seed_off_product("5942000000001", {"pl": "Aż po brzegi łuskanne"},
                     markets=("PL",), popularity=5)
    for weird in ("---", "!!!", "-!_.", "..", "ze", "la", "a", "\u0142a"):
        t0 = time.perf_counter()
        r = client.get("/api/v1/foods/search", headers=admin, params={"q": weird})
        took = (time.perf_counter() - t0) * 1000
        assert r.status_code == 200, weird
        assert r.json()["total"] == 0 and r.json()["items"] == [], weird
        assert took < 1500, f"{weird} took {took:.0f}ms (gate broken?)"
    # >=3-char tokens unaffected:
    assert client.get("/api/v1/foods/search?q=brzegi",
                      headers=admin).json()["total"] == 1


def test_empty_numeric_filters_coerce_to_none(client, admin):
    """E: `minCalories=&maxCalories=` (empty query-string values — real
    browser/HTTP-client behaviour) must behave as ABSENT (200, unfiltered),
    not 422, on both search endpoints."""
    seed_off_product("5943000000001", {"pl": "Kala peak"},
                     markets=("PL",), popularity=5, calories=420.0)
    for url in ("/api/v1/foods/search?q=kala&minCalories=&maxCalories=",
                "/api/v1/foods/search?q=kala&minCalories=&maxCalories=1000"):
        r = client.get(url, headers=admin)
        assert r.status_code == 200, (url, r.text)
        assert r.json()["total"] == 1, url
    # garbage stays a 422 (coercion is for EMPTY only):
    assert client.get("/api/v1/foods/search?q=kala&minCalories=abc",
                      headers=admin).status_code == 422
