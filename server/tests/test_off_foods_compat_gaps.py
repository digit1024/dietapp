"""Characterisation gates for the food read paths (P0 compat bridge → P3b).

These pin the properties the food endpoints kept when ``foods`` became a
product table. All three originate as the P0 compat-gap defects of the first
0007 cut:

* the uncollapsed view returned one row PER (product, language) with the SAME
  id -> duplicated items and unstable LIMIT/OFFSET paging, and /foods/{id}
  could answer with a different language row than search showed;
* ``app.foods.SEARCH_FIELDS`` filters ``food_category`` / ``scientific_name``,
  but 0007 moved those into ``origin_data`` expressions whose trigram indexes
  had been dropped, so the OR predicate lost every index.

P0 fixed both IN PLACE (collapsed view + partial expression GINs) and P2 then
retired the whole legacy UNION machinery: ``app/foods.py`` reads the product
tables directly.

P3b UPDATE (0008): ``foods_legacy`` and its three FDC-only indexes are GONE,
so the view-level pins below are re-expressed against the surviving runtime
carriers of the same invariants —

* the one-row-per-product display collapse now lives ONLY in the read paths:
  the per-user display LATERAL in app/foods.py (tier chain) and the legacy
  rule text ``off_rules.legacy_display_order_sql`` (used by templates.py). The
  first test asserts BOTH: the SQL-level collapse through the surviving
  fragment, and the wire-level collapse through search/detail;
* search returns each product once and agrees with /foods/{id} — unchanged,
  those were endpoint gates all along;
* the index-coverage gate flips: the two partial origin_data GINs and the
  FDC partial btree must NO LONGER EXIST (0008 dropped them; their only
  consumer was the view), while the P2 surfaces stay covered.
"""

from conftest import DB_SCHEMA, seed_foods, sync_conn

from app import foods as food_domain
from app import off_rules


def _seed_one_product_two_languages():
    """fdc 990001 with an 'en' and a 'pl' text row (0007 merges them).

    Both descriptions carry the same token so ONE search query matched both
    text rows of the single product (the exact duplicate-id trigger).
    """
    ids = seed_foods([
        {"fdc_id": 990001, "description": "Zebra bars, plain",
         "food_category": "Cereals and Cereal-Products", "calories": 250.0},
        {"fdc_id": 990001, "description": "Zebra bars, zwykłe", "language": "pl",
         "food_category": "Zboża i produkty zbożowe", "calories": 999.0},
    ])
    assert len(set(ids)) == 1, f"the two language rows must merge: {ids}"
    return ids[0]


def test_display_collapse_survives_without_the_view(client, auth):
    """P3b re-pin of the collapsed-view gate. The old form read
    ``SELECT language, description FROM foods_legacy``; the view is gone with
    0008 and no per-product single-row SELECT survives as a view anymore. The
    pinned behaviour splits into its two surviving carriers, asserted here:

    1. SQL rule: the legacy display pick — the exact ORDER BY fragment
       templates.py builds its subquery from, and the rule 0007's view LATERAL
       carried — resolves EXACTLY ONE text row per product, the 'en' one,
       against the merged product;
    2. wire rule: /foods/{id} for a default-language ('en') user answers with
       that same single row (language 'en', the en description) — the P2
       _DISPLAY_LATERAL is now the only per-product collapse, and it agrees.
    """
    food_id = _seed_one_product_two_languages()
    with sync_conn() as conn:
        gone = conn.execute(
            "SELECT count(*) AS c FROM information_schema.views"
            " WHERE table_schema = %s AND table_name = 'foods_legacy'",
            (DB_SCHEMA,),
        ).fetchone()
        assert gone["c"] == 0, "0008 must have retired the compat view"
        rows = conn.execute(
            "SELECT t.lang, t.name FROM foods f"
            " JOIN LATERAL ("
            "   SELECT tt.lang, tt.name FROM food_texts tt"
            "   WHERE tt.food_id = f.id"
            f"   ORDER BY {off_rules.legacy_display_order_sql('tt')} LIMIT 1"
            ") t ON TRUE WHERE f.id = %s",
            (food_id,),
        ).fetchall()
    assert len(rows) == 1, rows
    assert rows[0]["lang"] == "en"
    assert rows[0]["name"] == "Zebra bars, plain"

    detail = client.get(f"/api/v1/foods/{food_id}", headers=auth).json()
    assert detail["language"] == "en"
    assert detail["description"] == "Zebra bars, plain"


def test_search_returns_each_product_once(client, auth):
    """A product with two language texts must not occupy two result slots.

    (The first cut of this gate queried q=bag, which no seeded row contains —
    the author's stated trigger token is the shared "Zebra b…" text, so the
    query is q=bar: pre-collapse that LIKE matched BOTH text rows and the
    duplicated ids made this assertion fail.)
    """
    food_id = _seed_one_product_two_languages()
    body = client.get(
        "/api/v1/foods/search?q=bar&limit=50", headers=auth
    ).json()
    ids = [item["id"] for item in body["items"]]
    assert ids.count(food_id) == 1, f"duplicated product id in {ids}"


def test_search_item_and_detail_agree_for_a_merged_product(client, auth):
    """One product, one id, one name — search and detail must show the same one."""
    food_id = _seed_one_product_two_languages()
    items = client.get("/api/v1/foods/search?q=zebra", headers=auth).json()["items"]
    hits = [i for i in items if i["id"] == food_id]
    assert len(hits) == 1, f"product appears {len(hits)}x in one result set"
    detail = client.get(f"/api/v1/foods/{food_id}", headers=auth).json()
    assert hits[0] == detail  # same row, same field order, same values


def test_p2_index_surface_after_the_bridge_drop(client):
    """Index coverage moved WITH the predicate (P2), and P3b deleted the
    bridge's indexes WITH the view: the single search expression is
    ``fold(food_texts.name) LIKE`` — served by ``ix_food_texts_name_trgm`` —
    and the barcode lookup is ``source='off' AND source_id`` — served by the
    partial ``ix_foods_source_id_off`` (plus ``uq_foods_source_source_id`` for
    FDC/custom id lookups). The two partial origin_data GINs and the partial
    ``ix_foods_source_fdc`` existed ONLY for the view's/legacy branches'
    predicates; 0008 drops them, and asserting they are GONE keeps a
    re-introduction from slipping back in unexamined.
    """
    with sync_conn() as conn:
        defs = {
            r["indexname"]: r["indexdef"] for r in conn.execute(
                "SELECT indexname, indexdef FROM pg_indexes WHERE schemaname = %s",
                (DB_SCHEMA,),
            ).fetchall()
        }
    # The name branch: folded food_texts.name, trigram.
    assert any("fold(name)" in d and "gin_trgm_ops" in d for d in defs.values()), (
        "no trigram index on fold(food_texts.name)"
    )
    # The barcode branch: partial index over exactly source='off' rows.
    assert "ix_foods_source_id_off" in defs
    assert "source = 'off'" in defs["ix_foods_source_id_off"]
    # The retired bridge (0008): its three FDC-only objects must not come back.
    for name in (
        "ix_foods_category_legacy_trgm",
        "ix_foods_scientific_name_legacy_trgm",
        "ix_foods_source_fdc",
    ):
        assert name not in defs, name


def test_the_domain_matches_names_only(client):
    """P2 replaced app/foods.py's legacy UNION machinery wholesale and P3b
    deleted the view it read through; P4b token-AND centralized the LIKE
    predicates in ONE helper (`_like_frag` over fold(<col>)), so the pin
    moved from per-statement regex counts to the single-source rule: the
    module contains EXACTLY one LIKE %s template — the helper — which folds
    only food_texts.name / search_aliases.term (the two sanctioned
    surfaces); the legacy origin_data/bridge expressions stay impossible."""
    import pathlib
    import re

    source = pathlib.Path(food_domain.__file__).read_text()
    assert "FROM foods_legacy" not in source and "JOIN foods_legacy" not in source
    assert source.count("LIKE %s") == 1, source.count("LIKE %s")
    assert "fold({col}) LIKE %s" in source  # the one place IS the helper
    cols = set(re.findall(r"_like_frag\('([\w.]+)'", source))
    assert cols == {"t.name", "x.name", "a.term", "a2.term"}, cols
    # retired legacy predicates (origin_data category/scientific LIKEs)
    # must not come back:
    assert "food_category, '') LIKE" not in source
    assert "scientific_name, '') LIKE" not in source
    assert not hasattr(food_domain, "SEARCH_FIELDS")  # legacy branch map is gone
    assert not hasattr(food_domain, "_ID_BRANCH_SQLS")
