from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Query

from .. import aggregate as agg
from .. import foods
from .. import off_rules
from ..config import get_settings
from ..deps import SCAN_MISS_LIMITER, current_user, db_conn
from ..models import NulFreeText, OptionalQueryFloat, ScanMissIn
from ..users import User
from .errors import error_envelope

router = APIRouter(dependencies=[Depends(current_user)])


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
    return {
        "total": total,
        "items": items,
        "pagination": agg.offset_pagination_meta(page, limit, total),
    }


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
    """P3 data-vintage read for the recipe-hint chip and the About attribution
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
