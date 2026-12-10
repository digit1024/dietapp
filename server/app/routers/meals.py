from fastapi import APIRouter, Depends, HTTPException, Response

from .. import aggregate as agg
from ..deps import current_user, db_conn
from ..models import MealCreate, MealUpdate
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
    # indistinguishable from a nonexistent one.
    return HTTPException(
        status_code=404,
        detail={"code": "not_found", "message": "Meal not found", "details": {}},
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


@router.get("/meals/{meal_id}")
async def get_meal(
    meal_id: int, user: User = Depends(current_user), conn=Depends(db_conn)
):
    meal = await agg.get_meal(conn, user.id, meal_id)
    if meal is None:
        raise _meal_not_found()
    return meal


@router.post("/meals", status_code=201)
async def create_meal(
    body: MealCreate, user: User = Depends(current_user), conn=Depends(db_conn)
):
    # Every meal is attributed to the authenticated request user (B2).
    return await agg.create_meal(conn, user.id, body.model_dump())


@router.put("/meals/{meal_id}")
async def update_meal(
    meal_id: int,
    body: MealUpdate,
    user: User = Depends(current_user),
    conn=Depends(db_conn),
):
    meal = await agg.update_meal(conn, user.id, meal_id, body.model_dump(exclude_unset=True))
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
