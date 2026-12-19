"""app/off_rules.py — the P2 shared-rule module (pure, no DB).

Two halves:

* behavioural unit tests for the D4 market map, the N9 barcode validation,
  the image CDN folder rule (pinned to the live-CDN shapes verified
  2026-12-16: 13-digit 3/3/3/4, EAN-8 zero-padded to 13 — e.g. 18562712 ->
  000/001/856/2712 — and 14-digit 3/3/3/rest), and the Settings overlay
  semantics;
* the CROSS-PIN against the pipeline copies these rules must never drift
  from: scripts/off/02_normalize.is_junk_code / validate_product portion
  keys (loaded by path, same harness as test_off_normalize), and the legacy
  display ORDER BY text that templates.py now builds from the fragment while
  the immutable migration copies carry their own literals (0007's view,
  recreated verbatim by 0008's downgrade — the retirement pins live in
  test_off_normalize; the view-vs-05_load pair died with the bridge at P3b).
"""

import importlib.util
import json
import pathlib
import re

from app import off_rules
from app.config import Settings

REPO = pathlib.Path(__file__).resolve().parents[2]
_spec = importlib.util.spec_from_file_location(
    "off_normalize_script_rules", REPO / "scripts" / "off" / "02_normalize.py")
norm = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(norm)


# ---------------------------------------------------------------- market map --


def test_default_map_matches_d4_and_is_extendable_only_by_null_or_upper():
    m = off_rules.LANG_MARKET
    assert m["pl"] == "PL" and m["de"] == "DE" and m["uk"] == "UA"  # uk=Ukraine
    assert m["nb"] == "NO" and m["no"] == "NO"
    assert "en" not in m  # D4: English = world, never a market
    # every value is an ISO-3166-1-alpha2 uppercase code
    assert all(re.fullmatch(r"[A-Z]{2}", v) for v in m.values())


def test_market_for_language_lookup():
    mapping = {**off_rules.LANG_MARKET, "tr": None}
    assert off_rules.market_for_language("pl", mapping) == "PL"
    assert off_rules.market_for_language(" PL ", mapping) == "PL"  # normalised
    assert off_rules.market_for_language("en", mapping) is None
    assert off_rules.market_for_language("xx", mapping) is None  # never a locale
    assert off_rules.market_for_language(None, mapping) is None
    assert off_rules.market_for_language("tr", mapping) is None  # null = removed
    assert off_rules.market_for_language("zz", mapping) is None  # unmapped


def test_settings_lang_market_overlay_merges_and_normalises():
    s = Settings(lang_market_map={"CS": "cz", "pl": None, " IS ": "is"})
    eff = s.lang_market
    assert eff["cs"] == "CZ"          # key lowered, value uppered
    assert eff["is"] == "IS"
    assert eff["pl"] is None          # explicit null REMOVES the default pair
    assert eff["de"] == "DE"          # untouched defaults survive the merge


def test_settings_lang_market_map_is_json_env_override(monkeypatch, tmp_path):
    # pydantic-settings parses a dict field from the environment as JSON —
    # that is the "admins extend without code" path (P5 per-market checklist).
    monkeypatch.setenv("LANG_MARKET_MAP", '{"sk": "SK"}')
    monkeypatch.chdir(tmp_path)  # no .env side channel
    s = Settings(_env_file=None)
    assert s.lang_market["sk"] == "SK" and s.lang_market["pl"] == "PL"


def test_settings_lang_market_map_malformed_input_hard_fails_at_startup(monkeypatch,
                                                                         tmp_path):
    """T2 (P2 close-out): a malformed override must never silently drop or
    corrupt the D4 map. Both entry points fail HARD at Settings construction
    (= startup; the property read would be too late):

    * not-parseable JSON in the env var (pydantic-settings SettingsError);
    * well-formed JSON with non-string/non-null values or empty keys
      (the field validator's ValidationError)."""
    import pytest
    from pydantic import ValidationError
    from pydantic_settings.exceptions import SettingsError

    boom = (ValidationError, SettingsError)
    for bad in ({"pl": 42},            # int value
                {"pl": ["PL"]},        # list value
                {"pl": True},          # bool value (an int subclass — caught)
                {"": "PL"},            # empty language key
                {"pl": "   "}):        # blank country code
        with pytest.raises(boom):
            Settings(lang_market_map=bad, _env_file=None)
    monkeypatch.chdir(tmp_path)
    for raw in ("{not json", '"pl=PL"', "[1,2]"):  # junk / wrong JSON shape
        monkeypatch.setenv("LANG_MARKET_MAP", raw)
        with pytest.raises(boom):
            Settings(_env_file=None)


# ---------------------------------------------------------------- barcodes ----


def test_normalize_barcode_accepts_real_widths():
    for code in ("5901234123457", "12345678", "0007203671378", "59012345",
                 "2001234500000", "123456789012"):
        assert off_rules.normalize_barcode(code) == code
    assert off_rules.normalize_barcode("  5901234123457\n") == "5901234123457"
    # trailing zeros are SIGNIFICANT (real EAN-8s survive)
    assert off_rules.normalize_barcode("59012340") == "59012340"


def test_normalize_barcode_rejects_everything_else():
    for bad in (
        "", "   ", "1234567",            # below EAN-8
        "123456789012345",               # > 14 digits
        "00000000", "000000000063",      # N9 junk placeholders
        "590123412345a", "590-123-456", "٥٩٠١٢٣٤١٢٣٤٥",  # non-ASCII digits
        "590123412345 7",                # inner space (scanner garble)
    ):
        assert off_rules.normalize_barcode(bad) is None, bad
    assert off_rules.normalize_barcode(None) is None
    assert off_rules.normalize_barcode(5901234123457) is None  # type, not digits


def test_junk_rule_is_the_pipeline_rule():
    """The scripts/off README junk-code contract, one rule for both worlds:
    server and loader may NEVER disagree about which codes are real."""
    corpus = [
        "00000000", "000000000063", "0000000000000", "000001234567",
        "12345678", "5901234123457", "0872447000956", "2001234500000",
        "59012340", "9999999", "00000001234500",
    ]
    for code in corpus:
        assert off_rules.is_junk_code(code) == norm.is_junk_code(code), code
    assert off_rules.MIN_SIGNIFICANT_DIGITS == 8


def test_barcode_lookup_keys_exact_then_padded():
    assert off_rules.barcode_lookup_keys("5901234123457") == ["5901234123457"]
    assert off_rules.barcode_lookup_keys("123456789012") == [
        "123456789012", "0123456789012",
    ]
    assert off_rules.barcode_lookup_keys("59012345") == [
        "59012345", "0000059012345",
    ]


# ------------------------------------------------------------------- images ---


def test_image_base_matches_the_verified_off_folder_rule():
    # 13 digits -> 3/3/3/4 (live-verified with 3168930010883).
    assert off_rules.image_base("3168930010883", True) == (
        "https://images.openfoodfacts.org/images/products/316/893/001/0883/"
    )
    # EAN-8 padded to 13 (live API + the 2024 move_ean8 script rule).
    assert off_rules.image_base("18562712", True) == (
        "https://images.openfoodfacts.org/images/products/000/001/856/2712/"
    )
    # GTIN-14: first 9 split, the WHOLE remainder last (live-verified 2026-12-16).
    assert off_rules.image_base("10000000000025", True) == (
        "https://images.openfoodfacts.org/images/products/100/000/000/00025/"
    )
    # UPC-A stored with its leading zero: folder keeps every digit.
    assert off_rules.image_base("0198715787764", True) == (
        "https://images.openfoodfacts.org/images/products/019/871/578/7764/"
    )


def test_image_base_none_cases():
    assert off_rules.image_base("5901234123457", False) is None  # no usable keys
    assert off_rules.image_base(None, True) is None
    assert off_rules.image_base("", True) is None
    assert off_rules.image_base("590123412345X", True) is None
    # N-6 (close-out): the guard is BARCODE_MAX, not 25 — a 15-digit code is
    # junk the loader can never produce, and the URL builder must not wrap a
    # nonsense folder. 14 (GTIN-14) is the widest legal path.
    assert off_rules.image_base("9" * 15, True) is None
    assert off_rules.image_base("9" * 30, True) is None
    assert isinstance(off_rules.image_base("9" * 14, True), str)


# ----------------------------------------------------------- image_urls (rev) --


def test_image_urls_builds_slots_only_with_a_rev():
    base = off_rules.image_base("5901234123457", True)
    files = [
        {"key": "front_pl", "rev": 231},
        {"key": "nutrition_pl", "rev": 97},
        {"key": "ingredients_en", "rev": None},   # rev missing -> null slots
        {"key": "packaging_de", "rev": 5},
    ]
    urls = off_rules.image_urls(base, files)
    sl = chr(47)  # the CDN folder separator
    root = "https://images.openfoodfacts.org" + sl + "images" + sl + "products"
    assert urls == {
        "front_400": f"{root}{sl}590{sl}123{sl}412{sl}3457{sl}front_pl.231.400.jpg",
        "front_200": f"{root}{sl}590{sl}123{sl}412{sl}3457{sl}front_pl.231.200.jpg",
        "nutrition_400": (
            f"{root}{sl}590{sl}123{sl}412{sl}3457{sl}nutrition_pl.97.400.jpg"),
        # NO packaging slot in the contract, and ingredients has no rev:
        "ingredients_400": None,
    }
    # No folder -> no map at all (a product without usable keys renders nothing).
    assert off_rules.image_urls(None, files) is None


def test_image_urls_never_fabricates_and_degrades_garbage_to_nulls():
    base = off_rules.image_base("3168930010883", True)
    # Rev-less front NEVER degrades to the rev-less URL (measured 404):
    assert all(v is None for v in
               off_rules.image_urls(base, [{"key": "front_pl", "rev": None}]).values())
    # Junk shapes in origin_data never raise:
    for junk in (None, {}, [], "front_pl", [{"key": "front_pl"}],
                 [{"key": "front_pl", "rev": "231"}],   # str rev: not emitted
                 [{"key": "front_pl", "rev": True}],    # bool rev: not emitted
                 [{"key": "front_pl", "rev": 0}]):
        urls = off_rules.image_urls(base, junk)
        assert urls is None or all(v is None for v in urls.values()), junk
    # A non-whitelisted key never yields a URL:
    assert all(v is None for v in
               off_rules.image_urls(base, [{"key": "1", "rev": 3}]).values())


def test_image_prefix_whitelist_and_slots_pinned_equal_to_pipeline():
    # off_rules must render exactly the files 02_normalize vetted, and the
    # URL slots must be (prefix, size) pairs of that whitelist.
    assert off_rules.IMAGE_PREFIX_PRIORITY == norm.IMAGE_PREFIX_PRIORITY
    assert off_rules.IMAGE_URL_SLOTS
    for slot in off_rules.IMAGE_URL_SLOTS:
        prefix, size = slot.rsplit("_", 1)
        assert f"{prefix}_" in off_rules.IMAGE_PREFIX_PRIORITY
        assert size.isdigit()


# ------------------------------------------------------------ portions keys ---


def test_portion_keys_superset_of_the_pipeline_vocab():
    # The loader emits exactly the three OFF keys; the server adds 'usda'
    # (migration-0007 FDC rows) — the renderer contract from P0's NOTE.
    assert set(off_rules.PORTION_KEYS) == {"100g", "serving", "package", "usda"}
    src = (REPO / "scripts" / "off" / "02_normalize.py").read_text()
    m = re.search(r"p\.get\(\"key\"\) not in \(([^)]+)\)", src)
    assert m, "02_normalize portion-key whitelist literal moved"
    pipeline_keys = set(re.findall(r'"([^"]+)"', m.group(1)))
    assert pipeline_keys == {"100g", "serving", "package"}
    assert pipeline_keys < set(off_rules.PORTION_KEYS)


# ------------------------------------------------------- display SQL fragments --


def test_legacy_display_order_fragment_is_the_pinned_rule_text():
    assert off_rules.legacy_display_order_sql("t") == "(t.lang = 'en') DESC, t.lang"
    # The templates.py copy is BUILT from the fragment (no hand-copied literal;
    # and the retired bridge's own LATERAL text (literal copies inside the
    # immutable 0007/0008 migrations, pinned verbatim-equal to each other by
    # test_off_normalize) carries the same rule.
    source = (REPO / "server" / "app" / "templates.py").read_text()
    assert "legacy_display_order_sql('t')" in source  # single source of truth
    assert "(t.lang = 'en') DESC, t.lang" not in source  # no duplicated literal
    mig = (REPO / "server" / "alembic" / "versions" / "0007_off_foods.py").read_text()
    assert "(tt.lang = 'en') DESC, tt.lang" in mig


def test_user_display_chain_orders_xx_last_and_tiers_deterministically():
    frag = off_rules.lang_tier_sql("t.lang", "f.origin_data->>'main_lang'")
    assert frag.count("%s") == 1  # exactly one bind: the user language
    assert "'xx'" in frag and "COALESCE(f.origin_data->>'main_lang', 'en')" in frag
    order = off_rules.user_display_order_sql(
        "t.lang", "f.origin_data->>'main_lang'"
    )
    assert order.startswith("CASE WHEN t.lang = %s THEN 0")


def test_fallback_tier_sql_has_no_user_branch_and_no_binds():
    frag = off_rules.fallback_tier_sql("t.lang", "f.origin_data->>'main_lang'")
    assert "%s" not in frag  # the rest-query excludes user-lang rows already
    assert frag.startswith("CASE WHEN t.lang = COALESCE")
    assert "THEN 1" in frag and "THEN 3" in frag and "ELSE 2" in frag
    assert "'xx'" in frag


def test_scan_miss_insert_has_no_user_column():
    assert off_rules.scan_miss_insert_sql() == (
        "INSERT INTO scan_misses (code, derived_market) VALUES (%s, %s)"
    )


# ------------------------------------------------------- conftest import guard --


def test_json_helper_roundtrip_survives_double_encoding():
    # Same tolerance the legacy reader had (foods.py._parse_json_column).
    from app import foods

    blob = [{"key": "serving", "grams": 30}]
    assert foods._parse_json_column(json.dumps(json.dumps(blob))) == blob
    assert foods._parse_json_column("{not json") is None
    assert foods._parse_json_column(None) is None
