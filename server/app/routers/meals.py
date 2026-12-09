from fastapi import APIRouter, Depends, HTTPException, Response

from .. import aggregate as agg
from ..config import get_settings
from ..deps import current_user, db_conn
from ..models import MealCreate, MealUpdate

router = APIRouter(dependencies=[Depends(current_user)])


def _valid_date(value: str, param: str = "date") -> str:
    try:
        agg.parse_date(value)
    except (TypeError, ValueError):
        raise HTTPException(
            status_code=400,
            detail={
                "code": "invalid_date",
                "message": f"{param} must be a real date in YYYY-MM-DD format",
            },
        )
    return value


@router.get("/meals")
async def list_meals(
    date: str | None = None,
    page: int = 1,
    limit: int = agg.DEFAULT_LIMIT,
    after: int | None = None,
    conn=Depends(db_conn),
):
    if date == "today":
        date = agg.today()
    return await agg.list_meals(conn, date=date, page=page, limit=limit, after=after)


# Registered before /meals/summary/{date} so the literal path is not shadowed.
@router.get("/meals/summary/weekly")
async def weekly_summary(
    end: str | None = None,
    days: int = 7,
    conn=Depends(db_conn),
):
    end = _valid_date(end or agg.today(), "end")
    return await agg.get_weekly_summary(conn, end, days)


@router.get("/meals/summary/{date}")
async def daily_summary(date: str, conn=Depends(db_conn)):
    return await agg.get_daily_summary(conn, _valid_date(date))


@router.get("/meals/{meal_id}")
async def get_meal(meal_id: int, conn=Depends(db_conn)):
    meal = await agg.get_meal(conn, meal_id)
    if meal is None:
        raise HTTPException(
            status_code=404, detail={"code": "not_found", "message": "Meal not found"}
        )
    return meal


@router.post("/meals", status_code=201)
async def create_meal(body: MealCreate, conn=Depends(db_conn)):
    # B1: every meal is attributed to the seeded admin user (see
    # agg.resolve_user_id); B2 switches this to the request's user.
    return await agg.create_meal(conn, body.model_dump(), get_settings())


@router.put("/meals/{meal_id}")
async def update_meal(meal_id: int, body: MealUpdate, conn=Depends(db_conn)):
    meal = await agg.update_meal(conn, meal_id, body.model_dump(exclude_unset=True))
    if meal is None:
        raise HTTPException(
            status_code=404, detail={"code": "not_found", "message": "Meal not found"}
        )
    return meal


@router.delete("/meals/{meal_id}", status_code=204)
async def delete_meal(meal_id: int, conn=Depends(db_conn)):
    if not await agg.delete_meal(conn, meal_id):
        raise HTTPException(
            status_code=404, detail={"code": "not_found", "message": "Meal not found"}
        )
    return Response(status_code=204)
