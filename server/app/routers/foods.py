from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Query, Response

from .. import aggregate as agg
from .. import foods
from .. import off_rules
from .. import templates
from ..config import get_settings
from ..deps import CUSTOM_FOOD_LIMITER, SCAN_MISS_LIMITER, current_user, db_conn
from ..models import CustomFoodIn, NulFreeText, OptionalQueryFloat, ScanMissIn
from ..users import User
from .errors import error_envelope, translate_food_error

router = APIRouter(dependencies=[Depends(current_user)])


@router.post("/foods", status_code=201)
async def create_food(
    body: CustomFoodIn,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """P6a custom food: the user's OWN product (source='custom',
    origin_data.created_by stamped). Visible only to its creator (the search/
    barcode/detail anti-join, docs/STACK.md §4); ranks after OFF hits in the
    creator's own market (popularity NULL → NULLS LAST). Rate-limited per
    user (POST /foods/scan-miss pattern — an authenticated flood is a write
    amplifier) and quota-bound (the template quota: per-user override else
    MAX_PRIVATE_RECIPES_DEFAULT). The response is the FULL enriched food wire
    row (search-item == detail-row rule)."""
    settings = get_settings()
    key = f"custom-food:{user.id}"
    if not CUSTOM_FOOD_LIMITER.allow(
        key, settings.custom_food_rate_max, settings.rate_limit_window_seconds
    ):
        raise HTTPException(
            status_code=429,
            detail=error_envelope("rate_limited", "Too many requests"),
            headers={
                "Cache-Control": "no-store",
                "Retry-After": str(
                    CUSTOM_FOOD_LIMITER.retry_after(
                        key, settings.rate_limit_window_seconds
                    )
                ),
            },
        )
    lang, _market = await foods.user_context(conn, user.id)
    try:
        return await foods.create_custom(
            conn, user.id, lang, body.model_dump(),
            default_limit=settings.max_custom_foods_default,
        )
    except foods.FoodError as exc:
        raise translate_food_error(exc)


@router.get("/foods/search")
async def search(
    q: Annotated[NulFreeText, Query(min_length=1)],
    # allow_inf_nan=False: the JSON/URL parsers turn `NaN`, `Infinity` and
    # `1e400` into non-finite floats, which would be bound straight into the
    # calorie predicate (see models.FiniteFloat for why that must not happen).
    # E (close-out): OptionalQueryFloat coerces `minCalories=` (empty value)
    # to None; non-numeric junk still 422s via the standard envelope.
    min_calories: Annotated[OptionalQueryFloat, Query(alias="minCalories")] = None,
    max_calories: Annotated[OptionalQueryFloat, Query(alias="maxCalories")] = None,
    page: int = 1,
    limit: int = agg.DEFAULT_LIMIT,
    include_nutrients: bool = Query(default=False, alias="includeNutrients"),
    # P6a history fusion: fold the composer's recall surfaces into the SAME
    # round trip (the plan's contract-freeze option). Absent/false keeps the
    # response EXACTLY the frozen search shape.
    include_history: bool = Query(default=False, alias="includeHistory"),
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    q = q.strip()
    if not q:
        raise HTTPException(
            status_code=400,
            detail={"code": "invalid_query", "message": "Search query (q) is required"},
        )
    if min_calories is not None and max_calories is not None and min_calories > max_calories:
        raise HTTPException(
            status_code=400,
            detail={
                "code": "invalid_range",
                "message": "minCalories cannot be greater than maxCalories",
            },
        )

    page, limit = agg.clamp_pagination(page, limit)
    items, total = await foods.search_page(
        conn, user.id, q, min_calories, max_calories, page, limit, include_nutrients
    )
    out = {
        "total": total,
        "items": items,
        "pagination": agg.offset_pagination_meta(page, limit, total),
    }
    if include_history:
        # Sections, per the frozen contract — P6c factored the composition
        # into ONE shared builder (templates.build_history_sections) so the
        # dedicated GET /foods/history can never drift shape from the fusion.
        _lang, folded, tokens = await foods.query_context(conn, user.id, q)
        out["history"] = await templates.build_history_sections(
            conn, user.id, folded=folded, tokens=tokens, name_query=q
        )
    return out


@router.get("/foods/history")
async def history(
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """P6c: the composer's recall sections WITHOUT a query.

    The includeHistory fusion only answers together with a `q`; the empty
    composer state (recent chips visible before the first keystroke) needed
    either a client cache or this endpoint. Same section shapes and ranking
    rules as the fusion minus the query tier (exact-match first), wider item
    cap (12). Pure recall of the CALLER's own 30-day data; nothing global.
    """
    return await templates.build_history_sections(
        conn, user.id, items_cap=agg.HISTORY_OPEN_ITEMS_CAP
    )


@router.get("/foods/barcode/{code}")
async def barcode(
    code: NulFreeText,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """Exact OFF barcode lookup (plan §6 P2). Malformed/scanner junk is a 400
    `invalid_barcode` (digits only, 8–14, N9 placeholder rule — the shared
    off_rules validator); a well-formed unknown code is a 404
    `unknown_barcode` whose details carry the normalized code, so the client's
    miss→prefill path (D2) can show what it scanned. A hit returns exactly the
    /foods/{id} enriched shape (incl. the `markets` hint — a 200-style code is
    ONE product; the client renders where it sells, the server never picks a
    "variant")."""
    normalized = off_rules.normalize_barcode(code)
    if normalized is None:
        raise HTTPException(
            status_code=400,
            detail=error_envelope(
                "invalid_barcode",
                "Barcode must be 8–14 digits (a real EAN/UPC/GTIN, not a"
                " placeholder)",
                {"code": code.strip()},
            ),
        )
    food = await foods.get_by_barcode(conn, normalized, user.id)
    if food is None:
        raise HTTPException(
            status_code=404,
            detail=error_envelope(
                "unknown_barcode", "No product for this barcode",
                {"code": normalized},
            ),
        )
    return food


@router.post("/foods/scan-miss", status_code=202)
async def scan_miss(
    body: ScanMissIn,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """N2 capture: a scanned code the client could not resolve. The market is
    derived from the caller's language (D4); NO user linkage is stored — the
    row is (code, derived_market, created_at) and only the admin aggregate
    ever reads it. The shared off_rules validator (digits, 8–14, N9 junk rule)
    rejects placeholder garbage as a standard 422. Rate-limited per user (an
    authenticated flood would be a silent write amplifier). 202 + bare {}:
    the capture is fire-and-forget for the client's journey (D2: the miss
    screen lands a logged meal regardless of whether this POST made it)."""
    settings = get_settings()
    miss_key = f"scan-miss:{user.id}"
    if not SCAN_MISS_LIMITER.allow(
        miss_key,
        settings.scan_miss_rate_max,
        settings.rate_limit_window_seconds,
    ):
        # P2 close-out: Retry-After is DERIVED (seconds until the oldest hit
        # leaves the window) instead of the pre-P2 constant 60, which
        # under-promised on a RATE_LIMIT_WINDOW_SECONDS=900 budget. The
        # login/global middleware keeps its documented constant behaviour.
        raise HTTPException(
            status_code=429,
            detail=error_envelope("rate_limited", "Too many requests"),
            headers={
                "Cache-Control": "no-store",
                "Retry-After": str(
                    SCAN_MISS_LIMITER.retry_after(
                        miss_key, settings.rate_limit_window_seconds
                    )
                ),
            },
        )
    code = off_rules.normalize_barcode(body.code)
    if code is None:
        # Body-field violation → the standard validation_error code (the
        # barcode PATH param answers its own 400 invalid_barcode instead).
        raise HTTPException(
            status_code=422,
            detail=error_envelope(
                "validation_error",
                "code must be 8–14 digits (a real EAN/UPC/GTIN, not a"
                " placeholder)",
                {"field": "code"},
            ),
        )
    _lang, market = await foods.user_context(conn, user.id)
    await foods.record_scan_miss(conn, code, market)
    return {}


@router.get("/foods/meta")
async def meta(
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """P3 data-vintage read for the template-hint chip and the About attribution
    line: {import_batch, product_count, loaded_at} of the newest SWAPPED
    import_run, all-null before the first import. Registered BEFORE
    /foods/{food_id}: the static path must win over the dynamic one."""
    return await foods.get_meta(conn)


@router.get("/foods/{food_id}")
async def detail(
    food_id: int,
    include_nutrients: bool = Query(default=False, alias="includeNutrients"),
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    food = await foods.get_food(conn, food_id, user.id, include_nutrients)
    if food is None:
        raise HTTPException(
            status_code=404, detail={"code": "not_found", "message": "Food not found"}
        )
    return food


@router.delete("/foods/{food_id}", status_code=204)
async def delete_food(
    food_id: int,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    """P7d — the creator retires their OWN custom food (docs/STACK.md §4
    'custom-food deletion'). 404 for anything not a stamped custom row owned
    by the caller (catalog, foreign, unstamped legacy, absent — one shape,
    existence never confirmed); 409 `food_in_use` naming the blocking
    template ids when a My Meal still references it; 204 otherwise. Logged
    meal lines SURVIVE: meal_items.food_id is ON DELETE SET NULL and history
    reads the frozen label + snapshot (the account-delete semantics, P6c).
    Write-side rate limiting shares the POST /foods bucket."""
    settings = get_settings()
    key = f"custom-food:{user.id}"
    if not CUSTOM_FOOD_LIMITER.allow(
        key, settings.custom_food_rate_max, settings.rate_limit_window_seconds
    ):
        raise HTTPException(
            status_code=429,
            detail=error_envelope("rate_limited", "Too many requests"),
            headers={
                "Cache-Control": "no-store",
                "Retry-After": str(
                    CUSTOM_FOOD_LIMITER.retry_after(
                        key, settings.rate_limit_window_seconds
                    )
                ),
            },
        )
    try:
        await foods.delete_custom(conn, user.id, food_id)
    except foods.FoodError as exc:
        raise translate_food_error(exc)
    return Response(status_code=204)
