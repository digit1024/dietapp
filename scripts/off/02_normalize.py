#!/usr/bin/env python3
"""Stage 2: normalize the gated world slice into COPY-ready Postgres CSVs.

Reads data/off/slice_world.parquet (stage 1) and writes into data/off/work/:

  foods.csv            one row per import-ready OFF product (id = 1..N)
  food_texts.csv       one row per (product, resolved language)
  product_markets.csv  facet ∪ EAN-prefix market membership (world = absent)
  search_aliases.csv   P4a category-synonym aliases (0009 table) — the
                       "nabiał finds nothing" hole closed from the OFF
                       taxonomy's OFFICIAL translations (zero LLM). Emission
                       is two-phase: work/search_aliases_raw.csv (per-product
                       pick_aliases rows + popularity) then a duckdb per-
                       (lang, term) top-K cap (ALIAS_TOPK_PER_TERM, most
                       scanned first) writes the final CSV — a generic term
                       must not turn a category query into a 25k-candidate
                       scan for every user (measured on the clone).
  rejected.csv         rows dropped here, one reject reason each
  normalize_stats.json measurements (feature counts + timings)
  manifest.json        batch id / dump sha / row counts consumed by 05_load

Rules (plan §4 stage 3 + §5, with the corrections established in P1):
  * nutriscore: keep a-f, map unknown/not-applicable/'' -> NULL (char(1) +
    ck_foods_nutriscore_grade only accept a-f, so garbage would abort the
    swap-time constraint add otherwise).
  * text entries with lang='main' resolve to the product's real language
    (`lang` column), else 'xx'; one food_texts row per language; an explicit
    language entry beats a colliding 'main' entry, same kind -> first wins.
  * portions canonical [{key,label,grams,raw?}]: '100g' always; serving/
    package only when the parsed value is in [1,5000] and serving <=
    package*1.2 when the package is known; grams are NEVER fabricated (the
    29-row trap: rows where quantity AND serving_size are both unparseable
    simply keep the 100g entry).
  * kJ fallback: energy carried as kj only -> kcal = kj/4.184 (rounded to 3,
    exactly what stage 1 gated on), origin_data.kcal_derived=true.
  * stores: title-case dedupe ('biedronka' -> 'Biedronka'); raw kept in
    origin_data.stores_tags.
  * image_keys: only front_/ingredients_/nutrition_/packaging_ keys with a
    size-200 or full render available, priority-ordered, max 6 per product.
    P2 close-out: the same selection is ALSO emitted as jsonb
    `origin_data.image_files` = [{key, rev}, ...] — the OFF CDN serves
    selected images only as <key>.<rev>.<size>.jpg, so the per-image rev
    (slice projection `r`) is required to build a working URL. `image_keys
    text[]` stays as-is for the cheap non-empty gate (image_base) and any
    future EXISTS filter; a dedicated column was rejected because
    origin_data already carries read-path fields (main_lang) and adding a
    column would bump the migration head that 05_load pins (§loader parity).
  * popularity = unique_scans_n; popularity_key/rev/last_modified_t/
    completeness (plus provenance extras) live in origin_data.
  * Duplicate barcodes inside the slice keep ONE product deterministically
    (max unique_scans_n, then popularity_key, then rev, then last_modified_t);
    losers -> rejected.csv.
  * Junk barcodes (all-zero padding, or < 8 significant digits after the
    leading-zero strip, e.g. '00000000' / '000000000063') cannot be real
    GTINs — rejected.csv reason junk_code. Trailing zeros are significant.
  * Raw NULs are stripped by nul_free(); every strip is counted
    (stats/manifest nul_mutations) so the sanitizer never runs silently.
  * A validation pass mirrors the DB CHECKs (source vocab, char(1) nutriscore;
    the ck_foods_fdc_source_id regex is NOT applied — rows here are
    source='off', whose source_id is a variable-length barcode).
  * P4a SEARCH ALIASES: each emitted product gets up to ALIAS_MAX_TAGS
    leaf-most OFF category tags (measured: rank-0 alone is generic-ish,
    rank-2 adds only 17% — the caps balance coverage vs volume), each tag's
    PRIMARY synonym per language, restricted to ALIAS_LANGS (the languages
    the server actually offers today; per-market extension is one deliberate
    commit, README follow-ups). Guards: skip terms folding to fewer than
    ALIAS_MIN_FOLD_LEN chars, categories outside ALIAS_SKIP_TREES (junk
    subtrees), terms whose folded form is already contained in that product's
    name IN THAT LANGUAGE (the alias would add no row the trigram name scan
    cannot find), and the global per-product cap. Emission order is
    (tag specificity, then ALIAS_LANGS order) so the cap degrades evenly
    across languages instead of starving one of them.
  * P4a TRANSLATION MERGE (gap-fill, NOT override): an optional
    --translations CSV (03_translate.py output: code,lang,term,...) fills
    MISSING (product, lang) name rows as food_texts rows with
    origin='translated'. A dump row for the same (food_id, lang) ALWAYS wins:
    the tail by construction lists products WITHOUT a name in that language,
    and dump text is upstream ground truth; re-translating over it would
    launder model output into provenance-free rows. Malformed translation
    lines (empty/xx lang, blank/oversized term, unknown code) are counted
    into stats["translations_dropped"], never applied silently.

Only stdlib + duckdb (reader). The pure functions are exercised by
server/tests/test_off_normalize.py — keep them dependency-free.

Usage: data/off/venv/bin/python scripts/off/02_normalize.py [--force] [--limit N]
       [--translations data/off/translations_PL.csv]
"""

import argparse
import collections
import csv
import hashlib
import json
import math
import pathlib
import re
import sys
import time
import unicodedata
from datetime import datetime, timezone

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import off_common as oc  # noqa: E402

FOODS_HEADER = (
    "id", "source", "source_id", "brands", "quantity_g", "quantity_raw",
    "calories", "protein", "carbs", "fat", "fiber", "sugar", "salt",
    "nutriscore_grade", "nova_group", "vegan", "vegetarian", "allergens",
    "stores", "categories", "portions", "image_keys", "popularity",
    "completeness", "source_rev", "source_updated_at", "import_batch",
    "origin_data",
)
TEXTS_HEADER = ("food_id", "lang", "name", "generic_name", "ingredients_text", "origin")
MARKETS_HEADER = ("food_id", "country", "is_primary")
ALIAS_RAW_HEADER = ("food_id", "lang", "term", "kind", "popularity")
ALIAS_HEADER = ("food_id", "lang", "term", "kind")

# --- P4a alias policy (measured on the 2026-12-16 slice, see README) ---------
# The 21 rollout markets (ean_prefixes.csv) speak 14 distinct taxonomy languages;
# emitting all of them uncapped costs 41.8M alias rows (cap 6: 9.2M) for text
# the CURRENT server vocabulary cannot even route (PREFERENCE_ENUMS is en|pl —
# opening a market is one commit, and the alias refresh ships with it). The
# shipped policy: {pl,en} x 3 leaf-most tags, cap 4 per product -> 5.77M rows,
# 1.41M products with >=1 pl alias, 1.53M with >=1 en alias.
CATEGORY_TAXONOMY = oc.OFF_DIR / "categories.txt"
ALIAS_LANGS = ("pl", "en")
ALIAS_MAX_TAGS = 3          # leaf-most categories per product
ALIAS_MAX_PER_PRODUCT = 4   # alias rows per product (cap applies after guards)
ALIAS_MIN_FOLD_LEN = 3      # trigrams need >=3 chars; shorter terms are noise
# Per-(lang, term) product cap, ordered by popularity (unique_scans_n), then
# food_id — measured on the 2026-12-16 slice: generic terms hold 40-78k
# products each (pl 'Słodkie przekąski' = 78,575), and the tier-0 candidate
# cost scales with that fan-out, not with the table size. Keeping the K
# most-scanned products per term bounds ANY category query's alias leg to
# ~(matching terms) x K candidates — the P4a clone measurement set K=1500
# (worst-case category page stays inside the ~100ms budget, README).
# A product outside a term's top-K keeps all its OTHER alias rows and the
# full name surface — the cap trims the long tail of giant categories.
ALIAS_TOPK_PER_TERM = 1500
# OFF's own junk top-levels (products miscategorised into them must not gain
# searchable category words): every block in these subtrees is skipped.
ALIAS_SKIP_TREES = ("non-food-products", "incorrect-product-type")

# plan §5 anchored quantity grammar (szt./pieces never yield grams on their own).
QUANTITY_RE = re.compile(r"^(\d+(?:[.,]\d+)?)\s?(g|kg|ml|l|szt\.?|pieces?)$", re.I)
PAREN_RE = re.compile(r"\(([^()]*)\)")
GRAM_UNITS = {"g": 1.0, "kg": 1000.0, "ml": 1.0, "l": 1000.0}
PORTION_MIN, PORTION_MAX = 1.0, 5000.0
SERVING_PACKAGE_SLACK = 1.2
NUTRISCORE_OK = frozenset("abcdef")
IMAGE_PREFIX_PRIORITY = ("front_", "nutrition_", "ingredients_", "packaging_")
IMAGE_KEY_LIMIT = 6
EPOCH_SANE_MAX = 4102444800  # 2100-01-01: later last_modified_t is junk -> NULL

# Deterministic dedupe winner inside the slice (documented, stable, no clock):
# more scans, then popularity_key, then rev. N8 adds the FINAL tie-breaker
# (max last_modified_t): rows tied on all three existed, and with them the
# winner could flip between runs (duckdb's sort order inside a tie band is not
# pinned) — with it the emitted row, and every downstream count, is stable.
DEDUPE_KEY = lambda r: (  # noqa: E731
    -(r["unique_scans_n"] or 0),
    -(r["popularity_key"] or 0),
    -(r["rev"] or 0),
    -(r.get("last_modified_t") or 0),
)


def clean_num(value):
    """float only when finite; NaN/inf/bool/string garbage -> None."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    v = float(value)
    return v if math.isfinite(v) else None


# N7: sanitizer telemetry. Every nul_free() call that actually removed bytes
# bumps `mutations` (call-site count, not distinct rows: one string sanitized
# at two sites counts twice — the point is "never silently", see README).
NUL_STATS = {"mutations": 0}


def nul_free(value):
    """Strip embedded 0x00 bytes recursively from strings in str/list/dict.

    OFF crowd-entered texts contain raw NULs (measured in the 2026-12 dump:
    foods.csv line ~473061) and Postgres rejects 0x00 in both `text` COPY and
    `jsonb` — this is the loader-side gate for every emitted value. Every
    stripping call is counted in NUL_STATS["mutations"] (normalize() reports
    the total into stats/manifest and the run log).
    """
    if isinstance(value, str):
        if "\x00" not in value:
            return value
        NUL_STATS["mutations"] += 1
        return value.replace("\x00", "")
    if isinstance(value, list):
        return [nul_free(v) for v in value]
    if isinstance(value, dict):
        return {k: nul_free(v) for k, v in value.items()}
    return value


def parse_quantity(text):
    """Parse an OFF `quantity` string -> (grams, kind).

    kind: 'mass' (g/kg), 'volume' (ml/l, stored 1:1 in grams per plan §5),
    'count' (szt./pieces — grams UNKNOWN), None = unparseable.
    """
    if not text:
        return None, None
    m = QUANTITY_RE.match(text.strip())
    if not m:
        return None, None
    value = float(m.group(1).replace(",", "."))
    unit = m.group(2).lower().rstrip(".")
    if unit.startswith(("szt", "piece")):
        return None, "count"
    return value * GRAM_UNITS[unit], ("volume" if unit in ("ml", "l") else "mass")


def parse_serving(text):
    """Parse a serving description -> grams (or None).

    Prefers a parenthesized gram amount — '1 Bun (50 g)' -> 50, '2/3 cup (90 g)'
    -> 90, '1 portion (12 fl oz)' -> None (no gram amount, never fabricate).
    Falls back to the bare string ('273g' -> 273). Household measures without
    a grams parenthetical are unparseable BY DESIGN.
    """
    if not text:
        return None
    text = text.strip()
    for group in reversed(PAREN_RE.findall(text)):
        grams, kind = parse_quantity(group)
        if grams is not None and kind in ("mass", "volume"):
            return grams
    grams, kind = parse_quantity(text)
    return grams if grams is not None and kind in ("mass", "volume") else None


def parse_plain_grams(text):
    """Parse OFF `serving_quantity`: a bare decimal = grams by definition; also
    accepts a trailing g/kg/ml/l unit. Anything else -> None."""
    if text is None:
        return None
    m = re.match(r"^(\d+(?:[.,]\d+)?)\s*([a-zA-Z]*)$", str(text).strip())
    if not m:
        return None
    unit = m.group(2).lower()
    if unit and unit not in GRAM_UNITS:
        return None
    return float(m.group(1).replace(",", ".")) * (GRAM_UNITS.get(unit, 1.0))


def build_portions(quantity_raw, serving_raw, serving_qty_raw):
    """Canonical portions list (plan §5 + P1 corrections). Pure.

    Returns (portions, flags). Preset gate: parsed value in [1,5000];
    serving <= package*1.2 when the package grams are known; nothing
    parseable -> only the 100g entry (the 29-row trap). Grams NEVER fabricated.
    """
    portions = [{"key": "100g", "label": None, "grams": 100.0}]
    flags = {"has_package": False, "has_serving": False}
    quantity_raw = nul_free(quantity_raw)
    serving_raw = nul_free(serving_raw)
    pkg_g, pkg_kind = parse_quantity(quantity_raw)
    if pkg_g is not None and pkg_kind in ("mass", "volume") \
            and PORTION_MIN <= pkg_g <= PORTION_MAX:
        portions.append({"key": "package", "label": quantity_raw.strip(),
                         "grams": pkg_g, "raw": quantity_raw.strip()})
        flags["has_package"] = True
    srv_g = parse_serving(serving_raw)
    if srv_g is None:
        srv_g = parse_plain_grams(serving_qty_raw)
    if srv_g is not None and not PORTION_MIN <= srv_g <= PORTION_MAX:
        flags["serving_out_of_range"] = True
        srv_g = None
    if srv_g is not None and pkg_g is not None and srv_g > pkg_g * SERVING_PACKAGE_SLACK:
        flags["serving_gt_package"] = True
        srv_g = None
    if srv_g is not None:
        label = (serving_raw or str(serving_qty_raw)).strip()
        portions.append({"key": "serving", "label": label, "grams": srv_g, "raw": label})
        flags["has_serving"] = True
    return portions, flags


def resolve_text_entries(entries, main_lang):
    """{lang: text} from a STRUCT(lang,text)[] dump entry.

    'main' (and empty) resolve to the product's main language (`lang` column)
    or 'xx'. Deterministic collision rule: an explicit-language entry beats a
    'main' entry for the same resolved language; same kind -> first wins.
    Note: 'xx' is OFF's UNKNOWN-LANGUAGE placeholder, not a locale — P2 must
    never offer it as a language (see README known-data notes).
    """
    out = {}  # lang -> (text, explicit_flag)
    for item in entries or []:
        if not isinstance(item, dict):
            continue
        text = (item.get("text") or "").strip()
        if not text:
            continue
        raw_lang = (item.get("lang") or "").strip().lower()
        explicit = raw_lang not in ("", "main", "xx")
        lang = raw_lang if explicit else ((main_lang or "").strip().lower() or "xx")
        prev = out.get(lang)
        if prev is None or (not prev[1] and explicit):
            out[lang] = (text, explicit)
    return {k: v[0] for k, v in out.items()}


def main_lang_stats_key(main_lang):
    """Which main-lang counter a 'main'/empty text entry belongs to.

    N9 wording fix: OFF's literal `lang='xx'` placeholder means UNKNOWN
    language, so a product "resolving" to xx never got a real language —
    counting it as main_lang_resolved overstated the resolvable share.
    """
    return "main_lang_resolved" if main_lang and main_lang != "xx" else "main_lang_xx"


def clean_stores(tags):
    """Title-case store slugs, dedupe case-insensitively ('biedronka' ->
    'Biedronka'); deterministic first-seen order."""
    seen, out = set(), []
    for tag in tags or []:
        s = str(tag or "").strip()
        if not s:
            continue
        key = s.lower()
        if key in seen:
            continue
        seen.add(key)
        out.append(s.title())
    return out


def dedupe_tags(tags, lower=False):
    """Dedupe a tag list keeping deterministic order; optional casefold."""
    seen, out = set(), []
    for tag in tags or []:
        s = str(tag or "").strip()
        if lower:
            s = s.lower()
        if not s or s in seen:
            continue
        seen.add(s)
        out.append(s)
    return out


def map_nutriscore(grade):
    """a-f survive (char(1) + ck_foods_nutriscore_grade); unknown /
    not-applicable / '' / None -> NULL."""
    if not grade:
        return None
    g = grade.strip().lower()
    return g if len(g) == 1 and g in NUTRISCORE_OK else None


def pick_image_files(images, limit=IMAGE_KEY_LIMIT):
    """Whitelist front_/nutrition_/ingredients_/packaging_ keys that have a
    200px or full size rendered (slice images projection {k,s2,sf,r}),
    priority-ordered, deduped, at most `limit` entries.

    P2 close-out (image-rev fix): each entry carries the PER-IMAGE revision
    as {"key", "rev"} — the CDN needs <key>.<rev>.<size>.jpg, and rev is
    0/None-safe: an entry without a usable int rev keeps its key in
    `image_keys` but lands `"rev": null` in image_files, and the server then
    nulls the URL slots that depend on it (never fabricates a rev-less URL).
    """
    buckets = {p: [] for p in IMAGE_PREFIX_PRIORITY}
    for img in images or []:
        if not isinstance(img, dict):
            continue
        key = img.get("k")
        if not key or not (img.get("s2") or img.get("sf")):
            continue
        rev = img.get("r")
        rev = rev if isinstance(rev, int) and not isinstance(rev, bool) and rev > 0 else None
        for prefix in IMAGE_PREFIX_PRIORITY:
            if key.startswith(prefix):
                buckets[prefix].append((key, rev))
                break
    out, seen = [], set()
    for prefix in IMAGE_PREFIX_PRIORITY:
        # First-seen rev wins for a repeated key (OFF can list the same image
        # twice; the key, not the row, is what the URL is built from).
        # Sorted by KEY only: tuples with a None rev would otherwise crash the
        # comparison on repeated keys (same-key order is dump-stable).
        for key, rev in sorted(buckets[prefix], key=lambda e: e[0]):
            if key in seen:
                continue
            seen.add(key)
            out.append({"key": key, "rev": rev})
            if len(out) >= limit:
                return out
    return out


def vegan_flags(tags):
    """ingredients_analysis_tags -> (vegan, vegetarian) tri-state.
    'en:maybe-*' and absence stay NULL — never guessed."""
    s = set(str(t).lower() for t in tags or [])
    vegan = True if "en:vegan" in s else (False if "en:non-vegan" in s else None)
    vegetarian = True if "en:vegetarian" in s else (False if "en:non-vegetarian" in s else None)
    return vegan, vegetarian


def to_epoch_iso(seconds):
    """BIGINT epoch seconds -> 'YYYY-MM-DD HH:MM:SS+00' (0/absurd -> None)."""
    if isinstance(seconds, bool) or not isinstance(seconds, (int, float)):
        return None
    if seconds <= 0 or seconds > EPOCH_SANE_MAX:
        return None
    return datetime.fromtimestamp(int(seconds), tz=timezone.utc).strftime(
        "%Y-%m-%d %H:%M:%S+00")


def pg_array(values):
    """Serialize a list of str as a Postgres text[] COPY literal."""
    if not values:
        return "{}"
    parts = []
    for v in values:
        v = nul_free(str(v))
        if v == "" or re.search(r'[",{}\\\s]', v):
            parts.append('"' + v.replace("\\", "\\\\").replace('"', '\\"') + '"')
        else:
            parts.append(v)
    return "{" + ",".join(parts) + "}"


def derived_kcal(kcal100, kj100):
    """Per-100g kcal: the dump value when present, else kj/4.184 rounded to 3
    decimals (the energy-kj fallback; stage 1 gated on the same formula)."""
    if kcal100 is not None:
        return kcal100, False
    kj = clean_num(kj100)
    return (round(kj / 4.184, 3) if kj is not None else None), (kj is not None)


def is_junk_code(code):
    """True for barcodes that can never be a real GTIN (N9 junk codes).

    OFF carries crowd-entered placeholders: all-zero codes ('00000000',
    '0000000000000') and codes whose significant digits (leading zeros are
    padding, trailing ones are significant) number fewer than 8 — no symbology
    below EAN-8 exists ('000000000063' -> 2 significant digits). The slice was
    measured 2026-12-16: 41,869 such codes, 41,866 of them zero-padded
    placeholders, none colliding with a bare >=8-digit code.
    """
    s = str(code)
    return s.strip("0") == "" or len(s.lstrip("0")) < 8


# unaccent folds these single letters too, but they decompose to NOTHING
# (plain letters, not combining sequences) — a tiny explicit map keeps the
# Python approximation honest for the scripts the taxonomy uses.
_FOLD_EXTRA = str.maketrans({
    "ı": "i", "ŀ": "l", "ł": "l", "Ń": "n", "ŉ": "n", "ŧ": "t", "ø": "o",
    "đ": "d", "æ": "ae", "œ": "oe", "ß": "ss", "Ŋ": "n", "ħ": "h",
})


# Shared with 03_translate.BAD_CHARS_RE (golden-pinned in the tests):
# replacement chars + C0 controls except tab/newline/CR.
BAD_TEXT_RE = re.compile(r"[\uFFFD\x00-\x08\x0B\x0C\x0E-\x1F]")


def fold_term(text):
    """Python approximation of the DB's IMMUTABLE fold() (unaccent+lower).

    Combining-mark strip after NFD plus the small explicit map equals
    unaccent for the letters these taxonomies use (CJK/Thai have no marks
    and stay byte-identical). It is used ONLY for the emission guards here
    (length, name containment); the live fold is what the index and the
    query run, so any residual ruleset drift could at worst emit a few
    harmless extra/missing alias rows — never break matching, which is
    entirely index-side (and self-consistent: term and name fold together).
    """
    decomposed = unicodedata.normalize("NFD", str(text).lower())
    stripped = "".join(c for c in decomposed if not unicodedata.combining(c))
    return stripped.translate(_FOLD_EXTRA)


def category_slug(text):
    """OFF taxonomy synonym -> tag slug (the text after 'en:' in a product's
    categories_tags): lowercase, combining marks folded away FIRST (accented
    synonyms like 'Édelweiss' slug to edelweiss, mid-word vowels survive the
    hyphen collapse), then ANY run of non-alphanumerics — apostrophes
    included — becomes one hyphen. This mirrors OFF's tagifier exactly as
    evidenced by the dump's own tags ('sheep's-milk cheeses' ->
    sheep-s-milk-cheeses); fold_term() is the mark-strip idiom reused."""
    lowered = fold_term(unicodedata.normalize("NFKC", str(text)).lower())
    # NO apostrophe removal: OFF's tagifier turns apostrophes (and every run
    # of non-alphanumerics) into a single hyphen — dump tag
    # 'sheep-s-milk-cheeses' for taxonomy line "sheep's-milk cheeses" is the
    # proof (close-out M1 investigation; dropping the apostrophe here lost
    # every possessive-s category, e.g. 3,292 sheep-cheese products).
    return re.sub(r"[^a-z0-9]+", "-", lowered).strip("-")


def build_alias_taxonomy(text, langs=ALIAS_LANGS, skip_trees=ALIAS_SKIP_TREES,
                         stats_out=None):
    """Parse the OFF categories taxonomy -> {en slug: {'rank', 'trans'}}.

    File grammar (measured on the 2026-12 copy, 9,590 en blocks): blank-line
    separated segments; `ll: syn1, syn2` name lines (ll = [a-z][a-z_]{1,7},
    e.g. nl_be); a line whose remainder contains another ':' is a PROPERTY
    (wikidata:en:, foodex2_*...); '< ll: name' lines before the block declare
    its PARENTS. A segment is a block iff it carries exactly one en line
    (0 or 1 occur — 2+ does not). The index also maps every (lang, slug) of
    every block so non-en parent references (fr:, xx:) resolve.

    Per en slug the entry keeps:
      rank  — specificity sort key: (has children?, -depth); leaf-most first,
              then the DEEPEST (most specific) tags, so generic parents like
              'plant-based-foods-and-beverages' lose their slots.
      trans — {lang: FIRST synonym} for the languages in `langs`
              (the primary official translation; synonym sprawl was rejected:
              it multiplies rows without measurable recall gain).

    Blocks inside a junk subtree (skip_trees, transitively) are omitted
    entirely. depth = BFS distance from any root; a node whose parent chain
    never reaches a root (268 measured: dangling refs inside cycles) falls
    back to depth 0 — it only orders tags, never gates them.
    """
    blocks = []  # each: {'trans': {lang: [syns]}, 'parents': [(lang, name)]}
    index = {}   # (lang, slug) -> block id
    seg = []

    def flush(seg):
        if not seg:
            return
        trans, ps = {}, []
        for line in seg:
            if line.startswith("<"):
                m = re.match(r"^<\s*([a-z][a-z_]{1,7}):\s*(.+)$", line)
                if m:
                    ps.append((m.group(1), m.group(2).strip()))
                continue
            if line.lstrip().startswith("#"):
                continue
            first = line.find(":")
            if first <= 0:
                continue
            key, rest = line[:first], line[first + 1:].strip()
            if ":" in rest or not re.fullmatch(r"[a-z][a-z_]{1,7}", key):
                continue  # property line or junk
            syns = [t.strip() for t in rest.split(",") if t.strip()]
            if syns:
                trans.setdefault(key, []).extend(syns)
        if not trans:
            return
        i = len(blocks)
        blocks.append({"trans": trans, "parents": ps})
        for lang, syns in trans.items():
            for s in syns:
                index.setdefault((lang, category_slug(s)), i)

    for raw in text.splitlines():
        line = raw.rstrip()
        if not line.strip():
            flush(seg)
            seg = []
        else:
            seg.append(line)
    flush(seg)

    children = {}
    for i, b in enumerate(blocks):
        for lang, name in b["parents"]:
            j = index.get((lang, category_slug(name)))
            if j is not None and j != i:
                children.setdefault(j, set()).add(i)
    # Roots: no parent line at all, or only unresolvable ones.
    depth = {
        i: 0 for i, b in enumerate(blocks)
        if all(index.get((lg, category_slug(n))) is None
               for lg, n in b["parents"])
    }
    frontier = collections.deque(sorted(depth))
    while frontier:
        i = frontier.popleft()
        for c in children.get(i, ()):
            if c not in depth:
                depth[c] = depth[i] + 1
                frontier.append(c)

    # M2 close-out: a skip-tree root that no longer resolves means the file
    # shape drifted (renamed root?) — silently disabling junk protection is
    # exactly the never-silent rule the pipeline lives by. Die with words.
    missing_roots = [t for t in skip_trees if ("en", t) not in index]
    if missing_roots:
        raise ValueError(
            f"category taxonomy: ALIAS_SKIP_TREES root(s) {missing_roots} not "
            "found — the file shape drifted; refusing to emit aliases with a "
            "silently disabled junk filter (update the constant or the fetch)")
    junk = set()
    frontier = collections.deque(index[("en", t)] for t in skip_trees)
    while frontier:
        i = frontier.popleft()
        if i in junk:
            continue
        junk.add(i)
        frontier.extend(children.get(i, ()))

    if stats_out is not None:  # M1: makes TAGIFIER drift loud — the driver
        # compares product en-tags against this full index (not the
        # junk-filtered alias map) and counts what the taxonomy lacks.
        stats_out["index_slugs"] = {slug for (lg, slug) in index if lg == "en"}
        stats_out["blocks"] = len(blocks)
        stats_out["junk_blocks"] = len(junk)
    out = {}
    for i, b in enumerate(blocks):
        if i in junk or "en" not in b["trans"]:
            continue
        trans = {lang: b["trans"][lang][0] for lang in langs if lang in b["trans"]}
        rank = (1 if children.get(i) else 0, -depth.get(i, 0))
        for s in b["trans"]["en"]:
            slug = category_slug(s)
            if slug and slug not in out:
                out[slug] = {"rank": rank, "trans": trans}
    return out


def pick_aliases(categories_tags, taxonomy, names_by_lang,
                 langs=ALIAS_LANGS, max_tags=ALIAS_MAX_TAGS,
                 cap=ALIAS_MAX_PER_PRODUCT, min_len=ALIAS_MIN_FOLD_LEN):
    """One product's alias rows: list of (lang, term), emission-ordered.

    `names_by_lang` is the product's RESOLVED dump names ({lang: name}); a
    term whose folded form is contained in the same-language name adds no row
    the name trigram scan cannot already find — dropped. Deterministic under
    unsorted tag lists (sort key ends in the tag). See the module docstring
    for the policy knobs.
    """
    scored = []
    for tag in categories_tags or []:
        if not tag.startswith("en:"):
            continue  # non-en tags are legacy junk (measured 56% distinct,
            # ~1.4% of occurrences; the taxonomy is keyed on en slugs)
        entry = taxonomy.get(tag[3:])
        if entry is None:
            continue  # unmapped / junk subtree
        scored.append(((entry["rank"] + (tag,)), entry["trans"]))
    scored.sort(key=lambda e: e[0])
    out, seen = [], set()
    for _, trans in scored[:max_tags]:
        for lang in langs:
            term = trans.get(lang)
            if not term or (lang, term) in seen:
                continue
            folded = fold_term(term)
            if len(folded) < min_len:
                continue
            name = names_by_lang.get(lang)
            if name and folded in fold_term(name):
                continue
            seen.add((lang, term))
            out.append((lang, term))
            if len(out) >= cap:
                return out
    return out


def load_translations(path):
    """03_translate.py CSV -> {code: {lang: term}} plus drop counters.

    Columns (header-named, extra ignored): code, lang, term. Rows with an
    empty/xx/dup lang, blank term, a term folding to nothing or >2000 chars
    are counted and skipped — QA belongs to the translator tool, this is the
    last deterministic gate before the CSV becomes user-visible text.
    A duplicate (code, lang) keeps the FIRST row (the runner orders by
    attempt success; a later retry row is a tool bug, not a merge signal).
    """
    out, dropped = {}, {}

    def drop(reason):
        dropped[reason] = dropped.get(reason, 0) + 1

    with path.open(newline="", encoding="utf-8") as fh:
        reader = csv.DictReader(fh)
        if not reader.fieldnames or not {"code", "lang", "term"} <= set(
                reader.fieldnames):
            raise ValueError(
                f"{path}: translation CSV needs at least the columns code,lang,term "
                f"(found {reader.fieldnames})")
        for row in reader:
            code = (row.get("code") or "").strip()
            lang = (row.get("lang") or "").strip().lower()
            term = nul_free((row.get("term") or "").strip())
            if not code:
                drop("empty_code")
                continue
            if lang in ("", "xx", "main"):
                drop("bad_lang")
                continue
            if not term or len(term) > 2000 or not fold_term(term):
                drop("bad_term")
                continue
            # Close-out #7 (gate parity with 03_translate.qa_check): the
            # runner's QA must be the MINIMUM the merge accepts — a term
            # with no letters ("!!!") or with control/replacement junk
            # never reaches food_texts even if hand-edited into the CSV.
            if BAD_TEXT_RE.search(term):
                drop("encoding_sanity")
                continue
            if not re.search(r"\w", unicodedata.normalize("NFC", term)):
                drop("no_letters")
                continue
            per = out.setdefault(code, {})
            if lang in per:
                drop("duplicate_pair")
                continue
            per[lang] = term
    return out, dropped


def merge_translations(texts, translated, stats=None):
    """P4a gap-fill merge (module docstring): append origin='translated' text
    entries for languages the dump did not cover. THE DUMP ALWAYS WINS on a
    present (food_id, lang) row; translated terms are length-truncated like
    names (2000). Returns the extended list; stats counters (when given) keep
    the merge never-silent.
    """
    have = {t["lang"] for t in texts}
    out = list(texts)
    for lang in sorted(translated or {}):
        if lang in have:
            if stats is not None:
                stats["translations_skipped_dump_exists"] += 1
            continue
        term = nul_free(translated[lang])[:2000].rstrip()
        if not term or not fold_term(term):
            if stats is not None:
                stats["translations_dropped"]["empty_after_fold"] = (
                    stats["translations_dropped"].get("empty_after_fold", 0) + 1)
            continue
        out.append({"lang": lang, "name": term, "generic_name": None,
                    "ingredients_text": None, "origin": "translated"})
        if stats is not None:
            stats["translations_merged"] += 1
    return out


def validate_product(row, portions, texts):
    """Mirror the DB-level checks so a bad row lands in rejected.csv instead of
    aborting the COPY / the swap-time constraint add. Reason string or None."""
    if not row["source_id"]:
        return "empty_source_id"
    if is_junk_code(row["source_id"]):
        return "junk_code"  # N9: placeholder barcodes must not enter the catalog
    grade = row["nutriscore_grade"]
    if grade is not None and (len(grade) != 1 or grade not in NUTRISCORE_OK):
        return "bad_nutriscore"
    if not texts:
        return "no_usable_name"
    for t in texts:
        if not t["lang"] or not t["name"]:
            return "bad_text_row"
    for p in portions:
        if p.get("key") not in ("100g", "serving", "package"):
            return "bad_portion_key"
        if p.get("grams") is not None and clean_num(p["grams"]) is None:
            return "bad_portion_grams"
    for col in ("calories", "protein", "carbs", "fat", "fiber", "sugar", "salt"):
        val = row.get(col)
        if val is not None and clean_num(val) is None:
            return "bad_numeric"
    return None


def cap_alias_csv(raw_path, out_path, topk=ALIAS_TOPK_PER_TERM):
    """Per-(lang, term) top-K cap of the raw alias rows, ordered by
    popularity DESC NULLS LAST then food_id ASC (fully deterministic). Duckdb
    does the partitioned ranking in one spillable pass; the output is sorted
    by (food_id, lang, term) so successive runs are byte-stable.

    Returns (capped_rows, per_lang_counts, raw_rows, products, pl_products)."""
    import duckdb

    con = duckdb.connect()
    con.execute("SET threads=4")
    con.execute("SET temp_directory='/tmp/opencode/p1_duckdb_tmp'")
    con.execute(f"""
        CREATE TABLE capped AS
        SELECT food_id, lang, term, kind FROM (
          SELECT *, ROW_NUMBER() OVER (PARTITION BY lang, term
                     ORDER BY popularity DESC NULLS LAST, food_id) AS rn
            FROM read_csv('{raw_path}', header=true,
                          columns={{'food_id': 'bigint', 'lang': 'varchar',
                                   'term': 'varchar', 'kind': 'varchar',
                                   'popularity': 'bigint'}})
        ) WHERE rn <= {int(topk)}
    """)
    con.execute(f"""
        COPY (SELECT food_id, lang, term, kind FROM capped
              ORDER BY food_id, lang, term)
        TO '{out_path}' (FORMAT CSV, HEADER true, NULL '')
    """)
    capped_rows = con.execute("SELECT count(*) FROM capped").fetchone()[0]
    per_lang = dict(con.execute(
        "SELECT lang, count(*) FROM capped GROUP BY lang").fetchall())
    products = con.execute(
        "SELECT count(DISTINCT food_id) FROM capped").fetchone()[0]
    pl_products = con.execute(
        "SELECT count(DISTINCT food_id) FROM capped WHERE lang = 'pl'").fetchone()[0]
    raw_rows = con.execute(
        "SELECT count(*) FROM read_csv('%s', header=true, columns={"
        "'food_id': 'bigint', 'lang': 'varchar', 'term': 'varchar', "
        "'kind': 'varchar', 'popularity': 'bigint'})" % raw_path).fetchone()[0]
    con.close()
    return capped_rows, per_lang, raw_rows, products, pl_products


# --------------------------------------------------------------------------
# streaming driver
# --------------------------------------------------------------------------

def _csvval(v):
    """CSV cell under the NULL-'' COPY convention."""
    if v is None:
        return ""
    if v is True:
        return "true"
    if v is False:
        return "false"
    return v


def normalize(batch_id, limit=0, log_every=500_000, translations_path=None):
    """One ordered pass over the slice. Rows arrive ORDER BY code (stage 1
    guarantee), so duplicate barcodes are adjacent and dedupe is a 1-group
    window: the previous group's winner is emitted when the next code starts."""
    import duckdb

    NUL_STATS["mutations"] = 0  # N7: count this pass only, not the process
    stats = {
        "rows_in": 0, "foods": 0, "food_texts": 0, "product_markets": 0,
        "rejected": {}, "kj_derived": 0, "portions_any": 0, "portions_package": 0,
        "portions_serving": 0, "serving_dropped_implausible": 0,
        "main_lang_resolved": 0, "main_lang_xx": 0, "nul_mutations": 0,
        "text_langs_top": {}, "markets_top": {}, "world_only": 0,
        "images_capped": 0, "products_with_images": 0, "images_rev_missing": 0,
        "quantity_parsed": 0, "serving_parseable": 0, "popularity_positive": 0,
        "search_aliases_raw": 0, "products_with_aliases_raw": 0,
        "alias_langs_raw": {},
        "translations_in": 0, "translations_merged": 0,
        "translations_skipped_dump_exists": 0, "translations_dropped": {},
    }
    con = duckdb.connect()
    con.execute("SET threads=4")
    con.execute("SET temp_directory='/tmp/opencode/p1_duckdb_tmp'")

    if not CATEGORY_TAXONOMY.is_file():
        oc.die(f"category taxonomy missing: {CATEGORY_TAXONOMY} — alias stage "
               "cannot run without it; fetch it with scripts/off/00_fetch.sh "
               "(or scripts/off/00b_fetch_taxonomies.sh — data/off is NOT in "
               "git)")
    tax_stats = {}
    taxonomy = build_alias_taxonomy(
        CATEGORY_TAXONOMY.read_text(encoding="utf-8"), stats_out=tax_stats)
    stats["taxonomy_slugs"] = len(taxonomy)
    stats["taxonomy_index_slugs"] = len(tax_stats["index_slugs"])
    index_slugs = tax_stats["index_slugs"]
    translations, tdropped = ({}, {})
    if translations_path is not None:
        translations, tdropped = load_translations(pathlib.Path(translations_path))
        stats["translations_in"] = sum(len(v) for v in translations.values())
        stats["translations_dropped"] = tdropped

    oc.WORK_DIR.mkdir(parents=True, exist_ok=True)
    files = {}
    writers = {}
    for name, header in (
        ("foods", FOODS_HEADER), ("food_texts", TEXTS_HEADER),
        ("product_markets", MARKETS_HEADER),
        ("search_aliases_raw", ALIAS_RAW_HEADER),
    ):
        files[name] = (oc.WORK_DIR / f"{name}.csv").open("w", newline="", encoding="utf-8")
        writers[name] = csv.writer(files[name])
        writers[name].writerow(header)
    files["rejected"] = (oc.WORK_DIR / "rejected.csv").open("w", newline="", encoding="utf-8")
    writers["rejected"] = csv.writer(files["rejected"])
    writers["rejected"].writerow(["code", "reason", "detail"])

    def reject(reason, code, detail=""):
        stats["rejected"][reason] = stats["rejected"].get(reason, 0) + 1
        writers["rejected"].writerow([code, reason, detail])

    state = {"next_id": 1, "tax_miss": {}}

    def emit(row):
        """Normalize one slice row into the three CSVs. Returns the food id."""
        food_id = state["next_id"]

        kcal, derived = derived_kcal(clean_num(row["kcal100"]), row["kj100"])
        if derived:
            stats["kj_derived"] += 1

        portions, flags = build_portions(
            nul_free(row["quantity"]), nul_free(row["serving_size"]),
            row["serving_quantity"])
        stats["quantity_parsed"] += int(flags["has_package"])
        stats["serving_parseable"] += int(flags["has_serving"])
        stats["serving_dropped_implausible"] += int(
            bool(flags.get("serving_gt_package") or flags.get("serving_out_of_range")))
        stats["portions_any"] += int(flags["has_package"] or flags["has_serving"])
        stats["portions_package"] += int(flags["has_package"])
        stats["portions_serving"] += int(flags["has_serving"])

        main_lang = (row["lang"] or "").strip().lower() or None
        names = resolve_text_entries(row["product_name"], main_lang)
        generics = resolve_text_entries(row["generic_name"], main_lang)
        ingredients = resolve_text_entries(row["ingredients_text"], main_lang)
        main_entries = sum(
            1 for e in (row["product_name"] or [])
            if isinstance(e, dict)
            and (e.get("lang") or "").strip().lower() in ("main", "")
            and (e.get("text") or "").strip())
        if main_entries:
            stats[main_lang_stats_key(main_lang)] += 1

        texts = []
        for lang in sorted(names):
            name = names[lang][:2000].rstrip()
            texts.append({
                "lang": lang, "name": name,
                "generic_name": generics.get(lang),
                "ingredients_text": ingredients.get(lang),
                "origin": "dump",
            })
            stats["text_langs_top"][lang] = stats["text_langs_top"].get(lang, 0) + 1
        # P4a translation merge (gap-fill only — a dump row always wins):
        # translated names land as origin='translated' food_texts rows on the
        # same product id. text_langs_top keeps its historical meaning (DUMP
        # name coverage per language); merge counters are separate stats.
        texts = merge_translations(texts, translations.get(row["code"]), stats)
        texts = nul_free(texts)

        eligible = sum(
            1 for i in (row["images_s"] or [])
            if isinstance(i, dict) and str(i.get("k", "")).startswith(IMAGE_PREFIX_PRIORITY)
            and (i.get("s2") or i.get("sf")))
        image_files = pick_image_files(row["images_s"])
        image_keys = [e["key"] for e in image_files]
        stats["images_capped"] += int(eligible > IMAGE_KEY_LIMIT)
        # P3b stats fix: products_with_images counts what foods.csv rows
        # actually carry — it used to increment HERE, before validate_product,
        # over-counting every rejected product (~34k on the 2026-12 dump). The
        # increment now sits post-validation, next to stats["foods"].
        stats["images_rev_missing"] += sum(1 for e in image_files if e["rev"] is None)

        origin_data = {
            "popularity_key": row["popularity_key"],
            "rev": row["rev"],
            "last_modified_t": row["last_modified_t"],
            "completeness": clean_num(row["completeness"]),
            "main_lang": main_lang,
            "nutrition_data_per": row["nutrition_data_per"],
            "serving_size": row["serving_size"],
            "serving_quantity": row["serving_quantity"],
            "stores_tags": dedupe_tags(row["stores_tags"]),
            "additives_tags": dedupe_tags(row["additives_tags"]),
            "labels_tags": dedupe_tags(row["labels_tags"]),
            "ingredients_analysis_tags": dedupe_tags(row["ingredients_analysis_tags"]),
            "countries_tags": dedupe_tags(row["countries_tags"]),
            "quantity": row["quantity"],
            "product_quantity": row["product_quantity"],
            "product_quantity_unit": row["product_quantity_unit"],
            # P2 close-out: per-image rev for the CDN URL rule (see the module
            # docstring). `rev` here is the IMAGE revision — top-level
            # origin_data.rev is the product revision; they are distinct.
            "image_files": image_files,
        }
        if derived:
            origin_data["kcal_derived"] = True
        origin_data = nul_free(origin_data)

        mapped = {
            "source_id": row["code"],
            "nutriscore_grade": map_nutriscore(row["nutriscore_grade"]),
            "calories": kcal, "protein": clean_num(row["prot100"]),
            "carbs": clean_num(row["carb100"]), "fat": clean_num(row["fat100"]),
            "fiber": clean_num(row["fiber100"]), "sugar": clean_num(row["sugar100"]),
            "salt": clean_num(row["salt100"]),
        }
        reason = validate_product(mapped, portions, texts)
        if reason:
            reject(reason, row["code"], "")
            return None
        stats["foods"] += 1
        # P3b: post-validation (see the images block above) — the population
        # written to foods.csv, never the raw input slice.
        stats["products_with_images"] += int(bool(image_keys))
        state["next_id"] += 1

        vegan, vegetarian = vegan_flags(row["ingredients_analysis_tags"])
        popularity = row["unique_scans_n"]
        stats["popularity_positive"] += int(bool(popularity and popularity > 0))
        pkg_g, _ = parse_quantity(row["quantity"])

        writers["foods"].writerow([
            food_id, "off", row["code"],
            nul_free((row["brands"] or "").strip()), _csvval(pkg_g),
            _csvval(nul_free(row["quantity"])),
            _csvval(kcal), _csvval(mapped["protein"]), _csvval(mapped["carbs"]),
            _csvval(mapped["fat"]), _csvval(mapped["fiber"]), _csvval(mapped["sugar"]),
            _csvval(mapped["salt"]), _csvval(mapped["nutriscore_grade"]),
            row["nova_group"] if isinstance(row["nova_group"], int) else "",
            _csvval(vegan), _csvval(vegetarian),
            pg_array(dedupe_tags(row["allergens_tags"])),
            pg_array(clean_stores(row["stores_tags"])),
            pg_array(dedupe_tags(row["categories_tags"])),
            json.dumps(portions, separators=(",", ":"), ensure_ascii=False),
            pg_array(image_keys),
            _csvval(popularity), _csvval(origin_data["completeness"]),
            _csvval(row["rev"]), _csvval(to_epoch_iso(row["last_modified_t"])),
            batch_id,
            json.dumps(origin_data, separators=(",", ":"), ensure_ascii=False),
        ])
        for t in texts:
            writers["food_texts"].writerow([
                food_id, t["lang"], t["name"],
                _csvval(t["generic_name"]), _csvval(t["ingredients_text"]),
                t["origin"]])
            stats["food_texts"] += 1
        # P4a category aliases (the 0009 table) — see pick_aliases; rows land
        # RAW (with popularity) and main() applies the per-(lang, term) top-K
        # cap via cap_alias_csv before the final search_aliases.csv exists.
        for _tag in row["categories_tags"] or []:
            if isinstance(_tag, str) and _tag.startswith("en:") \
                    and _tag[3:] not in index_slugs:
                # M1 drift counter: en-tags the taxonomy (under THIS
                # tagifier) does not know. Non-zero after a slug-rule change
                # is expected (legacy tags); explosive growth = file drift.
                state["tax_miss"][_tag[3:]] = state["tax_miss"].get(
                    _tag[3:], 0) + 1
        aliases = pick_aliases(row["categories_tags"], taxonomy,
                               {t["lang"]: t["name"] for t in texts})
        for lang, term in aliases:
            writers["search_aliases_raw"].writerow(
                [food_id, lang, term, "category", popularity if popularity else ""])
            stats["search_aliases_raw"] += 1
            stats["alias_langs_raw"][lang] = stats["alias_langs_raw"].get(lang, 0) + 1
        if aliases:
            stats["products_with_aliases_raw"] += 1

        facet = list(row["facet_isos"] or [])
        facetset = set(facet)
        ordered = facet + [i for i in (row["market_isos"] or []) if i not in facetset]
        if ordered:
            stats["markets_top"][ordered[0]] = stats["markets_top"].get(ordered[0], 0) + 1
            for i, iso in enumerate(ordered):
                writers["product_markets"].writerow(
                    [food_id, iso, "true" if i == 0 else "false"])
                stats["product_markets"] += 1
        else:
            stats["world_only"] += 1
        return food_id

    cur = con.execute(f"SELECT * FROM read_parquet('{oc.SLICE_PARQUET}')")
    cols = [d[0] for d in cur.description]
    started = time.perf_counter()
    group = None  # (code, winner_row)

    def drain():
        nonlocal group
        if group is not None:
            emit(group[1])
            group = None

    while True:
        chunk = cur.fetchmany(100_000)
        if not chunk:
            break
        for tup in chunk:
            row = dict(zip(cols, tup))
            stats["rows_in"] += 1
            code = row["code"]
            if group is not None and group[0] == code:
                if DEDUPE_KEY(row) < DEDUPE_KEY(group[1]):
                    reject("duplicate_code", group[0], "superseded by better row")
                    group = (code, row)
                else:
                    reject("duplicate_code", code, "lost dedupe")
                continue
            drain()
            group = (code, row)
            if limit and stats["rows_in"] >= limit:
                break
        if limit and stats["rows_in"] >= limit:
            break
        if stats["rows_in"] % log_every == 0:
            oc.log(f"normalize {stats['rows_in']:,} rows in, {stats['foods']:,} emitted, "
                   f"{round(time.perf_counter() - started)}s")
    drain()

    for fh in files.values():
        fh.close()
    stats["nul_mutations"] = NUL_STATS["mutations"]  # N7: sanitizer never silent
    stats["taxonomy_miss_distinct"] = len(state["tax_miss"])
    stats["taxonomy_miss_rows"] = sum(state["tax_miss"].values())
    stats["taxonomy_miss_top"] = sorted(state["tax_miss"].items(),
                                        key=lambda kv: (-kv[1], kv[0]))[:20]
    stats["elapsed_s"] = round(time.perf_counter() - started, 1)
    con.close()
    return stats


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--force", action="store_true", help="redo even if inputs unchanged")
    ap.add_argument("--limit", type=int, default=0, help="normalize first N rows (dev)")
    ap.add_argument("--date", default=time.strftime("%Y%m%d"), help="batch date stamp")
    ap.add_argument("--translations", default="",
                    help="optional 03_translate.py CSV merged as gap-fill "
                         "origin='translated' food_texts rows")
    args = ap.parse_args(argv)

    if not oc.SLICE_PARQUET.is_file():
        oc.die("slice_world.parquet missing — run scripts/off/01_slice.py first")
    stats_path = oc.WORK_DIR / "slice_stats.json"
    slice_stats = json.loads(stats_path.read_text(encoding="utf-8")) if stats_path.is_file() else {}
    dump_sha = slice_stats.get("dump_sha") or oc.cached_dump_sha()

    # P4a: the alias stage reads the fetched taxonomy, and the translation
    # merge reads an operator-provided CSV — BOTH change the outputs, so both
    # join the skip-guard inputs (N6 principle: stale inputs must never let a
    # rule-sensitive stage skip as "up to date").
    taxo_sha = (hashlib.sha256(CATEGORY_TAXONOMY.read_bytes()).hexdigest()[:12]
                if CATEGORY_TAXONOMY.is_file() else "missing")
    xlate = pathlib.Path(args.translations) if args.translations else None
    if xlate is not None and not xlate.is_file():
        oc.die(f"--translations given but {xlate} does not exist")
    xlate_sha = (hashlib.sha256(xlate.read_bytes()).hexdigest()[:12]
                 if xlate is not None else "")

    meta_path = oc.WORK_DIR / "normalize_meta.json"
    # N6: the skip guard keys on this script's own sha256 too (mirrors 01's
    # sql_digest): an edited rule set must never be skipped as "up to date".
    script_sha = hashlib.sha256(pathlib.Path(__file__).read_bytes()).hexdigest()[:12]
    if not args.force and not args.limit and meta_path.is_file():
        try:
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
        except ValueError:
            meta = {}
        if (meta.get("dump_sha") == dump_sha
                and meta.get("slice_size") == oc.SLICE_PARQUET.stat().st_size
                and meta.get("script_sha") == script_sha
                and meta.get("taxonomy_sha") == taxo_sha
                and meta.get("translations_sha", "") == xlate_sha
                and (oc.WORK_DIR / "foods.csv").is_file()):
            oc.log(f"normalize up to date ({meta.get('foods')} foods) — skipping (--force)")
            return 0

    batch = oc.batch_id(None if dump_sha == "(unverified)" else dump_sha, args.date)
    oc.log(f"batch_id={batch} slice={oc.SLICE_PARQUET.name}")
    stats = normalize(batch, limit=args.limit, translations_path=xlate)

    expected = slice_stats.get("slice_rows")
    if not args.limit and expected is not None and stats["rows_in"] != expected:
        oc.die(f"slice row mismatch: read {stats['rows_in']} expected {expected}")

    # P4a alias phase 2: per-(lang, term) top-K by popularity (docstring +
    # README). Runs on --limit dev passes too so the dev CSV has the FINAL
    # shape; a count mismatch against the streaming stats is fatal.
    t_cap = time.perf_counter()
    capped, per_lang, raw_rows, prods, pl_prods = cap_alias_csv(
        oc.WORK_DIR / "search_aliases_raw.csv",
        oc.WORK_DIR / "search_aliases.csv", ALIAS_TOPK_PER_TERM)
    if raw_rows != stats["search_aliases_raw"]:
        oc.die(f"alias raw count mismatch: file {raw_rows} stats "
               f"{stats['search_aliases_raw']}")
    stats.update({
        "search_aliases": capped,
        "alias_langs": per_lang,
        "products_with_aliases": prods,
        "products_with_pl_aliases": pl_prods,
        "alias_topk_per_term": ALIAS_TOPK_PER_TERM,
        "alias_cap_dropped": raw_rows - capped,
        "alias_cap_s": round(time.perf_counter() - t_cap, 1),
    })
    stats["batch_id"] = batch
    stats["dump_sha"] = dump_sha
    stats["done_at"] = time.strftime("%F %T")
    oc.write_json(oc.WORK_DIR / "normalize_stats.json", stats)
    if args.limit:
        oc.log(f"LIMITED DEV RUN ({stats['rows_in']} rows): manifest/meta NOT written "
               "— full re-run required before loading")
        return 0
    oc.write_json(meta_path, {
        "dump_sha": dump_sha,
        "slice_size": oc.SLICE_PARQUET.stat().st_size,
        "script_sha": script_sha,  # N6: rules live in this file — sha gates the skip
        "taxonomy_sha": taxo_sha,  # P4a: alias stage input
        "translations_sha": xlate_sha,  # P4a: merge input ("" = absent)
        "foods": stats["foods"],
    })
    # manifest.json feeds 05_load. NOTE (tester wording): the import_runs
    # column this matches on is `batch` (NOT batch_id), and a second run of
    # the same batch OVERWRITES import_runs.notes — the per-run history lives
    # in the JSON artifacts this manifest keys (load_timings_*.json etc.).
    oc.write_json(oc.WORK_DIR / "manifest.json", {
        "batch_id": batch,  # JSON key; the DB column is import_runs.batch
        "dump_sha": dump_sha,
        "rows_in_dump": (slice_stats.get("funnels", {}).get("FUNNEL.total") or [{}])[0].get("rows_total"),
        "rows_ready": stats["foods"],
        "rows_texts": stats["food_texts"],
        "rows_markets": stats["product_markets"],
        "rows_aliases": stats["search_aliases"],
        "rejected": stats["rejected"],
        "nul_mutations": stats["nul_mutations"],
    })
    oc.log(
        f"normalized: foods={stats['foods']:,} texts={stats['food_texts']:,} "
        f"markets={stats['product_markets']:,} aliases={stats['search_aliases']:,} "
        f"(products_with={stats['products_with_aliases']:,}, "
        f"translated_merged={stats['translations_merged']:,}) "
        f"rejected={sum(stats['rejected'].values()):,} "
        f"in {stats['elapsed_s']}s (kj_derived={stats['kj_derived']:,}, "
        f"presets={stats['portions_any']:,}, nul_stripped={stats['nul_mutations']:,})")
    oc.log("NORMALIZE_OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
