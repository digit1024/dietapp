from fastapi import APIRouter, Depends, HTTPException, Response

from .. import aggregate as agg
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
def list_meals(
    date: str | None = None,
    page: int = 1,
    limit: int = agg.DEFAULT_LIMIT,
    after: int | None = None,
    conn=Depends(db_conn),
):
    if date == "today":
        date = agg.today()
    return agg.list_meals(conn, date=date, page=page, limit=limit, after=after)


# Registered before /meals/summary/{date} so the literal path is not shadowed.
@router.get("/meals/summary/weekly")
def weekly_summary(
    end: str | None = None,
    days: int = 7,
    conn=Depends(db_conn),
):
    end = _valid_date(end or agg.today(), "end")
    return agg.get_weekly_summary(conn, end, days)


@router.get("/meals/summary/{date}")
def daily_summary(date: str, conn=Depends(db_conn)):
    return agg.get_daily_summary(conn, _valid_date(date))


@router.get("/meals/{meal_id}")
def get_meal(meal_id: int, conn=Depends(db_conn)):
    meal = agg.get_meal(conn, meal_id)
    if meal is None:
        raise HTTPException(
            status_code=404, detail={"code": "not_found", "message": "Meal not found"}
        )
    return meal


@router.post("/meals", status_code=201)
def create_meal(body: MealCreate, conn=Depends(db_conn)):
    return agg.create_meal(conn, body.model_dump())


@router.put("/meals/{meal_id}")
def update_meal(meal_id: int, body: MealUpdate, conn=Depends(db_conn)):
    meal = agg.update_meal(conn, meal_id, body.model_dump(exclude_unset=True))
    if meal is None:
        raise HTTPException(
            status_code=404, detail={"code": "not_found", "message": "Meal not found"}
        )
    return meal


@router.delete("/meals/{meal_id}", status_code=204)
def delete_meal(meal_id: int, conn=Depends(db_conn)):
    if not agg.delete_meal(conn, meal_id):
        raise HTTPException(
            status_code=404, detail={"code": "not_found", "message": "Meal not found"}
        )
    return Response(status_code=204)
