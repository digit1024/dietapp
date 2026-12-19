"""Shared OFF read-path rules (P2 of the OFF integration plan).

Pure stdlib — no FastAPI, no psycopg, no DB access (docs/STACK.md §2 spirit,
the same rule ``app/portions.py`` follows): this is the single home for the
vocabulary the OFF-aware endpoints and future pipeline tooling must agree on.
The P1 pipeline (``scripts/off/02_normalize.py``) carries its own copies
because it runs under a separate interpreter without ``server/`` on the path;
``tests/test_off_rules.py`` pins the shared rules (junk codes, portion keys,
display-order SQL) equal to the pipeline/migration copies, so a silent drift
fails the suite instead of shipping two subtly different product worlds.

Contents:

* ``LANG_MARKET`` — D4 user-language → implied market map (``pl→PL`` …,
  ``en`` deliberately absent: English means world ranking, no boost).
  Extendable per deployment through ``Settings.lang_market_map`` (JSON env).
* ``PORTION_KEYS`` — the canonical ``foods.portions`` key vocabulary
  (P0 note: FDC rows written by migration 0007 carry ``usda``; the OFF
  pipeline emits ``100g``/``serving``/``package``; renderers must know all).
* Barcode validation — the same digit/length/junk rules the P1 loader applies
  (README "Junk barcodes die in validation"), reused by the barcode endpoint
  and the scan-miss capture so junk can never enter either.
* ``image_base`` / ``image_urls`` — the OFF image CDN folder for a barcode
  and the ready-to-fetch slot map built from ``origin_data.image_files``
  (verified against the live CDN 2026-12-16, see the function docstrings for
  the exact rules).
* Display-preference SQL fragments — ONE textual source for the deterministic
  display-row pick: ``legacy_display_order_sql()`` (the ``(lang='en') DESC,
  lang`` rule the retired ``foods_legacy`` view, the 0007 downgrade and
  ``templates.py`` share byte-exactly — the view itself is dropped by 0008, its
  textual copies live on only in the immutable migrations, pinned verbatim by
  ``test_off_normalize``) and ``lang_tier_sql()`` (the P2 user-language
  fallback chain: user lang → product main lang → any real lang → ``xx`` last,
  never as a locale).
"""

# --- D4: user language implies market ---------------------------------------

# ISO 639-1 user-language code -> ISO 3166-1 alpha-2 market. Keys are matched
# against the LOWERCASE stored preference value; values are the uppercase
# country codes held in product_markets.country. `en` is deliberately ABSENT:
# an English user gets world ranking with no market boost (plan D4 — en covers
# US/GB/AU/…, picking one would silently bury the others).
LANG_MARKET: dict[str, str] = {
    "pl": "PL",
    "de": "DE",
    "fr": "FR",
    "es": "ES",
    "it": "IT",
    "uk": "UA",  # Ukrainian -> Ukraine (NOT the United Kingdom)
    "pt": "PT",
    "nl": "NL",
    "sv": "SE",
    "da": "DK",
    "fi": "FI",
    "no": "NO",
    "nb": "NO",  # bokmål shares the Norwegian market
}


def market_for_language(lang: str | None, mapping: dict[str, str | None]) -> str | None:
    """The implied market for a user language, or None (world ranking).

    ``mapping`` is the effective (deployment-configured) map; an entry may be
    explicitly None — that is the admin's way to REMOVE a default pairing
    without code. Unknown/empty languages never fabricate a market.
    """
    if not lang:
        return None
    return mapping.get(str(lang).strip().lower()) or None


# --- canonical portions vocabulary (P0 note) ----------------------------------

# The only `key` values a portions entry may carry:
# * '100g' / 'serving' / 'package' — OFF pipeline (scripts/off/02_normalize.py
#   validate_product mirrors this exact tuple);
# * 'usda' — FDC rows canonicalised by migration 0007 / app.portions.
# Renderers (P2 search items, P3 review card) must treat 'usda' like the
# canonical keys: label/grams optional, never fabricate.
PORTION_KEYS = ("100g", "serving", "package", "usda")

# --- barcode validation (N9 junk rule, shared with scripts/off) ---------------

# Real product codes: EAN-8/13, UPC-A (12) and GTIN-14 — nothing wider.
BARCODE_MIN = 8
BARCODE_MAX = 14

# No symbology below EAN-8 exists, so fewer than 8 significant digits (leading
# zeros are padding; TRAILING zeros are significant) can never be a real code.
# Same constant and rule as scripts/off/02_normalize.MIN_SIGNIFICANT /
# is_junk_code — pinned equal by tests/test_off_rules.py.
MIN_SIGNIFICANT_DIGITS = 8


def is_junk_code(code) -> bool:
    """True for barcodes that can never be a real GTIN (N9 junk codes).

    Byte-for-byte the rule the P1 loader validated against: all-zero codes
    ('00000000') and codes whose leading-zero-stripped body is shorter than
    EAN-8 ('000000000063' -> 2 significant digits). Trailing zeros stay
    significant, so real EAN-8s survive.
    """
    s = str(code)
    return s.strip("0") == "" or len(s.lstrip("0")) < MIN_SIGNIFICANT_DIGITS


def normalize_barcode(raw) -> str | None:
    """Validate a user-supplied scanned code, returning the normalized digits.

    Accepted: 8–14 ASCII digits after trimming surrounding whitespace (the
    widths of every real symbology the dump carries). Rejected (None): empty,
    non-digit (a scanner may emit separators), out-of-width, and the N9 junk
    placeholders. The endpoints translate None into their own 400/422 envelopes;
    this function never raises.
    """
    if not isinstance(raw, str):
        return None
    s = raw.strip()
    if not (BARCODE_MIN <= len(s) <= BARCODE_MAX):
        return None
    if not s.isdigit() or not s.isascii():
        return None
    if is_junk_code(s):
        return None
    return s


def barcode_lookup_keys(code: str) -> list[str]:
    """The source_id candidates for a validated code, best match first.

    The dump stores OFF codes under the source width (EAN-8 stays 8 digits,
    UPC-A is 0-padded to 13 — verified on the 2026-12-16 load). A phone
    scanning a 12-digit UPC-A therefore has to probe its 0-padded GTIN-13
    equivalent too. Deterministic: the exact scanned code wins whenever both
    rows exist, so a padded probe can never shadow an explicit match.
    """
    keys = [code]
    padded = code.zfill(13)
    if padded != code:
        keys.append(padded)
    return keys


# --- OFF image CDN (do not import images; derive URLs — data/off/REPORT.md) ---

# The canonical OFF image host. Verified 2026-12-16 against the live CDN:
# * folder rule: pad a code to 13 digits (codes shorter than 13 — incl.
#   EAN-8; the 2024 OFF "move_ean8_products_to_new_path" normalisation),
#   then split `^(...)(...)(...)(.*)$` — three groups of 3 digits plus the
#   whole remainder (14-digit codes get a 5-char last group);
#   e.g. 3168930010883 -> 316/893/001/0883, 18562712 -> 000/001/856/2712.
# * raw image files (<digit>.jpg / <digit>.<size>.jpg) resolve under the
#   folder WITHOUT a revision; SELECTED images (front_xx, nutrition_xx, …)
#   only exist as <key>.<rev>.<size>.jpg — the rev-less form 404s (measured
#   2026-12-16). Since the P2 close-out the pipeline emits the per-image rev
#   alongside each whitelisted key (foods.origin_data.image_files), and
#   image_urls() below builds the ready-to-fetch slot map the P3 client
#   renders — no rev-less URL is ever emitted (rev missing -> slot null).
IMAGE_CDN_BASE = "https://images.openfoodfacts.org/images/products/"

# Same whitelist and priority as scripts/off/02_normalize.IMAGE_PREFIX_PRIORITY
# (pinned equal by tests/test_off_rules.py): image_urls must only ever name
# files the pipeline vetted for a 200/full render.
IMAGE_PREFIX_PRIORITY = ("front_", "nutrition_", "ingredients_", "packaging_")

# URL slots the P3 render path consumes (docs/STACK.md §4). Each slot is
# `<whitelisted prefix>_<size token>`; the server fills a slot only when the
# product carries that prefix with a per-image rev, else the slot is null.
# 200 sizes exist for every whitelisted prefix too, but P3 only asked for
# these four — extra slots are added by extending this tuple, never by
# changing the builder.
IMAGE_URL_SLOTS = ("front_400", "front_200", "nutrition_400", "ingredients_400")


def image_base(source_id, has_usable_image_keys: bool) -> str | None:
    """The CDN folder URL for a product code, or None.

    None whenever there is nothing to render: no usable whitelisted keys
    (``image_keys`` empty/NULL — the pipeline already dropped unusable ones),
    or a code shape the chunking rule cannot express (non-digit, or longer
    than the widest real GTIN — N-6: BARCODE_MAX 14 digits; anything wider is
    junk the loader should never have kept, and the read path must not emit
    a nonsense URL either. The pipeline pads to 13 before splitting).
    """
    if not has_usable_image_keys or not isinstance(source_id, str):
        return None
    code = source_id.strip()
    if not code or not (code.isdigit() and code.isascii()) or len(code) > BARCODE_MAX:
        return None
    padded = code.zfill(13)
    return f"{IMAGE_CDN_BASE}{padded[:3]}/{padded[3:6]}/{padded[6:9]}/{padded[9:]}/"


def image_urls(base: str | None, image_files):
    """Full render URLs for the contract slots, or None when there is no
    folder (mirrors ``image_base`` nullability — a product without usable
    keys has nothing to point at, null map included).

    ``image_files`` is the pipeline's jsonb list ``[{key, rev}, ...]``
    (``foods.origin_data.image_files``, emitted by 02_normalize). A slot
    resolves to the FIRST entry carrying that prefix (the pipeline emits
    priority order, so that is the whitelisted winner) only when the entry
    has a positive int rev: ``base + key + '.' + rev + '.' + size + '.jpg'``.
    Rev-less entries NEVER degrade to the rev-less URL (measured 404) — the
    slot stays null. Garbage in origin_data (wrong types) degrades to nulls,
    never an exception.
    """
    if base is None:
        return None
    by_prefix: dict[str, tuple[str, int]] = {}
    if isinstance(image_files, list):
        for entry in image_files:
            if not isinstance(entry, dict):
                continue
            key, rev = entry.get("key"), entry.get("rev")
            if (not isinstance(key, str) or isinstance(rev, bool)
                    or not isinstance(rev, int) or rev <= 0):
                continue
            for prefix in IMAGE_PREFIX_PRIORITY:
                if key.startswith(prefix):
                    by_prefix.setdefault(prefix, (key, rev))
                    break
    urls: dict[str, str | None] = {}
    for slot in IMAGE_URL_SLOTS:
        prefix, size = slot.rsplit("_", 1)  # "front_400" -> ("front", "400")
        hit = by_prefix.get(f"{prefix}_")
        urls[slot] = f"{base}{hit[0]}.{hit[1]}.{size}.jpg" if hit else None
    return urls


# --- display-preference SQL fragments ------------------------------------------

# Language tier of a food_texts row for a user request (fallback chain,
# P2 contract; 'xx' is OFF's unknown-language placeholder and NEVER a
# selectable locale — scripts/off/README "Known-data notes"):
#
#   0  the user's own language
#   1  the product's main language (origin_data->>'main_lang'; FDC rows have
#      none and coalesce to 'en', which reproduces the legacy en-first rule)
#   2  any other real language
#   3  an 'xx' row — last resort only, shown as-is
#
# Every placeholder argument is passed through positionally by the caller:
# the tier expression binds ONE parameter (the user language) wherever it is
# used. ``main_expr`` is a SQL expression string (already schema-qualified by
# the caller's query), e.g. ``"f.origin_data->>'main_lang'"``.
def lang_tier_sql(lang_expr: str, main_expr: str) -> str:
    return (
        f"CASE WHEN {lang_expr} = %s THEN 0"
        f" WHEN {lang_expr} = COALESCE({main_expr}, 'en') THEN 1"
        f" WHEN {lang_expr} = 'xx' THEN 3"
        f" ELSE 2 END"
    )


def fallback_tier_sql(lang_expr: str, main_expr: str) -> str:
    """The tier ladder for the ANY-LANGUAGE leg of the chain (the search
    rest-query): the user-language branch is already excluded by predicate
    there, so the CASE starts at tier 1 and binds NO parameter."""
    return (
        f"CASE WHEN {lang_expr} = COALESCE({main_expr}, 'en') THEN 1"
        f" WHEN {lang_expr} = 'xx' THEN 3"
        f" ELSE 2 END"
    )


def user_display_order_sql(lang_expr: str, main_expr: str) -> str:
    """ORDER BY selecting the user-aware display text row of one product.

    Used as ``ORDER BY <this>, <alias>.lang`` so products whose text rows
    share a tier still resolve to one deterministic row (lowest language tag;
    junk OFF lang values sort deterministically alongside ISO ones).
    """
    return lang_tier_sql(lang_expr, main_expr) + " ASC"


# The pre-P2 (legacy) rule, VERBATIM as the (P3b-retired) foods_legacy view
# LATERAL, the 0007 downgrade backfill and templates.py all order: prefer 'en',
# else lowest lang. templates.py builds its subquery from this function so the
# two copies cannot drift; the textual copies inside 0007 and 0008's downgrade
# STAY (migration history is immutable) and are pinned verbatim equal to each
# other by tests/test_off_normalize.py.
def legacy_display_order_sql(alias: str = "t") -> str:
    return f"({alias}.lang = 'en') DESC, {alias}.lang"


# --- custom-food visibility (P6a) ---------------------------------------------

def custom_visibility_sql(alias: str) -> str:
    """The one predicate that decides which ``foods`` rows a USER may discover
    (docs/STACK.md §4/§6a, plan P6a): everything that is not ``custom`` stays
    shared exactly as before; a ``custom`` row stamped with
    ``origin_data.created_by`` (every POST /foods row) is visible ONLY to its
    creator; a ``custom`` row WITHOUT the stamp is legacy shared content —
    the 0010 legacy-Sample cohort was already searchable for everyone pre-P6,
    and a shared template's lines must stay renderable by detail reads.

    The stamp binds as TEXT (``origin_data->>'created_by' = %s`` with
    ``str(user_id)``): a jsonb number and a jsonb string both surface through
    ``->>`` as the same digits, so the comparison can never cast-fail on junk.
    Use for single-row reads (detail/barcode/snapshot lookups), where the
    ``alias`` row is already in the plan. The search chains use
    ``hidden_custom_not_in_sql`` instead — same partition, one initplan.
    """
    return (
        f"({alias}.source <> 'custom'"
        f" OR NOT (COALESCE({alias}.origin_data, '{{}}'::jsonb) ? 'created_by')"
        f" OR {alias}.origin_data->>'created_by' = %s)"
    )


def hidden_custom_not_in_sql(food_id_expr: str) -> str:
    """Search-chain form of the SAME rule, shaped for the rank legs: a
    NON-correlated NOT IN over the (tiny, stamped-``custom`` only) hidden id
    set. The subquery is an initplan evaluated once per statement — no
    per-candidate PK probe, no forced ``foods`` join in the trigram scans —
    so the P2 tier-chain plan shape (docs/STACK.md §6a) is untouched for
    OFF/FDC traffic. Binds ONE parameter: the caller's user id as text.
    ``id`` is never NULL so NOT IN can no-op on a NULL list element."""
    return (
        f"{food_id_expr} NOT IN (SELECT c.id FROM foods c"
        "   WHERE c.source = 'custom'"
        "     AND COALESCE(c.origin_data, '{}'::jsonb) ? 'created_by'"
        "     AND c.origin_data->>'created_by' IS DISTINCT FROM %s)"
    )


def scan_miss_insert_sql() -> str:
    """The scan-miss capture INSERT (N2).

    Deliberately NO user linkage column — the row is (code, derived_market,
    created-at-default) and the admin report aggregates it. Kept here so the
    vocabulary (code / derived_market) has exactly one writer."""
    return (
        "INSERT INTO scan_misses (code, derived_market)"
        " VALUES (%s, %s)"
    )
