"""Food search domain — OFF-aware reads (async, psycopg3 over Postgres).

P2 of the OFF integration plan replaced the legacy ``foods_legacy`` path
entirely. Search and the single-food reads now address the PRODUCT tables
directly (``foods`` + ``food_texts`` + ``product_markets``), so millions of
OFF rows and the (small) FDC supplement flow through ONE ranked pipeline,
ordered per the requesting user's language (docs/STACK.md §6a "Food search
(P2)") — executed as the LAZY TIER CHAIN of plan §3:

* language tiers — matches in the user's own language (tier 0) are queried
  FIRST and alone whenever the page fits; the any-language tail (its own
  tiers: the product's main language — ``origin_data->>'main_lang'``,
  coalesced to 'en' for FDC rows, reproducing the legacy display rule — then
  any other real language, then an ``xx`` row last) continues the page when
  tier 0 runs out. 'xx' is OFF's unknown-language placeholder, never a
  locale (scripts/off/README known-data notes), and the chain resolves via
  the text rows ACTUALLY PRESENT: a product whose main_lang has no name row
  falls through to another language, matching the 29,440-products gap
  measured in the 2026-12-16 dump;
* P4a category ALIASES add a THIRD SEGMENT between tier 0 and the tail:
  ``search_aliases`` rows (emitted by the pipeline from the OFF taxonomy's
  official translations) make a product match when the query folds into a
  same-language category word ("nabiał" → products tagged ``en:dairies``),
  never through the tail or the barcode path. The segment answers exactly
  the products tier 0 missed (its anti-join = the tail's exclusion pair),
  ranks them with the SAME tail keys (similarity over the folded term), and
  runs ONLY when a page reaches past the user-language names — name-
  sufficient searches never touch the alias table (the union-into-tier-0
  variant was built and measured out of budget: §6a "Search aliases (P4a)").
  Within the user's language, alias-only products therefore rank after
  every name-matched product and before any other-language row.
* P4b TOKEN-AND matching (both surfaces): a folded query splits on
  non-alphanumerics and EVERY trigram-capable token (>=3 chars of
  [a-z0-9]) must hit the SAME row — 'jogurt naturalny' matches
  'Naturalny jogurt' (order-free), each conjunct rides the GIN, and
  similarity still ranks against the full folded string. A pattern with NO
  trigram-capable token ('ab', 'ła'→'la', '---', '!!!') short-circuits the
  whole search to ([], 0): pg_trgm cannot serve those conjuncts at all and
  the pre-P4b seq-scan measured 6-18s on the clone. Contract for the
  client: never fire searches below 3 alphanumeric characters (type-ahead
  min length, STACK §4).
* market boost — products carrying a ``product_markets`` row for the user's
  implied market (D4, derived from their language) rank above the rest within
  a tier; an English (or otherwise unmapped) user has NO market and the boost
  disappears from the SQL entirely (not a NULL trick);
* popularity — then ``popularity DESC NULLS LAST`` (FDC rows have NULL
  popularity and therefore rank below equally-tiered OFF products; intended,
  documented), then trigram relevance (similarity of the folded name within
  THAT tier's matching rows — a tier's list is ranked by how well THAT
  language's name matches), then ``f.id``. The id tiebreak makes the order
  total, so paging stays stable and deterministic across requests; the tier
  statements partition the product set DISJOINTLY (the tail excludes products
  with a user-language match), so an id can never repeat across the chain;
* total — the DISTINCT product count matching in ANY language
  (calorie-filtered), unchanged from the legacy contract: the page continues
  across tiers, and every page reports the same total.

Why tier-by-tier instead of one unified window: measured on the 3.3M-product
dev clone, a unified query pays similarity() on EVERY trigram-matched row
(3,930 rows at 'jogurt'; 24,738 at 'yogurt' spilled a 13MB external sort) —
pg_trgm undercounts common tokens ~10x, dragging the wide foods rows through
the aggregate. The user-language predicate pushed into the scan collapses
tier 0 to its 398 rows — see the block comment above ``_rank_tail`` for the
statement shapes. (P2-era per-query ms claims replaced: the close-out pass
pinned the endpoint-level figures and the budget reading in docs/STACK.md
§6a — 4-core box, page-1 SQL p95 ~46ms / endpoint p95 ~80–100ms.)

The wire shape keeps the legacy column set FIRST and byte-identical in key
ORDER (the compat tests pin it): for ``source='fdc'`` products everything
comes back from ``origin_data`` with the same CASE-guarded back-casts the
retired ``foods_legacy`` view carried (malformed blobs degrade, never 500). OFF rows
add the P2 enrichment fields; ``fdc_id`` is NULL for them (an old client
never saw OFF rows before, and the Flutter ``Food.fdcId`` parses nullable —
verified in app/lib/domain/models/food.dart, read-only for this phase).

Same rules as aggregate.py: plain dicts in and out, no FastAPI, bound
parameters only. LIKE wildcards in user input are escaped so hostile queries
match literally and can never error or inject. Trigram matching rides the
existing ``ix_food_texts_name_trgm`` over ``fold(name)`` and — P4a — the 0009
``ix_search_aliases_term_trgm`` over ``fold(term)`` (same ``fold()`` function,
so query/index normalisation is shared by construction); language/market
filters are query-time predicates (one index, no per-language partials —
plan §3). ``generic_name`` and the legacy ``food_category``/
``scientific_name`` strings are NOT searched anymore: the product-name
expression is the single match surface from P2, and 0008 (P3b) retired the
view whose old UNION branches matched the others.
"""

import json
import math
import re
from datetime import datetime
from decimal import Decimal

import psycopg

from . import off_rules
from .aggregate import DEFAULT_LIMIT, clamp_pagination, iso, now_utc
from .config import get_settings
from .user_settings import DEFAULT_PREFERENCES

# The legacy wire order, frozen (tests/test_off_foods_schema pins the list).
# all_nutrients sits mid-list and appears ONLY when include_nutrients asked.
LEGACY_KEYS_HEAD = (
    "id",
    "fdc_id",
    "ndb_number",
    "description",
    "food_class",
    "food_category",
    "scientific_name",
    "calories",
    "protein",
    "carbs",
    "fat",
)
LEGACY_KEYS_TAIL = (
    "food_portions",
    "nutrient_conversion_factors",
    "data_type",
    "publication_date",
    "is_historical_reference",
    "created_at",
    "updated_at",
)

# JSONB columns whose stored value the legacy reader tolerated being double-
# stringified (import-era junk). The back-casts read them straight out of
# origin_data, so the decode path is unchanged from the pre-0007 reader.
JSON_COLUMNS = ("all_nutrients", "food_portions", "nutrient_conversion_factors")

# Additive P2 fields, in wire order (after the legacy block). Frozen contract;
# see docs/STACK.md §4 "Foods — OFF-aware reads (P2)". image_base is computed
# from (source_id, image_keys) in Python, never selected; image_urls (P2
# close-out) is built from image_base + the selected {key, rev} pairs the
# pipeline carries in origin_data.image_files — the image_files blob itself
# stays internal like main_lang (off_rules.image_urls is the single builder).
ADDITIONAL_KEYS = (
    "language",
    "source",
    "source_id",
    "brands",
    "quantity_g",
    "quantity_raw",
    "nutriscore_grade",
    "nova_group",
    "vegan",
    "vegetarian",
    "allergens",
    "portion_options",
    "image_base",
    "image_keys",
    "image_urls",
    "popularity",
    "provenance",
    "markets",
)


def escape_like(value: str) -> str:
    """Escape LIKE wildcards so user input matches literally (default
    backslash escape character)."""
    return value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


# --- per-request user context (D4) --------------------------------------------


def _lang_market_from(preferences) -> tuple[str, str | None]:
    """(language, implied market) from a stored preferences JSONB. A
    non-object blob (only hand-writable — the API cannot produce one) or a
    missing row degrades to the server default language, exactly like the
    settings read path itself (docs/STACK.md §4)."""
    prefs = preferences if isinstance(preferences, dict) else {}
    lang = prefs.get("language")
    if not isinstance(lang, str) or not lang.strip():
        lang = DEFAULT_PREFERENCES["language"]
    market = off_rules.market_for_language(lang, get_settings().lang_market)
    return lang.strip().lower(), market


async def user_context(conn, user_id: int) -> tuple[str, str | None]:
    """(language, implied market) of the requesting user (D4).

    The language lives in ``user_settings.preferences`` under the ``language``
    key (B3 vocabulary; server default 'en'). Admins get no privileged path:
    every caller passes its OWN authenticated id. Search reads both this and
    the folded query in one combined statement (``_fold_and_context``) to
    save a round trip on the hot path.
    """
    cur = await conn.execute(
        "SELECT preferences FROM user_settings WHERE user_id = %s", (user_id,)
    )
    row = await cur.fetchone()
    return _lang_market_from(row["preferences"] if row else None)


async def _fold_and_context(conn, user_id: int, q: str):
    """One round trip: fold(q) through the SAME IMMUTABLE SQL function the
    indexes are built on (query/index normalisation can never drift), plus
    the user's stored preferences row. Returns (lang, market, folded)."""
    cur = await conn.execute(
        "SELECT fold(%s) AS folded,"
        " (SELECT preferences FROM user_settings WHERE user_id = %s)"
        "     AS preferences",
        (q, user_id),
    )
    row = await cur.fetchone()
    lang, market = _lang_market_from(row["preferences"])
    return lang, market, row["folded"] or ""


# --- row -> wire dict ----------------------------------------------------------


def _parse_json_column(value):
    """Decode a JSONB column value, tolerating legacy double encoding.

    psycopg returns JSONB as parsed Python (dict/list/scalar); a row stored as
    a JSON *string* containing JSON arrives as `str` and is decoded here (up to
    two levels, exactly as the sqlite version did). A value that is not JSON at
    all degrades to None — a bad row never 500s the endpoint.
    """
    if value is None or value == "":
        return None
    parsed = value
    for _ in range(2):
        if not isinstance(parsed, str):
            break
        try:
            parsed = json.loads(parsed)
        except ValueError:
            return None  # not JSON at all; never let a bad row 500 the endpoint
    return parsed


def _plain_number(value):
    """numeric/Decimal columns must not reach json.dumps (a Decimal is not
    JSON-serialisable); the legacy FDC macros are double precision and arrive
    as float — only the OFF-side numeric(quantity_g) needs the conversion."""
    if isinstance(value, Decimal):
        return float(value)
    return value


# pg_trgm extracts trigrams from word-padded runs ([a-z0-9]{3,} after
# fold()); without one, a LIKE '%pat%' probe cannot ride the GIN at all.
TRIGRAM_RUN = re.compile(r"[a-z0-9]{3,}")


def _item_dict(row, markets: list[str]) -> dict:
    """One joined foods/display row -> the wire dict in FROZEN key order:
    the legacy column set first (byte-identical; all_nutrients appears only
    when the SELECT carried it), then the additive P2 fields in
    ``ADDITIONAL_KEYS`` order. The order is asserted from this list, not from
    the SELECT list, so a column reorder upstream cannot silently shuffle it."""
    conv: dict = {}
    internal: dict = {}
    for key, value in row.items():
        if key in ("main_lang", "image_files"):
            # internal-only: the tier-expression input and the image-rev
            # source, never on the wire (off_rules.image_urls consumes the
            # latter into the additive image_urls map).
            internal[key] = value
            continue
        if key in JSON_COLUMNS:
            conv[key] = _parse_json_column(value)
        elif isinstance(value, datetime):
            conv[key] = iso(value)
        else:
            conv[key] = _plain_number(value)

    legacy_keys = list(LEGACY_KEYS_HEAD)
    if "all_nutrients" in conv:
        legacy_keys.append("all_nutrients")
    legacy_keys.extend(LEGACY_KEYS_TAIL)
    item = {key: conv[key] for key in legacy_keys}
    item["is_historical_reference"] = bool(item.get("is_historical_reference"))

    item["language"] = conv["language"]
    item["source"] = conv["source"]
    item["source_id"] = conv["source_id"]
    item["brands"] = conv["brands"]
    item["quantity_g"] = conv["quantity_g"]
    item["quantity_raw"] = conv["quantity_raw"]
    item["nutriscore_grade"] = conv["nutriscore_grade"]
    item["nova_group"] = conv["nova_group"]
    item["vegan"] = conv["vegan"]
    item["vegetarian"] = conv["vegetarian"]
    item["allergens"] = conv["allergens"]
    item["portion_options"] = _parse_json_column(conv["portions"])
    item["image_base"] = off_rules.image_base(
        conv["source_id"], bool(conv["image_keys"])
    )
    item["image_keys"] = conv["image_keys"]
    item["image_urls"] = off_rules.image_urls(
        item["image_base"], internal.get("image_files")
    )
    item["popularity"] = conv["popularity"]
    item["provenance"] = {
        "source": conv["source"],
        "source_updated_at": conv["source_updated_at"],
        "import_batch": conv["import_batch"],
    }
    item["markets"] = markets
    return item


# --- the enriched projection ---------------------------------------------------

# The legacy-view back-casts, VERBATIM in expression and order, plus the
# additive P2 columns. ``d`` is the display-text LATERAL: exactly one
# food_texts row per product, resolved with THIS user's fallback chain
# (user lang → main lang → any → xx), deterministic inside a tier by lowest
# lang — the same rule list as the candidate tiers, built from the SAME
# off_rules fragment, so ranking and rendering can never drift apart.
def _item_columns(include_nutrients: bool) -> str:
    cols = [
        "f.id",
        # int back-cast ONLY for FDC rows: ck_foods_fdc_source_id guarantees
        # that source_id is ≤9 pure digits there, so the cast can never fail.
        # OFF barcodes are wider than int4 and were never FDC ids -> NULL.
        "CASE WHEN f.source = 'fdc' AND f.source_id ~ '^[0-9]+$'"
        "     THEN f.source_id::integer END AS fdc_id",
        "CASE WHEN (f.origin_data->>'ndb_number') ~ '^-?[0-9]+$'"
        "     THEN (f.origin_data->>'ndb_number')::integer END AS ndb_number",
        "d.name AS description",
        "f.origin_data->>'food_class' AS food_class",
        "f.origin_data->>'food_category' AS food_category",
        "f.origin_data->>'scientific_name' AS scientific_name",
        "f.calories",
        "f.protein",
        "f.carbs",
        "f.fat",
    ]
    if include_nutrients:
        cols.append("f.origin_data->'all_nutrients' AS all_nutrients")
    cols.extend(
        [
            "f.origin_data->'food_portions' AS food_portions",
            "f.origin_data->'nutrient_conversion_factors'"
            "     AS nutrient_conversion_factors",
            "f.origin_data->>'data_type' AS data_type",
            "f.origin_data->>'publication_date' AS publication_date",
            # jsonb equality instead of a text cast: anything that is not the
            # literal true decodes as false, exactly like the view.
            "COALESCE(f.origin_data->'is_historical_reference' = 'true'::jsonb,"
            "         false) AS is_historical_reference",
            "f.created_at",
            "f.updated_at",
            # --- additive (P2 contract) ---
            "d.lang AS language",
            "f.source",
            "f.source_id",
            "f.brands",
            "f.quantity_g",
            "f.quantity_raw",
            "f.nutriscore_grade",
            "f.nova_group",
            "f.vegan",
            "f.vegetarian",
            "f.allergens",
            "f.portions",
            "f.image_keys",
            # jsonb, not ->>: a non-list stored value must arrive as a Python
            # object image_urls can type-check (internal only, never on wire).
            "f.origin_data->'image_files' AS image_files",
            "f.popularity",
            "f.source_updated_at",
            "f.import_batch",
            "f.origin_data->>'main_lang' AS main_lang",
        ]
    )
    return ", ".join(cols)


# One positional user-lang parameter is consumed HERE (inside the LATERAL's
# ORDER BY). Callers bind it FIRST, then the id list.
_DISPLAY_LATERAL = (
    "JOIN LATERAL ("
    " SELECT t.name, t.lang FROM food_texts t"
    " WHERE t.food_id = f.id"
    " ORDER BY "
    + off_rules.user_display_order_sql("t.lang", "f.origin_data->>'main_lang'")
    + ", t.lang LIMIT 1"
    ") d ON TRUE"
)


async def _fetch_items(conn, ids, include_nutrients: bool, lang: str,
                       user_id: int) -> list[dict]:
    """Full wire rows for the given product ids, in the ids' order.

    Two statements total (no N+1): the enriched projection for the page, and
    one product_markets fan-in for the whole page's ids (primary market
    first, then alphabetical). ANY(...) does not preserve order; the page's
    relevance order is restored in Python. A product that lost its last
    text row between the two statements (a concurrent bulk reload — dev-only
    until P5) simply drops out, exactly like the legacy view join always did.
    """
    if not ids:
        return []
    sql = (
        f"SELECT {_item_columns(include_nutrients)}"
        " FROM foods f "
        + _DISPLAY_LATERAL
        + " WHERE f.id = ANY(%s)"
        # P6a: another user's STAMPED custom product reads as NOT FOUND here
        # (404, never 403) on every enriched surface — search items, detail,
        # barcode. Unstamped custom rows (the 0010 legacy-Sample cohort) stay
        # shared, exactly as they were searchable pre-P6a.
        + " AND " + off_rules.custom_visibility_sql("f")
    )
    cur = await conn.execute(sql, [lang, list(ids), str(user_id)])
    by_id = {r["id"]: dict(r) for r in await cur.fetchall()}

    cur = await conn.execute(
        "SELECT food_id, country FROM product_markets WHERE food_id = ANY(%s)"
        " ORDER BY food_id, is_primary DESC, country",
        (list(ids),),
    )
    markets: dict[int, list[str]] = {}
    for r in await cur.fetchall():
        markets.setdefault(r["food_id"], []).append(r["country"])

    return [_item_dict(by_id[i], markets.get(i, [])) for i in ids if i in by_id]


# --- the ranked candidate statements (lazy segment chain) --------------------
#
# Measured on the 3,315,834-product dev clone (docs/STACK.md §6a, close-out
# perf pass: page-1 SQL p95 ~46ms / endpoint p95 ~80–100ms on a 4-core box):
# a SINGLE unified window query must trigram-similarity EVERY text row
# matching the pattern — 'jogurt' matches 3,930 rows across all languages and
# the flat shape cost ~75ms of SQL (a 13MB external sort spill at 'yogurt'
# scale, 24,738 rows). Pushing the USER-LANGUAGE predicate into the candidate
# scan instead collapses tier 0 to its 398 rows — similarity runs only on the
# survivors. That is the fallback
# CHAIN of the plan (§3), executed segment-by-segment: tier 0 is queried
# first and alone answers the page whenever it holds; the P4a alias segment
# continues the page when the user-language names run out; the any-language
# tail (its own 1/2/3 tiers) runs last. Every later segment excludes the
# earlier ones via NOT EXISTS, so the segments partition the candidate set
# DISJOINTLY and `total` counts the FULL chain (deduped products across every
# segment), keeping the legacy count semantics.
#
# Order-within-a-segment is the P2 contract, extended by P8: reference-layer
# promotion DESC (at most two USDA rows, and only when the query IS that row's
# ingredient word — see _reference_gate), implied-market hit DESC, popularity
# DESC NULLS LAST, similarity DESC, food_id ASC (deterministic, stable paging).
# The promotion LEADS the market tier deliberately: placed after it, a pl user's
# `pomarańcz` still ranked 193rd behind PL-tagged products. Similarity is
# measured over the matching rows OF THAT
# SEGMENT — the unified form's cross-tier MAX(sim) would let a product's
# English-name closeness outrank its Polish-name distance for a pl user; the
# chain ranks each segment by how well THAT segment's text matches, which is
# what the user reads. Documented in STACK.md §6a.
#
# P4a added the alias segment (the category-synonym surface, migration 0009):
# the UNION-into-tier-0 variant was BUILT and MEASURED out of budget first
# (every search paid the full alias fan-out: clone jogurt 43→179ms at 12k
# candidates, no-match 9→56ms), so aliases are a LAZY second branch. The tail
# exclusion pair below must stay in lock-step with _alias_page's anti-join
# (same user-language surfaces, names + aliases) — the positional replay in
# tests/test_off_search_aliases.py pins every statement's placeholder-vs-
# bind order structurally.
#
# SECOND fix round (P4 close-out A/B/5):
# * TOKEN-AND MATCHING (lever 5): a folded query is split on non-alphanumerics
#   and every trigram-capable token (>=3 chars of [a-z0-9]) becomes its own
#   escaped-LIKE conjunct — `fold(x) LIKE %t1% AND fold(x) LIKE %t2%` ON THE
#   SAME ROW, for name legs AND alias legs alike. This generalizes the old
#   contiguous phrase LIKE: 'jogurt naturalny' matches 'Naturalny jogurt'
#   (word-order-insensitive), each conjunct is trigram-indexable (PG bitmap-
#   ANDs them), and multi-word zero-hit phrases ('100 pomarańcza',
#   'czekoladowo orzechowy') resolve to their per-token intersections.
#   Semantics pinned: tokens must co-occur in ONE text row (cross-row AND
#   deliberately rejected: index-combinable single-row matching keeps the
#   six statements simple); similarity/ranking still runs against the FULL
#   folded query string, so the order tail is byte-stable for single-token
#   queries; sub-trigram fragments (<3 chars) contribute NOTHING (they
#   cannot ride the GIN) and are dropped.
# * ZERO-TRIGRAM SHORT-CIRCUIT (A): when NO token survives, `search_page`
#   returns ([], 0) immediately. The old behaviour was a 17.5s seq-scan
#   (measured on the clone: '---' 18.3s, '!!!' 17.7s, 'ze' 6.5s, 'a' 14.2s)
#   because pg_trgm has nothing to extract — such patterns "match" only
#   punctuation noise inside 3.7M names. Documented consequence: queries
#   shorter than 3 characters (and 2-char folded forms like 'ła'→'la')
#   return empty; the P5 client must not fire searches below 3 characters
#   (type-ahead min length — scripts/off/README follow-ups, STACK §4).
# * STRUCTURAL PRODUCT-DISTINCT `total` (B): every _count_all leg carries
#   its own GROUP BY food_id, so the count is product-distinct regardless
#   of how many legs (or languages) match one product — no path where the
#   chain count can silently degenerate into a text-row count again.

# pg_trgm extracts trigrams from word characters only ([a-z0-9] after
# fold()); one such run of length >= 3 is the minimum an escaped-LIKE
# predicate needs to ride the GIN.
TRIGRAM_TOKEN = re.compile(r"[a-z0-9]{3,}")


def trigram_tokens(folded: str) -> list[str]:
    """The AND-matching token set of a folded query (shared single source —
    the A-gate, the alias gate and every leg predicate derive from this).
    Non-alphanumerics split ('100% soku' -> ['100', 'soku']); fragments
    shorter than 3 chars cannot produce a trigram and are dropped; an empty
    result means the query is unindexable and the search short-circuits."""
    return TRIGRAM_TOKEN.findall(folded)


def _like_frag(col: str, count: int) -> str:
    """AND-chain of escaped-LIKE predicates over one folded column
    expression (each %s bound by _like_pats in the same order)."""
    return "(" + " AND ".join([f"fold({col}) LIKE %s"] * count) + ")"


def _like_pats(tokens) -> list[str]:
    """LIKE patterns for the token list, wildcards escaped per token."""
    return [f"%{escape_like(t)}%" for t in tokens]


def _calories(min_calories, max_calories):
    """(SQL fragment, params) of the shared per-product calorie filter."""
    sql, params = "", []
    if min_calories is not None:
        sql += " AND f.calories >= %s"
        params.append(min_calories)
    if max_calories is not None:
        sql += " AND f.calories <= %s"
        params.append(max_calories)
    return sql, params


def _rank_tail(market, promote=False):
    """Shared ORDER BY tail after the segment key: reference-layer promotion
    (P8, only where the promotion columns exist), market hit (only when the
    user HAS an implied market — world-language searches pay no
    per-candidate probe), popularity, relevance, id. Comma-free start; the
    caller prepends its segment key. Params: the promotion cap, then the
    market country, when set.

    PROMOTION LEADS THE MARKET TIER ON PURPOSE. Measured on the clone with a
    pl user: placed AFTER the market key the plain ingredient still lands 180–
    1100th (hundreds of PL-tagged products outrank it), which is exactly the
    behaviour P8 exists to remove. Placed first it lands 1st, and every
    brand-intent query is untouched, because the gate is false for branded
    searches and the tail degenerates to today's order. Params: the market
    country, when set (the promotion itself is a precomputed column)."""
    parts, params = [], []
    if promote:
        # Precomputed in the statement (tier 0 only): at most
        # REFERENCE_PROMOTION reference rows, ranked over the reference
        # subset alone. No bind of its own.
        parts.append("g.promoted DESC")
    if market:
        parts.append(
            "(EXISTS (SELECT 1 FROM product_markets pm"
            "   WHERE pm.food_id = g.food_id AND pm.country = %s)) DESC"
        )
        params.append(market)
    parts.append("g.popularity DESC NULLS LAST")
    parts.append("g.sim DESC")
    parts.append("g.food_id ASC")
    return ", ".join(parts), params


# --- P8 reference-layer promotion ---------------------------------------------
#
# The generic/raw ingredient rows (USDA SR Legacy + FNDDS) have no scans, so
# `popularity DESC NULLS LAST` alone buries them: with the data present and a pl
# user, "Pomarańcza, surowa" still ranked 166th for `pomarańcz` — the complaint
# survives the import. A relevance-first tail was measured and REJECTED: it
# promotes never-scanned OFF rows that happen to be named "Jogurt"/"Ser" above
# the products people actually buy. So the fix is narrow: promote at most
# REFERENCE_PROMOTION reference rows, and only when the query IS that row's
# ingredient word.
REFERENCE_PROMOTION = 2      # slots, at the head of the page
REFERENCE_WORD_SIM = 0.65    # inflection tolerance ("ziemniaki" for "ziemniak")
REFERENCE_WORD_SLACK = 2     # |len| delta for stem-vs-inflected forms
REFERENCE_LEN_SLACK = 4      # CHEAP prefilter: skip the trigram work unless the
#                             word length is even in range (measured: without it
#                             `ser` on the English tier cost +1.2s of similarity
#                             calls over ~50k candidate rows)
# "Pomarańcza, surowa" -> "pomarancza"; "Ryż z rodzynkami" -> "ryż". The first
# WORD of the folded name, i.e. the ingredient itself, modifiers aside.
REFERENCE_WORD_SQL = "split_part(split_part(%s, ',', 1), ' ', 1)"


def _reference_gate(word="m.fword", fname="m.fname"):
    """Per-row predicate: is THIS row the plain ingredient the query names?

    Three ways in, because Polish inflects: the leading word equals the folded
    query, or is trigram-similar to it (banan→banany scores 0.57, so equality
    alone is too strict), or one is a prefix of the other within
    REFERENCE_WORD_SLACK chars (that bound keeps "Kaszanka" out of `kasza`
    while "Pomarańcza" stays in for `pomarańcz`). The last conjunct requires
    the leading comma-part to BE that single word: without it, USDA's "Nutella
    sandwich on white bread, frozen" is an ingredient-word hit for `nutella`
    and would outrank the real product.

    The outer length test is a cheap gate evaluated first (Postgres short-
    circuits AND left to right) so similarity() never runs for rows it cannot
    accept — without it a 50k-candidate query paid +1.2s.

    Binds SIX params, all the folded query, in text order. No wildcard building
    anywhere: starts_with takes plain text both sides, so a query holding `%`/`_`
    can never act as a pattern, and no new LIKE surface enters the module
    (tests/test_off_foods_compat_gaps.py pins that there is exactly one).
    """
    return (
        f"(abs(length({word}) - length(%s)) <= {REFERENCE_LEN_SLACK}"
        f" AND ({word} = %s OR similarity({word}, %s) >= {REFERENCE_WORD_SIM}"
        f"      OR (starts_with({word}, %s) OR starts_with(%s, {word}))"
        f"         AND abs(length({word}) - length(%s)) <= {REFERENCE_WORD_SLACK})"
        f" AND split_part({fname}, ',', 1) = {word})"
    )


def _reference_rank_terms():
    """ORDER BY of the reference leg — plainest name wins: exact match, then the
    comma-modifier form ('Ryż, biały…' before 'Ryż z rodzynkami'), then shortest,
    then closest."""
    return ("bool_or(m.fname = %s) DESC, bool_or(starts_with(m.fname, %s)) DESC,"
            " min(length(m.fname)) ASC, max(similarity(m.fname, %s)) DESC,"
            " m.food_id ASC")


async def _tier0_page(conn, folded, tokens, lang, cal_sql, cal_params, market,
                      limit, offset, uid):
    """First segment, ONE statement: products matching BY NAME IN THE
    USER'S LANGUAGE (token-AND over the same food_texts row), ranked by
    (reference promotion, market, popularity, similarity, id) — the P2
    statement shape plus the P8 promotion, so name-sufficient searches never
    touch aliases.

    The trigram scan runs ONCE into a materialized CTE (food_id, lang,
    folded-name — narrow on purpose, the wide origin_data stays out); the
    ranked branch aggregates similarity over only the user-language rows,
    and the same materialized rows answer the NAMES-ANY-LANGUAGE window
    count — kept as `total_hint` only as a degenerate-case fallback (the
    chain `total` is product-DISTINCT across both surfaces; the fast path
    pays one direct _count_all instead, see search_page).

    P8 promotion is a SEPARATE leg (`ref`) joined back onto the aggregate,
    deliberately: `agg` keeps the P2 shape byte-for-byte, and the leg re-reads
    the MATERIALIZED rows through the foods source index, so its per-row word
    predicates run over ~13.6k reference products instead of the OFF mass.
    Folding them into the aggregate measured +1.2s on an English `ser`
    (50k candidates). The relation the tail sorts on is still named `g`,
    which is what _rank_tail emits — do not rename it.

    Returns (ids, n0, total_hint); n0/total_hint are None when the page
    matched no tier-0 rows at all (offset past tier 0)."""
    np = _like_pats(tokens)
    join = " JOIN foods f ON f.id = t.food_id" if cal_params else ""
    tail, tail_params = _rank_tail(market, promote=True)
    sql = (
        "WITH mat AS MATERIALIZED ("
        " SELECT t.food_id, t.lang, fold(t.name) AS fname"
        "   FROM food_texts t"
        f"{join}"
        f"  WHERE {_like_frag('t.name', len(np))}"
        f"{cal_sql}"
        f"   AND {off_rules.hidden_custom_not_in_sql('t.food_id')}),"
        # The P2 aggregate, untouched by the promotion.
        "agg AS ("
        " SELECT m.food_id,"
        "        MAX(similarity(m.fname, %s)) AS sim,"
        "        MIN(f.popularity) AS popularity"
        "   FROM mat m"
        "   JOIN foods f ON f.id = m.food_id"
        "  WHERE m.lang = %s"
        "  GROUP BY m.food_id),"
        # refids: the reference product ids, ONCE. Expressing this as
        # `EXISTS (… id = m0.food_id AND source='fdc')` or a plain join let the
        # planner drive from the (source, source_id) index and re-scan ~10.7k
        # rows per candidate row (prod `ryż`: +300ms, 84% of the whole
        # promotion cost). A materialized id list hashes once instead.
        "refids AS MATERIALIZED ("
        " SELECT id AS food_id FROM foods WHERE source = 'fdc'),"
        "ref AS ("
        " SELECT m.food_id,"
        f"        row_number() OVER (ORDER BY {_reference_rank_terms()}) AS grn"
        "   FROM (SELECT m0.food_id, m0.fname,"
        f"              {REFERENCE_WORD_SQL % 'm0.fname'} AS fword"
        "           FROM mat m0"
        "           JOIN refids ri ON ri.food_id = m0.food_id"
        "          WHERE m0.lang = %s) m"
        f"  WHERE {_reference_gate()}"
        "  GROUP BY m.food_id),"
        "g AS ("
        " SELECT a.food_id, a.sim, a.popularity,"
        f"        COALESCE(r.grn <= {REFERENCE_PROMOTION}, FALSE) AS promoted"
        "   FROM agg a LEFT JOIN ref r ON r.food_id = a.food_id)"
        " SELECT g.food_id, COUNT(*) OVER () AS n0,"
        "        tc.n AS total"
        "   FROM g, (SELECT COUNT(DISTINCT food_id) AS n FROM mat) tc"
        f"  ORDER BY {tail}"
        + " LIMIT %s OFFSET %s"
    )
    params = [*np, *cal_params, uid, folded, lang,
              folded, folded + ",", folded,          # reference rank terms
              lang,                                  # reference leg rows
              *[folded] * 6,                         # reference gate
              *tail_params, limit, offset]
    cur = await conn.execute(sql, params)
    rows = await cur.fetchall()
    if not rows:
        return [], None, None
    return [r["food_id"] for r in rows], rows[0]["n0"], rows[0]["total"]


async def _alias_page(conn, folded, tokens, lang, cal_sql, cal_params, market,
                      limit, offset, uid):
    """P4a alias segment: products with a USER-LANGUAGE ALIAS match (same-row
    token-AND over fold(term)) and no user-language name match (the
    token-AND anti-join keeps the partition disjoint — the products here are
    exactly the ones segment 1 missed), ranked by the shared tail keys with
    similarity over the folded term.

    COUNT(*) OVER () is the segment size `na` (the caller's rest-offset
    math); tc.n is the CHAIN total — DISTINCT products matching by name in
    any language OR by alias in the user's language, the `total` every page
    reports identically. Lazy by design: this statement runs only when a
    page reached past tier 0."""
    np = _like_pats(tokens)
    ap = _like_pats(tokens)
    tail, tail_params = _rank_tail(market)
    join = " JOIN foods f ON f.id = t.food_id" if cal_params else ""
    ajoin = " JOIN foods f ON f.id = a2.food_id" if cal_params else ""
    sql = (
        "WITH g AS ("
        " SELECT a.food_id,"
        "        MAX(similarity(fold(a.term), %s)) AS sim,"
        "        MIN(f.popularity) AS popularity"
        "   FROM search_aliases a"
        "   JOIN foods f ON f.id = a.food_id"
        f"  WHERE a.lang = %s AND {_like_frag('a.term', len(ap))}"
        "    AND NOT EXISTS ("
        "          SELECT 1 FROM food_texts x"
        "           WHERE x.food_id = a.food_id"
        "             AND x.lang = %s"
        f"             AND {_like_frag('x.name', len(np))})"
        f"{cal_sql}"
        f"   AND {off_rules.hidden_custom_not_in_sql('a.food_id')}"
        "  GROUP BY a.food_id),"
        " tc AS ("
        " SELECT COUNT(*) AS n FROM ("
        "   SELECT t.food_id FROM food_texts t"
        f"{join}"
        f"    WHERE {_like_frag('t.name', len(np))}"
        f"{cal_sql}"
        f"    AND {off_rules.hidden_custom_not_in_sql('t.food_id')}"
        "   GROUP BY t.food_id"
        "   UNION"
        "   SELECT a2.food_id FROM search_aliases a2"
        f"{ajoin}"
        f"    WHERE a2.lang = %s AND {_like_frag('a2.term', len(ap))}"
        f"{cal_sql}"
        f"    AND {off_rules.hidden_custom_not_in_sql('a2.food_id')}"
        "   GROUP BY a2.food_id))"
        " SELECT g.food_id, COUNT(*) OVER () AS na, tc.n AS total"
        "   FROM g, tc"
        f"  ORDER BY {tail}"
        + " LIMIT %s OFFSET %s"
    )
    params = [folded, lang, *ap, lang, *np, *cal_params, uid,
              *np, *cal_params, uid, lang, *ap, *cal_params, uid,
              *tail_params, limit, offset]
    cur = await conn.execute(sql, params)
    rows = await cur.fetchall()
    if not rows:
        return [], 0, None
    return [r["food_id"] for r in rows], rows[0]["na"], rows[0]["total"]


async def _tier0_count(conn, tokens, lang, cal_sql, cal_params, uid):
    """Products matching by NAME in the user's language — the window-less
    fallback when a page STARTS past tier 0 (no rows, no window). No
    similarity: the lang predicate alone keeps this a ~5ms bitmap count."""
    np = _like_pats(tokens)
    sql = (
        "SELECT COUNT(*) AS n FROM ("
        " SELECT t.food_id FROM food_texts t"
        " JOIN foods f ON f.id = t.food_id"
        f"  WHERE t.lang = %s AND {_like_frag('t.name', len(np))}"
        f"{cal_sql}"
        f"   AND {off_rules.hidden_custom_not_in_sql('t.food_id')}"
        " GROUP BY t.food_id) g"
    )
    cur = await conn.execute(sql, [lang, *np, *cal_params, uid])
    return (await cur.fetchone())["n"]


async def _alias_count(conn, tokens, lang, cal_sql, cal_params, uid):
    """Alias-segment size ONLY (products with a user-language alias match
    and no user-language name match) — the recovery probe for pages that
    START past the alias segment: _alias_page's window (and tc total) die
    with the empty result set, so search_page re-asks the count here to get
    the tail offset right. One grouped bitmap; ~1ms when nothing matches."""
    np = _like_pats(tokens)
    ap = _like_pats(tokens)
    join = " JOIN foods f ON f.id = a.food_id" if cal_params else ""
    sql = (
        "SELECT COUNT(*) AS n FROM ("
        " SELECT a.food_id FROM search_aliases a"
        f"{join}"
        f"  WHERE a.lang = %s AND {_like_frag('a.term', len(ap))}"
        "    AND NOT EXISTS ("
        "          SELECT 1 FROM food_texts x"
        "           WHERE x.food_id = a.food_id"
        "             AND x.lang = %s"
        f"             AND {_like_frag('x.name', len(np))})"
        f"{cal_sql}"
        f"   AND {off_rules.hidden_custom_not_in_sql('a.food_id')}"
        " GROUP BY a.food_id) g"
    )
    cur = await conn.execute(
        sql, [lang, *ap, lang, *np, *cal_params, uid])
    return (await cur.fetchone())["n"]


async def _rest_page(conn, folded, tokens, lang, cal_sql, cal_params, market,
                     limit, offset, uid):
    """The any-language tail: rows NOT in the user's language, from products
    that matched the query in the user's language through NEITHER surface
    (NOT EXISTS pair: names AND aliases — the exact exclusion
    _alias_page's anti-join defines, kept in lock-step by the positional
    replay pin). Internal order: fallback tier (main language → any real →
    xx last), then the shared rank tail. Only run when a page reaches past
    tier 0 AND past the alias segment. Aliases deliberately never EXTEND the
    tail: a pl category word does not make a German-only product a candidate
    for a de user — the alias gate IS the language."""
    np = _like_pats(tokens)
    ap = _like_pats(tokens)
    tier = off_rules.fallback_tier_sql("t.lang", "f.origin_data->>'main_lang'")
    order, tail_params = _rank_tail(market)
    sql = (
        "WITH g AS ("
        " SELECT t.food_id,"
        f"        MIN({tier}) AS tier,"
        f"        MAX(similarity(fold(t.name), %s)) AS sim,"
        "        MIN(f.popularity) AS popularity"
        "   FROM food_texts t"
        "   JOIN foods f ON f.id = t.food_id"
        f"  WHERE t.lang <> %s AND {_like_frag('t.name', len(np))}"
        "    AND NOT EXISTS ("
        "          SELECT 1 FROM food_texts x"
        "           WHERE x.food_id = t.food_id"
        "             AND x.lang = %s"
        f"             AND {_like_frag('x.name', len(np))})"
        "    AND NOT EXISTS ("
        "          SELECT 1 FROM search_aliases a"
        "           WHERE a.food_id = t.food_id"
        "             AND a.lang = %s"
        f"             AND {_like_frag('a.term', len(ap))})"
        f"{cal_sql}"
        f"   AND {off_rules.hidden_custom_not_in_sql('t.food_id')}"
        "  GROUP BY t.food_id)"
        " SELECT g.food_id FROM g"
        f" ORDER BY g.tier ASC, {order}"
        + " LIMIT %s OFFSET %s"
    )
    params = [folded, lang, *np, lang, *np, lang, *ap,
              *cal_params, uid, *tail_params, limit, offset]
    cur = await conn.execute(sql, params)
    return [r["food_id"] for r in await cur.fetchall()]


async def _count_all(conn, tokens, lang, cal_sql, cal_params, uid):
    """The full chain total: DISTINCT products matching (token-AND) by name
    in ANY language OR (token-AND) by alias in the USER's language — the
    `total` contract extended by the P4a surface (the same set _alias_page
    reports on). B (close-out): EACH leg is structurally product-distinct
    via its own GROUP BY food_id — a product with three same-language... or
    multi-language matching rows is ONE candidate, no matter which legs
    fire; the count can never degenerate into a text-row count on any path.
    Similarity-free by design: the trigram bitmaps + UNION dedupe across
    legs."""
    np = _like_pats(tokens)
    ap = _like_pats(tokens)
    join = " JOIN foods f ON f.id = t.food_id" if cal_params else ""
    ajoin = " JOIN foods f ON f.id = a.food_id" if cal_params else ""
    sql = (
        "SELECT COUNT(*) AS n FROM ("
        " SELECT t.food_id FROM food_texts t"
        f"{join}"
        f"  WHERE {_like_frag('t.name', len(np))}"
        f"{cal_sql}"
        f"   AND {off_rules.hidden_custom_not_in_sql('t.food_id')}"
        " GROUP BY t.food_id"
        "  UNION"
        " SELECT a.food_id FROM search_aliases a"
        f"{ajoin}"
        f"  WHERE a.lang = %s AND {_like_frag('a.term', len(ap))}"
        f"{cal_sql}"
        f"   AND {off_rules.hidden_custom_not_in_sql('a.food_id')}"
        " GROUP BY a.food_id) g"
    )
    cur = await conn.execute(
        sql, [*np, *cal_params, uid, lang, *ap, *cal_params, uid])
    return (await cur.fetchone())["n"]


async def query_context(conn, user_id: int, q: str) -> tuple[str, str, list[str]]:
    """(lang, folded, trigram tokens) of a raw query — the SAME fold round
    trip the search chain uses, exposed so the history sections rank on
    identical inputs (single rule home: trigram_tokens)."""
    lang, _market, folded = await _fold_and_context(conn, user_id, q)
    return lang, folded, trigram_tokens(folded)


async def search_page(conn, user_id: int, q: str, min_calories=None,
                      max_calories=None, page: int = 1,
                      limit: int = DEFAULT_LIMIT,
                      include_nutrients: bool = False) -> tuple[list[dict], int]:
    """One search: the page's items AND the full candidate total, under the
    requesting user's language/market context (lazy segment chain: user-name
    tier -> P4a alias tier -> any-language tail — see the block comment).

    Returns (items, total). A query with NOTHING TRIGRAM-CAPABLE is
    ([], 0), never a 500 and never a seq-scan: the pre-0007 short circuit
    generalised (A close-out) — folded='', '---', 'ze', 'ła'→'la' all take
    it. UX consequence, contract-documented (STACK §4): searches below
    three alphanumeric characters return empty; the P5 client type-ahead
    must hold a min length of 3.
    """
    page, limit = clamp_pagination(page, limit)
    lang, market, folded = await _fold_and_context(conn, user_id, q)
    tokens = trigram_tokens(folded)
    if not tokens:
        return [], 0
    cal_sql, cal_params = _calories(min_calories, max_calories)
    offset = (page - 1) * limit
    # P6a custom-food visibility: ONE text bind per leg (the same predicate on
    # every leg keeps the chain partition — and the structural replay pins —
    # exact; see the block comment and off_rules.hidden_custom_not_in_sql).
    uid = str(user_id)

    ids, n0, total_hint = await _tier0_page(
        conn, folded, tokens, lang, cal_sql, cal_params, market, limit, offset, uid
    )
    total = None
    if total_hint is None:
        # The page STARTED past tier 0 (no rows, no window on either count).
        n0 = await _tier0_count(conn, tokens, lang, cal_sql, cal_params, uid)
    rest = limit - len(ids)
    if rest > 0:
        # Tier 0 exhausted inside this page: continue with the P4a alias
        # segment from the exact position the page needs.
        pos = max(0, offset - n0)
        alias_ids, na, total_chain = await _alias_page(
            conn, folded, tokens, lang, cal_sql, cal_params, market, rest, pos, uid)
        total = total_chain
        ids = ids + alias_ids
        if not alias_ids and pos > 0:
            # The window died with the empty page (started PAST the segment):
            # re-ask the count, else the tail offset double-counts it.
            na = await _alias_count(conn, tokens, lang, cal_sql, cal_params, uid)
    else:
        pos, na = max(0, offset - n0), 0
    if rest > 0 and len(ids) < limit:
        # The alias segment (when it ran) ran dry inside this page: continue
        # with the any-language tail from the combined position.
        tail_ids = await _rest_page(
            conn, folded, tokens, lang, cal_sql, cal_params, market,
            limit - len(ids), max(0, pos - na), uid,
        )
        ids = ids + tail_ids
    if rest == 0:
        # The page fit inside tier 0. `total` must still count alias-only
        # products: ONE direct chain count beats a gated probe pair (the
        # empty alias leg costs ~1ms, while gating first then counting paid
        # the alias bitmaps twice — clone: jogurt 156ms gated vs 84ms
        # direct).
        total = await _count_all(conn, tokens, lang, cal_sql, cal_params, uid)
    if total is None:
        # Straddle pages whose alias statement matched no rows at all (no
        # window answered): the direct chain count.
        total = total_hint if (total_hint is not None and rest == 0) \
            else await _count_all(conn, tokens, lang, cal_sql, cal_params, uid)
    if not ids:
        return [], total
    return await _fetch_items(conn, ids, include_nutrients, lang, user_id), total

# --- single-food reads ----------------------------------------------------------


async def get_food(conn, food_id: int, user_id: int,
                   include_nutrients: bool = False) -> dict | None:
    """One product by id, display-resolved for the requesting user. Any
    source is readable now (OFF/FDC/custom); a product with no food_texts row
    is invisible (the LATERAL collapses it away), exactly like the legacy
    view did — None, so the router answers 404 (never 403)."""
    lang, _market = await user_context(conn, user_id)
    items = await _fetch_items(conn, [food_id], include_nutrients, lang, user_id)
    return items[0] if items else None


async def find_barcode_product(conn, code: str) -> dict | None:
    """Exact OFF barcode lookup on the partial index
    ``ix_foods_source_id_off`` (source='off' AND source_id): the unique
    (source, source_id) key makes multi-row results impossible, and the
    candidate list only ever holds the scanned code plus its 0-padded
    GTIN-13 equivalent (the dump stores UPC-A products under the padded
    width; EAN-8 products stay 8 wide), exact width first — a padded probe
    can never shadow an explicit match."""
    cur = await conn.execute(
        "SELECT id, source_id FROM foods"
        " WHERE source = 'off' AND source_id = ANY(%s)"
        " ORDER BY (source_id = %s) DESC, id LIMIT 1",
        (off_rules.barcode_lookup_keys(code), code),
    )
    return await cur.fetchone()


async def get_by_barcode(conn, code: str, user_id: int) -> dict | None:
    """Barcode -> the same enriched wire shape as /foods/{id}. The market
    HINT (``markets``, primary first) is part of that shape — a 200-style
    code resolves to exactly one product, and the client renders where it
    sells rather than the server picking a "variant"."""
    lang, _market = await user_context(conn, user_id)
    row = await find_barcode_product(conn, code)
    if row is None:
        return None
    items = await _fetch_items(conn, [row["id"]], False, lang, user_id)
    return items[0] if items else None


# --- scan-miss capture (N2) ------------------------------------------------------


async def record_scan_miss(conn, code: str, market: str | None) -> None:
    """Log one scanned-but-unknown code. NO user linkage is stored (N2: the
    table is anonymous by construction); the market comes from the scanner's
    language (D4), created_at defaults server-side. Plain insert: repeats are
    the signal (that is what the 90-day admin aggregate counts), and the row
    is cheap. The 90-day TTL lives in scripts/off/07_prune_misses.sh."""
    await conn.execute(off_rules.scan_miss_insert_sql(), (code, market))


# --- custom-food creation (P6a) -------------------------------------------------


class FoodError(Exception):
    """Base class for the food-domain failures of P6a; routers translate."""


class CustomQuotaExceeded(FoodError):
    def __init__(self, limit: int):
        super().__init__(f"custom food limit reached ({limit})")
        self.limit = limit


class InvalidCustomFood(FoodError):
    def __init__(self, field: str, message: str):
        super().__init__(message)
        self.field = field


class CustomFoodNotFound(FoodError):
    """DELETE target is not the caller's stamped custom row. One worded 404
    for every miss (catalog rows, foreign customs, the unstamped 0010 legacy
    cohort, plain absence) — the meals tenancy rule: never confirm that a
    row EXISTS to someone who may not touch it."""


class CustomFoodInUse(FoodError):
    def __init__(self, template_ids: list[int]):
        listed = ", ".join(f"#{tid}" for tid in template_ids)
        where = f"your My Meals ({listed})" if listed else "a My Meal"
        super().__init__(f"used by {where} — remove it there first")
        self.template_ids = template_ids


CUSTOM_FOOD_COLUMNS = ("calories", "protein", "carbs", "fat", "fiber", "sugar")


def _new_custom_source_id() -> str:
    """'uuid7-ish' (plan §2): 48-bit unix-ms time-sortable prefix + random
    tail, 32 hex chars. Foods is the only consumer; the (source, source_id)
    UNIQUE keeps collisions loud rather than merged. (Python 3.12 has no
    uuid.uuid7 — the hand roll is deliberate, pinned by tests.)"""
    import time
    import uuid
    return f"{int(time.time() * 1000) & (2**48 - 1):012x}{uuid.uuid4().hex[:20]}"


def _validate_custom_payload(data: dict, *, create: bool) -> None:
    """Domain-side bounds for direct callers; the HTTP boundary runs the same
    through models.CustomFoodIn (pinned equal by tests)."""
    if create:
        name = data.get("name")
        if not isinstance(name, str) or not name.strip():
            raise InvalidCustomFood("name", "name must be a non-empty string")
        if len(name) > 200:
            raise InvalidCustomFood("name", "name must be at most 200 characters")
        if "\x00" in name:
            raise InvalidCustomFood("name", "name must not contain NUL characters")
        if data.get("calories") is None:
            raise InvalidCustomFood("calories", "calories are required (per 100 g)")
    for col in CUSTOM_FOOD_COLUMNS:
        value = data.get(col)
        if value is None:
            continue
        try:
            number = float(value)
        except (TypeError, ValueError):
            raise InvalidCustomFood(col, f"{col} must be a number") from None
        if not math.isfinite(number) or number < 0 or number > 1_000_000:
            raise InvalidCustomFood(
                col, f"{col} must be finite, >= 0 and <= 1000000")
    brand = data.get("brand")
    if brand is not None and (not isinstance(brand, str) or not brand.strip()
                              or len(brand) > 120 or "\x00" in brand):
        raise InvalidCustomFood("brand", "brand must be a short non-empty string")
    portion = data.get("portion")
    if portion is not None:
        label = portion.get("label") if isinstance(portion, dict) else None
        grams = portion.get("grams") if isinstance(portion, dict) else None
        if not isinstance(label, str) or not label.strip() or len(label) > 80 \
                or "\x00" in label:
            raise InvalidCustomFood("portion", "portion.label must be a short"
                                              " non-empty string")
        if grams is not None:
            try:
                g = float(grams)
            except (TypeError, ValueError):
                raise InvalidCustomFood("portion.grams",
                                        "portion.grams must be a number") from None
            if not math.isfinite(g) or not (0 < g <= 5000.0):
                raise InvalidCustomFood(
                    "portion.grams", "portion.grams must be > 0 and <= 5000")


async def _enforce_custom_quota(conn, user_id: int, default_limit: int) -> None:
    """Reuse of the template-quota pattern (soft, check-then-insert, same
    documented race tolerance): count the caller's STAMPED custom rows against
    the override/default. The unstamped 0010 legacy cohort belongs to nobody
    and counts against nobody."""
    cur = await conn.execute(
        "SELECT max_private_recipes FROM users WHERE id = %s", (user_id,)
    )
    row = await cur.fetchone()
    limit = default_limit
    if row is not None and row["max_private_recipes"] is not None:
        limit = row["max_private_recipes"]
    cur = await conn.execute(
        "SELECT COUNT(*) AS c FROM foods"
        " WHERE source = 'custom' AND origin_data ? 'created_by'"
        "   AND origin_data->>'created_by' = %s",
        (str(user_id),),
    )
    count = (await cur.fetchone())["c"]
    if count >= limit:
        raise CustomQuotaExceeded(limit)


async def create_custom(conn, user_id: int, lang: str, data: dict, *,
                        default_limit: int, now=None) -> dict:
    """POST /foods — one private custom product.

    Lands as foods(source='custom', source_id=<uuid7-ish>, per-100 macros,
    brands, portions) with ``origin_data.created_by`` stamped (the visibility
    key) + a ``food_texts`` row in the CALLER's language (origin 'manual' —
    the vocabulary 0007 reserved for exactly this). Returns the full enriched
    wire row (the creator always sees it). Quota: the same per-user
    ``max_private_recipes`` override/default the templates use (the column
    name predates the rename; a full quota is CustomQuotaExceeded → 409)."""
    now = now or now_utc()
    _validate_custom_payload(data, create=True)
    await _enforce_custom_quota(conn, user_id, default_limit)
    portions = []
    if data.get("portion"):
        portion = data["portion"]
        portions.append({
            "key": "serving",
            "label": portion["label"],
            "grams": None if portion.get("grams") is None
            else float(portion["grams"]),
        })
    origin = {
        "created_by": int(user_id),
        "data_type": "Custom",
        "created_at": now.strftime("%Y-%m-%dT%H:%M:%S"),
    }
    if data.get("portion"):
        origin["portion_label"] = data["portion"]["label"]
    async with conn.transaction():
        # N2 (review round): the product + its text row commit ATOMICALLY — a
        # torn write would leave a text-less product (invisible through the
        # display LATERAL, yet quota-counted) on a failure between the two.
        cur = await conn.execute(
            "INSERT INTO foods (source, source_id, calories, protein, carbs, fat,"
            "                   fiber, sugar, brands, portions, origin_data)"
            " VALUES ('custom', %s, %s, %s, %s, %s, %s, %s, %s, CAST(%s AS jsonb),"
            "         CAST(%s AS jsonb)) RETURNING id",
            (
                _new_custom_source_id(),
                data.get("calories"), data.get("protein"), data.get("carbs"),
                data.get("fat"), data.get("fiber"), data.get("sugar"),
                data.get("brand"),
                json.dumps(portions), json.dumps(origin),
            ),
        )
        food_id = (await cur.fetchone())["id"]
        await conn.execute(
            "INSERT INTO food_texts (food_id, lang, name, origin)"
            " VALUES (%s, %s, %s, 'manual')",
            (food_id, lang or "en", data["name"].strip()),
        )
    items = await _fetch_items(conn, [food_id], False, lang or "en", user_id)
    if not items:
        # The creator MUST read back its own just-committed row; a miss means
        # a concurrent bulk reload dropped it mid-request (dev-only window,
        # STACK §6a). FoodError → the router's 500 envelope — never a bare
        # AssertionError escaping the domain (N2: an assert here would 500
        # without the standard envelope).
        raise FoodError("custom food creation failed its readback")
    return items[0]


async def delete_custom(conn, user_id: int, food_id: int) -> None:
    """DELETE /foods/{id} (P7d) — retire the caller's OWN custom product.

    Ownership is the SAME predicate the quota uses: `source='custom'` + a
    stamped `origin_data.created_by`. Anything else — a catalog/OFF/FDC row,
    another user's custom, the unstamped 0010 legacy cohort, a missing id —
    answers CustomFoodNotFound (one 404 for all four: existence is never
    confirmed to a caller who may not touch the row).

    Reference semantics mirror the account-delete path (P6c, STACK §4):
    `meal_items.food_id` is ON DELETE SET NULL, so every logged line keeps
    its `label` + frozen `macro_snapshot` and history totals stay
    byte-stable; `food_texts` / `search_aliases` / `product_markets` cascade.
    `template_items` is NO ACTION (a template line must resolve to a real
    product), so a referenced food is refused BEFORE the delete with the
    blocking template ids named — the user removes it from that My Meal
    first. The scan runs inside the same transaction as the delete, so a
    concurrent template write cannot strand the row: the FK violation is
    caught and re-raised as the same worded refusal."""
    async with conn.transaction():
        cur = await conn.execute(
            "SELECT 1 FROM foods"
            " WHERE id = %s AND source = 'custom'"
            "   AND origin_data ? 'created_by'"
            "   AND origin_data->>'created_by' = %s",
            (food_id, str(user_id)),
        )
        if await cur.fetchone() is None:
            raise CustomFoodNotFound()
        cur = await conn.execute(
            "SELECT DISTINCT template_id FROM template_items"
            " WHERE food_id = %s ORDER BY template_id",
            (food_id,),
        )
        blocking = [row["template_id"] for row in await cur.fetchall()]
        if blocking:
            raise CustomFoodInUse(blocking)
        try:
            await conn.execute("DELETE FROM foods WHERE id = %s", (food_id,))
        except psycopg.errors.ForeignKeyViolation:
            # A template line committed between the scan and the delete: the
            # transaction is already aborted, nothing is dropped. Same worded
            # refusal, ids unnamed (the scan could not see them).
            raise CustomFoodInUse([]) from None


# --- import vintage (P3 template-hint + attribution) ---------------------------


async def get_meta(conn) -> dict:
    """Data vintage of the OFF product tables, from import_runs (one small
    SELECT, no joins): the NEWEST swapped batch answers as
    ``{import_batch, product_count, loaded_at}``. The client uses
    `import_batch` two ways — a per-user cached last-seen value drives the
    one-time "template totals recalculated" chip (N1 hint; the Recipes tab
    becomes My Meals in P6b), and About
    renders it as the attribution vintage line. `rows_ready` is the batch's
    usable-product count; `finished_at` (started_at fallback, the swap row is
    always finished in practice) is `loaded_at`. No swapped run -> all three
    null: the client hides the vintage line and never nags the chip. Bare
    object, like every success body (STACK §4)."""
    cur = await conn.execute(
        "SELECT batch, rows_ready,"
        "       COALESCE(finished_at, started_at) AS loaded_at"
        "  FROM import_runs"
        " WHERE swapped"
        " ORDER BY COALESCE(finished_at, started_at) DESC, batch DESC"
        " LIMIT 1"
    )
    row = await cur.fetchone()
    if row is None:
        return {"import_batch": None, "product_count": None, "loaded_at": None}
    loaded = row["loaded_at"]
    return {
        "import_batch": row["batch"],
        "product_count": row["rows_ready"],
        "loaded_at": iso(loaded) if isinstance(loaded, datetime) else loaded,
    }
