from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException, Query

from .. import aggregate as agg
from .. import foods
from ..deps import current_user, db_conn
from ..models import NulFreeText

router = APIRouter(dependencies=[Depends(current_user)])


@router.get("/foods/search")
async def search(
    q: Annotated[NulFreeText, Query(min_length=1)],
    # allow_inf_nan=False: the JSON/URL parsers turn `NaN`, `Infinity` and
    # `1e400` into non-finite floats, which would be bound straight into the
    # calorie predicate (see models.FiniteFloat for why that must not happen).
    min_calories: float | None = Query(
        default=None, alias="minCalories", allow_inf_nan=False
    ),
    max_calories: float | None = Query(
        default=None, alias="maxCalories", allow_inf_nan=False
    ),
    page: int = 1,
    limit: int = agg.DEFAULT_LIMIT,
    include_nutrients: bool = Query(default=False, alias="includeNutrients"),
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
    items = await foods.search_foods(
        conn, q, min_calories, max_calories, page, limit, include_nutrients
    )
    total = await foods.count_search(conn, q, min_calories, max_calories)
    return {
        "total": total,
        "items": items,
        "pagination": agg.offset_pagination_meta(page, limit, total),
    }


@router.get("/foods/{food_id}")
async def detail(
    food_id: int,
    include_nutrients: bool = Query(default=False, alias="includeNutrients"),
    conn=Depends(db_conn),
):
    food = await foods.get_food(conn, food_id, include_nutrients)
    if food is None:
        raise HTTPException(
            status_code=404, detail={"code": "not_found", "message": "Food not found"}
        )
    return food
