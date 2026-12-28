"""Meals — /api/v1/meals (v1 flat compat + v2 composite, P6a).

Two wire shapes share POST /meals (docs/STACK.md §4 compat matrix):

* **v1 flat body** (installed APKs): {meal_name, quantity, unit, calories,…}
  → stored as header + ONE item + mirrored flat columns; the response keeps
  every v1 key with exactly the values that were sent (byte-parity).
* **v2 composite body** {date, time?, name?, notes?, items[]}: the server
  re-reads `foods` for every catalog item snapshot (client macros for catalog
  items are IGNORED — the snapshot-not-trusted rule), computes totals with
  the frozen rounding (unrounded per line, round(·,2) at the end) and mirrors
  them onto the deprecated columns.

Dispatch is shape-based: a body with `items` validates as MealCreateV2, one
without validates as MealCreate; each model REJECTS the other's marker key
so a mixed body can never half-pass. GET/summary/weekly keep the v1 shapes
(additively: every meal row also carries `name`/`items`/`totals`).
"""

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import ValidationError

from .. import aggregate as agg
from .. import foods as foods_domain
from ..deps import current_user, db_conn
from ..models import MealCreate, MealCreateV2, MealPatch, MealRelogIn, MealUpdate
from ..routers.errors import error_envelope, meal_quota_http, validation_http
from ..users import User

# No router-level auth dependency: every handler takes `current_user`
# directly because each one needs the requester's id to scope its queries
# (FastAPI resolves the dependency once per request).
router = APIRouter()


def _valid_date(value: str, param: str = "date") -> str:
    try:
        agg.parse_date(value)
    except (TypeError, ValueError):
        raise HTTPException(
            status_code=400,
            detail={
                "code": "invalid_date",
                "message": f"{param} must be a real date in YYYY-MM-DD format",
                "details": {},
            },
        )
    return value


def _meal_not_found() -> HTTPException:
    # 404 (never 403) for another tenant's meal: a foreign id must be
    # indistinguishable from a nonexistent one. P6a: the meal's ITEMS share
    # that answer — items are only ever read through their owning meal row.
    return HTTPException(
        status_code=404,
        detail={"code": "not_found", "message": "Meal not found", "details": {}},
    )


def _meal_error(exc: agg.MealError) -> HTTPException:
    """Domain meal errors → the one envelope (mirrors translate_template_error:
    unknown food 422 invalid_food; anything else validation_error)."""
    if isinstance(exc, agg.MealQuotaExceeded):
        return meal_quota_http(exc)
    if isinstance(exc, agg.MealUnknownFood):
        return HTTPException(
            422,
            error_envelope(
                "invalid_food",
                "A meal item references a food that does not exist",
                {"food_ids": exc.food_ids},
            ),
        )
    if isinstance(exc, agg.InvalidMeal):
        return HTTPException(
            422, error_envelope("validation_error", str(exc), {"field": exc.field})
        )
    return HTTPException(
        500, error_envelope("internal_error", "Internal server error")
    )


@router.get("/meals")
async def list_meals(
    date: str | None = None,
    page: int = 1,
    limit: int = agg.DEFAULT_LIMIT,
    after: int | None = None,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    if date == "today":
        date = agg.today()
    return await agg.list_meals(conn, user.id, date=date, page=page, limit=limit, after=after)


# Registered before /meals/summary/{date} so the literal path is not shadowed.
@router.get("/meals/summary/weekly")
async def weekly_summary(
    end: str | None = None,
    days: int = 7,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    end = _valid_date(end or agg.today(), "end")
    return await agg.get_weekly_summary(conn, user.id, end, days)


@router.get("/meals/summary/{date}")
async def daily_summary(
    date: str, user: User = Depends(current_user), conn=Depends(db_conn)
):
    return await agg.get_daily_summary(conn, user.id, _valid_date(date))


@router.post("/meals/{meal_id}/relog", status_code=201)
async def relog_meal(
    meal_id: int,
    body: MealRelogIn,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """One round-trip re-log (plan §2): the meal's items are copied
    SERVER-side, snapshots carried verbatim (history is frozen, not
    re-resolved), under a fresh header at NOW — so the derived meal_type
    re-derives. date defaults to today; notes are per-day and not copied."""
    date = body.date  # validated by the model
    try:
        meal = await agg.relog_meal(conn, user.id, meal_id, date=date)
    except agg.MealError as exc:
        raise _meal_error(exc)
    if meal is None:
        raise _meal_not_found()
    return meal


# PATCH is the v2 edit surface; PUT below stays the v1 flat merge. Declared
# before the {meal_id} detail routes it could shadow? No — distinct methods
# on the same path: FastAPI dispatches by method, order is irrelevant here.
@router.patch("/meals/{meal_id}")
async def patch_meal(
    meal_id: int,
    body: MealPatch,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """v2 edit: header fields merge; sending `items` REPLACES the whole list
    positionally (the server re-snapshots every catalog line — the composer's
    edit rule). Empty items is a 422 (a meal without lines is not a meal)."""
    _lang, _market = await foods_domain.user_context(conn, user.id)
    try:
        meal = await agg.patch_meal_v2(
            conn, user.id, meal_id, body.model_dump(exclude_unset=True), lang=_lang
        )
    except agg.MealError as exc:
        raise _meal_error(exc)
    if meal is None:
        raise _meal_not_found()
    return meal


@router.get("/meals/{meal_id}")
async def get_meal(
    meal_id: int, user: User = Depends(current_user), conn=Depends(db_conn)
):
    meal = await agg.get_meal(conn, user.id, meal_id)
    if meal is None:
        raise _meal_not_found()
    return meal


# create_meal reads the raw body to dispatch between two shapes, so FastAPI
# cannot infer a requestBody. Declare v2 only (no oneOf: generated clients and
# agent tools stay simple). `$defs` is dropped because MealItemIn is already in
# components through MealPatch; tests check that every $ref resolves.
_CREATE_MEAL_SCHEMA = MealCreateV2.model_json_schema(
    ref_template="#/components/schemas/{model}"
)
_CREATE_MEAL_SCHEMA.pop("$defs", None)


@router.post(
    "/meals",
    status_code=201,
    openapi_extra={
        "requestBody": {
            "required": True,
            "content": {"application/json": {"schema": _CREATE_MEAL_SCHEMA}},
        }
    },
)
async def create_meal(
    request: Request,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """POST /meals — shape-dispatched v1 shim / v2 composite (module docstring
    and docs/STACK.md §4). The raw body is read once, then validated against
    exactly ONE model; each model rejects the other shape's marker key, so the
    standard 422 envelope answers before any query runs."""
    try:
        raw = await request.json()
    except ValueError:  # bad JSON or bad encoding
        raise HTTPException(
            422,
            error_envelope("validation_error", "Request body is not valid JSON"),
        )
    if not isinstance(raw, dict):
        raise HTTPException(
            422, error_envelope("validation_error", "body must be a JSON object", {})
        )
    if "items" in raw:
        return await _create_meal_v2(raw, user, conn)
    try:
        body = MealCreate.model_validate(raw)
    except ValidationError as exc:
        # The global RequestValidationError handler never sees a manual
        # validate() — answer the IDENTICAL envelope here (same code, same
        # sanitised details; pinned by tests/test_meals.py + compat parity).
        raise validation_http(exc)
    # Every meal is attributed to the authenticated request user (B2).
    try:
        return await agg.create_meal(conn, user.id, body.model_dump())
    except agg.MealError as exc:
        raise _meal_error(exc)


async def _create_meal_v2(raw: dict, user: User, conn) -> dict:
    try:
        body = MealCreateV2.model_validate(raw)
    except ValidationError as exc:
        raise validation_http(exc)
    _lang, _market = await foods_domain.user_context(conn, user.id)
    try:
        return await agg.create_meal_v2(
            conn, user.id, body.model_dump(), lang=_lang
        )
    except agg.MealError as exc:
        raise _meal_error(exc)


@router.put("/meals/{meal_id}")
async def update_meal(
    meal_id: int,
    body: MealUpdate,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """PUT /meals/{id} — the v1 flat merge (installed clients). The item list
    resyncs to exactly one item derived from the merged flat record; on a
    multi-item meal this is the documented COLLAPSE (docs/STACK.md §4 compat
    matrix): the old edit sheet PUTs the whole record as it sees it."""
    try:
        meal = await agg.update_meal(
            conn, user.id, meal_id, body.model_dump(exclude_unset=True)
        )
    except agg.MealError as exc:
        raise _meal_error(exc)
    if meal is None:
        raise _meal_not_found()
    return meal


@router.delete("/meals/{meal_id}", status_code=204)
async def delete_meal(
    meal_id: int, user: User = Depends(current_user), conn=Depends(db_conn)
):
    if not await agg.delete_meal(conn, user.id, meal_id):
        raise _meal_not_found()
    return Response(status_code=204)
