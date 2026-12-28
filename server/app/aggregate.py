"""Meals domain — pure business logic (async, psycopg3 over Postgres).

Every function here takes an open async connection plus plain values and
returns plain dicts/lists/scalars. Nothing in this module imports FastAPI or
pydantic; routers do the HTTP translation. Business functions accept `data` as
a dict so the pydantic schemas stay an HTTP-boundary concern.

Temporal columns are real Postgres types (date/time/timestamptz); the wire
contract is unchanged — `_meal_dict` serialises them back to the exact strings
the sqlite TEXT columns used to produce.

P6a (plan §2) makes a meal a HEADER + ``meal_items`` lines:

* every wire meal now carries ``name`` (the header label; same stored value as
  the deprecated ``meal_name``), ``items[]`` and computed ``totals``. The v1
  flat keys stay populated on EVERY response (docs/STACK.md §4 compat matrix);
* ``macro_snapshot`` is ALWAYS per-100-`unit` macros + UI meta, so the line
  math is one rule everywhere: ``contribution = macro * grams / 100``, summed
  UNROUNDED and rounded once at the end — the exact semantics the flat
  columns already had (0011 backfills ``snapshot = flat * 100 / quantity``,
  the byte-parity-proven inverse of the same formula);
* the meal-level flat columns (``meal_name``/``quantity``/``unit``/macro sums)
  remain NOT NULL for meal_name/calories (nullable for quantity/unit only on
  multi-item headers) and are MIRRORED on every write — they are what the
  installed APK reads;
* summary aggregates read ITEMS-when-present and fall back to the flat
  columns for item-less rows (hand-seeded legacy rows in tests; production is
  fully backfilled by 0011).
"""

import json
import math
from datetime import date as date_type
from datetime import datetime, time as time_type, timedelta, timezone

from . import off_rules
from .config import get_settings

# Meal type is NOT stored — it is derived from `time` at read time, exactly as
# the Express backend did. Bands are half-open on the hour, inclusive of the
# whole hour (06:00-10:59 is breakfast).
MEAL_TYPE_BANDS = (
    (6, 11, "breakfast"),
    (11, 14, "lunch"),
    (14, 17, "snack"),
    (17, 21, "dinner"),
)
MEAL_TYPE_OTHER = "other"  # 21:00-05:59

DEFAULT_LIMIT = 20
MAX_LIMIT = 100

# Upper bound for `page`. Every paged query computes OFFSET as
# (page - 1) * limit, and an unbounded Python int overflows Postgres' bigint
# there — a NumericValueOutOfRange 500 instead of an empty page. One million
# pages of the maximum limit is 100M rows deep, far past any real collection,
# and clamping (rather than rejecting) matches how `limit` and `days` already
# behave on this API. clamp_pagination is the single funnel every paged
# endpoint goes through, so bounding it here bounds all of them.
MAX_PAGE = 1_000_000

MIN_WEEKLY_DAYS = 1
MAX_WEEKLY_DAYS = 31

# Whitelist of writable columns. Update statements build their SET clause from
# this tuple only, so a caller-supplied key can never become an identifier.
# DEPRECATED MIRROR FIELDS (P6a): every name in here except date/time/notes is
# a v1 flat mirror — the v2 source of truth is meal_items. Writers keep the
# mirrors current on every path; reads never DERIVE them from items (the old
# wire returns exactly what v1 stored).
MEAL_COLUMNS = (
    "date",
    "time",
    "meal_name",
    "quantity",
    "unit",
    "calories",
    "protein",
    "carbs",
    "fat",
    "fiber",
    "sugar",
    "notes",
)

# --- P6a: composite items -----------------------------------------------------
#
# Storage-sanity bounds for direct (non-HTTP) callers; the HTTP boundary
# (models.MealItemIn / MealCreateV2 / MealPatch) enforces the same values, and
# tests/test_meals_v2.py pins the three layers (models, domain, migration 0011
# CHECK) equal — the repo's standing "pinned equal" rule.
MEAL_ITEM_GRAMS_MAX = 5000.0
MAX_MEAL_ITEMS = 50
MEAL_ITEM_LABEL_MAX = 200
MEAL_ITEM_UNIT_MAX = 40
# models.CATALOG_UNITS mirror (pinned equal, with the 0011 CHECK, by
# tests/test_meals_v2.py::test_v2_bounds_pinned_equal_across_layers)
CATALOG_UNITS = ("g", "ml")

# The snapshot's macro keys, in wire order. A snapshot value is per 100 `unit`s
# of the line (see module docstring); JSON null means "the source does not
# carry it" and reads as 0, exactly like a NULL flat column in the old SUM.
SNAPSHOT_MACRO_KEYS = ("calories", "protein", "carbs", "fat", "fiber", "sugar")

# A numeric-shaped JSON string would only come from a hand-written snapshot;
# the CASE guard mirrors the foods_legacy back-cast idiom (0007): malformed
# values degrade to 0, they never 500 the aggregate.
_SNAPSHOT_NUM_RE = r"^-?([0-9]+(\.[0-9]+)?|\.[0-9]+)([eE][+-]?[0-9]+)?$"


class MealError(Exception):
    """Base class for meal-domain failures. Routers translate; never raised
    straight to a client."""


class MealUnknownFood(MealError):
    """A v2 item referenced a food id that does not exist OR is not visible to
    the caller (another user's custom product — indistinguishable by design)."""

    def __init__(self, food_ids):
        self.food_ids = sorted({int(i) for i in food_ids if i is not None})
        super().__init__(f"unknown food ids: {self.food_ids}")


class MealQuotaExceeded(MealError):
    def __init__(self, limit: int):
        super().__init__(f"meal storage limit reached ({limit})")
        self.limit = limit


async def enforce_meal_quota(conn, user_id: int) -> None:
    """Bound what one account can store. Every INSERT INTO meals on the request
    path calls this first (pinned by tests/test_abuse_limits.py). A soft
    check-then-insert like the other quotas."""
    limit = get_settings().max_meals_per_user
    cur = await conn.execute(
        "SELECT count(*) AS n FROM meals WHERE user_id = %s", (user_id,)
    )
    if (await cur.fetchone())["n"] >= limit:
        raise MealQuotaExceeded(limit)


class InvalidMeal(MealError):
    def __init__(self, field: str, message: str):
        super().__init__(message)
        self.field = field

SUM_COLUMNS = ("calories", "protein", "carbs", "fat", "fiber", "sugar")

# Per-row ceiling applied INSIDE the SQL aggregate. Input bounds (models) keep
# new meals small, but pre-existing rows may hold a finite-but-huge value (or a
# NaN/Infinity predating FiniteFloat) that overflows `sum(double precision)` and
# turns every later summary into a 500. Clamping each term here keeps the sum
# finite even then; the cap is far above any real daily/weekly aggregate yet
# tiny relative to float max, so no realistic row count can overflow the total.
# Postgres orders NaN above every number and Infinity above that, so both hit
# the `> cap` arm; NULL falls through to 0.
SUM_CAP = 1e15


def now_utc() -> datetime:
    return datetime.now(timezone.utc)


def iso(dt: datetime) -> str:
    return dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S")


def today() -> str:
    return _date_str(now_utc())


def _date_str(d) -> str:
    return d.strftime("%Y-%m-%d")


def parse_date(value: str) -> date_type:
    """Strict YYYY-MM-DD -> date. Raises ValueError on anything else, including
    a well-formed but non-existent date such as 2024-02-30."""
    return datetime.strptime(value, "%Y-%m-%d").date()


def parse_time(value: str) -> time_type:
    """Strict HH:MM -> time (the API never accepts seconds)."""
    return datetime.strptime(value, "%H:%M").time()


def _coerce(col: str, value):
    """Bound-parameter adaptation for the temporal columns: send real
    date/time objects so Postgres never has to guess a text cast."""
    if value is None:
        return None
    if col == "date" and isinstance(value, str):
        return parse_date(value)
    if col == "time" and isinstance(value, str):
        return parse_time(value)
    return value


def meal_type_for_time(time_str: str | None) -> str:
    try:
        hour = int(str(time_str).split(":")[0])
    except (ValueError, IndexError):
        return MEAL_TYPE_OTHER
    for start, end, label in MEAL_TYPE_BANDS:
        if start <= hour < end:
            return label
    return MEAL_TYPE_OTHER


def _num(value, default=0.0) -> float:
    """A finite float, or `default` (mirrors the templates-domain `_finite`;
    kept local because aggregate must not import sibling domains)."""
    try:
        number = float(value)
    except (TypeError, ValueError):
        return default
    return number if math.isfinite(number) else default


def _snapshot_json(macros: dict, *, source: str, origin: str,
                   food_source_id: str | None = None,
                   image_base: str | None = None) -> str:
    """The macro_snapshot JSONB text: the six per-100 macro keys (None kept as
    JSON null), plus the UI/provenance meta the plan froze. Macro values are
    coerced to finite floats or None — a NaN could never reach here through
    the wire bounds, and a hand-written one must not poison reads."""
    snap = {}
    for key in SNAPSHOT_MACRO_KEYS:
        value = macros.get(key)
        snap[key] = None if value is None else _num(value, default=None)
    snap["source"] = source
    snap["origin"] = origin
    snap["food_source_id"] = food_source_id
    snap["image_base"] = image_base
    return json.dumps(snap)


def _snapshot_line_macros(snapshot, grams) -> dict:
    """UNROUNDED per-line contributions of one item, keyed by macro.

    ``snapshot`` arrives as a parsed dict from psycopg's jsonb reader; a
    malformed row (no object, junk values) contributes 0 per key — the
    same degrade-not-500 rule the read path has always had."""
    if not isinstance(snapshot, dict):
        snapshot = {}
    factor = _num(grams) / 100.0
    out = {}
    for key in SNAPSHOT_MACRO_KEYS:
        out[key] = _num(snapshot.get(key)) * factor
    return out


def _item_dict(row) -> dict:
    """One meal_items row -> wire dict: the frozen line fields plus `macros`,
    this line's ROUNDED contribution (2 dp) — a composer row renders its kcal
    without re-implementing the math. `macros` comes from the UNROUNDED
    snapshot so summing lines matches the meal `totals` up to per-line 2-dp
    rounding (the template ingredient rule, reused)."""
    snapshot = row["macro_snapshot"]
    raw = _snapshot_line_macros(snapshot, row["grams"])
    return {
        "id": row["id"],
        "position": row["position"],
        "food_id": row["food_id"],
        "label": row["label"],
        "grams": _num(row["grams"]),
        "unit": row["unit"],
        "macro_snapshot": snapshot if isinstance(snapshot, dict) else {},
        "macros": {key: _round(raw[key]) for key in SNAPSHOT_MACRO_KEYS},
        "created_at": (
            iso(row["created_at"]) if isinstance(row["created_at"], datetime)
            else row["created_at"]
        ),
    }


def _totals_from_items(item_rows) -> tuple[dict, dict]:
    """(rounded totals, raw sums) over item rows — unrounded per-line sum,
    round(·,2) once at the end (the frozen v2 rule)."""
    raw = {key: 0.0 for key in SNAPSHOT_MACRO_KEYS}
    for row in item_rows:
        contrib = _snapshot_line_macros(row["macro_snapshot"], row["grams"])
        for key in SNAPSHOT_MACRO_KEYS:
            raw[key] += contrib[key]
    return {key: _round(raw[key]) for key in SNAPSHOT_MACRO_KEYS}, raw


def _totals_from_flat(row) -> dict:
    """Item-less fallback: the meal's own stored flat macros (NULL reads 0.0,
    the old SUM semantics)."""
    return {key: _round(row.get(key)) for key in SNAPSHOT_MACRO_KEYS}


async def _items_by_meal(conn, meal_ids) -> dict:
    """All item rows for the given meals in ONE query (no N+1), ordered by
    (meal_id, position, id) — position is the list order the API writes; id
    breaks ties deterministically."""
    if not meal_ids:
        return {}
    cur = await conn.execute(
        "SELECT id, meal_id, position, food_id, label, grams, unit,"
        "       macro_snapshot, created_at"
        "  FROM meal_items WHERE meal_id = ANY(%s)"
        "  ORDER BY meal_id, position, id",
        (list(meal_ids),),
    )
    grouped: dict[int, list] = {}
    for row in await cur.fetchall():
        grouped.setdefault(row["meal_id"], []).append(row)
    return grouped


async def attach_items(conn, meals: list[dict]) -> list[dict]:
    """Fill `items`/`totals` on already-serialised meal dicts from ONE fan-out
    query. Meals without item rows keep `_meal_dict`'s flat-derived fallback.
    `attach=False` is never a case: every meal read goes through here."""
    grouped = await _items_by_meal(conn, [m["id"] for m in meals])
    for meal in meals:
        rows = grouped.get(meal["id"], [])
        if not rows:
            continue
        meal["items"] = [_item_dict(r) for r in rows]
        meal["totals"], _ = _totals_from_items(rows)
    return meals


def _meal_dict(row, item_rows=None) -> dict:
    """Row -> wire dict. `user_id` stays internal (not part of the API
    contract), `meal_type` is derived, and temporal values are serialised
    exactly as the sqlite TEXT contract did.

    The v1 flat keys return the STORED mirror values untouched (byte-parity
    for installed clients, docs/STACK.md §4). The P6a additions (`name`,
    `items`, `totals`) are appended after the legacy block; list/detail/
    summary pass pre-fetched item rows (or call `attach_items`) so `totals`
    come from the items when present, falling back to the flat columns when
    a row has none (hand-seeded legacy data).
    """
    meal = dict(row)
    meal.pop("user_id", None)
    if isinstance(meal.get("date"), date_type):
        meal["date"] = meal["date"].strftime("%Y-%m-%d")
    if isinstance(meal.get("time"), time_type):
        meal["time"] = meal["time"].strftime("%H:%M")
    if isinstance(meal.get("created_at"), datetime):
        meal["created_at"] = iso(meal["created_at"])
    meal["meal_type"] = meal_type_for_time(meal.get("time"))
    meal["name"] = meal.get("meal_name")
    rows = item_rows or []
    meal["items"] = [_item_dict(r) for r in rows]
    if rows:
        meal["totals"], _ = _totals_from_items(rows)
    else:
        meal["totals"] = _totals_from_flat(row)
    return meal


def _round(value) -> float:
    """Round an aggregate to 2dp, never emitting a non-finite number.

    ``SUM_CAP`` already keeps the SQL total finite, but this is the last line of
    defence: ``JSONResponse`` renders with ``allow_nan=False``, so one inf/nan
    reaching here would 500 every summary for that user. A non-finite value
    degrades to a finite endpoint instead.
    """
    try:
        number = float(value or 0.0)
    except (TypeError, ValueError):
        return 0.0
    if not math.isfinite(number):
        return SUM_CAP if number > 0 else 0.0
    return round(number, 2)


# TENANCY RULE (B2): every function below takes the authenticated requester's
# `user_id` and EVERY query filters by it — reads, writes, and deletes. A meal
# belonging to another user is indistinguishable from a nonexistent one: the
# function returns None/empty and the router answers 404 (never 403, which
# would leak the record's existence). `user_id` sits directly after `conn` in
# every signature so a missing scope argument is a loud TypeError, not a
# silent cross-tenant leak. There is no "any user" variant, and admins get no
# privileged path: an admin calling these sees exactly their own meals.
# P6a extends the rule DOWN the aggregate: item reads/writes are always
# reached through a meal_id the caller owns — another tenant's item is
# unaddressable, and a foreign meal's items never serialize (no separate item
# route exists on purpose).


async def _insert_legacy_item(conn, meal_id: int, row, now) -> None:
    """The v1-shim single item: label=meal_name, grams=quantity, unit as sent,
    snapshot = flat * 100 / quantity — EXACTLY the 0011 backfill expression
    (tests pin the two derivations equal), so a v1-written and a
    migration-backfilled row are indistinguishable in the items-derived read."""
    quantity = _num(row["quantity"], default=float("nan"))
    if not quantity > 0:  # hand-seeded row the flat surface never accepted
        raise InvalidMeal("quantity", "a flat meal needs a positive quantity")
    macros = {key: row.get(key) for key in SNAPSHOT_MACRO_KEYS}
    snapshot = {
        key: (None if macros[key] is None else _num(macros[key]) * 100.0 / quantity)
        for key in SNAPSHOT_MACRO_KEYS
    }
    await conn.execute(
        "INSERT INTO meal_items (meal_id, position, food_id, label, grams, unit,"
        "                       macro_snapshot, created_at)"
        " VALUES (%s, 0, NULL, %s, %s, %s, CAST(%s AS jsonb), %s)",
        (
            meal_id, row["meal_name"], quantity, row["unit"],
            _snapshot_json(snapshot, source="legacy", origin="legacy"), now,
        ),
    )


async def create_meal(conn, user_id: int, data: dict, now=None) -> dict:
    """POST /meals **v1 shape** (and the templates log-to-diary path).

    Writes the flat mirror columns EXACTLY as the pre-P6 path did (the old
    client re-reads what it sent, byte-for-byte) PLUS one derived item, then
    returns the full v2-shaped meal. This is the compatibility shim of the
    compat release (docs/STACK.md §4)."""
    now = now or now_utc()
    values = [_coerce(col, data.get(col)) for col in MEAL_COLUMNS]
    await enforce_meal_quota(conn, user_id)
    async with conn.transaction():
        cur = await conn.execute(
            "INSERT INTO meals (user_id, date, time, meal_name, quantity, unit, calories, protein,"
            " carbs, fat, fiber, sugar, notes, created_at)"
            " VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s) RETURNING *",
            [user_id] + values + [now],
        )
        row = await cur.fetchone()
        await _insert_legacy_item(conn, row["id"], row, now)
    # Read back through get_meal so the CREATE response carries the same
    # items/totals the later reads will show (no half-shape on the wire).
    return await get_meal(conn, user_id, row["id"])


async def get_meal(conn, user_id: int, meal_id: int) -> dict | None:
    cur = await conn.execute(
        "SELECT * FROM meals WHERE id = %s AND user_id = %s", (meal_id, user_id)
    )
    row = await cur.fetchone()
    if row is None:
        return None
    return (await attach_items(conn, [_meal_dict(row)]))[0]


async def update_meal(conn, user_id: int, meal_id: int, data: dict) -> dict | None:
    """PUT /meals/{id} — the **v1 flat merge** (installed clients only).

    The sent fields land in the mirror columns verbatim; the item list then
    RESYNCS to exactly one item derived from the merged flat record (label =
    meal_name, grams = quantity, snapshot = flat * 100 / quantity). For a
    multi-item meal this is a documented COLLAPSE: the old client cannot
    represent composite meals, and its edit sheet's PUT body is the whole
    record as it sees it (STACK §4 compat matrix). quantity/unit fall back to
    the item decomposition when the stored mirror is NULL (v2 multi-item rows
    are NULL there by design)."""
    cur = await conn.execute(
        "SELECT * FROM meals WHERE id = %s AND user_id = %s", (meal_id, user_id)
    )
    stored = await cur.fetchone()
    if stored is None:
        return None
    old_items = (await _items_by_meal(conn, [meal_id])).get(meal_id, [])

    # N1 (review round): the installed client's PUT body re-sends its row
    # model; on a composite row the parser's defaults arrive as quantity=0 /
    # unit='' (meal.dart fromJson). Treat those sentinels as OMITTED — the
    # fallback below recomputes both mirrors from the meal's items, so the old
    # client can edit composite rows without a 422 dead-end. Any explicit
    # positive quantity / non-blank unit keeps the exact v1 semantics.
    data = {
        k: v for k, v in data.items()
        if not (k == "quantity" and v is not None and _num(v) <= 0)
        and not (k == "unit" and v == "")
    }

    merged = {col: stored[col] for col in MEAL_COLUMNS}
    for col, value in data.items():
        if col in MEAL_COLUMNS:
            merged[col] = value
    # Collapse fallbacks (see docstring) BEFORE the item resync.
    if merged.get("quantity") is None:
        merged["quantity"] = sum(_num(i["grams"]) for i in old_items) or None
    if merged.get("unit") is None and old_items:
        units = {i["unit"] for i in old_items}
        merged["unit"] = next(iter(units)) if len(units) == 1 else "g"
    quantity = _num(merged.get("quantity"), default=float("nan"))
    if not quantity > 0:
        raise InvalidMeal("quantity", "a flat meal needs a positive quantity")

    fields = [col for col in MEAL_COLUMNS if col in data]
    # a v1 PUT on a row whose mirrors are NULL (v2 multi-item header) PERSISTS
    # the collapse fallbacks — the items resync below reads them back off the
    # row, and the old clients must never see quantity/unit NULL after an edit
    # they made through the flat surface (compat matrix).
    for col in ("quantity", "unit"):
        if col not in fields and merged.get(col) != stored.get(col):
            fields.append(col)
    async with conn.transaction():
        if fields:
            assignments = ", ".join(f"{col} = %s" for col in fields)
            await conn.execute(
                f"UPDATE meals SET {assignments} WHERE id = %s AND user_id = %s",
                [_coerce(col, merged[col]) for col in fields] + [meal_id, user_id],
            )
        cur = await conn.execute(
            "SELECT * FROM meals WHERE id = %s AND user_id = %s", (meal_id, user_id)
        )
        row = await cur.fetchone()
        await conn.execute("DELETE FROM meal_items WHERE meal_id = %s", (meal_id,))
        await _insert_legacy_item(conn, meal_id, row, row["created_at"])
    return await get_meal(conn, user_id, meal_id)


async def delete_meal(conn, user_id: int, meal_id: int) -> bool:
    cur = await conn.execute(
        "DELETE FROM meals WHERE id = %s AND user_id = %s", (meal_id, user_id)
    )
    return cur.rowcount > 0


# --- v2 write paths ------------------------------------------------------------
#
# The composer writes composites: items[] in, server-owned snapshots, header
# mirrors computed from the items. The snapshot/trust/mirror rules live ONCE in
# `_v2_items_and_totals`, shared by create and by the PATCH items-replace.


async def _lookup_catalog_foods(conn, food_ids, user_id: int, lang: str) -> dict:
    """Catalog rows + display labels for a v2 write, in ONE query.

    Visibility mirrors the food surfaces exactly (off_rules.custom_visibility_
    sql): a foreign user's custom product is INDISTINGUISHABLE from a missing
    one and the caller gets MealUnknownFood (→ 422 invalid_food, never 403).
    The label resolves with the caller's display chain (the P2 rule the food
    detail wire uses), so a logged line shows what the user saw when picking
    it. Returns {id: row}.
    """
    unique = sorted({int(i) for i in food_ids})
    if not unique:
        return {}
    cur = await conn.execute(
        # text order: the display LATERAL binds lang FIRST (same convention as
        # foods._DISPLAY_LATERAL), then ANY(%s) ids, then the visibility uid.
        "SELECT f.id, f.calories, f.protein, f.carbs, f.fat, f.fiber, f.sugar,"
        "       f.source, f.source_id, f.image_keys,"
        "       (SELECT t.name FROM food_texts t"
        "         WHERE t.food_id = f.id"
        "         ORDER BY "
        + off_rules.user_display_order_sql("t.lang", "f.origin_data->>'main_lang'")
        + ", t.lang LIMIT 1) AS label"
        "  FROM foods f"
        " WHERE f.id = ANY(%s)"
        "   AND " + off_rules.custom_visibility_sql("f"),
        [lang, unique, str(user_id)],
    )
    rows = await cur.fetchall()
    return {r["id"]: r for r in rows}


def _item_from_food(food, grams, unit) -> dict:
    """One catalog line: the food's per-100 macros VERBATIM from the row —
    client-sent macros are DROPPED here (the snapshot-not-trusted rule, pinned
    by tests). OFF lines carry image_base for the composer UI (off_rules
    .image_base is the single builder). Returns a meal_items row dict."""
    macros = {key: food.get(key) for key in SNAPSHOT_MACRO_KEYS}
    image_base = (
        off_rules.image_base(food.get("source_id"), bool(food.get("image_keys")))
        if food.get("source") == "off"
        else None
    )
    return {
        "food_id": food["id"],
        "label": (food.get("label") or "")[:MEAL_ITEM_LABEL_MAX],
        "grams": grams,
        "unit": unit,
        "macro_snapshot": json.loads(
            _snapshot_json(
                macros,
                source="food",
                origin="catalog",
                food_source_id=food.get("source_id"),
                image_base=image_base,
            )
        ),
    }


def _item_free_text(item: dict) -> dict:
    macros = {key: item.get(key) for key in SNAPSHOT_MACRO_KEYS}
    return {
        "food_id": None,
        "label": item["label"],
        "grams": item["grams"],
        "unit": item.get("unit") or "g",
        "macro_snapshot": json.loads(
            _snapshot_json(macros, source="manual", origin="manual")
        ),
    }


def _validate_items_domain(items) -> None:
    """Defensive bounds for direct (non-HTTP) callers, mirroring
    models.MealItemIn / MealCreateV2 / MealPatch (pinned equal by tests)."""
    if not isinstance(items, list) or not 1 <= len(items) <= MAX_MEAL_ITEMS:
        raise InvalidMeal("items", f"a meal needs 1 to {MAX_MEAL_ITEMS} items")
    for item in items:
        grams = _num(item.get("grams"), default=float("nan"))
        if not (0 < grams <= MEAL_ITEM_GRAMS_MAX):
            raise InvalidMeal(
                "grams",
                f"grams must be greater than 0 and at most {MEAL_ITEM_GRAMS_MAX}",
            )
        food_id = item.get("food_id")
        if food_id is not None and (
            not isinstance(food_id, int) or isinstance(food_id, bool) or food_id < 1
        ):
            raise InvalidMeal("food_id", "food_id must be a positive integer")
        if food_id is not None and (item.get("unit") or "g") not in CATALOG_UNITS:
            raise InvalidMeal(
                "unit", "a catalog item (with food_id) must use unit 'g' or 'ml'")
        if food_id is None:
            label = item.get("label")
            if not isinstance(label, str) or not label.strip():
                raise InvalidMeal("label", "a free-text item needs a label")
            if item.get("calories") is None:
                raise InvalidMeal("calories", "a free-text item needs per-100 macros")


async def _v2_items_and_totals(conn, user_id: int, items, lang: str) -> tuple[list, dict]:
    """(row dicts in position order, (totals, raw sums)) — the ONE place v2
    items are validated, catalog-re-read, snapshot-built and totalled, so
    create and patch cannot drift. Raises MealUnknownFood / InvalidMeal."""
    _validate_items_domain(items)
    food_ids = [i["food_id"] for i in items if i.get("food_id") is not None]
    foods = await _lookup_catalog_foods(conn, food_ids, user_id, lang)
    missing = [i for i in sorted({int(x) for x in food_ids}) if i not in foods]
    if missing:
        raise MealUnknownFood(missing)
    rows = []
    for item in items:
        if item.get("food_id") is not None:
            rows.append(
                _item_from_food(foods[item["food_id"]], float(item["grams"]),
                                item.get("unit") or "g")
            )
        else:
            rows.append(_item_free_text(item))
    totals, raw = _totals_from_items(rows)
    return rows, (totals, raw)


def _mirror_values(name, item_rows, totals) -> dict:
    """The deprecated flat mirror values of a v2 write: header label = sent
    name else the first item's label; quantity/unit mirror the SINGLE item
    (a composite header has none); macros = round2 of the raw sums."""
    meal_name = name or (item_rows[0]["label"] if item_rows else "") or "Meal"
    single = item_rows[0] if len(item_rows) == 1 else None
    return {
        "meal_name": meal_name[:MEAL_ITEM_LABEL_MAX],
        "quantity": single["grams"] if single else None,
        "unit": single["unit"] if single else None,
        **{key: totals[key] for key in SNAPSHOT_MACRO_KEYS},
    }


async def _insert_items(conn, meal_id: int, item_rows, created_at) -> None:
    for position, item in enumerate(item_rows):
        await conn.execute(
            "INSERT INTO meal_items (meal_id, position, food_id, label, grams,"
            " unit, macro_snapshot, created_at)"
            " VALUES (%s, %s, %s, %s, %s, %s, CAST(%s AS jsonb), %s)",
            (
                meal_id, position, item["food_id"], item["label"],
                item["grams"], item["unit"],
                json.dumps(item["macro_snapshot"]), created_at,
            ),
        )


async def create_meal_v2(conn, user_id: int, data: dict, lang: str = "en",
                         now=None) -> dict:
    """POST /meals **v2 body**: header + items[]; the server re-reads foods for
    the snapshots, computes totals (unrounded per line, round 2 at the end) and
    mirrors them onto the deprecated flat columns. Response = full v2 meal."""
    now = now or now_utc()
    item_rows, (totals, _raw) = await _v2_items_and_totals(
        conn, user_id, data.get("items") or [], lang
    )
    mirrors = _mirror_values(data.get("name"), item_rows, totals)
    time_value = (
        parse_time(data["time"]) if data.get("time")
        else now.time().replace(microsecond=0)
    )
    await enforce_meal_quota(conn, user_id)
    async with conn.transaction():
        cur = await conn.execute(
            "INSERT INTO meals (user_id, date, time, meal_name, quantity, unit,"
            " calories, protein, carbs, fat, fiber, sugar, notes, created_at)"
            " VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s) RETURNING *",
            (
                user_id, parse_date(data["date"]), time_value,
                mirrors["meal_name"], mirrors["quantity"], mirrors["unit"],
                mirrors["calories"], mirrors["protein"], mirrors["carbs"],
                mirrors["fat"], mirrors["fiber"], mirrors["sugar"],
                data.get("notes"), now,
            ),
        )
        row = await cur.fetchone()
        await _insert_items(conn, row["id"], item_rows, now)
    return await get_meal(conn, user_id, row["id"])


async def patch_meal_v2(conn, user_id: int, meal_id: int, data: dict,
                        lang: str = "en", now=None) -> dict | None:
    """PATCH /meals/{id} — v2 header edit + FULL items[] replace.

    Sending `items` re-snapshots every line from the CURRENT catalog (the
    composer's edit) and rewrites the flat mirrors from the new totals;
    omitting it leaves the items and their snapshots untouched — history stays
    frozen even when the header moves. Header-only edits never touch items.
    None = not the caller's meal (→ 404)."""
    cur = await conn.execute(
        "SELECT * FROM meals WHERE id = %s AND user_id = %s", (meal_id, user_id)
    )
    stored = await cur.fetchone()
    if stored is None:
        return None
    now = now or now_utc()

    assignments: list[str] = []
    params: list = []
    for col in ("date", "time", "notes"):
        if col in data:
            assignments.append(f"{col} = %s")
            params.append(_coerce(col, data[col]))
    if "name" in data:
        assignments.append("meal_name = %s")
        params.append(data["name"])

    if data.get("items") is not None:
        item_rows, (totals, _raw) = await _v2_items_and_totals(
            conn, user_id, data["items"], lang
        )
        mirrors = _mirror_values(data.get("name", stored["meal_name"]),
                                 item_rows, totals)
        for col in ("quantity", "unit", "calories", "protein", "carbs", "fat",
                    "fiber", "sugar"):
            assignments.append(f"{col} = %s")
            params.append(mirrors[col])
        # `name` sent together with items: the FIRST ITEM label wins for the
        # header only when no explicit name arrived (handled above).
    async with conn.transaction():
        if assignments:
            await conn.execute(
                f"UPDATE meals SET {', '.join(assignments)} WHERE id = %s AND user_id = %s",
                params + [meal_id, user_id],
            )
        if data.get("items") is not None:
            await conn.execute("DELETE FROM meal_items WHERE meal_id = %s", (meal_id,))
            await _insert_items(conn, meal_id, item_rows, now)
    return await get_meal(conn, user_id, meal_id)


async def relog_meal(conn, user_id: int, meal_id: int, date: str | None = None,
                     now=None) -> dict | None:
    """POST /meals/{id}/relog — ONE round trip, server-side.

    Copies the meal's items VERBATIM (label/grams/unit/macro_snapshot — the
    snapshots are history and are carried, not re-read from the catalog) into
    a new header: `date` (default: today) + the server's current time, so the
    derived meal_type re-derives to when the user actually re-logged it. The
    per-day `notes` are NOT copied. The flat mirrors are recomputed from the
    copied items. None = not the caller's meal (→ 404)."""
    cur = await conn.execute(
        "SELECT * FROM meals WHERE id = %s AND user_id = %s", (meal_id, user_id)
    )
    source = await cur.fetchone()
    if source is None:
        return None
    items = (await _items_by_meal(conn, [meal_id])).get(meal_id, [])
    if not items:
        # Only hand-mutated rows lack items (0011 guarantees ≥1); copying an
        # empty meal would create the forbidden 0-item state. Treat it like a
        # v1 flat record if the mirror still carries one, else refuse.
        raise InvalidMeal("items", "this meal has no lines to re-log")
    now = now or now_utc()
    totals, _raw = _totals_from_items(items)
    item_rows = [
        {"food_id": i["food_id"], "label": i["label"], "grams": i["grams"],
         "unit": i["unit"], "macro_snapshot": i["macro_snapshot"]}
        for i in items
    ]
    mirrors = _mirror_values(source["meal_name"], item_rows, totals)
    time_value = now.time().replace(microsecond=0)
    await enforce_meal_quota(conn, user_id)
    async with conn.transaction():
        cur = await conn.execute(
            "INSERT INTO meals (user_id, date, time, meal_name, quantity, unit,"
            " calories, protein, carbs, fat, fiber, sugar, notes, created_at)"
            " VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,NULL,%s) RETURNING *",
            (
                user_id, parse_date(date or today()), time_value,
                mirrors["meal_name"], mirrors["quantity"], mirrors["unit"],
                mirrors["calories"], mirrors["protein"], mirrors["carbs"],
                mirrors["fat"], mirrors["fiber"], mirrors["sugar"], now,
            ),
        )
        row = await cur.fetchone()
        await _insert_items(conn, row["id"], item_rows, now)
    return await get_meal(conn, user_id, row["id"])


def clamp_pagination(page, limit):
    page = min(MAX_PAGE, max(1, int(page or 1)))
    limit = min(MAX_LIMIT, max(1, int(limit or DEFAULT_LIMIT)))
    return page, limit


def offset_pagination_meta(page: int, limit: int, total: int) -> dict:
    total_pages = math.ceil(total / limit) if limit else 0
    return {
        "page": page,
        "limit": limit,
        "total": total,
        "total_pages": total_pages,
        "has_next": page < total_pages,
        "has_prev": page > 1,
    }


async def list_meals(conn, user_id: int, date: str | None = None, page: int = 1,
                     limit: int = DEFAULT_LIMIT, after: int | None = None) -> dict:
    """Paged meal list for ONE user, newest date first and chronological
    within a date.

    `after` is a cursor (id > after) layered on top of offset paging. `total`
    reflects the user + date filter only, not the cursor — matching the
    Express backend, which counted the whole filtered set.
    """
    page, limit = clamp_pagination(page, limit)

    # The tenancy filter is unconditional and always the first predicate.
    where = ["user_id = %s"]
    params: list = [user_id]
    if date:
        # An unparseable filter matched nothing when the column was TEXT; a
        # NULL bind parameter reproduces that instead of raising a cast error.
        where.append("date = %s")
        try:
            params.append(parse_date(date))
        except ValueError:
            params.append(None)
    if after is not None:
        where.append("id > %s")
        params.append(after)
    clause = "WHERE " + " AND ".join(where)

    cur = await conn.execute(f"SELECT COUNT(*) AS c FROM meals {clause}", params)
    total = (await cur.fetchone())["c"]
    cur = await conn.execute(
        f"SELECT * FROM meals {clause} ORDER BY date DESC, time ASC LIMIT %s OFFSET %s",
        params + [limit, (page - 1) * limit],
    )
    rows = await cur.fetchall()

    return {
        "total": total,
        # P6a: day-list rows carry items[] (one fan-out query, no N+1).
        "items": await attach_items(conn, [_meal_dict(r) for r in rows]),
        "pagination": offset_pagination_meta(page, limit, total),
    }


def _sums_select(prefix: str = "") -> str:
    def guarded(col: str) -> str:
        expr = f"{prefix}{col}"
        return (
            f"COALESCE(SUM(CASE WHEN {expr} > {SUM_CAP} THEN {SUM_CAP}"
            f" WHEN {expr} < 0 THEN 0 ELSE COALESCE({expr}, 0) END), 0)"
            f" AS total_{col}"
        )

    return ", ".join(guarded(col) for col in SUM_COLUMNS)


def _sums_from_row(row) -> dict:
    # fiber/sugar were documented by the old Swagger spec but never totalled by
    # the JS reduce; they are included here because the columns exist.
    return {f"total_{col}": _round(row[f"total_{col}"]) for col in SUM_COLUMNS}


def _item_contribution_expr(col: str) -> str:
    """SQL for one item's UNROUNDED macro contribution:
    ``snapshot[col] * grams / 100`` with the frozen line math. The CASE guard
    mirrors the foods_legacy back-cast idiom (0007): a malformed snapshot
    value (hand-written junk, a JSON string) reads 0 instead of erroring, and
    a JSON null falls through COALESCE to 0 — the exact semantics the old
    COALESCE(m.col,0) had for a NULL flat column. grams is double precision
    NOT NULL; NaN/Infinity in it is handled by the outer clamp (float8 order:
    NaN > every number)."""
    return (
        f"COALESCE(CASE WHEN (i.macro_snapshot->>'{col}') ~ '{_SNAPSHOT_NUM_RE}'"
        f"        THEN (i.macro_snapshot->>'{col}')::double precision"
        f"             * i.grams / 100.0 END, 0)"
    )


def _sums_source_sql(meal_where: str, with_date: bool = False) -> str:
    """The dual-read aggregate source (docs/STACK.md §4, the compat matrix):
    ITEMS-derived contributions for meals that HAVE items, falling back to the
    deprecated flat columns for meals without any. Both arms alias their macro
    columns to the flat names, so the existing `_sums_select("t.")` clamp is
    reused verbatim (per-term SUM_CAP / negative guards unchanged).

    `meal_where` is the meals-scoped predicate (tenancy always first);
    `with_date` projects m.date for the weekly GROUP BY."""
    projection = "m.date AS date, " if with_date else ""
    item_cols = ", ".join(f"{_item_contribution_expr(col)} AS {col}" for col in SUM_COLUMNS)
    flat_cols = ", ".join(f"m.{col}" for col in SUM_COLUMNS)
    return (
        f"FROM ("
        f"  SELECT {projection}{item_cols}"
        f"    FROM meals m JOIN meal_items i ON i.meal_id = m.id"
        f"   WHERE {meal_where}"
        f"  UNION ALL"
        f"  SELECT {projection}{flat_cols}"
        f"    FROM meals m"
        f"   WHERE {meal_where}"
        f"     AND NOT EXISTS (SELECT 1 FROM meal_items i2 WHERE i2.meal_id = m.id)"
        f") t"
    )


async def get_daily_summary(conn, user_id: int, date: str) -> dict:
    d = parse_date(date)
    cur = await conn.execute(
        "SELECT COUNT(*) AS meal_count FROM meals WHERE user_id = %s AND date = %s",
        (user_id, d),
    )
    counts = await cur.fetchone()
    cur = await conn.execute(
        f"SELECT {_sums_select('t.')} "
        + _sums_source_sql("m.user_id = %s AND m.date = %s", with_date=False),
        (user_id, d, user_id, d),
    )
    totals = await cur.fetchone()
    cur = await conn.execute(
        "SELECT * FROM meals WHERE user_id = %s AND date = %s ORDER BY time ASC",
        (user_id, d),
    )
    meals = await cur.fetchall()
    return {
        "date": date,
        "meal_count": counts["meal_count"],
        **_sums_from_row(totals),
        # P6a: same response shape, meals[] additionally carrying items[].
        "meals": await attach_items(conn, [_meal_dict(m) for m in meals]),
    }


async def get_weekly_summary(conn, user_id: int, end_date: str, days: int = 7) -> dict:
    """Daily totals for the `days` ending on `end_date` (inclusive), for ONE
    user.

    One grouped query over the whole range instead of the Express backend's
    one query per day (N+1); days with no meals are filled with zeros. The
    per-day macro totals ride the dual-read source (items when present, flat
    fallback), grouped by the meal date; `meal_count` stays the header count
    exactly as before — meal_count counts MEALS, never items.
    """
    # A falsy `days` falls back to the 7-day default before clamping, matching
    # the Express backend (`parseInt(days) || 7`).
    days = min(MAX_WEEKLY_DAYS, max(MIN_WEEKLY_DAYS, int(days or 7)))
    end = parse_date(end_date)
    start = end - timedelta(days=days - 1)

    cur = await conn.execute(
        "SELECT date, COUNT(*) AS meal_count FROM meals"
        " WHERE user_id = %s AND date BETWEEN %s AND %s GROUP BY date",
        (user_id, start, end),
    )
    counts_by_date = {r["date"]: r["meal_count"] for r in await cur.fetchall()}
    cur = await conn.execute(
        f"SELECT t.date, {_sums_select('t.')} "
        + _sums_source_sql(
            "m.user_id = %s AND m.date BETWEEN %s AND %s", with_date=True
        )
        + " GROUP BY t.date",
        (user_id, start, end, user_id, start, end),
    )
    sums_by_date = {r["date"]: r for r in await cur.fetchall()}

    empty = {f"total_{col}": 0.0 for col in SUM_COLUMNS}
    summaries = []
    for offset in range(days):
        d = start + timedelta(days=offset)
        counts = counts_by_date.get(d)
        row = sums_by_date.get(d)
        totals = _sums_from_row(row) if row else dict(empty)
        summaries.append({
            "date": _date_str(d),
            "meal_count": counts if counts is not None else 0,
            **totals,
        })

    totals = {
        col: sum(s[f"total_{col}"] for s in summaries) for col in SUM_COLUMNS
    }
    return {
        "end_date": end_date,
        "days": days,
        "summaries": summaries,
        "averages": {col: _round(totals[col] / days) for col in SUM_COLUMNS},
    }


# --- P6a history fusion (plan §2: `include_history=true` on /foods/search) ----
#
# The composer's recall surfaces live HERE (they are meals data); the search
# router composes the sections and passes the ALREADY-folded query + its
# trigram tokens (foods.trigram_tokens / off_rules stay the single rule home),
# so aggregate never needs foods and there is no import cycle.
#
# Ranking (frozen): exact label/name equality first, then FREQUENCY, then
# RECENCY, then alphabetical — deterministic and cheap inside a bounded
# window. All queries are per-user (tenancy rule), window-capped and
# LIMIT-capped; the label probe rides the 0011 GIN ix_meal_items_label_trgm.

HISTORY_WINDOW_DAYS = 30
HISTORY_ITEMS_CAP = 10
# P6c: the dedicated no-query GET /foods/history surfaces a WIDER quick-add
# strip than the query-fused includeHistory (no exact-match tier competes for
# the slots). Shapes stay identical; only the cap differs.
HISTORY_OPEN_ITEMS_CAP = 12
HISTORY_MEALS_CAP = 5
HISTORY_TEMPLATES_CAP = 5


def _escape_like(value: str) -> str:
    """Local LIKE escape (the templates.py precedent: domains keep their own
    copy; behaviour pinned by tests/test_history_fusion.py)."""
    return value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _and_like(fragment: str, tokens) -> tuple[str, list]:
    pats = [f"%{_escape_like(t)}%" for t in tokens]
    sql = "(" + " AND ".join([f"fold({fragment}) LIKE %s"] * len(pats)) + ")"
    return sql, pats


def history_recent_sql(user_id: int, window_start, *, filtered: bool,
                       folded: str | None, tokens: list[str] | None,
                       cap: int) -> tuple[str, list]:
    """The signature query as DATA (P6c): history_recent_items executes
    exactly this text and the test EXPLAINs it — the plan pin cannot drift
    from the shipped query.

    P6c perf (N4): ONE windowed pass replaces both former shapes —
    `array_agg(... ORDER BY ...)[1]` (materialized every group's full
    snapshot array) and the per-signature LIMIT-1 LATERAL probe (no usable
    index on the signature columns; it degraded on the accumulated mid-suite
    data). DISTINCT ON keeps the freshest row's snapshot per
    (label, unit, food_id, grams); the OVER() windows compute uses +
    last_used in the SAME pass. `tokens=None` (filtered=False) is the
    match-all shape of GET /foods/history; a non-empty list layers the
    trigram AND-filter and the exact-match rank tier (fusion contract).
    """
    where = ["m.user_id = %s", "m.date >= %s"]
    params: list = [user_id, window_start]
    if filtered:
        like, pats = _and_like("i.label", tokens or [])
        where.append(like)
        params.extend(pats)
    # Frequency FIRST, then recency, then a fully deterministic identity
    # tie-break (item 8: equal counts AND equal last_used must never flip
    # order between calls).
    rank = ["d.uses DESC", "d.last_used DESC",
            "d.label", "d.food_id", "d.grams"]
    if folded is not None:
        rank = ["(fold(d.label) = %s) DESC", *rank]
        params.append(folded)
    sql = (
        "SELECT * FROM ("
        "  SELECT DISTINCT ON (i.label, i.unit, i.food_id, i.grams)"
        "         i.label, i.unit, i.food_id, i.grams,"
        "         i.macro_snapshot AS snapshot,"
        "         count(*) OVER (PARTITION BY i.label, i.unit,"
        "                                    i.food_id, i.grams) AS uses,"
        "         max(i.created_at) OVER (PARTITION BY i.label, i.unit,"
        "                                          i.food_id, i.grams)"
        "             AS last_used"
        "    FROM meals m JOIN meal_items i ON i.meal_id = m.id"
        f"   WHERE {' AND '.join(where)}"
        "   ORDER BY i.label, i.unit, i.food_id, i.grams,"
        "            i.created_at DESC, i.id DESC"
        ") d"
        f" ORDER BY {', '.join(rank)}"
        " LIMIT %s"
    )
    return sql, [*params, cap]


async def history_recent_items(conn, user_id: int, folded: str | None = None,
                               tokens: list[str] | None = None,
                               *, days: int = HISTORY_WINDOW_DAYS,
                               cap: int = HISTORY_ITEMS_CAP,
                               today_iso: str | None = None):
    """Quick-add pool: distinct (label, unit, grams, food_id) item signatures
    logged in the window, each with the FRESHEST row's frozen snapshot.

    Query semantics (P6c): `tokens=None` = MATCH-ALL (the no-query
    GET /foods/history) — pure frequency x recency. A LIST is the fusion
    contract: empty means the impossible query ('---') and answers [] —
    pinned by tests/test_history_fusion.py. Non-empty ranks
    exact-label-first as frozen in P6a. The SQL itself lives in
    history_recent_sql (SHARED with the EXPLAIN plan pin, N4 closure).
    """
    if tokens is not None and not tokens:
        return []
    window_start = parse_date(today_iso or today()) - timedelta(days=days - 1)
    sql, sql_params = history_recent_sql(
        user_id, window_start, filtered=tokens is not None, folded=folded,
        tokens=tokens, cap=cap,
    )
    cur = await conn.execute(sql, sql_params)
    rows = []
    for r in await cur.fetchall():
        last_used = r["last_used"]
        rows.append({
            "label": r["label"],
            "unit": r["unit"],
            "food_id": r["food_id"],
            "grams": _num(r["grams"]),
            "uses": r["uses"],
            "last_used": iso(last_used) if isinstance(last_used, datetime)
            else last_used,
            "snapshot": r["snapshot"] if isinstance(r["snapshot"], dict) else {},
        })
    return rows


async def history_past_meals(conn, user_id: int, folded: str | None = None,
                             tokens: list[str] | None = None,
                             *, days: int = HISTORY_WINDOW_DAYS,
                             cap: int = HISTORY_MEALS_CAP,
                             today_iso: str | None = None):
    """Past MEALS — re-log targets, newest instance per header name, with the
    stored snapshots' totals (frozen history, not re-read).

    `tokens` semantics mirror history_recent_items: None = match-all (the
    /foods/history endpoint), [] = impossible query (fusion contract, stays []).
    """
    if tokens is not None and not tokens:
        return []
    window_start = parse_date(today_iso or today()) - timedelta(days=days - 1)
    where = ["m.user_id = %s", "m.date >= %s"]
    params: list = [user_id, window_start]
    if tokens is not None:
        like_name, pats_name = _and_like("m.meal_name", tokens)
        like_label, pats_label = _and_like("i.label", tokens)
        where.append(
            f"({like_name} OR EXISTS (SELECT 1 FROM meal_items i"
            f"                              WHERE i.meal_id = m.id AND {like_label}))"
        )
        params.extend([*pats_name, *pats_label])
    rank = ["count(DISTINCT m.id) DESC", "max(m.date) DESC", "m.meal_name"]
    rank_params: list = []
    if tokens is not None:
        rank = ["(fold(min(m.meal_name)) = %s) DESC", *rank]
        rank_params.append(folded)
    cur = await conn.execute(
        "SELECT m.meal_name AS name,"
        "       count(DISTINCT m.id) AS uses,"
        "       max(m.date) AS last_date,"
        "       (array_agg(m.id ORDER BY m.date DESC, m.time DESC, m.id DESC))[1]"
        "           AS meal_id"
        "  FROM meals m"
        f" WHERE {' AND '.join(where)}"
        " GROUP BY m.meal_name"
        f" ORDER BY {', '.join(rank)}"
        " LIMIT %s",
        [*params, *rank_params, cap],
    )
    found = await cur.fetchall()
    if not found:
        return []
    grouped = await _items_by_meal(conn, [f["meal_id"] for f in found])
    out = []
    for f in found:
        items = grouped.get(f["meal_id"], [])
        totals = _totals_from_items(items)[0] if items else {}
        last_date = f["last_date"]
        out.append({
            "meal_id": f["meal_id"],
            "name": f["name"],
            "date": last_date.strftime("%Y-%m-%d")
            if isinstance(last_date, date_type) else last_date,
            "uses": f["uses"],
            "item_count": len(items),
            "totals": totals,
        })
    return out
