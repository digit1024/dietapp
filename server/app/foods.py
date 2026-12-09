"""Food search domain — pure business logic (FTS5 over the USDA food table).

Ported from backend/src/repositories/FoodRepository.js and
backend/src/services/FoodService.js. Same rules as aggregate.py: plain dicts in
and out, no FastAPI, bound parameters only.
"""

import json
import sqlite3

from .aggregate import DEFAULT_LIMIT, clamp_pagination

# Columns returned when the caller asks for nutrients. `all_nutrients` is a
# large blob, so it is dropped from the projection otherwise.
COLUMNS = (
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
    "all_nutrients",
    "food_portions",
    "nutrient_conversion_factors",
    "data_type",
    "publication_date",
    "is_historical_reference",
    "created_at",
    "updated_at",
)
NUTRIENTS_COLUMN = "all_nutrients"

# Stored as TEXT JSON. The original import script double-stringified some rows,
# so decoding has to tolerate one or two levels (see backend/src/models/Food.js).
JSON_COLUMNS = ("all_nutrients", "food_portions", "nutrient_conversion_factors")


def _columns(include_nutrients: bool) -> str:
    cols = COLUMNS if include_nutrients else [c for c in COLUMNS if c != NUTRIENTS_COLUMN]
    return ", ".join(f"f.{c}" for c in cols)


def _parse_json_column(value):
    """Decode a TEXT JSON column, tolerating double encoding."""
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


def _food_dict(row) -> dict:
    food = dict(row)
    for col in JSON_COLUMNS:
        if col in food:
            food[col] = _parse_json_column(food[col])
    food["is_historical_reference"] = bool(food.get("is_historical_reference"))
    return food


def escape_fts_query(query: str) -> str:
    """Quote FTS5 string literals by doubling embedded double quotes."""
    return query.replace('"', '""')


def _match_sql(query: str, min_calories, max_calories, select: str, tail: str = ""):
    """Build a parameterised FTS5 MATCH query.

    `select` and `tail` are module-level constants, never caller input, so the
    only interpolated text is trusted SQL; every value stays a bound parameter.
    """
    sql = (
        f"SELECT {select} FROM foods_fts ft"
        " JOIN foods f ON f.id = ft.rowid"
        " WHERE foods_fts MATCH ?"
    )
    params: list = [escape_fts_query(query)]
    if min_calories is not None:
        sql += " AND f.calories >= ?"
        params.append(min_calories)
    if max_calories is not None:
        sql += " AND f.calories <= ?"
        params.append(max_calories)
    return sql + tail, params


def _ranked_ids(conn, query: str, min_calories=None, max_calories=None,
                limit=None, offset=None):
    """Row ids matching the FTS query, in relevance order, after calorie filters.

    Returns None when the match expression is not valid FTS5 syntax, which the
    caller turns into an empty result set rather than a 500.
    """
    # The Express version re-sorted the page by id ASC, discarding the FTS
    # ranking; relevance order is the point of a search endpoint, so rank is
    # kept here and drives paging as well.
    tail = " ORDER BY ft.rank"
    if limit is not None:
        tail += " LIMIT ? OFFSET ?"
    sql, params = _match_sql(query, min_calories, max_calories, "ft.rowid", tail)
    if limit is not None:
        params += [limit, offset or 0]

    try:
        return [r["rowid"] for r in conn.execute(sql, params).fetchall()]
    except sqlite3.OperationalError:
        return None


def _fetch_by_ids(conn, ids, include_nutrients: bool) -> list[dict]:
    if not ids:
        return []
    placeholders = ", ".join("?" for _ in ids)
    rows = conn.execute(
        f"SELECT {_columns(include_nutrients)} FROM foods f WHERE f.id IN ({placeholders})",
        ids,
    ).fetchall()
    by_id = {r["id"]: _food_dict(r) for r in rows}
    # IN (...) does not preserve order; restore the relevance order from FTS.
    return [by_id[i] for i in ids if i in by_id]


def search_foods(conn, q: str, min_calories=None, max_calories=None, page: int = 1,
                 limit: int = DEFAULT_LIMIT, include_nutrients: bool = False) -> list[dict]:
    page, limit = clamp_pagination(page, limit)
    ids = _ranked_ids(conn, q, min_calories, max_calories, limit, (page - 1) * limit)
    if not ids:
        return []
    return _fetch_by_ids(conn, ids, include_nutrients)


def count_search(conn, q: str, min_calories=None, max_calories=None) -> int:
    sql, params = _match_sql(q, min_calories, max_calories, "COUNT(*) AS c")
    try:
        return conn.execute(sql, params).fetchone()["c"]
    except sqlite3.OperationalError:
        return 0  # malformed FTS5 syntax, same as search_foods


def get_food(conn, food_id: int, include_nutrients: bool = False) -> dict | None:
    row = conn.execute(
        f"SELECT {_columns(include_nutrients)} FROM foods f WHERE f.id = ?",
        (food_id,),
    ).fetchone()
    return _food_dict(row) if row else None
