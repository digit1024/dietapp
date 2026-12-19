"""P2 barcode lookup endpoint — GET /api/v1/foods/barcode/{code}.

Contract (docs/STACK.md §6a): EXACT match on the partial index
(source='off' AND source_id), hit -> the same enriched shape as
/foods/{id} incl. the `markets` hint (a 200-style code IS one product —
the client renders where it sells, the server never "picks a variant");
well-formed unknown -> 404 unknown_barcode (details carries the normalized
code); malformed/junk -> 400 invalid_barcode, decided by the shared
off_rules validator BEFORE any DB probe. Auth like every food route.
"""

import pytest
from conftest import create_user, seed_off_product, set_preference, sync_conn

from app import off_rules
from app.config import get_settings
from app.security import create_token

CODE = "5901234500001"


def _lang_headers(client, username, language):
    create_user(username)
    if language is not None:
        set_preference(username, language=language)
    with sync_conn() as conn:
        uid = conn.execute(
            "SELECT id FROM users WHERE username = %s", (username,)
        ).fetchone()["id"]
    return {"Authorization": "Bearer " + create_token(
        username, get_settings(), uid=uid
    )}


@pytest.fixture
def product(client):
    return seed_off_product(
        CODE, {"pl": "Musli z owocami", "en": "Fruit musli"},
        main_lang="pl", markets=["PL", "DE"],  # PL primary (first seeded)
        brands="Kofita", quantity_g=900, quantity_raw="900 g",
        calories=250.0, protein=15.5, carbs=48.0, fat=2.1,
        nutriscore_grade="a", nova_group=4, vegan=True, vegetarian=True,
        allergens=["en:gluten"],
        portions=[{"key": "100g", "label": None, "grams": 100.0},
                  {"key": "package", "label": "900 g", "grams": 900.0,
                   "raw": "900 g"}],
        image_keys=["front_pl", "nutrition_pl"], popularity=12800,
        source_updated_at="2026-03-14T03:50:09+00:00",
        import_batch="off-7ab18f2f-20261216",
    )


def test_barcode_requires_auth(client):
    assert client.get(f"/api/v1/foods/barcode/{CODE}").status_code == 401


def test_barcode_hit_returns_the_enriched_detail_shape(client, auth, product):
    r = client.get(f"/api/v1/foods/barcode/{CODE}", headers=auth)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["id"] == product
    assert body["source"] == "off" and body["source_id"] == CODE
    assert body["fdc_id"] is None
    assert body["brands"] == "Kofita"
    assert body["portion_options"][1] == {
        "key": "package", "label": "900 g", "grams": 900.0, "raw": "900 g",
    }
    assert body["image_base"] == (
        "https://images.openfoodfacts.org/images/products/590/123/450/0001/"
    )
    assert body["provenance"] == {
        "source": "off",
        "source_updated_at": "2026-03-14T03:50:09",
        "import_batch": "off-7ab18f2f-20261216",
    }
    # The market HINT: primary first, then alphabetical — the P3 scan journey
    # renders this instead of the server selecting a "variant".
    assert body["markets"] == ["PL", "DE"]
    # Same builder as /foods/{id}: identical bytes on both routes…
    detail = client.get(f"/api/v1/foods/{product}", headers=auth).json()
    assert body == detail
    # …for the ADMIN (en) user that is the 'en' text row.
    assert body["language"] == "en" and body["description"] == "Fruit musli"


def test_barcode_display_follows_the_requesting_user(client, product):
    """Language resolves PER REQUEST, like search: the same barcode answers
    in Polish to a pl user and in English to the default 'en' one."""
    alicja = _lang_headers(client, "bcalicja", "pl")
    body = client.get(f"/api/v1/foods/barcode/{CODE}", headers=alicja).json()
    assert body["language"] == "pl"
    assert body["description"] == "Musli z owocami"
    assert body["id"] == product


def test_ean8_code_stores_and_resolves_at_its_own_width(client, auth):
    prod = seed_off_product("18562712", {"fr": "Camembert"}, main_lang="fr",
                            markets=["FR"], popularity=30,
                            image_keys=["front_fr", "nutrition_fr"])
    r = client.get("/api/v1/foods/barcode/18562712", headers=auth)
    assert r.status_code == 200 and r.json()["id"] == prod
    # image folder rule verified live: EAN-8 pads to 13 before splitting.
    assert r.json()["image_base"].endswith("/products/000/001/856/2712/")
    # And a product WITHOUT usable keys never gets a base (empty image_keys
    # or NULL — the pipeline already dropped the unusable renders).
    seed_off_product("18562713", {"fr": "Camembert light"},
                     main_lang="fr", image_keys=[])
    assert client.get("/api/v1/foods/barcode/18562713",
                      headers=auth).json()["image_base"] is None


def test_upc_a_scans_reach_the_zero_padded_store_row(client, auth):
    """The dump normalizes UPC-A to 13 digits; phones report 12. The exact
    scanned width still wins whenever a real 12-wide row also exists
    (deterministic, so the padded probe can never shadow it)."""
    padded = seed_off_product("0123456789012", {"en": "Padded twin"},
                              main_lang="en", markets=["US"])
    bare = seed_off_product("123456789012", {"en": "Bare twin"},
                            main_lang="en", markets=["US"])
    hit = client.get("/api/v1/foods/barcode/123456789012", headers=auth).json()
    assert hit["id"] == bare
    hit = client.get("/api/v1/foods/barcode/0123456789012", headers=auth).json()
    assert hit["id"] == padded
    # With no bare row, the 12-wide scan falls through to the padded twin:
    solo = seed_off_product("0987654321098", {"en": "Solo padded"}, main_lang="en")
    hit = client.get("/api/v1/foods/barcode/987654321098", headers=auth).json()
    assert hit["id"] == solo


def test_ten_digit_scans_win_over_the_padded_twin_exact_width(client, auth):
    """T3 (P2 close-out): the tester's determinism probe, made permanent.
    `1234567890` is 10 wide (10 significant digits — legal, and NOT one of
    the 8/12/13 widths the UPC test exercises). Its zfill(13) probe is
    `0001234567890`, a DIFFERENT legal row that may also exist. The exact
    scanned width must win, deterministically, in both directions:
    a padded-only scan falls through to its exact row, and a 10-digit scan
    with a twin present never resolves to the twin. Padding is to 13 digits
    (STACK §4/§6a contract note): rows stored at widths OUTSIDE {8,12→13,13,
    14-verbatim} are reachable only at their exact stored width."""
    padded = seed_off_product("0001234567890", {"pl": "Padded twin"},
                              main_lang="pl")
    exact = seed_off_product("1234567890", {"pl": "Exact twin"}, main_lang="pl")
    hit = client.get("/api/v1/foods/barcode/1234567890", headers=auth).json()
    assert hit["id"] == exact          # exact width wins over the padded probe
    hit = client.get("/api/v1/foods/barcode/0001234567890", headers=auth).json()
    assert hit["id"] == padded         # the padded row stays directly scannable
    # And without the exact twin, the 10-wide scan reaches ONLY its padded
    # twin via the probe (no other width is invented):
    solo = seed_off_product("0009876543210", {"pl": "Solo padded"}, main_lang="pl")
    assert client.get("/api/v1/foods/barcode/9876543210",
                      headers=auth).json()["id"] == solo


def test_barcode_miss_is_404_unknown_with_normalized_code(client, auth):
    r = client.get("/api/v1/foods/barcode/4001234500008", headers=auth)
    assert r.status_code == 404
    assert r.json()["error"] == {
        "code": "unknown_barcode",
        "message": "No product for this barcode",
        "details": {"code": "4001234500008"},
    }
    # A 12-wide scan misses BOTH widths (bare and padded) -> still 404, and
    # the details carry the code the client SENT (normalized, not padded).
    r = client.get("/api/v1/foods/barcode/999999999999", headers=auth)
    assert r.status_code == 404
    assert r.json()["error"]["details"]["code"] == "999999999999"


@pytest.mark.parametrize("bad", [
    "00000000",          # N9 all-zero placeholder
    "000000000063",      # N9: 2 significant digits once padding is stripped
    "1234567",           # below EAN-8 width
    "123456789012345",   # above the GTIN-14 width
    "abcdefghijklmno",   # not digits
    "590123412345x",     # mixed
    "9" * 20,            # absurd width
])
def test_barcode_rejects_junk_before_touching_the_db(client, auth, bad):
    r = client.get(f"/api/v1/foods/barcode/{bad}", headers=auth)
    assert r.status_code == 400, (bad, r.text)
    err = r.json()["error"]
    assert err["code"] == "invalid_barcode"
    assert err["details"]["code"] == bad
    assert "message" in err


def test_barcode_rejects_inner_separators(client, auth):
    r = client.get("/api/v1/foods/barcode/590%20123%20450%200001", headers=auth)
    assert r.status_code == 400
    assert r.json()["error"]["code"] == "invalid_barcode"


def test_barcode_422_on_nul_in_path(client, auth):
    r = client.get("/api/v1/foods/barcode/5901%00234500001", headers=auth)
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "validation_error"


def test_product_without_text_rows_is_invisible(client, auth):
    """Exactly the legacy rule, now on the real tables: a foods row with no
    food_texts row has no display, so BOTH endpoints answer 404 even though
    the barcode itself matched."""
    prod = seed_off_product("5909876500009", {}, markets=["PL"])
    r = client.get("/api/v1/foods/barcode/5909876500009", headers=auth)
    assert r.status_code == 404 and r.json()["error"]["code"] == "unknown_barcode"
    assert client.get(f"/api/v1/foods/{prod}", headers=auth).status_code == 404


def test_barcode_lookup_plans_on_the_partial_index(client, product):
    """EXPLAIN pin (acceptance): the lookup SQL must ride
    ix_foods_source_id_off, never a scan of the 3.3M-row products table. The
    tiny test DB would happily seq-scan, so sequential access is disallowed
    while planning — the same idiom the 0007 planner tests and the P1
    dev-run probe (05_load.py: "Index Scan using ix_foods_source_id_off")
    use."""
    plan_sql = (
        "EXPLAIN SELECT id, source_id FROM foods"
        " WHERE source = 'off' AND source_id = ANY(%s)"
        " ORDER BY (source_id = %s) DESC, id LIMIT 1"
    )
    with sync_conn() as conn:
        conn.execute("BEGIN")
        conn.execute("SET LOCAL enable_seqscan = off")
        plan = "\n".join(
            r["QUERY PLAN"] for r in conn.execute(
                plan_sql, (off_rules.barcode_lookup_keys(CODE), CODE)
            ).fetchall()
        )
        conn.execute("ROLLBACK")
    assert "ix_foods_source_id_off" in plan, plan
