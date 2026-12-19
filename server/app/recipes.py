"""Recipes domain — reusable meal templates (B4), private or global.

A **recipe** is a reusable meal template. It is deliberately distinct from the
`meals` diary: a diary meal is a private, per-user log entry, while a recipe
names a set of ingredients (linked to the `foods` database) whose macros are
computed and scale with the ingredient grams. Users get private recipes
(``owner_id = user``); an admin maintains a single shared/global library
(``owner_id IS NULL``). The UI labels these "meals" / "my meals" / "shared
meals"; the internal name is `recipes` so it never collides with the diary.

Everything here follows the same rules as aggregate.py / foods.py /
user_settings.py: async functions take an open connection plus plain values,
return plain dicts, never import FastAPI, and use bound parameters only.

Tenancy (docs/STACK.md §5, extended for B4):

* A user may read their own private recipes and every global recipe, but may
  modify/delete only their OWN private ones. A foreign or nonexistent id is
  indistinguishable: the function returns None/False and the router answers
  **404** (never 403).
* The admin surface operates ONLY on global recipes (``owner_id IS NULL``).
  Every admin query filters on that, so a private recipe id is a 404 even for
  an admin — there is no path by which an admin reads or mutates a user's
  recipe (or diary). Global-recipe mutations are recorded in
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
private recipes and inserts in the same request. Two concurrent creates can
therefore briefly exceed the limit; making it exact would need a per-user
advisory lock or a serialisable transaction, which is not warranted for a
storage quota.
"""

import math
from datetime import datetime

from psycopg import errors as pg_errors

from . import off_rules
from .aggregate import (
    SUM_CAP,
    clamp_pagination,
    create_meal,
    iso,
    now_utc,
    offset_pagination_meta,
)

# Computed macro fields, in wire order. `foods` stores these per 100 g.
MACRO_FIELDS = ("calories", "protein", "carbs", "fat")

# Defensive bounds for direct (non-HTTP) callers. The HTTP boundary enforces
# the same values in models.RecipeCreate / RecipeUpdate; these keep the domain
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
# A logged recipe snapshot becomes a diary meal, so it must obey the same
# per-field storage bounds as POST /meals (models.MealNumeric). Pinned equal to
# models.MEAL_NUMERIC_MAX by a test.
MEAL_NUMERIC_MAX = 1_000_000.0

# Audit vocabulary for the global (shared) recipe library. Account-changing
# actions live in users.AUDIT_ACTIONS; these are admin content actions and are
# deliberately kept separate.
RECIPE_AUDIT_ACTIONS = ("recipe.create", "recipe.update", "recipe.delete")


class RecipeError(Exception):
    """Base class for recipe-domain failures. Routers translate; never raised
    straight to a client."""


class QuotaExceeded(RecipeError):
    def __init__(self, limit: int):
        super().__init__(f"private recipe limit reached ({limit})")
        self.limit = limit


class UnknownFood(RecipeError):
    def __init__(self, food_ids):
        self.food_ids = sorted({int(i) for i in food_ids if i is not None})
        super().__init__(f"unknown food ids: {self.food_ids}")


class InvalidRecipe(RecipeError):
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
            raise InvalidRecipe(missing[0], f"{missing[0]} is required")

    if "name" in data:
        name = data["name"]
        if not isinstance(name, str) or not name.strip():
            raise InvalidRecipe("name", "name must be a non-empty string")
        if "\x00" in name:
            raise InvalidRecipe("name", "name must not contain NUL characters")
        if len(name) > NAME_MAX:
            raise InvalidRecipe("name", f"name must be at most {NAME_MAX} characters")

    if data.get("description") is not None:
        description = data["description"]
        if not isinstance(description, str) or len(description) > DESCRIPTION_MAX:
            raise InvalidRecipe(
                "description",
                f"description must be at most {DESCRIPTION_MAX} characters",
            )
        if "\x00" in description:
            raise InvalidRecipe(
                "description", "description must not contain NUL characters"
            )

    if "servings" in data:
        servings = _finite(data["servings"], default=float("nan"))
        if not (0 < servings <= SERVINGS_MAX):
            raise InvalidRecipe(
                "servings", f"servings must be greater than 0 and at most {SERVINGS_MAX}"
            )

    if "ingredients" in data:
        ingredients = data["ingredients"]
        if not isinstance(ingredients, list) or not 1 <= len(ingredients) <= MAX_INGREDIENTS:
            raise InvalidRecipe(
                "ingredients",
                f"a recipe needs 1 to {MAX_INGREDIENTS} ingredients",
            )
        for item in ingredients:
            food_id = item.get("food_id")
            if (
                not isinstance(food_id, int)
                or isinstance(food_id, bool)
                or not 1 <= food_id <= FOOD_ID_MAX
            ):
                raise InvalidRecipe(
                    "ingredients",
                    f"food_id must be a positive integer no greater than {FOOD_ID_MAX}",
                )
            grams = _finite(item.get("grams"), default=float("nan"))
            if not (0 < grams <= GRAMS_MAX):
                raise InvalidRecipe(
                    "ingredients",
                    f"grams must be greater than 0 and at most {GRAMS_MAX}",
                )


async def _ensure_foods_exist(conn, food_ids) -> None:
    """Reject a recipe that references a food id that does not exist, with a
    clean domain error, instead of letting the FK violation surface as a 500."""
    unique = sorted(set(food_ids))
    if not unique:
        return
    cur = await conn.execute("SELECT id FROM foods WHERE id = ANY(%s)", (unique,))
    found = {row["id"] for row in await cur.fetchall()}
    missing = [i for i in unique if i not in found]
    if missing:
        raise UnknownFood(missing)


async def _insert_ingredients(conn, recipe_id: int, ingredients) -> None:
    # psycopg3's async connection has no executemany(); a bounded loop (≤100)
    # is fine and keeps this inside the enclosing transaction.
    for position, item in enumerate(ingredients):
        await conn.execute(
            "INSERT INTO recipe_ingredients (recipe_id, food_id, grams, position)"
            " VALUES (%s, %s, %s, %s)",
            (recipe_id, int(item["food_id"]), float(item["grams"]), position),
        )


async def _ingredients_by_recipe(conn, recipe_ids) -> dict:
    """All ingredient rows for the given recipes, in ONE query (no N+1).

    Macros come straight from ``foods`` (per 100 g, unchanged by 0007). The
    display name does NOT: 0007 moved ``foods.description`` into
    ``food_texts.name``, so each line resolves the product's display text with
    the same deterministic rule as the ``foods_legacy`` backfill (prefer
    'en', else lowest lang) via the UNIQUE(food_id, lang) index — a per-
    ingredient indexed lookup, never a second scan. The ORDER BY fragment now
    comes from ``off_rules.legacy_display_order_sql`` (the single textual
    source for that rule since P2's rule consolidation), keeping this copy
    byte-identical to the view; P2's per-USER display language applies to the
    FOOD endpoints only — recipe lines stay on the legacy rule until the
    P3/P5 client journey decides otherwise, so the wire output remains
    byte-identical to the old ``f.description`` join for every existing food.
    """
    if not recipe_ids:
        return {}
    cur = await conn.execute(
        "SELECT ri.recipe_id, ri.id, ri.food_id, ri.grams, ri.position,"
        " (SELECT t.name FROM food_texts t"
        "   WHERE t.food_id = ri.food_id"
        f"   ORDER BY {off_rules.legacy_display_order_sql('t')} LIMIT 1)"
        " AS food_description,"
        " f.calories, f.protein, f.carbs, f.fat"
        " FROM recipe_ingredients ri"
        " JOIN foods f ON f.id = ri.food_id"
        " WHERE ri.recipe_id = ANY(%s)"
        " ORDER BY ri.recipe_id, ri.position, ri.id",
        (list(recipe_ids),),
    )
    grouped: dict[int, list] = {}
    for row in await cur.fetchall():
        grouped.setdefault(row["recipe_id"], []).append(row)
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
    the recipe totals up to per-line rounding.
    """
    raw = {field: _finite(row[field]) for field in MACRO_FIELDS}
    factor = _finite(row["grams"]) / 100.0
    per_100g = {field: _round_macro(raw[field]) for field in MACRO_FIELDS}
    macros = {field: _round_macro(raw[field] * factor) for field in MACRO_FIELDS}
    return per_100g, macros


def _ingredient_dict(row) -> dict:
    per_100g, macros = _ingredient_macros(row)
    return {
        "id": row["id"],
        "food_id": row["food_id"],
        "food_description": row["food_description"] or "",
        # Defence-in-depth: a corrupted (non-finite) row must never make the
        # read fail JSON serialisation.
        "grams": _finite(row["grams"]),
        "position": row["position"],
        "per_100g": per_100g,
        "macros": macros,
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


async def _serialize_many(conn, rows) -> list[dict]:
    if not rows:
        return []
    grouped = await _ingredients_by_recipe(conn, [row["id"] for row in rows])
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
        "SELECT COUNT(*) AS c FROM recipes WHERE owner_id = %s", (user_id,)
    )
    count = (await cur.fetchone())["c"]
    if count >= limit:
        raise QuotaExceeded(limit)


async def _owned_private_row(conn, user_id: int, recipe_id: int):
    cur = await conn.execute(
        "SELECT * FROM recipes WHERE id = %s AND owner_id = %s", (recipe_id, user_id)
    )
    return await cur.fetchone()


async def _global_row(conn, recipe_id: int):
    cur = await conn.execute(
        "SELECT * FROM recipes WHERE id = %s AND owner_id IS NULL", (recipe_id,)
    )
    return await cur.fetchone()


async def _record_recipe_audit(conn, actor_id, action: str, recipe_id: int, name: str) -> None:
    """Append one admin_audit_log row for a GLOBAL recipe change.

    `target_user_id` is NULL — a global recipe has no target account — and the
    detail holds only the recipe id/name (never any user data or secret).
    """
    if action not in RECIPE_AUDIT_ACTIONS:
        raise ValueError(f"unknown recipe audit action: {action}")
    await conn.execute(
        "INSERT INTO admin_audit_log (actor_user_id, action, target_user_id, detail)"
        " VALUES (%s, %s, NULL, %s)",
        (actor_id, action, f"recipe_id={recipe_id} name={name}"),
    )


# ---------------------------------------------------------------------------
# User (private) recipes — visible set is own private + every global recipe.
# ---------------------------------------------------------------------------


async def create_recipe(conn, user_id: int, data: dict, *, default_limit: int,
                        now=None) -> dict:
    """Create a PRIVATE recipe owned by the caller, enforcing the quota."""
    now = now or now_utc()
    _validate_payload(data, create=True)
    await _ensure_foods_exist(conn, [item["food_id"] for item in data["ingredients"]])
    await _enforce_quota(conn, user_id, default_limit)
    try:
        async with conn.transaction():
            cur = await conn.execute(
                "INSERT INTO recipes (owner_id, name, description, servings,"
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
            recipe_id = (await cur.fetchone())["id"]
            await _insert_ingredients(conn, recipe_id, data["ingredients"])
    except pg_errors.ForeignKeyViolation:
        # A food was deleted between the existence check and the insert.
        raise UnknownFood([item["food_id"] for item in data["ingredients"]]) from None
    recipe = await get_recipe(conn, user_id, recipe_id)
    assert recipe is not None  # just inserted as this user's own private row
    return recipe


async def get_recipe(conn, user_id: int, recipe_id: int) -> dict | None:
    """The caller's own private recipe or any global recipe; else None."""
    cur = await conn.execute(
        "SELECT * FROM recipes WHERE id = %s AND (owner_id = %s OR owner_id IS NULL)",
        (recipe_id, user_id),
    )
    row = await cur.fetchone()
    if row is None:
        return None
    return (await _serialize_many(conn, [row]))[0]


async def update_recipe(conn, user_id: int, recipe_id: int, data: dict,
                        now=None) -> dict | None:
    """Update the caller's OWN private recipe; else None (→ 404)."""
    _validate_payload(data, create=False)
    row = await _owned_private_row(conn, user_id, recipe_id)
    if row is None:
        return None
    if "ingredients" in data:
        await _ensure_foods_exist(conn, [item["food_id"] for item in data["ingredients"]])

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
        return (await _serialize_many(conn, [row]))[0]

    now = now or now_utc()
    try:
        async with conn.transaction():
            if assignments:
                await conn.execute(
                    f"UPDATE recipes SET {', '.join(assignments)}, updated_at = %s"
                    " WHERE id = %s AND owner_id = %s",
                    params + [now, recipe_id, user_id],
                )
            else:
                await conn.execute(
                    "UPDATE recipes SET updated_at = %s WHERE id = %s AND owner_id = %s",
                    (now, recipe_id, user_id),
                )
            if replace_ingredients:
                await conn.execute(
                    "DELETE FROM recipe_ingredients WHERE recipe_id = %s", (recipe_id,)
                )
                await _insert_ingredients(conn, recipe_id, data["ingredients"])
    except pg_errors.ForeignKeyViolation:
        raise UnknownFood([item["food_id"] for item in data["ingredients"]]) from None
    return await get_recipe(conn, user_id, recipe_id)


async def delete_recipe(conn, user_id: int, recipe_id: int) -> bool:
    """Delete the caller's OWN private recipe; False otherwise (→ 404)."""
    cur = await conn.execute(
        "DELETE FROM recipes WHERE id = %s AND owner_id = %s", (recipe_id, user_id)
    )
    return cur.rowcount > 0


async def log_recipe(conn, user_id: int, recipe_id: int, data: dict,
                     now=None) -> dict | None:
    """Snapshot a recipe into the caller's diary as one meal.

    Visibility is the same as a read: own private or any global, else None
    (→ 404). The meal is always attributed to the caller, so this can never
    write into another user's diary. ``quantity`` is the serving count, the
    unit is ``"serving"``, and each macro is ``per_serving × servings`` rounded
    to 2 dp — a later edit to the recipe or its foods does not rewrite history.
    """
    recipe = await get_recipe(conn, user_id, recipe_id)
    if recipe is None:
        return None
    servings = _finite(data.get("servings"), default=float("nan"))
    if not (0 < servings <= SERVINGS_MAX):
        raise InvalidRecipe(
            "servings", f"servings must be greater than 0 and at most {SERVINGS_MAX}"
        )
    per_serving = recipe["per_serving"]
    meal = {
        "date": data["date"],
        "time": data["time"],
        "meal_name": recipe["name"],
        "quantity": servings,
        "unit": "serving",
        "calories": _round_macro(per_serving["calories"] * servings),
        "protein": _round_macro(per_serving["protein"] * servings),
        "carbs": _round_macro(per_serving["carbs"] * servings),
        "fat": _round_macro(per_serving["fat"] * servings),
    }
    # A recipe may have tiny `servings` and huge ingredient grams, so the
    # derived per-serving macros can exceed what POST /meals accepts. The
    # snapshot bypasses models.MealCreate, so enforce the same storage rule
    # here: reject (not clamp) a value outside [0, MEAL_NUMERIC_MAX], matching
    # POST /meals, rather than store a meal that PUT /meals could never re-save.
    for field in MACRO_FIELDS:
        if not 0 <= meal[field] <= MEAL_NUMERIC_MAX:
            raise InvalidRecipe(
                field,
                f"{field} snapshot is outside the diary meal bounds"
                f" (0 to {MEAL_NUMERIC_MAX:.0f})",
            )
    return await create_meal(conn, user_id, meal, now=now)


async def list_recipes(conn, user_id: int, page: int = 1, limit: int = 20,
                       scope: str = "all", q: str | None = None) -> dict:
    """Paged list of the recipes VISIBLE to the caller.

    ``scope`` narrows the visible set: ``all`` (default) is own private + every
    global, ``private`` is the caller's own private only, ``global`` is the
    shared library only. ``q`` is an accent/case-insensitive name substring
    search (via the same ``fold()`` function food search uses). Recipe names are
    not trigram-indexed, so this filter is a sequential scan — fine at the
    current scale, and documented rather than hidden.
    """
    if scope not in ("all", "private", "global"):
        raise InvalidRecipe("scope", "scope must be all, private or global")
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
    cur = await conn.execute(f"SELECT COUNT(*) AS c FROM recipes {clause}", params)
    total = (await cur.fetchone())["c"]
    cur = await conn.execute(
        f"SELECT * FROM recipes {clause} ORDER BY id DESC LIMIT %s OFFSET %s",
        params + [limit, (page - 1) * limit],
    )
    rows = await cur.fetchall()
    return {
        "total": total,
        "items": await _serialize_many(conn, rows),
        "pagination": offset_pagination_meta(page, limit, total),
    }


# ---------------------------------------------------------------------------
# Admin global (shared) recipes — ONLY rows with owner_id IS NULL.
# ---------------------------------------------------------------------------


async def list_global_recipes(conn, page: int = 1, limit: int = 20) -> dict:
    page, limit = clamp_pagination(page, limit)
    cur = await conn.execute("SELECT COUNT(*) AS c FROM recipes WHERE owner_id IS NULL")
    total = (await cur.fetchone())["c"]
    cur = await conn.execute(
        "SELECT * FROM recipes WHERE owner_id IS NULL ORDER BY id DESC LIMIT %s OFFSET %s",
        (limit, (page - 1) * limit),
    )
    rows = await cur.fetchall()
    return {
        "total": total,
        "items": await _serialize_many(conn, rows),
        "pagination": offset_pagination_meta(page, limit, total),
    }


async def create_global_recipe(conn, actor_id: int, data: dict, now=None) -> dict:
    """Create a GLOBAL recipe (owner_id NULL) and audit it."""
    now = now or now_utc()
    _validate_payload(data, create=True)
    await _ensure_foods_exist(conn, [item["food_id"] for item in data["ingredients"]])
    try:
        async with conn.transaction():
            cur = await conn.execute(
                "INSERT INTO recipes (owner_id, name, description, servings,"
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
            recipe_id = (await cur.fetchone())["id"]
            await _insert_ingredients(conn, recipe_id, data["ingredients"])
            await _record_recipe_audit(
                conn, actor_id, "recipe.create", recipe_id, data["name"]
            )
    except pg_errors.ForeignKeyViolation:
        raise UnknownFood([item["food_id"] for item in data["ingredients"]]) from None
    recipe = await get_global_recipe(conn, recipe_id)
    assert recipe is not None  # just inserted as a global row
    return recipe


async def get_global_recipe(conn, recipe_id: int) -> dict | None:
    row = await _global_row(conn, recipe_id)
    if row is None:
        return None
    return (await _serialize_many(conn, [row]))[0]


async def update_global_recipe(conn, actor_id: int, recipe_id: int, data: dict,
                               now=None) -> dict | None:
    """Edit a GLOBAL recipe; a private recipe id is None (→ 404)."""
    _validate_payload(data, create=False)
    row = await _global_row(conn, recipe_id)
    if row is None:
        return None
    if "ingredients" in data:
        await _ensure_foods_exist(conn, [item["food_id"] for item in data["ingredients"]])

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
        return (await _serialize_many(conn, [row]))[0]

    now = now or now_utc()
    detail_name = data.get("name") or row["name"]
    try:
        async with conn.transaction():
            if assignments:
                await conn.execute(
                    f"UPDATE recipes SET {', '.join(assignments)}, updated_at = %s"
                    " WHERE id = %s AND owner_id IS NULL",
                    params + [now, recipe_id],
                )
            else:
                await conn.execute(
                    "UPDATE recipes SET updated_at = %s WHERE id = %s AND owner_id IS NULL",
                    (now, recipe_id),
                )
            if replace_ingredients:
                await conn.execute(
                    "DELETE FROM recipe_ingredients WHERE recipe_id = %s", (recipe_id,)
                )
                await _insert_ingredients(conn, recipe_id, data["ingredients"])
            await _record_recipe_audit(
                conn, actor_id, "recipe.update", recipe_id, detail_name
            )
    except pg_errors.ForeignKeyViolation:
        raise UnknownFood([item["food_id"] for item in data["ingredients"]]) from None
    return await get_global_recipe(conn, recipe_id)


async def delete_global_recipe(conn, actor_id: int, recipe_id: int) -> bool:
    """Delete a GLOBAL recipe and audit it; a private id is False (→ 404)."""
    async with conn.transaction():
        cur = await conn.execute(
            "DELETE FROM recipes WHERE id = %s AND owner_id IS NULL"
            " RETURNING id, name",
            (recipe_id,),
        )
        row = await cur.fetchone()
        if row is None:
            return False
        await _record_recipe_audit(conn, actor_id, "recipe.delete", row["id"], row["name"])
    return True
