"""The MCP tools (docs/MCP.md): search_food, log_meal, get_day.

Thin adapters over the meal and food domains — no HTTP self-calls, no FastAPI.
Every tool acts for the user of the request's bearer token and nobody else.
"""

import hashlib
import json
from typing import Annotated, Any

from mcp.server.auth.middleware.auth_context import get_access_token
from mcp.server.mcpserver import MCPServer
from mcp.server.mcpserver.exceptions import ToolError
from mcp_types import ToolAnnotations
from pydantic import BaseModel, ConfigDict, Field, ValidationError

from . import aggregate as agg
from . import foods
from .db import get_pool
from .models import MEAL_NUMERIC_MAX, MealCreateV2

MACROS = agg.SNAPSHOT_MACRO_KEYS
PORTION_UNIT = "portion"
MAX_REQUEST_ID = 100

INSTRUCTIONS = (
    "Diet Tracker food diary of the signed-in user. To log food: search_food for"
    " catalog products and pass food_id + grams to log_meal; for anything not in"
    " the catalog (home cooking, restaurant dishes) pass a label with your"
    " estimate of the TOTAL calories and macros of the portion. get_day shows"
    " what is already logged. Dates and times are the user's local ones."
)

# Field descriptions are the model's only documentation — keep them concrete.
Total = Annotated[float | None, Field(default=None, ge=0)]


class LogItem(BaseModel):
    """One food in a meal: either a catalog product or a free-text estimate."""

    model_config = ConfigDict(extra="forbid")

    food_id: Annotated[int | None, Field(
        description="Catalog product id from search_food. Give grams with it and no"
        " label or macros: the server takes them from the catalog.")] = None
    grams: Annotated[float | None, Field(
        gt=0, le=agg.MEAL_ITEM_GRAMS_MAX,
        description="Amount eaten in grams (ml for drinks). Required with food_id;"
        " optional for a free-text item.")] = None
    label: Annotated[str | None, Field(
        description="Free-text item only: what was eaten.")] = None
    calories: Annotated[Total, Field(
        description="Free-text item only, required: TOTAL kcal of the portion eaten"
        " (not per 100 g).")] = None
    protein: Annotated[Total, Field(description="TOTAL grams of protein in the portion.")] = None
    carbs: Annotated[Total, Field(description="TOTAL grams of carbohydrate in the portion.")] = None
    fat: Annotated[Total, Field(description="TOTAL grams of fat in the portion.")] = None
    fiber: Annotated[Total, Field(description="TOTAL grams of fiber in the portion.")] = None
    sugar: Annotated[Total, Field(description="TOTAL grams of sugar in the portion.")] = None


def _user_id() -> int:
    token = get_access_token()
    if token is None:  # pragma: no cover — the transport requires a bearer
        raise ToolError("Not signed in")
    return int(token.subject)


def _storage_item(index: int, item: LogItem) -> dict:
    """A LogItem in the diary's storage shape: macros PER 100 units."""
    where = f"items[{index}]"
    totals = {k: getattr(item, k) for k in MACROS if getattr(item, k) is not None}
    if item.food_id is not None:
        if item.grams is None:
            raise ToolError(f"{where}: grams is required with food_id")
        if totals or item.label is not None:
            raise ToolError(
                f"{where}: with food_id send only food_id and grams; to log your own"
                " numbers, omit food_id and send label + calories"
            )
        return {"food_id": item.food_id, "grams": item.grams}
    if not (item.label or "").strip() or item.calories is None:
        raise ToolError(f"{where}: needs either food_id + grams, or label + calories")
    # Without a weight the line is "1 portion"; either way amount * per100 / 100
    # gives back the totals that were sent.
    grams = item.grams if item.grams is not None else 1.0
    out = {"label": item.label.strip(), "grams": grams,
           "unit": "g" if item.grams is not None else PORTION_UNIT}
    for key, total in totals.items():
        out[key] = total * 100.0 / grams
        if out[key] <= MEAL_NUMERIC_MAX:
            continue
        unit = "kcal" if key == "calories" else "g"
        limit = MEAL_NUMERIC_MAX * grams / 100.0
        hint = (
            "pass grams (the weight of the portion) or split it into several items"
            if item.grams is None else
            f"check grams={item.grams:g}, the weight of the whole portion"
        )
        raise ToolError(
            f"{where}.{key}: {total:g} {unit} is too much for one item"
            f"{' without grams' if item.grams is None else ''} (limit"
            f" {limit:g} {unit}); {hint}"
        )
    return out


def _meal_view(meal: dict) -> dict:
    return {
        "meal_id": meal["id"],
        "date": meal["date"],
        "time": meal["time"],
        "meal_type": meal["meal_type"],
        "name": meal["name"],
        "totals": meal["totals"],
        "items": [
            {"label": i["label"], "amount": i["grams"], "unit": i["unit"],
             "food_id": i["food_id"], **i["macros"]}
            for i in meal["items"]
        ],
    }


def _validation_message(exc: ValidationError) -> str:
    return "; ".join(
        f"{'.'.join(str(p) for p in e['loc'])}: {e['msg']}" for e in exc.errors()
    )


async def search_food(
    query: Annotated[str, Field(
        min_length=1, max_length=200,
        description="Product name, at least 3 characters.")],
    limit: Annotated[int, Field(ge=1, le=25)] = 10,
) -> dict[str, Any]:
    """Search the food catalog. Macros are PER 100 g (or ml). Use food_id with
    log_meal. An empty result means: log it as a free-text item instead."""
    user_id = _user_id()
    if "\x00" in query:
        raise ToolError("query must not contain NUL characters")
    async with get_pool().connection() as conn:
        items, total = await foods.search_page(conn, user_id, query.strip(), limit=limit)
    return {
        "total": total,
        "foods": [
            {
                "food_id": i["id"],
                "name": i["description"],
                "brand": i["brands"],
                "per_100": {k: i[k] for k in ("calories", "protein", "carbs", "fat")},
                "portions": i["portion_options"],
            }
            for i in items
        ],
    }


async def log_meal(
    date: Annotated[str, Field(description="The user's local date, YYYY-MM-DD.")],
    items: Annotated[list[LogItem], Field(min_length=1, max_length=agg.MAX_MEAL_ITEMS)],
    time: Annotated[str | None, Field(
        description="The user's local time, HH:MM; decides breakfast/lunch/etc."
        " Server time (UTC) if omitted.")] = None,
    name: Annotated[str | None, Field(description="Optional name for the meal.")] = None,
    request_id: Annotated[str | None, Field(
        min_length=1, max_length=MAX_REQUEST_ID,
        description="Unique id for this meal, e.g. a random UUID. Reuse the SAME id"
        " when retrying so the meal is not logged twice.")] = None,
) -> dict[str, Any]:
    """Add one meal to the user's food diary."""
    user_id = _user_id()
    try:
        data = MealCreateV2.model_validate({
            "date": date, "time": time, "name": name,
            "items": [_storage_item(i, item) for i, item in enumerate(items)],
        }).model_dump()
    except ValidationError as exc:
        raise ToolError(f"Invalid meal: {_validation_message(exc)}")
    if request_id is not None and "\x00" in request_id:
        raise ToolError("request_id must not contain NUL characters")

    payload_hash = hashlib.sha256(json.dumps(
        [date, time, name, [i.model_dump() for i in items]], sort_keys=True,
    ).encode()).hexdigest()

    async with get_pool().connection() as conn:
        lang, _market = await foods.user_context(conn, user_id)
        try:
            # One transaction: the key and the meal commit together, and a
            # concurrent retry blocks on the key until they have.
            async with conn.transaction():
                if request_id is not None:
                    cur = await conn.execute(
                        "INSERT INTO mcp_meal_requests (user_id, request_id,"
                        " payload_hash) VALUES (%s, %s, %s)"
                        " ON CONFLICT (user_id, request_id) DO NOTHING",
                        (user_id, request_id, payload_hash),
                    )
                    if cur.rowcount == 0:
                        return await _replay(conn, user_id, request_id, payload_hash)
                meal = await agg.create_meal_v2(conn, user_id, data, lang=lang)
                if request_id is not None:
                    await conn.execute(
                        "UPDATE mcp_meal_requests SET meal_id = %s"
                        " WHERE user_id = %s AND request_id = %s",
                        (meal["id"], user_id, request_id),
                    )
        except agg.MealUnknownFood as exc:
            raise ToolError(
                f"Unknown food_id {exc.food_ids}; use ids returned by search_food"
            )
        except agg.MealQuotaExceeded:
            raise ToolError(
                "The diary is full: this account has reached its meal storage limit"
            )
        except agg.InvalidMeal as exc:
            raise ToolError(f"Invalid meal: {exc}")
    return {**_meal_view(meal), "already_logged": False}


async def _replay(conn, user_id: int, request_id: str, payload_hash: str) -> dict:
    cur = await conn.execute(
        "SELECT payload_hash, meal_id FROM mcp_meal_requests"
        " WHERE user_id = %s AND request_id = %s",
        (user_id, request_id),
    )
    row = await cur.fetchone()
    if row["payload_hash"] != payload_hash:
        raise ToolError(
            "request_id was already used for a different meal; use a new request_id"
        )
    meal = None
    if row["meal_id"] is not None:
        meal = await agg.get_meal(conn, user_id, row["meal_id"])
    if meal is None:
        raise ToolError(
            "This request_id was logged earlier and the meal has since been deleted."
            " Use a new request_id to log it again."
        )
    return {**_meal_view(meal), "already_logged": True}


async def get_day(
    date: Annotated[str, Field(description="The user's local date, YYYY-MM-DD.")],
) -> dict[str, Any]:
    """The meals logged on one day, with the day's calorie and macro totals."""
    user_id = _user_id()
    try:
        agg.parse_date(date)
    except ValueError:
        raise ToolError("date must be a real date in YYYY-MM-DD format")
    async with get_pool().connection() as conn:
        day = await agg.get_daily_summary(conn, user_id, date)
    return {
        "date": date,
        "meal_count": day["meal_count"],
        "totals": {k: day[f"total_{k}"] for k in MACROS},
        "meals": [_meal_view(m) for m in day["meals"]],
    }


def build_server(version: str) -> MCPServer:
    server = MCPServer("Diet Tracker", version=version, instructions=INSTRUCTIONS,
                       log_level="WARNING")
    read_only = ToolAnnotations(read_only_hint=True, open_world_hint=False)
    server.add_tool(search_food, annotations=read_only)
    server.add_tool(log_meal, annotations=ToolAnnotations(
        read_only_hint=False, destructive_hint=False, open_world_hint=False))
    server.add_tool(get_day, annotations=read_only)
    return server
