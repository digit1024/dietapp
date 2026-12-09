"""Food search domain — pure business logic (async, psycopg3 over Postgres).

Search replaces sqlite FTS5 with accent-folded, case-insensitive trigram
matching: `fold(x) = unaccent(lower(x))` is an IMMUTABLE SQL wrapper created by
the initial migration and backed by GIN `gin_trgm_ops` indexes, so `mieso`
matches "Mięso mielone wołowe" and `losos` matches "Łosoś atlantycki" — no
`polish` text-search config needed (postgres:17-alpine does not ship one, and a
multi-language food DB outgrows any single tsvector config anyway).

Same rules as aggregate.py: plain dicts in and out, no FastAPI, bound
parameters only. LIKE wildcards in user input are escaped so hostile queries
match literally and can never error or inject.
"""

import json
from datetime import datetime

from .aggregate import DEFAULT_LIMIT, clamp_pagination, iso

# Columns returned when the caller asks for nutrients. `all_nutrients` is a
# large blob, so it is dropped from the projection otherwise. `language` is
# intentionally NOT projected: the column exists for the B6 translation
# pipeline, and the wire contract stays byte-identical to the sqlite API.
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

# Stored as JSONB. The original import script double-stringified some rows, so
# legacy data may still hold a JSON *string* containing JSON; decoding keeps
# the sqlite version's tolerance (see _parse_json_column).
JSON_COLUMNS = ("all_nutrients", "food_portions", "nutrient_conversion_factors")

# Fields the FTS5 index covered, and the trigram search must keep covering.
# COALESCE keeps fold()/similarity() (both STRICT) away from NULLs.
SEARCH_FIELDS = (
    "f.description",
    "COALESCE(f.food_category, '')",
    "COALESCE(f.scientific_name, '')",
)


def _columns(include_nutrients: bool) -> str:
    cols = COLUMNS if include_nutrients else [c for c in COLUMNS if c != NUTRIENTS_COLUMN]
    return ", ".join(f"f.{c}" for c in cols)


def _parse_json_column(value):
    """Decode a JSONB column value, tolerating legacy double encoding.

    psycopg returns JSONB as parsed Python (dict/list/scalar); a row stored as
    a JSON *string* containing JSON arrives as `str` and is decoded here (up to
    two levels, exactly as the sqlite TEXT version did). A value that is not
    JSON at all degrades to None — a bad row never 500s the endpoint.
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


def _food_dict(row) -> dict:
    food = dict(row)
    for col in JSON_COLUMNS:
        if col in food:
            food[col] = _parse_json_column(food[col])
    food["is_historical_reference"] = bool(food.get("is_historical_reference"))
    # Serialise timestamptz to the plain UTC string the TEXT column used to
    # carry, keeping business-layer output free of datetime objects.
    for col in ("created_at", "updated_at"):
        if isinstance(food.get(col), datetime):
            food[col] = iso(food[col])
    return food


def escape_like(value: str) -> str:
    """Escape LIKE wildcards so user input matches literally (default
    backslash escape character)."""
    return value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


async def _fold_query(conn, q: str) -> str:
    """Fold the query through the same IMMUTABLE SQL function the indexes are
    built on, so query and index normalisation can never drift apart."""
    cur = await conn.execute("SELECT fold(%s) AS folded", (q,))
    row = await cur.fetchone()
    return row["folded"] or ""


def _match_clause() -> str:
    return "(" + " OR ".join(f"fold({expr}) LIKE %s" for expr in SEARCH_FIELDS) + ")"


def _rank_expr() -> str:
    # Relevance: best trigram similarity across the searched fields. `id`
    # breaks ties so paging is deterministic.
    return (
        "GREATEST("
        + ", ".join(f"similarity(fold({expr}), %s)" for expr in SEARCH_FIELDS)
        + ")"
    )


def _where_sql(min_calories, max_calories) -> str:
    clause = f"WHERE {_match_clause()}"
    if min_calories is not None:
        clause += " AND f.calories >= %s"
    if max_calories is not None:
        clause += " AND f.calories <= %s"
    return clause


async def _ranked_ids(conn, pattern: str, folded: str, min_calories=None, max_calories=None,
                      limit=None, offset=None):
    """Ids of foods matching the folded LIKE pattern, in relevance order,
    after calorie filters. Parameter order follows textual order: the WHERE
    patterns first, then the ORDER BY rank expression."""
    sql_text = f"SELECT f.id FROM foods f {_where_sql(min_calories, max_calories)}"
    params: list = [pattern] * len(SEARCH_FIELDS)
    if min_calories is not None:
        params.append(min_calories)
    if max_calories is not None:
        params.append(max_calories)
    sql_text += f" ORDER BY {_rank_expr()} DESC, f.id ASC"
    params += [folded] * len(SEARCH_FIELDS)
    if limit is not None:
        sql_text += " LIMIT %s OFFSET %s"
        params += [limit, offset or 0]
    cur = await conn.execute(sql_text, params)
    return [r["id"] for r in await cur.fetchall()]


async def _fetch_by_ids(conn, ids, include_nutrients: bool) -> list[dict]:
    if not ids:
        return []
    cur = await conn.execute(
        f"SELECT {_columns(include_nutrients)} FROM foods f WHERE f.id = ANY(%s)",
        (list(ids),),
    )
    by_id = {r["id"]: _food_dict(r) for r in await cur.fetchall()}
    # ANY(...) does not preserve order; restore the relevance order.
    return [by_id[i] for i in ids if i in by_id]


async def search_foods(conn, q: str, min_calories=None, max_calories=None, page: int = 1,
                       limit: int = DEFAULT_LIMIT, include_nutrients: bool = False) -> list[dict]:
    page, limit = clamp_pagination(page, limit)
    folded = await _fold_query(conn, q)
    if not folded:
        return []  # nothing foldable in the query → empty result, never a 500
    pattern = f"%{escape_like(folded)}%"
    ids = await _ranked_ids(conn, pattern, folded, min_calories, max_calories,
                            limit, (page - 1) * limit)
    if not ids:
        return []
    return await _fetch_by_ids(conn, ids, include_nutrients)


async def count_search(conn, q: str, min_calories=None, max_calories=None) -> int:
    folded = await _fold_query(conn, q)
    if not folded:
        return 0
    pattern = f"%{escape_like(folded)}%"
    sql_text = f"SELECT COUNT(*) AS c FROM foods f {_where_sql(min_calories, max_calories)}"
    params: list = [pattern] * len(SEARCH_FIELDS)
    if min_calories is not None:
        params.append(min_calories)
    if max_calories is not None:
        params.append(max_calories)
    cur = await conn.execute(sql_text, params)
    return (await cur.fetchone())["c"]


async def get_food(conn, food_id: int, include_nutrients: bool = False) -> dict | None:
    cur = await conn.execute(
        f"SELECT {_columns(include_nutrients)} FROM foods f WHERE f.id = %s",
        (food_id,),
    )
    row = await cur.fetchone()
    return _food_dict(row) if row else None
