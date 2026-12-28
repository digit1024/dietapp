"""Templates domain — reusable meal templates (B4 "recipes", renamed by P6a).

A **template** is a reusable, named set of ingredients (linked to the `foods`
database) whose macros are computed and scale with the ingredient grams. It is
deliberately distinct from the `meals` diary: a diary meal is a private,
per-user log entry. Users get private templates (``owner_id = user``); an
admin maintains a single shared/global library (``owner_id IS NULL``). The UI
labels these "My Meals" (My / Shared); the pre-P6a names `recipes` /
`recipe_ingredients` survive ONLY as the deprecated /recipes route alias and
the users.max_private_recipes quota column (docs/STACK.md §4 compat matrix).

P6a changes ONE behaviour: `log_template` snapshots the meal as a COMPOSITE —
header + one frozen item per ingredient line (per-100g snapshots carried, the
meal_items rules of aggregate.py) — while the header's deprecated flat mirror
keeps the exact v1 keys (quantity = servings logged, unit = "serving").

Everything here follows the same rules as aggregate.py / foods.py /
user_settings.py: async functions take an open connection plus plain values,
return plain dicts, never import FastAPI, and use bound parameters only.

Tenancy (docs/STACK.md §5, extended for B4):

* A user may read their own private templates and every global template, but may
  modify/delete only their OWN private ones. A foreign or nonexistent id is
  indistinguishable: the function returns None/False and the router answers
  **404** (never 403).
* The admin surface operates ONLY on global templates (``owner_id IS NULL``).
  Every admin query filters on that, so a private template id is a 404 even for
  an admin — there is no path by which an admin reads or mutates a user's
  template (or diary). Global-template mutations are recorded in
  ``admin_audit_log`` with a NULL target (there is no target user).

Macros are computed, never stored: ``Σ (food.macro * grams / 100)`` over the
ingredients, with NULL/non-finite food macros treated as 0. The result is
returned as ``totals`` (the summed ingredient set) and ``per_serving``. Both
are computed from the same UNROUNDED raw sum and then rounded to 2 dp:
``per_serving = round(raw_total / servings, 2)`` — deliberately NOT
``round(raw_total) / servings``. The distinction is observable (e.g. a raw
125.2215 divided into 4 servings is 31.31 here, but 31.3 if the total were
rounded first) and is pinned by a test. Each ingredient also carries its
``per_100g`` food macros and its own ``macros`` contribution. Units: calories
in kcal, protein/carbs/fat in grams.

The quota is a soft, non-atomic guard: the create path counts the caller's
private templates and inserts in the same request. Two concurrent creates can
therefore briefly exceed the limit; making it exact would need a per-user
advisory lock or a serialisable transaction, which is not warranted for a
storage quota.
"""

import math
from datetime import datetime

from psycopg import errors as pg_errors

from . import off_rules
from .aggregate import (
    HISTORY_ITEMS_CAP,
    HISTORY_MEALS_CAP,
    HISTORY_TEMPLATES_CAP,
    MEAL_COLUMNS,
    MEAL_ITEM_GRAMS_MAX,
    MEAL_ITEM_LABEL_MAX,
    SUM_CAP,
    history_past_meals,
    history_recent_items,
    _coerce,
    _insert_items,
    _v2_items_and_totals,
    clamp_pagination,
    enforce_meal_quota,
    get_meal,
    iso,
    now_utc,
    offset_pagination_meta,
)

# Computed macro fields, in wire order. `foods` stores these per 100 g.
MACRO_FIELDS = ("calories", "protein", "carbs", "fat")

# Defensive bounds for direct (non-HTTP) callers. The HTTP boundary enforces
# the same values in models.TemplateCreate / TemplateUpdate; these keep the
# honest if another caller ever bypasses the routers.
NAME_MAX = 200
DESCRIPTION_MAX = 2000
SERVINGS_MAX = 1000.0
GRAMS_MAX = 100_000.0
MAX_INGREDIENTS = 100
# Postgres `foods.id` is a bigint, but the wire value is bounded to int32
# (models.FoodId does the same) so an oversized id is a clean 422, not a DB
# overflow 500. Pinned equal to models.INT32_MAX by a test.
FOOD_ID_MAX = 2**31 - 1
# A logged template snapshot becomes a diary meal, so it must obey the same
# per-field storage bounds as POST /meals (models.MealNumeric). Pinned equal to
# models.MEAL_NUMERIC_MAX by a test.
MEAL_NUMERIC_MAX = 1_000_000.0

# Audit vocabulary for the global (shared) template library. Account-changing
# actions live in users.AUDIT_ACTIONS; these are admin content actions and are
# deliberately kept separate.
TEMPLATE_AUDIT_ACTIONS = ("template.create", "template.update", "template.delete")


class TemplateError(Exception):
    """Base class for template-domain failures. Routers translate; never raised
    straight to a client."""


class QuotaExceeded(TemplateError):
    def __init__(self, limit: int):
        super().__init__(f"private template limit reached ({limit})")
        self.limit = limit


class UnknownFood(TemplateError):
    def __init__(self, food_ids):
        self.food_ids = sorted({int(i) for i in food_ids if i is not None})
        super().__init__(f"unknown food ids: {self.food_ids}")


class InvalidTemplate(TemplateError):
    def __init__(self, field: str, message: str):
        super().__init__(message)
        self.field = field


def _finite(value, default: float = 0.0) -> float:
    """A finite float, or `default`. Food macros are nullable and could in
    principle hold a non-finite value from a bad import; neither may poison the
    computed totals (JSONResponse renders with allow_nan=False)."""
    try:
        number = float(value)
    except (TypeError, ValueError):
        return default
    return number if math.isfinite(number) else default


def _round_macro(value: float) -> float:
    """Round a macro to 2 dp, never returning a non-finite number."""
    if not math.isfinite(value):
        return SUM_CAP if value > 0 else 0.0
    return round(value, 2)


def _escape_like(value: str) -> str:
    """Escape LIKE wildcards so a search term matches literally."""
    return value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def _validate_payload(data: dict, *, create: bool) -> None:
    """Domain-side validation for direct callers (the HTTP layer runs the same
    bounds through pydantic)."""
    if create:
        missing = [k for k in ("name", "servings", "ingredients") if data.get(k) is None]
        if missing:
            raise InvalidTemplate(missing[0], f"{missing[0]} is required")

    if "name" in data:
        name = data["name"]
        if not isinstance(name, str) or not name.strip():
            raise InvalidTemplate("name", "name must be a non-empty string")
        if "\x00" in name:
            raise InvalidTemplate("name", "name must not contain NUL characters")
        if len(name) > NAME_MAX:
            raise InvalidTemplate("name", f"name must be at most {NAME_MAX} characters")

    if data.get("description") is not None:
        description = data["description"]
        if not isinstance(description, str) or len(description) > DESCRIPTION_MAX:
            raise InvalidTemplate(
                "description",
                f"description must be at most {DESCRIPTION_MAX} characters",
            )
        if "\x00" in description:
            raise InvalidTemplate(
                "description", "description must not contain NUL characters"
            )

    if "servings" in data:
        servings = _finite(data["servings"], default=float("nan"))
        if not (0 < servings <= SERVINGS_MAX):
            raise InvalidTemplate(
                "servings", f"servings must be greater than 0 and at most {SERVINGS_MAX}"
            )

    if "ingredients" in data:
        ingredients = data["ingredients"]
        if not isinstance(ingredients, list) or not 1 <= len(ingredients) <= MAX_INGREDIENTS:
            raise InvalidTemplate(
                "ingredients",
                f"a template needs 1 to {MAX_INGREDIENTS} ingredients",
            )
        for item in ingredients:
            food_id = item.get("food_id")
            if (
                not isinstance(food_id, int)
                or isinstance(food_id, bool)
                or not 1 <= food_id <= FOOD_ID_MAX
            ):
                raise InvalidTemplate(
                    "ingredients",
                    f"food_id must be a positive integer no greater than {FOOD_ID_MAX}",
                )
            grams = _finite(item.get("grams"), default=float("nan"))
            if not (0 < grams <= GRAMS_MAX):
                raise InvalidTemplate(
                    "ingredients",
                    f"grams must be greater than 0 and at most {GRAMS_MAX}",
                )


async def _ensure_foods_exist(conn, food_ids, user_id: int) -> None:
    """Reject a template line whose food the user_id cannot address — nonexistent
    OR another user's STAMPED custom product — with one indistinguishable
    UnknownFood (→ 422 invalid_food, byte-identical details), instead of a bare
    FK 500 or (B1, review round) a silently private-reference-accepting write.

    P6a fix: the check is visibility-SCOPED (off_rules.custom_visibility_sql,
    the single predicate). Admin global templates validate against the ACTOR's
    visibility — an admin curates from the SHARED catalog, not from a user's
    private products (the admin-never-sees-user-data invariant extended to the
    food surface; unstamped legacy rows stay shared for everyone)."""
    unique = sorted(set(food_ids))
    if not unique:
        return
    cur = await conn.execute(
        "SELECT f.id FROM foods f WHERE f.id = ANY(%s)"
        " AND " + off_rules.custom_visibility_sql("f"),
        [unique, str(user_id)],
    )
    found = {row["id"] for row in await cur.fetchall()}
    missing = [i for i in unique if i not in found]
    if missing:
        raise UnknownFood(missing)


async def _insert_lines(conn, template_id: int, ingredients) -> None:
    # psycopg3's async connection has no executemany(); a bounded loop (≤100)
    # is fine and keeps this inside the enclosing transaction.
    for position, item in enumerate(ingredients):
        await conn.execute(
            "INSERT INTO template_items (template_id, food_id, grams, position)"
            " VALUES (%s, %s, %s, %s)",
            (template_id, int(item["food_id"]), float(item["grams"]), position),
        )


# The masked-line label (B1 read-path rule, docs/STACK.md §4): a template line
# whose food the VIEWER cannot see renders WITHOUT revealing product content —
# no name, zeroed per_100g/macros (so `totals` exclude the line). Only
# reachable for hand-written data: every API write is gated by
# _ensure_foods_exist, so post-fix no stored template can hold a line its
# owner could not see at save time (and a shared/admin template can never
# hold ANOTHER user's stamped custom row: admin writes validate against the
# ACTOR's visibility too).
INVISIBLE_LINE_LABEL = "(removed food)"


async def _ingredients_by_template(conn, template_ids, viewer_id: int) -> dict:
    """All ingredient rows for the given templates, in ONE query (no N+1),
    line-VISIBILITY scoped to `viewer_id` (B1 fix round).

    Macros come straight from ``foods`` (per 100 g, unchanged by 0007). The
    display name does NOT: 0007 moved ``foods.description`` into
    ``food_texts.name``, so each line resolves the product's display text with
    the same deterministic rule as the ``foods_legacy`` backfill (prefer
    'en', else lowest lang) via the UNIQUE(food_id, lang) index — a per-
    ingredient indexed lookup, never a second scan. The ORDER BY fragment now
    comes from ``off_rules.legacy_display_order_sql`` (the single textual
    source for that rule since P2's rule consolidation), keeping this copy
    byte-identical to the view; P2's per-USER display language applies to the
    FOOD endpoints only — template lines stay on the legacy rule until the
    P3/P5 client journey decides otherwise, so the wire output remains
    byte-identical to the old ``f.description`` join for every EXISTING food.

    The foods join is LEFT + off_rules.custom_visibility_sql with the `visible`
    flag column: for a row the viewer may not see, every product field in the
    result is NULL/hidden and ``_ingredient_dict`` renders the mask (rows'
    own structural fields — id, food_id as supplied, grams, position — survive;
    they are the template owner's data, not the foreign product's). The
    parameter binds FIRST (the JOIN clause precedes the WHERE ANY(%s) in text
    order) — the same positional discipline every fan-out query here keeps.
    """
    if not template_ids:
        return {}
    cur = await conn.execute(
        "SELECT ri.template_id, ri.id, ri.food_id, ri.grams, ri.position,"
        "       f.id AS visible,"
        "       CASE WHEN f.id IS NOT NULL THEN ("
        "           (SELECT t.name FROM food_texts t"
        "             WHERE t.food_id = ri.food_id"
        f"             ORDER BY {off_rules.legacy_display_order_sql('t')}"
        "             LIMIT 1)) END AS food_description,"
        " f.calories, f.protein, f.carbs, f.fat"
        " FROM template_items ri"
        " LEFT JOIN foods f ON f.id = ri.food_id"
        "   AND " + off_rules.custom_visibility_sql("f") +
        " WHERE ri.template_id = ANY(%s)"
        " ORDER BY ri.template_id, ri.position, ri.id",
        [str(viewer_id), list(template_ids)],
    )
    grouped: dict[int, list] = {}
    for row in await cur.fetchall():
        grouped.setdefault(row["template_id"], []).append(row)
    return grouped


def _macros(ingredient_rows, servings) -> tuple[dict, dict]:
    raw = {field: 0.0 for field in MACRO_FIELDS}
    for row in ingredient_rows:
        factor = _finite(row["grams"]) / 100.0
        for field in MACRO_FIELDS:
            raw[field] += _finite(row[field]) * factor
    servings = _finite(servings, default=1.0)
    if servings <= 0:
        servings = 1.0
    totals = {field: _round_macro(raw[field]) for field in MACRO_FIELDS}
    per_serving = {field: _round_macro(raw[field] / servings) for field in MACRO_FIELDS}
    return totals, per_serving


def _ingredient_macros(row) -> tuple[dict, dict]:
    """Per-100g macros and this line's contribution, both finite and 2 dp.

    The contribution uses the UNROUNDED food macros so summing lines matches
    the template totals up to per-line rounding.
    """
    raw = {field: _finite(row[field]) for field in MACRO_FIELDS}
    factor = _finite(row["grams"]) / 100.0
    per_100g = {field: _round_macro(raw[field]) for field in MACRO_FIELDS}
    macros = {field: _round_macro(raw[field] * factor) for field in MACRO_FIELDS}
    return per_100g, macros


def _ingredient_dict(row) -> dict:
    """One template line -> wire dict. A line the viewer cannot see (only
    reachable via hand-written data — every API write is gated by
    _ensure_foods_exist) renders MASKED: structural fields (id, food_id,
    grams, position) are the template owner's own data and survive; the
    product identity (name) and macros do not — per_100g/macros read 0 and
    the line therefore contributes 0 to `totals` (the fail-visible rule,
    docs/STACK.md §4)."""
    per_100g, macros = _ingredient_macros(row)
    visible = row.get("visible") is not None
    return {
        "id": row["id"],
        "food_id": row["food_id"],
        "food_description": (row["food_description"] or "") if visible
        else INVISIBLE_LINE_LABEL,
        # Defence-in-depth: a corrupted (non-finite) row must never make the
        # read fail JSON serialisation.
        "grams": _finite(row["grams"]),
        "position": row["position"],
        "per_100g": per_100g if visible else {f: 0.0 for f in MACRO_FIELDS},
        "macros": macros if visible else {f: 0.0 for f in MACRO_FIELDS},
    }


def _serialize(row, ingredient_rows) -> dict:
    totals, per_serving = _macros(ingredient_rows, row["servings"])
    return {
        "id": row["id"],
        "name": row["name"],
        "description": row["description"],
        "servings": _finite(row["servings"], default=1.0),
        "is_global": row["owner_id"] is None,
        "ingredients": [_ingredient_dict(ing) for ing in ingredient_rows],
        "totals": totals,
        "per_serving": per_serving,
        "created_at": (
            iso(row["created_at"]) if isinstance(row["created_at"], datetime)
            else row["created_at"]
        ),
        "updated_at": (
            iso(row["updated_at"]) if isinstance(row["updated_at"], datetime)
            else row["updated_at"]
        ),
    }


async def _serialize_many(conn, rows, viewer_id: int) -> list[dict]:
    """`viewer_id` scopes line VISIBILITY only — never row selection (which
    stays owner_id-owned); it is threaded through every read surface."""
    if not rows:
        return []
    grouped = await _ingredients_by_template(
        conn, [row["id"] for row in rows], viewer_id)
    return [_serialize(row, grouped.get(row["id"], [])) for row in rows]


async def _enforce_quota(conn, user_id: int, default_limit: int) -> None:
    cur = await conn.execute(
        "SELECT max_private_recipes FROM users WHERE id = %s", (user_id,)
    )
    row = await cur.fetchone()
    limit = default_limit
    if row is not None and row["max_private_recipes"] is not None:
        limit = row["max_private_recipes"]
    cur = await conn.execute(
        "SELECT COUNT(*) AS c FROM templates WHERE owner_id = %s", (user_id,)
    )
    count = (await cur.fetchone())["c"]
    if count >= limit:
        raise QuotaExceeded(limit)


async def _owned_private_row(conn, user_id: int, template_id: int):
    cur = await conn.execute(
        "SELECT * FROM templates WHERE id = %s AND owner_id = %s", (template_id, user_id)
    )
    return await cur.fetchone()


async def _global_row(conn, template_id: int):
    cur = await conn.execute(
        "SELECT * FROM templates WHERE id = %s AND owner_id IS NULL", (template_id,)
    )
    return await cur.fetchone()


async def _record_template_audit(conn, actor_id, action: str, template_id: int, name: str) -> None:
    """Append one admin_audit_log row for a GLOBAL template change.

    `target_user_id` is NULL — a global template has no target account — and the
    detail holds only the template id/name (never any user data or secret).
    """
    if action not in TEMPLATE_AUDIT_ACTIONS:
        raise ValueError(f"unknown template audit action: {action}")
    await conn.execute(
        "INSERT INTO admin_audit_log (actor_user_id, action, target_user_id, detail)"
        " VALUES (%s, %s, NULL, %s)",
        (actor_id, action, f"template_id={template_id} name={name}"),
    )


# ---------------------------------------------------------------------------
# User (private) templates — visible set is own private + every global template.
# ---------------------------------------------------------------------------


async def create_template(conn, user_id: int, data: dict, *, default_limit: int,
                        now=None) -> dict:
    """Create a PRIVATE template owned by the caller, enforcing the quota."""
    now = now or now_utc()
    _validate_payload(data, create=True)
    await _ensure_foods_exist(conn, [item["food_id"] for item in data["ingredients"]],
                              user_id)
    await _enforce_quota(conn, user_id, default_limit)
    try:
        async with conn.transaction():
            cur = await conn.execute(
                "INSERT INTO templates (owner_id, name, description, servings,"
                " created_by, created_at, updated_at)"
                " VALUES (%s, %s, %s, %s, %s, %s, %s) RETURNING id",
                (
                    user_id,
                    data["name"],
                    data.get("description"),
                    float(data["servings"]),
                    user_id,
                    now,
                    now,
                ),
            )
            template_id = (await cur.fetchone())["id"]
            await _insert_lines(conn, template_id, data["ingredients"])
    except pg_errors.ForeignKeyViolation:
        # A food was deleted between the existence check and the insert.
        raise UnknownFood([item["food_id"] for item in data["ingredients"]]) from None
    template = await get_template(conn, user_id, template_id)
    assert template is not None  # just inserted as this user's own private row
    return template


async def get_template(conn, user_id: int, template_id: int) -> dict | None:
    """The caller's own private template or any global template; else None."""
    cur = await conn.execute(
        "SELECT * FROM templates WHERE id = %s AND (owner_id = %s OR owner_id IS NULL)",
        (template_id, user_id),
    )
    row = await cur.fetchone()
    if row is None:
        return None
    return (await _serialize_many(conn, [row], user_id))[0]


async def update_template(conn, user_id: int, template_id: int, data: dict,
                        now=None) -> dict | None:
    """Update the caller's OWN private template; else None (→ 404)."""
    _validate_payload(data, create=False)
    row = await _owned_private_row(conn, user_id, template_id)
    if row is None:
        return None
    if "ingredients" in data:
        await _ensure_foods_exist(
            conn, [item["food_id"] for item in data["ingredients"]],
            user_id)

    assignments: list[str] = []
    params: list = []
    for column in ("name", "description", "servings"):
        if column in data:
            assignments.append(f"{column} = %s")
            params.append(
                float(data[column]) if column == "servings" else data[column]
            )

    replace_ingredients = "ingredients" in data
    if not assignments and not replace_ingredients:
        return (await _serialize_many(conn, [row], user_id))[0]

    now = now or now_utc()
    try:
        async with conn.transaction():
            if assignments:
                await conn.execute(
                    f"UPDATE templates SET {', '.join(assignments)}, updated_at = %s"
                    " WHERE id = %s AND owner_id = %s",
                    params + [now, template_id, user_id],
                )
            else:
                await conn.execute(
                    "UPDATE templates SET updated_at = %s WHERE id = %s AND owner_id = %s",
                    (now, template_id, user_id),
                )
            if replace_ingredients:
                await conn.execute(
                    "DELETE FROM template_items WHERE template_id = %s", (template_id,)
                )
                await _insert_lines(conn, template_id, data["ingredients"])
    except pg_errors.ForeignKeyViolation:
        raise UnknownFood([item["food_id"] for item in data["ingredients"]]) from None
    return await get_template(conn, user_id, template_id)


async def delete_template(conn, user_id: int, template_id: int) -> bool:
    """Delete the caller's OWN private template; False otherwise (→ 404)."""
    cur = await conn.execute(
        "DELETE FROM templates WHERE id = %s AND owner_id = %s", (template_id, user_id)
    )
    return cur.rowcount > 0


async def log_template(conn, user_id: int, template_id: int, data: dict,
                       lang: str = "en", now=None) -> dict | None:
    """Snapshot a template into the caller's diary as a COMPOSITE meal (P6a).

    Visibility is the same as a read: own private or any global, else None
    (→ 404). The meal is always attributed to the caller, so this can never
    write into another user's diary.

    Each ingredient line becomes ONE meal item: grams scaled to the logged
    servings (``line.grams × servings / template.servings``) and a PER-100g
    snapshot re-read from `foods` at log time — history is frozen, a later
    edit to the template or its foods never rewrites the diary (the plan's
    P0 invariant, extended). The header keeps the v1 flat mirror contract:
    ``meal_name`` = template name, ``quantity`` = servings logged, ``unit`` =
    "serving", macros = the items-derived totals (2 dp).

    Behaviour changes pinned by tests:
    * a line whose per-serving grams exceed the diary bound (5 000) is a 422
      `validation_error` (the item CHECK — absurd lines are refused, not
      clamped);
    * an ingredient referencing a STAMPED custom product invisible to the
      logger is a 422 `invalid_food` (fail closed; unstamped legacy rows
      stay shared) — and the log NEVER snapshots masked zeros;
    * fiber/sugar ride the snapshot too (NULL foods read as 0), and the
      totals are the unrounded line sum rounded once. Pre-P6a stored the
      DOUBLE-rounded snapshot (per_serving rounded, × servings, rounded):
      the two can differ by up to 0.005 × servings per macro (≤ 5 units at
      the 1 000-serving cap) — the compat matrix records this; the new
      derivation is the plan's frozen rounding, applied earlier to a row
      that used to be computed in Python at read time."""
    # Read the LINE ROWS directly for the logger (not the serialized wire
    # view): a line invisible to the LOGGER must REFUSE the log with the same
    # invalid_food envelope as an unknown id (fail closed). Masking belongs to
    # READS; recording masked macros as history would corrupt the diary
    # (get_template above still gates template VISIBILITY — 404 for foreign
    # private rows).
    row = await conn.execute(
        "SELECT * FROM templates WHERE id = %s AND (owner_id = %s OR owner_id IS NULL)",
        (template_id, user_id),
    )
    stored = await row.fetchone()
    if stored is None:
        return None  # (the router's get_template 404 pre-check keeps this a belt)
    servings = _finite(data.get("servings"), default=float("nan"))
    if not (0 < servings <= SERVINGS_MAX):
        raise InvalidTemplate(
            "servings", f"servings must be greater than 0 and at most {SERVINGS_MAX}"
        )
    template_servings = _finite(stored["servings"], default=1.0) or 1.0
    factor = servings / template_servings
    ing_group = await _ingredients_by_template(conn, [template_id], user_id)
    ings = ing_group.get(template_id, [])
    lines = []
    for ing in ings:
        if ing.get("visible") is None:
            # hand-written line referencing a now-private product: refuse the
            # whole log (never snapshot masked zeros as real history)
            raise UnknownFood([ing["food_id"]])
        lines.append({"food_id": ing["food_id"],
                      "grams": _finite(ing["grams"]) * factor, "unit": "g"})
    if not lines:
        raise InvalidTemplate("ingredients", "a template needs at least one line")
    for line in lines:
        if not (0 < line["grams"] <= MEAL_ITEM_GRAMS_MAX):
            raise InvalidTemplate(
                "grams",
                f"a logged line is outside the item grams bound"
                f" (0 to {MEAL_ITEM_GRAMS_MAX:.0f} per serving-amount)",
            )

    item_rows, (totals, _raw) = await _v2_items_and_totals(
        conn, user_id, lines, lang
    )
    # Storage-rule parity with POST /meals (the snapshot bypasses the models):
    # reject, never clamp, a total the diary surface could not store.
    for field in MACRO_FIELDS:
        if not 0 <= totals[field] <= MEAL_NUMERIC_MAX:
            raise InvalidTemplate(
                field,
                f"{field} snapshot is outside the diary meal bounds"
                f" (0 to {MEAL_NUMERIC_MAX:.0f})",
            )

    now = now or now_utc()
    header = {
        "date": data["date"],
        "time": data["time"],
        "meal_name": stored["name"][:MEAL_ITEM_LABEL_MAX],
        "quantity": servings,
        "unit": "serving",
        **{key: totals[key] for key in ("calories", "protein", "carbs", "fat",
                                        "fiber", "sugar")},
        "notes": None,
    }
    values = [_coerce(col, header.get(col)) for col in MEAL_COLUMNS]
    await enforce_meal_quota(conn, user_id)
    async with conn.transaction():
        cur = await conn.execute(
            "INSERT INTO meals (user_id, date, time, meal_name, quantity, unit,"
            " calories, protein, carbs, fat, fiber, sugar, notes, created_at)"
            " VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s) RETURNING id",
            [user_id] + values + [now],
        )
        meal_id = (await cur.fetchone())["id"]
        await _insert_items(conn, meal_id, item_rows, now)
    return await get_meal(conn, user_id, meal_id)


async def list_templates(conn, user_id: int, page: int = 1, limit: int = 20,
                       scope: str = "all", q: str | None = None) -> dict:
    """Paged list of the templates VISIBLE to the caller.

    ``scope`` narrows the visible set: ``all`` (default) is own private + every
    global, ``private`` is the caller's own private only, ``global`` is the
    shared library only. ``q`` is an accent/case-insensitive name substring
    search (via the same ``fold()`` function food search uses). Template names are
    not trigram-indexed, so this filter is a sequential scan — fine at the
    current scale, and documented rather than hidden.
    """
    if scope not in ("all", "private", "global"):
        raise InvalidTemplate("scope", "scope must be all, private or global")
    page, limit = clamp_pagination(page, limit)

    where: list[str] = []
    params: list = []
    if scope == "private":
        where.append("owner_id = %s")
        params.append(user_id)
    elif scope == "global":
        where.append("owner_id IS NULL")
    else:
        where.append("(owner_id = %s OR owner_id IS NULL)")
        params.append(user_id)

    if q:
        cur = await conn.execute("SELECT fold(%s) AS folded", (q,))
        folded = (await cur.fetchone())["folded"] or ""
        if folded:
            where.append("fold(name) LIKE %s")
            params.append(f"%{_escape_like(folded)}%")

    clause = "WHERE " + " AND ".join(where)
    cur = await conn.execute(f"SELECT COUNT(*) AS c FROM templates {clause}", params)
    total = (await cur.fetchone())["c"]
    cur = await conn.execute(
        f"SELECT * FROM templates {clause} ORDER BY id DESC LIMIT %s OFFSET %s",
        params + [limit, (page - 1) * limit],
    )
    rows = await cur.fetchall()
    return {
        "total": total,
        "items": await _serialize_many(conn, rows, user_id),
        "pagination": offset_pagination_meta(page, limit, total),
    }


# ---------------------------------------------------------------------------
# Admin global (shared) templates — ONLY rows with owner_id IS NULL.
# ---------------------------------------------------------------------------


async def list_global_templates(conn, viewer_id: int, page: int = 1,
                                limit: int = 20) -> dict:
    """`viewer_id` (the ADMIN ACTOR) only scopes line visibility of the shared
    library reads — the row set stays owner_id IS NULL for every viewer."""
    page, limit = clamp_pagination(page, limit)
    cur = await conn.execute("SELECT COUNT(*) AS c FROM templates WHERE owner_id IS NULL")
    total = (await cur.fetchone())["c"]
    cur = await conn.execute(
        "SELECT * FROM templates WHERE owner_id IS NULL ORDER BY id DESC LIMIT %s OFFSET %s",
        (limit, (page - 1) * limit),
    )
    rows = await cur.fetchall()
    return {
        "total": total,
        "items": await _serialize_many(conn, rows, viewer_id),
        "pagination": offset_pagination_meta(page, limit, total),
    }


async def create_global_template(conn, actor_id: int, data: dict, now=None) -> dict:
    """Create a GLOBAL template (owner_id NULL) and audit it. Food refs are
    validated against the ACTOR's visibility (B1: an admin cannot bind the
    shared library to another user's stamped custom product)."""
    now = now or now_utc()
    _validate_payload(data, create=True)
    await _ensure_foods_exist(conn, [item["food_id"] for item in data["ingredients"]],
                              actor_id)
    try:
        async with conn.transaction():
            cur = await conn.execute(
                "INSERT INTO templates (owner_id, name, description, servings,"
                " created_by, created_at, updated_at)"
                " VALUES (NULL, %s, %s, %s, %s, %s, %s) RETURNING id",
                (
                    data["name"],
                    data.get("description"),
                    float(data["servings"]),
                    actor_id,
                    now,
                    now,
                ),
            )
            template_id = (await cur.fetchone())["id"]
            await _insert_lines(conn, template_id, data["ingredients"])
            await _record_template_audit(
                conn, actor_id, "template.create", template_id, data["name"]
            )
    except pg_errors.ForeignKeyViolation:
        raise UnknownFood([item["food_id"] for item in data["ingredients"]]) from None
    template = await get_global_template(conn, template_id, actor_id)
    assert template is not None  # just inserted as a global row
    return template


async def get_global_template(conn, template_id: int, viewer_id: int) -> dict | None:
    row = await _global_row(conn, template_id)
    if row is None:
        return None
    return (await _serialize_many(conn, [row], viewer_id))[0]


async def update_global_template(conn, actor_id: int, template_id: int, data: dict,
                               now=None) -> dict | None:
    """Edit a GLOBAL template; a private template id is None (→ 404)."""
    _validate_payload(data, create=False)
    row = await _global_row(conn, template_id)
    if row is None:
        return None
    if "ingredients" in data:
        await _ensure_foods_exist(
            conn, [item["food_id"] for item in data["ingredients"]],
            actor_id)

    assignments: list[str] = []
    params: list = []
    for column in ("name", "description", "servings"):
        if column in data:
            assignments.append(f"{column} = %s")
            params.append(
                float(data[column]) if column == "servings" else data[column]
            )
    replace_ingredients = "ingredients" in data
    if not assignments and not replace_ingredients:
        return (await _serialize_many(conn, [row], actor_id))[0]

    now = now or now_utc()
    detail_name = data.get("name") or row["name"]
    try:
        async with conn.transaction():
            if assignments:
                await conn.execute(
                    f"UPDATE templates SET {', '.join(assignments)}, updated_at = %s"
                    " WHERE id = %s AND owner_id IS NULL",
                    params + [now, template_id],
                )
            else:
                await conn.execute(
                    "UPDATE templates SET updated_at = %s WHERE id = %s AND owner_id IS NULL",
                    (now, template_id),
                )
            if replace_ingredients:
                await conn.execute(
                    "DELETE FROM template_items WHERE template_id = %s", (template_id,)
                )
                await _insert_lines(conn, template_id, data["ingredients"])
            await _record_template_audit(
                conn, actor_id, "template.update", template_id, detail_name
            )
    except pg_errors.ForeignKeyViolation:
        raise UnknownFood([item["food_id"] for item in data["ingredients"]]) from None
    return await get_global_template(conn, template_id, actor_id)


async def delete_global_template(conn, actor_id: int, template_id: int) -> bool:
    """Delete a GLOBAL template and audit it; a private id is False (→ 404)."""
    async with conn.transaction():
        cur = await conn.execute(
            "DELETE FROM templates WHERE id = %s AND owner_id IS NULL"
            " RETURNING id, name",
            (template_id,),
        )
        row = await cur.fetchone()
        if row is None:
            return False
        await _record_template_audit(conn, actor_id, "template.delete", row["id"], row["name"])
    return True


# ---------------------------------------------------------------------------
# Shared history section builder (P6c)
# ---------------------------------------------------------------------------

async def build_history_sections(conn, user_id: int, *, folded: str | None = None,
                                 tokens: list[str] | None = None,
                                 name_query: str | None = None,
                                 items_cap: int = HISTORY_ITEMS_CAP,
                                 meals_cap: int = HISTORY_MEALS_CAP,
                                 templates_cap: int = HISTORY_TEMPLATES_CAP) -> dict:
    """The composer's three recall sections, ONE builder for both surfaces:

    * `GET /foods/search?includeHistory=true` (fusion): passes the query
      context (folded/tokens) + name_query — ranking exact-match first, capped
      at the frozen 10/5/5;
    * `GET /foods/history` (P6c): tokens=None (match-all), name_query=None,
      items_cap=12 — same SHAPES, no query to rank against.

    The router-composes-sections layering of P6a holds: no HTTP here, no SQL
    here beyond delegating to the two domains' own queries.
    """
    recent = await history_recent_items(conn, user_id, folded, tokens,
                                        cap=items_cap)
    meals = await history_past_meals(conn, user_id, folded, tokens,
                                     cap=meals_cap)
    page = await list_templates(conn, user_id, page=1, limit=templates_cap,
                                q=name_query)
    return {
        "recent_items": recent,
        "past_meals": meals,
        "templates": [
            {
                "id": t["id"],
                "name": t["name"],
                "servings": t["servings"],
                "is_global": t["is_global"],
                "totals": t["totals"],
                "item_count": len(t["ingredients"]),
                "updated_at": t["updated_at"],
            }
            for t in page["items"]
        ],
    }
