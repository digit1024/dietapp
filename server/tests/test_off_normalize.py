"""scripts/off/02_normalize.py — pure-function unit tests (P1 pipeline).

Mirrors the test_import_foods_script.py harness (module loaded by path). These
cover the normalization rules that decide what the 3.3M-row load actually
contains; the streaming CSV writer around them is exercised by the real
pipeline run (data/off/work artifacts) since it needs duckdb + the slice.

Rule sources: plan §5 (portions grammar), §4 stage 3, and the P1 corrections
(the zero-kcal rule, the accepted 'serving' rows, and the 29-row trap: rows
where BOTH quantity and serving_size are unparseable must keep only the 100 g
preset — grams are NEVER fabricated). P1 close-out adds the junk-code rule, the
dedupe tie-break, the NUL mutation counter, and the 05_load pins: the B1/N5
preflight guard. P3b re-targets the old N3 view-equivalence pin (loader copy
vs 0007 view — the loader pair is gone with the bridge): the surviving pair is
0008's DOWNGRADE recreation vs 0007's definition, pinned verbatim here, plus
the loader's 0008 object-set / carry-no-view pins.
"""

import importlib.util
import json
import pathlib
import re

import pytest

REPO = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "off" / "02_normalize.py"
_spec = importlib.util.spec_from_file_location("off_normalize_script", SCRIPT)
norm = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(norm)

# 05_load.py is duckdb- AND psycopg-free at import (the driver imports lazily),
# so its view constant and pure preflight logic are testable here.
_load_spec = importlib.util.spec_from_file_location(
    "off_load_script", REPO / "scripts" / "off" / "05_load.py")
offload = importlib.util.module_from_spec(_load_spec)
_load_spec.loader.exec_module(offload)


# ---------------------------------------------------------------- quantity ---

def test_parse_quantity_units():
    assert norm.parse_quantity("250 g") == (250.0, "mass")
    assert norm.parse_quantity("250g") == (250.0, "mass")
    assert norm.parse_quantity("1,5 kg") == (1500.0, "mass")   # decimal comma
    assert norm.parse_quantity("2 L") == (2000.0, "volume")
    assert norm.parse_quantity("330 ml") == (330.0, "volume")  # ml→grams 1:1
    assert norm.parse_quantity("0.25 KG") == (250.0, "mass")


def test_parse_quantity_counts_and_junk():
    # szt./pieces are counts: grams stay UNKNOWN (kind 'count', grams None).
    assert norm.parse_quantity("12 szt.") == (None, "count")
    assert norm.parse_quantity("6 pieces") == (None, "count")
    for junk in ("", None, "about 30 g", "1 portion", "2/3 cup", "500", "e 250g"):
        assert norm.parse_quantity(junk) == (None, None), junk


def test_parse_serving_paren_grams_win():
    assert norm.parse_serving("1 Bun (50 g)") == 50.0
    assert norm.parse_serving("2/3 cup (90 g)") == 90.0
    assert norm.parse_serving("0.125 PACKAGE (21 g)") == 21.0
    assert norm.parse_serving("1 serving (142 g)") == 142.0
    # bare grams still parse...
    assert norm.parse_serving("273g") == 273.0
    assert abs(norm.parse_serving("56.99999999999999g") - 57.0) < 1e-6
    # ...but a household measure WITHOUT a gram parenthetical is unparseable:
    assert norm.parse_serving("1 portion (12 fl oz)") is None
    assert norm.parse_serving("1 portion (4 oz)") is None
    assert norm.parse_serving(None) is None


# ---------------------------------------------------------------- portions ---

def test_portions_100g_always_present():
    portions, flags = norm.build_portions(None, None, None)
    assert portions == [{"key": "100g", "label": None, "grams": 100.0}]
    assert flags["has_package"] is False and flags["has_serving"] is False


def test_portions_29row_trap_no_fabrication():
    # The 29 rows in PASSING∩serving where quantity is unparseable AND
    # serving_size has no gram amount: only the 100g preset may exist.
    portions, flags = norm.build_portions("2/3 cup", "1 portion (4 oz)", None)
    assert [p["key"] for p in portions] == ["100g"]
    assert flags["has_package"] is False and flags["has_serving"] is False
    for p in portions:
        assert p.get("grams") is None or p["key"] == "100g"


def test_portions_range_and_package_plausibility():
    # parsed value must be in [1, 5000]
    _, flags = norm.build_portions("0.49g", None, None)  # below 1
    assert flags["has_package"] is False
    _, flags = norm.build_portions("6 kg", None, None)  # 6000 > 5000
    assert flags["has_package"] is False
    # serving <= package*1.2 when the package is known
    portions, flags = norm.build_portions("100 g", "250 g", None)
    assert flags["has_serving"] is False and flags["serving_gt_package"] is True
    assert [p["key"] for p in portions] == ["100g", "package"]
    # 120 <= 100*1.2 survives
    _, flags = norm.build_portions("100 g", "120 g", None)
    assert flags["has_serving"] is True
    # serving WITHOUT a package is kept (UI decides chips, not the importer)
    _, flags = norm.build_portions(None, "250 g", None)
    assert flags["has_serving"] is True


def test_portions_labels_and_serving_fallback():
    portions, _ = norm.build_portions("330 ml", "1 can (330 ml)", None)
    by_key = {p["key"]: p for p in portions}
    assert by_key["package"]["grams"] == 330.0
    assert by_key["package"]["label"] == "330 ml"  # unit preserved for display
    assert by_key["serving"]["grams"] == 330.0
    assert by_key["serving"]["raw"] == "1 can (330 ml)"
    # empty serving_size falls through to serving_quantity (bare number = grams)
    _, flags = norm.build_portions(None, "", "140")
    assert flags["has_serving"] is True
    portions, _ = norm.build_portions(None, "", "140")
    assert {p["key"] for p in portions} == {"100g", "serving"}
    assert portions[-1]["grams"] == 140.0
    # ...but a non-numeric serving_quantity is still NEVER fabricated
    _, flags = norm.build_portions(None, "", "1 cup")
    assert flags["has_serving"] is False


# ------------------------------------------------------------------ texts ----

def test_resolve_main_lang_from_product_lang():
    entries = [{"lang": "main", "text": "Śmietana 18%"}]
    assert norm.resolve_text_entries(entries, "pl") == {"pl": "Śmietana 18%"}
    # no lang column → deterministic 'xx'
    assert norm.resolve_text_entries(entries, None) == {"xx": "Śmietana 18%"}


def test_resolve_explicit_beats_main_regardless_of_order():
    a = [{"lang": "main", "text": "From main"}, {"lang": "pl", "text": "Explicit"}]
    b = [{"lang": "pl", "text": "Explicit"}, {"lang": "main", "text": "From main"}]
    assert norm.resolve_text_entries(a, "pl") == {"pl": "Explicit"}
    assert norm.resolve_text_entries(b, "pl") == {"pl": "Explicit"}
    # same kind collides → first wins (array order, deterministic)
    dup = [{"lang": "de", "text": "One"}, {"lang": "de", "text": "Two"}]
    assert norm.resolve_text_entries(dup, None) == {"de": "One"}


def test_resolve_skips_empty_and_keeps_others():
    entries = [
        {"lang": "main", "text": "Glace"},
        {"lang": "en", "text": "  "},
        {"lang": "fr", "text": "Glace vanille"},
    ]
    assert norm.resolve_text_entries(entries, "fr") == {"fr": "Glace vanille"}
    assert norm.resolve_text_entries(None, "pl") == {}


# ----------------------------------------------------------------- stores ----

def test_clean_stores_casing_and_dedupe():
    assert norm.clean_stores(["biedronka", "Lidl", "lidl", "", None]) == [
        "Biedronka",
        "Lidl",
    ]
    assert norm.clean_stores(["carrefour market"]) == ["Carrefour Market"]
    assert norm.clean_stores(None) == []


# ----------------------------------------------------- nutriscore/vegan/img ---

def test_map_nutriscore():
    for ok in "abcdef":
        assert norm.map_nutriscore(ok) == ok
    for junk in ("unknown", "not-applicable", "", None, "g", "ab", "0"):
        assert norm.map_nutriscore(junk) is None, junk
    assert norm.map_nutriscore("D ") == "d"  # char(1) domain is lowercase a-f


def test_vegan_flags_tristate():
    assert norm.vegan_flags(["en:vegan", "en:vegetarian"]) == (True, True)
    assert norm.vegan_flags(["en:non-vegan", "en:non-vegetarian"]) == (False, False)
    assert norm.vegan_flags(["en:maybe-vegan"]) == (None, None)
    assert norm.vegan_flags([]) == (None, None)
    assert norm.vegan_flags(None) == (None, None)


def test_pick_image_files_whitelist_limit_and_order():
    # P2 close-out: the slice projection carries the per-image rev (r) and the
    # picker emits [{key, rev}] — image_keys stays derived from these entries.
    imgs = [
        {"k": "1", "s2": True, "sf": True, "r": 9},            # raw: never
        {"k": "front_fr", "s2": True, "sf": False, "r": 3},
        {"k": "front_en", "s2": False, "sf": False, "r": 7},   # no render size
        {"k": "nutrition_pl", "s2": False, "sf": True, "r": None},  # rev-safe
        {"k": "ingredients_en", "s2": True, "sf": True, "r": 11},
        {"k": "packaging_de", "s2": True, "sf": False, "r": 5},
        {"k": "front_de", "s2": True, "sf": True, "r": 1},
        {"k": "nutrition_fr", "s2": True, "sf": False, "r": 2},
        {"k": "ingredients_fr", "s2": True, "sf": True, "r": "4"},  # junk rev
        {"k": "labels_en", "s2": True, "sf": True, "r": 8},     # not whitelisted
    ]
    files = norm.pick_image_files(imgs, limit=6)
    keys = [e["key"] for e in files]
    assert len(keys) == 6
    assert keys[:4] == ["front_de", "front_fr", "nutrition_fr", "nutrition_pl"]
    assert keys[4:] == ["ingredients_en", "ingredients_fr"]
    assert "labels_en" not in keys and "1" not in keys
    revs = dict((e["key"], e["rev"]) for e in files)
    assert revs["front_de"] == 1 and revs["nutrition_pl"] is None
    assert revs["ingredients_fr"] is None  # str rev is NOT emitted as a rev
    assert norm.pick_image_files(None) == []
    # Repeated key: first-seen rev wins (sorted by KEY only, tuple-safe).
    dup = [{"k": "front_pl", "s2": True, "sf": True},
           {"k": "front_pl", "s2": True, "sf": True, "r": 42}]
    assert norm.pick_image_files(dup) == [{"key": "front_pl", "rev": None}]


# --------------------------------------------------------------- numbers -----

def test_nul_bytes_never_reach_the_csv():
    # Postgres rejects 0x00 in text COPY and jsonb; OFF carries raw NULs.
    assert norm.nul_free("a\x00b") == "ab"
    assert norm.nul_free(["x\x00", {"k": "\x00"}]) == ["x", {"k": ""}]
    assert norm.nul_free(None) is None
    assert norm.pg_array(["lu\x00st", "ok"]) == '{lust,ok}'
    # full portions build over a NUL-bearing quantity keeps entries clean:
    portions, flags = norm.build_portions("250\x00 g", "1 bun\x00 (50 g)", None)
    rendered = json.dumps(portions)
    assert "\x00" not in rendered
    assert flags["has_package"] is True and flags["has_serving"] is True


def test_derived_kcal_fallback():
    assert norm.derived_kcal(480.0, 2000.0) == (480.0, False)
    kcal, derived = norm.derived_kcal(None, 1200.0)
    assert derived is True and kcal == round(1200.0 / 4.184, 3)
    assert norm.derived_kcal(None, None) == (None, False)


def test_clean_num_rejects_nan_and_bools():
    assert norm.clean_num(float("nan")) is None
    assert norm.clean_num(float("inf")) is None
    assert norm.clean_num(True) is None
    assert norm.clean_num("42") is None
    assert norm.clean_num(42) == 42.0


def test_to_epoch_iso():
    assert norm.to_epoch_iso(0) is None
    assert norm.to_epoch_iso(None) is None
    assert norm.to_epoch_iso(4102444801) is None
    assert norm.to_epoch_iso(1700000000) == "2023-11-14 22:13:20+00"


def test_pg_array_literals():
    assert norm.pg_array([]) == "{}"
    assert norm.pg_array(["lidl"]) == "{lidl}"
    assert norm.pg_array(["Biedronka", "Carrefour Market"]) == '{Biedronka,"Carrefour Market"}'
    assert norm.pg_array(['a"b']) == '{"a\\"b"}'


# ------------------------------------------------------------- validation ----

def _base_mapped(**over):
    row = {
        "source_id": "5901234123458",
        "nutriscore_grade": "a",
        "calories": 50.0, "protein": 1.0, "carbs": 2.0, "fat": 3.0,
        "fiber": None, "sugar": None, "salt": None,
    }
    row.update(over)
    return row


def test_validate_product_mirrors_db_checks():
    texts = [{"lang": "pl", "name": "X"}]
    portions = [{"key": "100g", "label": None, "grams": 100.0}]
    assert norm.validate_product(_base_mapped(), portions, texts) is None
    assert norm.validate_product(_base_mapped(nutriscore_grade="u"), portions, texts) == \
        "bad_nutriscore"  # would blow ck_foods_nutriscore_grade
    assert norm.validate_product(_base_mapped(source_id=""), portions, texts) == \
        "empty_source_id"
    assert norm.validate_product(_base_mapped(), portions, []) == "no_usable_name"
    assert norm.validate_product(
        _base_mapped(), [{"key": "100g", "grams": float("nan")}], texts
    ) == "bad_portion_grams"
    assert norm.validate_product(_base_mapped(calories=float("inf")), portions, texts) == \
        "bad_numeric"
    # source='off' barcodes are variable length: the fdc digit regex must NOT
    # be applied here — an EAN or a 200-code passes untouched:
    assert norm.validate_product(_base_mapped(source_id="2000000000003"),
                                 portions, texts) is None


def test_dedupe_key_prefers_scans_then_popularity_then_rev():
    a = {"unique_scans_n": 5, "popularity_key": 100, "rev": 3}
    b = {"unique_scans_n": 7, "popularity_key": 50, "rev": 1}
    c = {"unique_scans_n": 5, "popularity_key": 100, "rev": 9}
    assert norm.DEDUPE_KEY(b) < norm.DEDUPE_KEY(a)  # more scans wins
    assert norm.DEDUPE_KEY(c) < norm.DEDUPE_KEY(a)  # then higher rev


def test_dedupe_key_last_modified_final_tiebreak():
    # N8: rows tied on scans/popularity/rev are separated by last_modified_t
    # (max wins) so the dedupe winner — and every downstream count — cannot
    # flip between runs.
    a = {"unique_scans_n": 5, "popularity_key": 100, "rev": 3, "last_modified_t": 1600000000}
    b = {"unique_scans_n": 5, "popularity_key": 100, "rev": 3, "last_modified_t": 1700000000}
    assert norm.DEDUPE_KEY(b) < norm.DEDUPE_KEY(a)
    # NULL epoch counts as 0 (oldest): never wins an otherwise-tied group.
    c = {"unique_scans_n": 5, "popularity_key": 100, "rev": 3, "last_modified_t": None}
    assert norm.DEDUPE_KEY(c) > norm.DEDUPE_KEY(a)


# ---------------------------------------------------------------- junk codes --

def test_junk_code_rule():
    assert norm.is_junk_code("00000000")  # all-zero padding
    assert norm.is_junk_code("0000000000000")
    assert norm.is_junk_code("000000000063")  # 2 significant digits
    assert norm.is_junk_code("0000000475")
    assert norm.is_junk_code("1234567")  # short without padding too
    assert not norm.is_junk_code("96385092")  # real EAN-8
    assert not norm.is_junk_code("0012345678")  # 8 sig digits after padding
    assert not norm.is_junk_code("10000000")  # trailing zeros ARE significant
    assert not norm.is_junk_code("2000000000003")  # in-store code


def test_validate_product_rejects_junk_barcode():
    texts = [{"lang": "pl", "name": "X"}]
    portions = [{"key": "100g", "label": None, "grams": 100.0}]
    assert norm.validate_product(_base_mapped(source_id="00000000"),
                                 portions, texts) == "junk_code"
    assert norm.validate_product(_base_mapped(source_id="000000000063"),
                                 portions, texts) == "junk_code"
    assert norm.validate_product(_base_mapped(source_id="5901234123458"),
                                 portions, texts) is None


# ---------------------------------------------------------------- NUL counter -

def test_nul_free_counts_mutations():
    saved = norm.NUL_STATS["mutations"]
    try:
        norm.NUL_STATS["mutations"] = 0
        norm.nul_free("clean string")  # no bytes stripped -> not counted
        assert norm.NUL_STATS["mutations"] == 0
        assert norm.nul_free("a\x00b") == "ab"
        assert norm.NUL_STATS["mutations"] == 1
        norm.nul_free({"x": ["\x00", "y\x00z"]})  # two offenders in one tree
        assert norm.NUL_STATS["mutations"] == 3
        norm.nul_free(None)
        assert norm.NUL_STATS["mutations"] == 3
    finally:
        norm.NUL_STATS["mutations"] = saved


# ----------------------------------------------------------- main-lang stats --

def test_main_lang_stats_key_classifies_xx():
    # OFF's literal lang='xx' is the unknown-language placeholder, not a
    # locale: its 'main' entries must count as xx, not as resolved.
    assert norm.main_lang_stats_key("pl") == "main_lang_resolved"
    assert norm.main_lang_stats_key("PL".lower()) == "main_lang_resolved"
    assert norm.main_lang_stats_key("xx") == "main_lang_xx"
    assert norm.main_lang_stats_key(None) == "main_lang_xx"


# ------------------------------------------------- 01_slice GTIN width pin ----

def _norm_ws(text):
    return " ".join(text.split())


def test_slice_markets_normalizes_gtin_before_prefix_match():
    sql = (SCRIPT.parent / "01_slice.sql").read_text(encoding="utf-8")
    markets = sql.split("[MARKETS]", 1)[1].split("[MARKETLIST]", 1)[0]
    flat = _norm_ws(markets)
    # 14-digit GTIN-14 -> drop the packaging indicator digit;
    # 12-digit UPC-A -> match as its 0-prefixed GTIN-13;
    assert "CASE WHEN length(code) = 14 THEN substr(code, 2) " in flat
    assert "WHEN length(code) = 12 THEN '0' || code ELSE code END AS gtin" in flat
    # and the EAN leg joins on the normalized key, not the raw code:
    assert "FROM keyed k JOIN ean e ON length(k.gtin) >= e.width" in flat
    assert "AND try_cast(left(k.gtin, e.width) AS INTEGER)" in flat


# ------------------------------------- bridge retirement pins (P3b, was N3) --

def _sql_literal(text):
    """Whitespace-normalized, comment-free SQL compare form (cheap literal
    pin; P5 should add the pg_get_viewdef runtime variant of this test)."""
    text = re.sub(r"--[^\n]*", " ", text)
    return " ".join(text.split()).replace("( ", "(").replace(" )", ")")


_MIG07 = (REPO / "server" / "alembic" / "versions" / "0007_off_foods.py").read_text(
    encoding="utf-8")
_MIG08 = (REPO / "server" / "alembic" / "versions" / "0008_drop_foods_legacy.py").read_text(
    encoding="utf-8")


def _view_block(src):
    m = re.search(
        r"""CREATE VIEW "\{S\}"\.foods_legacy AS.*?WHERE f\.source = 'fdc'""", src, re.S)
    assert m, "foods_legacy CREATE VIEW statement not found in this migration"
    return m.group(0)


def _index_block(src, name):
    """The consecutive f-string lines building one CREATE INDEX statement
    (the migration files write these as implicit string concatenation)."""
    assert f"CREATE INDEX {name}" in src, f"{name} not created in this migration"
    m = re.search(
        r"""(?:[ \t]*f['"][^\n]*\n)+""",
        src[src.index(f"CREATE INDEX {name}") - 40:],
    )
    assert m, f"CREATE INDEX {name} block not found"
    return m.group(0)


def test_0008_downgrade_recreates_the_view_verbatim():
    """P3b retarget of the N3 pin. The old pair (05_load.py copy vs 0007 view)
    died with the loader's view rebuild: 0008 retired foods_legacy, so the
    surviving copy pair is 0008's DOWNGRADE recreation vs 0007's step-7
    definition. The escape hatch must restore exactly the POST-P0-FIX view
    (collapsed LATERAL pick, CASE-guarded back-casts) — any drift ships a
    downgrade that no reviewer ever saw. Behavioural equality of the two texts
    is additionally proven by the probe-cycle test (test_off_foods_schema
    6b: recreated view rows == 0007 view rows)."""
    assert _sql_literal(_view_block(_MIG08)) == _sql_literal(_view_block(_MIG07))


def test_0008_downgrade_recreates_the_fdc_indexes_verbatim():
    """Same pin for the three FDC-only index objects 0007 step 6 built and
    0008 recreates on downgrade."""
    for name in (
        "ix_foods_source_fdc",
        "ix_foods_category_legacy_trgm",
        "ix_foods_scientific_name_legacy_trgm",
    ):
        assert _sql_literal(_index_block(_MIG08, name)) == _sql_literal(
            _index_block(_MIG07, name)
        ), name


def test_loader_carries_no_view_copy_and_pins_the_0008_shape():
    """The swap must stop managing the retired bridge: no CREATE VIEW text, no
    FOODS_LEGACY_VIEW constant (the old N3 loader-vs-migration equivalence
    pair is gone by construction), and the CANONICAL object set must match
    the head the P3b/P4a passes ship — the 0008 shape for the foods trio
    (bridge indexes out, P2 surfaces in; 0009 adds search_aliases, pinned
    separately by test_loader_swaps_the_alias_table_too)."""
    loader_src = (SCRIPT.parent / "05_load.py").read_text(encoding="utf-8")
    assert "CREATE VIEW" not in loader_src
    assert "DROP VIEW" not in loader_src
    assert not hasattr(offload, "FOODS_LEGACY_VIEW")
    foods_objs = {c[0] for c in offload.CANONICAL["foods"]}
    assert foods_objs == {
        "foods_pkey",
        "uq_foods_source_source_id",
        "idx_foods_calories",
        "ix_foods_source_id_off",
    }
    assert {
        "ix_foods_source_fdc",
        "ix_foods_category_legacy_trgm",
        "ix_foods_scientific_name_legacy_trgm",
    }.isdisjoint(foods_objs)
    assert offload.EXPECTED_INDEXES["foods"] == foods_objs


# --------------------------------------------------------- preflight guard ----

class _FakeLoad:
    """Minimal stand-in for Load: scripted scalar() answers, recorded writes."""

    S = "dietapp"

    def __init__(self, scalars, stale_old=False):
        self.scalars = scalars  # {"non_off": n, "recipes": n}
        self.stale_old = stale_old
        self.writes = []

    def scalar(self, sqltext, params=None):
        if "to_regclass" in sqltext:
            return self.stale_old
        if "meal_items" in sqltext:  # P6a diary-line count (added to preflight)
            return self.scalars.get("diary", 0)
        if "template_items" in sqltext:
            return self.scalars["recipes"]
        if "IS DISTINCT FROM" in sqltext:
            return self.scalars["non_off"]
        raise AssertionError(f"unexpected scalar: {sqltext}")

    def x(self, sqltext, params=None):
        self.writes.append(sqltext)


def test_preflight_refuses_diary_carrying_target(capsys):
    """P6a: a target holding meal_items is non-off diary data — the plain
    swap must refuse it exactly like fdc/custom rows (merge mode handles it)."""
    load = _FakeLoad({"non_off": 0, "recipes": 0, "diary": 5})
    with pytest.raises(SystemExit) as exc:
        offload.preflight_target(load)
    assert exc.value.code != 0
    assert "5 meal_items rows" in capsys.readouterr().err
    assert load.writes == []


def test_preflight_passes_off_only_target(capsys):
    offload.preflight_target(_FakeLoad({"non_off": 0, "recipes": 0}))
    load = _FakeLoad({"non_off": 0, "recipes": 0}, stale_old=True)
    offload.preflight_target(load)
    out = capsys.readouterr().out
    assert "stale food_texts_old" in out  # N5: residue is loud, not silent
    assert [w.split('"')[3] for w in load.writes] == [
        "search_aliases_old", "food_texts_old", "product_markets_old", "foods_old",
    ]  # children first (P4a: search_aliases is a foods child too)


def test_preflight_refuses_non_off_target(capsys):
    for scalars in ({"non_off": 7, "recipes": 0}, {"non_off": 0, "recipes": 3},
                    {"non_off": 7, "recipes": 3}):
        load = _FakeLoad(scalars)
        with pytest.raises(SystemExit) as exc:
            offload.preflight_target(load)
        assert exc.value.code != 0
        assert "refusing to swap over non-off data without --merge-existing" \
            in capsys.readouterr().err
        assert load.writes == []  # refused before touching anything


def test_preflight_merge_flag_lifts_only_the_refusal(capsys):
    """P5: --merge-existing routes a non-off target to the carry path; the
    refusal (and its message) stands WITHOUT the flag (end-to-end variant:
    tests/test_off_merge.py; the real carry/re-anchor contract is pinned in
    full there)."""
    load = _FakeLoad({"non_off": 7, "recipes": 3})
    offload.preflight_target(load, merge=True)  # must NOT raise
    out = capsys.readouterr().out
    assert ("merge-existing: target holds 7 non-off foods rows, 3 "
            "template_items rows and 0 meal_items rows") in out
    assert load.writes == []  # preflight itself still writes nothing
    # N5 residue cleanup rides along unchanged in merge mode
    load = _FakeLoad({"non_off": 1, "recipes": 0}, stale_old=True)
    offload.preflight_target(load, merge=True)
    assert len(load.writes) == 4  # the four DROP TABLE ... *_old statements


# ------------------------------------- P4a alias taxonomy + emission rules ----

_TAXO_FIXTURE = """
## header comment block

synonyms:en: caramelised, caramelized

# please keep an extra line between synonyms
en: Milks, Milk
ar: ألبان
de: Milch
pl: Mleko
xx: unknown-language junk
foodex2_code:en: G01

< en: Milks
en: Fermented milk products, Fermented milks
fr: Produits laitiers fermentés
pl: Fermentowane produkty mleczne

< en: Fermented milk products
en: Yogurts
pl: Jogurty
de: Joghurts

< en: Non food products
en: Non food products
pl: Nie żywność

< en: Non food products
en: Cosmetic creams
pl: Kremy kosmetyczne

en: Incorrect product type
pl: Zly typ

< en: Milks
en: Plant milks
pl: Napoje roślinne
nl_be: Plantaardige melk
"""


def test_taxonomy_parses_blocks_synonyms_and_parents():
    tax = norm.build_alias_taxonomy(_TAXO_FIXTURE)
    # every en synonym becomes a lookup slug of the SAME block:
    assert "milks" in tax and "milk" in tax
    assert tax["milks"] == tax["milk"]
    # xx rows and property/comment lines never become alias terms; the en
    # canonical line rides as the en term (first synonym):
    assert tax["milks"]["trans"] == {"pl": "Mleko", "en": "Milks"}
    # FIRST synonym wins (official primary translation):
    assert tax["fermented-milk-products"]["trans"]["pl"] == \
        "Fermentowane produkty mleczne"
    # underscore lang codes parse (nl_be is a real row type in the file):
    assert "plant-milks" in tax
    # junk subtrees are GONE, transitively (the root and its children):
    assert "non-food-products" not in tax and "cosmetic-creams" not in tax
    # rank = (has-children, -depth): leaf-most first, then DEEPEST.
    assert tax["yogurts"]["rank"] == (0, -2)
    assert tax["fermented-milk-products"]["rank"] == (1, -1)  # parent of Yogurts
    assert tax["milks"]["rank"] == (1, 0)


def test_taxonomy_depth_survives_unresolvable_parent_refs():
    # The 268 measured dangling-chain blocks: a parent reference that cannot
    # resolve degrades silently (rank only ORDERS tags, never gates them),
    # and the BFS terminates regardless of what the chain looks like.
    src = ("< en: Nowhere Land\nen: Alpha\npl: Alfa\n\n"
           "en: Beta\npl: Beta\n\n< en: Beta\nen: Alpha Two\npl: Dwa\n")
    tax = norm.build_alias_taxonomy(src, skip_trees=())
    assert tax["alpha"]["rank"] == (0, 0)   # unresolvable parent -> root depth
    assert tax["alpha-two"]["rank"] == (0, -1)


def test_fold_term_and_category_slug():
    assert norm.fold_term("Nabiał") == "nabial"  # ł -> l (unaccent parity)
    assert norm.fold_term("Żywiec 0,0%") == "zywiec 0,0%"
    assert norm.fold_term("WROCŁAW") == "wroclaw"
    assert norm.category_slug("Cereals and Cereal-Products") == \
        "cereals-and-cereal-products"
    assert norm.category_slug("Bears' Candy") == "bears-candy"


def test_pick_aliases_emits_lang_gated_deduped_rows():
    tax = norm.build_alias_taxonomy(_TAXO_FIXTURE)
    tags = ["en:milks", "en:fermented-milk-products", "en:yogurts"]
    # no name coverage -> specificity order (deepest first), ALIAS_LANGS
    # inside each tag, cap after the 4th row (the generic 'milks' loses):
    got = norm.pick_aliases(tags, tax, {})
    assert got == [("pl", "Jogurty"), ("en", "Yogurts"),
                   ("pl", "Fermentowane produkty mleczne"),
                   ("en", "Fermented milk products")]
    # name-containment dedupe is PER LANGUAGE (skip when fold(term) is inside
    # fold(name) — exactly the queries the name trigram scan already answers):
    got = norm.pick_aliases(["en:milks"], tax, {"pl": "Mleko w proszku"})
    # the pl term folds away; the en alias survives (there is NO en name row
    # to dedupe against — the alias is a real new match surface for en users):
    assert got == [("en", "Milks")]
    got = norm.pick_aliases(["en:milks"], tax, {"pl": "Jogurt", "en": "Milk drink"})
    assert got == [("pl", "Mleko"), ("en", "Milks")]  # 'milks' NOT inside 'milk drink'
    got = norm.pick_aliases(["en:milks"], tax, {"pl": "Jogurt", "en": "Milks 3,2%"})
    assert got == [("pl", "Mleko")]  # now the en term IS inside the en name
    # a missing name row for the language never blocks its alias:
    assert ("pl", "Mleko") in norm.pick_aliases(["en:milks"], tax, {"de": "x"})
    # non-en tags are legacy junk -> skipped:
    assert norm.pick_aliases(["pl:mleko", "de:milch"], tax, {}) == []
    # unmapped tags skipped; deterministic under input order:
    assert norm.pick_aliases(tags, tax, {}) == norm.pick_aliases(
        sorted(tags, reverse=True), tax, {})
    # max_tags: only the 3 leaf-most/specific tags are CONSIDERED — the 4th
    # never takes a slot (direct mini-map, order-free):
    mini = {
        "t1": {"rank": (0, -4), "trans": {"pl": "Eins A"}},
        "t2": {"rank": (0, -3), "trans": {"pl": "Zwei B"}},
        "t3": {"rank": (0, -2), "trans": {"pl": "Drei C"}},
        "t4": {"rank": (0, -1), "trans": {"pl": "Vier D"}},
    }
    assert norm.pick_aliases(["en:t1", "en:t2", "en:t3", "en:t4"], mini, {},
                             cap=99) == [("pl", "Eins A"), ("pl", "Zwei B"),
                                          ("pl", "Drei C")]


def test_pick_aliases_cap_rounds_evenly_across_languages():
    tax = norm.build_alias_taxonomy(_TAXO_FIXTURE)
    tax["yogurts"]["trans"]["en"] = "Yogurts"
    tax["fermented-milk-products"]["trans"]["en"] = "Fermented milk products"
    tax["milks"]["trans"]["en"] = "Milks"
    tags = ["en:milks", "en:fermented-milk-products", "en:yogurts"]
    got = norm.pick_aliases(tags, tax, {}, cap=4)
    # (tag specificity, then lang priority) + cap -> two deepest tags fully,
    # the generic parent cut: the cap never starves ONE language of all rows.
    assert got == [("pl", "Jogurty"), ("en", "Yogurts"),
                   ("pl", "Fermentowane produkty mleczne"),
                   ("en", "Fermented milk products")]


def test_pick_aliases_short_term_guard():
    tax = norm.build_alias_taxonomy(_TAXO_FIXTURE)
    tax["yogurts"]["trans"]["pl"] = "Ił"  # folds to 'il': 2 chars, noise
    got = norm.pick_aliases(["en:yogurts"], tax, {})
    assert ("pl", "Ił") not in got


def test_load_translations_gates_and_counts():
    import tempfile

    good = ("code,lang,term,source_backend,model\n"
            '5900,pl,"Biały ser",ollama,qwen3:4b\n'
            "5900,en,White curd,ollama,qwen3:4b\n"
            "5901,PL,Twaróg,api,m\n")
    with tempfile.TemporaryDirectory() as td:
        p = pathlib.Path(td) / "t.csv"
        p.write_text(good, encoding="utf-8")
        got, dropped = norm.load_translations(p)
    assert got == {"5900": {"pl": "Biały ser", "en": "White curd"},
                   "5901": {"pl": "Twaróg"}}  # lang lower-cased (stored shape)
    assert dropped == {}

    junk = ("code,lang,term\n"
            ",pl,empty code\n"
            "5902,xx,nope\n"
            "5902,,blank lang\n"
            "5902,main,resolved placeholder\n"
            "5903,pl,\n"
            "5903,pl,\x00\n"
            "5904,pl,First\n5904,pl,Second\n")
    with tempfile.TemporaryDirectory() as td:
        p = pathlib.Path(td) / "j.csv"
        p.write_text(junk, encoding="utf-8")
        got, dropped = norm.load_translations(p)
    assert got == {"5904": {"pl": "First"}}  # dup pair: FIRST wins
    assert dropped == {"empty_code": 1, "bad_lang": 3, "bad_term": 2,
                       "duplicate_pair": 1}

    with tempfile.TemporaryDirectory() as td:
        p = pathlib.Path(td) / "h.csv"
        p.write_text("food_id,name\n1,x\n", encoding="utf-8")
        with pytest.raises(ValueError, match="code,lang,term"):
            norm.load_translations(p)


def test_merge_translations_is_gapfill_not_override():
    stats = {"translations_merged": 0, "translations_skipped_dump_exists": 0,
             "translations_dropped": {}}
    texts = [{"lang": "pl", "name": "Twaróg", "generic_name": None,
              "ingredients_text": None, "origin": "dump"}]
    merged = norm.merge_translations(texts, {"pl": "MODEL OUTPUT", "en": "Curd"},
                                    stats)
    assert [t["origin"] for t in merged] == ["dump", "translated"]
    assert merged[0]["name"] == "Twaróg"  # DUMP WINS on (food_id, lang)
    assert merged[1] == {"lang": "en", "name": "Curd", "generic_name": None,
                         "ingredients_text": None, "origin": "translated"}
    assert stats["translations_merged"] == 1
    assert stats["translations_skipped_dump_exists"] == 1
    # a term that folds to nothing never becomes a name row:
    merged = norm.merge_translations([], {"de": "\u0301"}, stats)  # bare combining
    assert merged == []
    assert stats["translations_dropped"]["empty_after_fold"] == 1


def test_loader_swaps_the_alias_table_too():
    """P4a: search_aliases rides the SAME stage/COPY/swap/FK pipeline as the
    other three; its CANONICAL objects mirror 0009, and the head pin moved."""
    assert "search_aliases" in offload.TABLES
    assert ("search_aliases_stage", norm.ALIAS_HEADER,
            "search_aliases.csv") in offload.COPY_TABLES
    alias_objs = {c[0] for c in offload.CANONICAL["search_aliases"]}
    assert alias_objs == {
        "uq_search_aliases_food_id_lang_term",
        "ix_search_aliases_term_trgm",
        "ix_search_aliases_lang",
    }
    assert offload.EXPECTED_CHECKS["search_aliases"] == {"ck_search_aliases_kind"}
    assert "search_aliases" in offload.EXPECTED_INDEXES
    loader_src = (SCRIPT.parent / "05_load.py").read_text(encoding="utf-8")
    # P6c (N3) head pin: the loader accepts ONLY 0012+ — the composite-meal
    # schema (0011) plus the templates rename (0012). Pre-0012 heads are
    # retired (the script names meal_items / template identifiers they lack);
    # a future 0013+ must be re-validated against CANONICAL and LISTED, never
    # range-accepted. Behavioural refusals are pinned in test_off_merge.py.
    assert 'if head not in ("0012", "0013", "0014", "0015"):' in loader_src
    assert "accepts ONLY" in loader_src
    # and the identifier preflight that catches a manually-stamped head:
    assert "required identifiers are absent" in loader_src
    for identifier in ("meal_items", "templates", "template_items"):
        assert f'"{identifier}"' in loader_src


def test_migration_0009_matches_the_loader_pins():
    """The swap adopts exactly what 0009 creates: same constraint/index names,
    GIN over the SAME fold(), cascade FK (cheap textual parity pin)."""
    src = (REPO / "server" / "alembic" / "versions"
           / "0009_search_aliases.py").read_text(encoding="utf-8")
    for name in ("uq_search_aliases_food_id_lang_term",
                 "ix_search_aliases_term_trgm", "ix_search_aliases_lang",
                 "ck_search_aliases_kind"):
        assert name in src, name
    assert 'fold(term) gin_trgm_ops' in src
    assert 'REFERENCES "{S}".foods(id) ON DELETE CASCADE' in src
    assert "revision = \"0009\"" in src and "down_revision = \"0008\"" in src

def test_cap_alias_csv_per_term_topk(tmp_path):
    """Per-(lang, term) top-K by popularity, NULL popularity last, food_id
    tiebreak; needs the duckdb-carrying venv (data/off/venv) to execute."""
    pytest.importorskip("duckdb", reason="cap pass runs in data/off/venv")
    raw = tmp_path / "raw.csv"
    out = tmp_path / "final.csv"
    rows = ["food_id,lang,term,kind,popularity"]
    # term 'Sery' (pl): popularity 900, 800, 700, NULL -> cap 2 keeps 900/800
    rows.append("1,pl,Sery,category,900")
    rows.append("2,pl,Sery,category,800")
    rows.append("3,pl,Sery,category,700")
    rows.append("4,pl,Sery,category,")            # no scans -> last
    rows.append("5,pl,Sery,category,800")         # tie with 2 -> food_id wins
    rows.append("6,en,Cheeses,category,10")       # its own partition
    raw.write_text("\n".join(rows) + "\n", encoding="utf-8")
    capped, per_lang, raw_rows, prods, pl_prods = norm.cap_alias_csv(
        raw, out, topk=2)
    assert raw_rows == 6 and capped == 3  # 2xSery + 1xCheeses
    # top-2 for pl/Sery: 900 (id1), then the 800 tie -> lower food_id (2).
    assert per_lang == {"pl": 2, "en": 1}
    assert prods == 3 and pl_prods == 2
    text = out.read_text(encoding="utf-8")
    assert "1,pl,Sery,category" in text and "2,pl,Sery,category" in text
    assert "3,pl,Sery" not in text and "4,pl,Sery" not in text
    assert "5,pl,Sery" not in text  # lost the 800-tie to food_id 2
    assert text.splitlines()[0] == "food_id,lang,term,kind"



# --------------------------------------- close-out #7/#8c gate + guard pins --


def test_load_translations_reuses_runner_grade_qa(tmp_path):
    """#7 (tester asymmetry): a HAND-EDITED CSV must not smuggle rows the
    03_translate QA itself would reject — '!!!' (no letters) and control/
    replacement junk drop exactly like the runner's rules; digit-bearing
    terms stay (runner parity, not stricter)."""
    import csv as _csv
    rows = [
        ("5901", "pl", "!!!"),                 # no letters -> dropped
        ("5902", "pl", "Keczup"),              # fine
        ("5903", "pl", "Sos\u0007"),          # control char -> dropped
        ("5904", "pl", "Pieczywo \ufffd"),    # U+FFFD replacement -> dropped
        ("5905", "pl", "0,0%"),                # digits ride a letter word? no
        ("5906", "pl", "Mleko 2"),             # letters present -> kept
    ]
    p = tmp_path / "t.csv"
    with p.open("w", newline="", encoding="utf-8") as fh:
        w = _csv.writer(fh)
        w.writerow(["code", "lang", "term"])
        w.writerows(rows)
    got, dropped = norm.load_translations(p)
    assert set(got) == {"5902", "5905", "5906"}
    # '0,0%' HAS \w (digits) — runner-grade means IDENTICAL semantics:
    assert got["5905"] == {"pl": "0,0%"}
    assert dropped == {"encoding_sanity": 2, "no_letters": 1}


def test_merge_then_alias_guard_translated_name_counts():
    """8c: the alias name-dedupe runs on the FINAL texts — a merged
    translated pl name suppresses the same-language alias row exactly like
    a dump name would (no pointless alias duplicating a name now present)."""
    tax = norm.build_alias_taxonomy(_TAXO_FIXTURE)
    texts = [{"lang": "en", "name": "Milk drink", "generic_name": None,
              "ingredients_text": None, "origin": "dump"}]
    stats = {"translations_merged": 1, "translations_skipped_dump_exists": 0,
             "translations_dropped": {}}
    merged = norm.merge_translations(texts, {"pl": "Mleko pełne"}, stats)
    names = {t["lang"]: t["name"] for t in merged}
    aliases = norm.pick_aliases(["en:milks"], tax, names)
    # pl alias 'Mleko' is now folded-contained in the TRANSLATED pl name:
    assert ("pl", "Mleko") not in aliases
    # the en side is untouched by the merge ('milks' not inside 'milk drink'):
    assert ("en", "Milks") in aliases


def test_taxonomy_die_on_unresolvable_skip_roots():
    """M2 (close-out): a junk-subtree root missing from the taxonomy means
    file drift — the guard DIES with words instead of silently shipping
    non-food aliases."""
    src = "en: Something\npl: Cos\n"
    with pytest.raises(ValueError, match="ALIAS_SKIP_TREES root"):
        norm.build_alias_taxonomy(src)
    # explicitly opting out is allowed (empty roots):
    assert "something" in norm.build_alias_taxonomy(src, skip_trees=())
    # and the REAL taxonomy satisfies the default roots:
    real = pathlib.Path(__file__).resolve().parents[2] / "data" / "off" / \
        "categories.txt"
    if real.is_file():  # fetched input (00b), absent on fresh clones
        tax = norm.build_alias_taxonomy(real.read_text(encoding="utf-8"))
        assert "non-food-products" not in tax  # guard actually active


def test_category_slug_strips_accents_before_hyphen():
    """M1 (close-out): OFF's tagifier folds accents BEFORE the non-alnum
    collapse — 'Édelweiss' tags as edelweiss, not delweiss; mid-word
    accents keep the vowel instead of opening a hyphen run."""
    assert norm.category_slug("Édelweiss") == "edelweiss"
    assert norm.category_slug("Café gunn") == "cafe-gunn"
    assert norm.category_slug("Crème  brûlée") == "creme-brulee"
    assert norm.category_slug("Nabiał") == "nabial"
    # apostrophes become hyphens (NOT dropped) — the dump's own tag for the
    # taxonomy line "sheep's-milk cheeses" is sheep-s-milk-cheeses:
    assert norm.category_slug("sheep's-milk cheeses") == "sheep-s-milk-cheeses"
    assert norm.category_slug("Cheese from cow's sheeps's and goat's milk") == \
        "cheese-from-cow-s-sheeps-s-and-goat-s-milk"
    assert norm.category_slug("L'Or Café") == "l-or-cafe"
