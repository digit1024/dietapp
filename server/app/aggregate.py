"""Meals domain — pure business logic.

Every function here takes an open sqlite connection plus plain values and
returns plain dicts/lists. Nothing in this module imports FastAPI or pydantic;
routers do the HTTP translation. Business functions accept `data` as a dict so
the pydantic schemas stay an HTTP-boundary concern.
"""

import math
from datetime import date, datetime, timedelta, timezone

# Meal type is NOT stored — it is derived from `time` at read time, exactly as
# the Express backend did. Bands are half-open on the hour, inclusive of the
# whole hour (06:00-10:59 is breakfast).
MEAL_TYPE_BANDS = (
    (6, 11, "breakfast"),
    (11, 14, "lunch"),
    (14, 17, "snack"),
    (17, 21, "dinner"),
)
MEAL_TYPE_OTHER = "other"  # 21:00-05:59

DEFAULT_LIMIT = 20
MAX_LIMIT = 100

MIN_WEEKLY_DAYS = 1
MAX_WEEKLY_DAYS = 31

# Whitelist of writable columns. Update statements build their SET clause from
# this tuple only, so a caller-supplied key can never become an identifier.
MEAL_COLUMNS = (
    "date",
    "time",
    "meal_name",
    "quantity",
    "unit",
    "calories",
    "protein",
    "carbs",
    "fat",
    "fiber",
    "sugar",
    "notes",
)

SUM_COLUMNS = ("calories", "protein", "carbs", "fat", "fiber", "sugar")


def now_utc() -> datetime:
    return datetime.now(timezone.utc)


def iso(dt: datetime) -> str:
    return dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S")


def today() -> str:
    return _date_str(now_utc())


def _date_str(d) -> str:
    return d.strftime("%Y-%m-%d")


def parse_date(value: str) -> date:
    """Strict YYYY-MM-DD -> date. Raises ValueError on anything else, including
    a well-formed but non-existent date such as 2024-02-30."""
    return datetime.strptime(value, "%Y-%m-%d").date()


def meal_type_for_time(time_str: str | None) -> str:
    try:
        hour = int(str(time_str).split(":")[0])
    except (ValueError, IndexError):
        return MEAL_TYPE_OTHER
    for start, end, label in MEAL_TYPE_BANDS:
        if start <= hour < end:
            return label
    return MEAL_TYPE_OTHER


def _meal_dict(row) -> dict:
    meal = dict(row)
    meal["meal_type"] = meal_type_for_time(meal.get("time"))
    return meal


def _round(value) -> float:
    return round(value or 0.0, 2)


def create_meal(conn, data: dict, now=None) -> dict:
    now = now or now_utc()
    created_at = iso(now)
    values = [data.get(col) for col in MEAL_COLUMNS]
    cur = conn.execute(
        "INSERT INTO meals (date, time, meal_name, quantity, unit, calories, protein, carbs,"
        " fat, fiber, sugar, notes, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
        values + [created_at],
    )
    conn.commit()
    row = conn.execute("SELECT * FROM meals WHERE id = ?", (cur.lastrowid,)).fetchone()
    return _meal_dict(row)


def get_meal(conn, meal_id: int) -> dict | None:
    row = conn.execute("SELECT * FROM meals WHERE id = ?", (meal_id,)).fetchone()
    return _meal_dict(row) if row else None


def update_meal(conn, meal_id: int, data: dict) -> dict | None:
    if get_meal(conn, meal_id) is None:
        return None
    fields = [col for col in MEAL_COLUMNS if col in data]
    if fields:
        assignments = ", ".join(f"{col} = ?" for col in fields)
        conn.execute(
            f"UPDATE meals SET {assignments} WHERE id = ?",
            [data[col] for col in fields] + [meal_id],
        )
        conn.commit()
    return get_meal(conn, meal_id)


def delete_meal(conn, meal_id: int) -> bool:
    cur = conn.execute("DELETE FROM meals WHERE id = ?", (meal_id,))
    conn.commit()
    return cur.rowcount > 0


def clamp_pagination(page, limit):
    page = max(1, int(page or 1))
    limit = min(MAX_LIMIT, max(1, int(limit or DEFAULT_LIMIT)))
    return page, limit


def offset_pagination_meta(page: int, limit: int, total: int) -> dict:
    total_pages = math.ceil(total / limit) if limit else 0
    return {
        "page": page,
        "limit": limit,
        "total": total,
        "total_pages": total_pages,
        "has_next": page < total_pages,
        "has_prev": page > 1,
    }


def list_meals(conn, date: str | None = None, page: int = 1, limit: int = DEFAULT_LIMIT,
               after: int | None = None) -> dict:
    """Paged meal list, newest date first and chronological within a date.

    `after` is a cursor (id > after) layered on top of offset paging. `total`
    reflects the date filter only, not the cursor — matching the Express
    backend, which counted the whole filtered set.
    """
    page, limit = clamp_pagination(page, limit)

    where = []
    params = []
    if date:
        where.append("date = ?")
        params.append(date)
    if after is not None:
        where.append("id > ?")
        params.append(after)
    clause = ("WHERE " + " AND ".join(where)) if where else ""

    total = conn.execute(f"SELECT COUNT(*) c FROM meals {clause}", params).fetchone()["c"]
    rows = conn.execute(
        f"SELECT * FROM meals {clause} ORDER BY date DESC, time ASC LIMIT ? OFFSET ?",
        params + [limit, (page - 1) * limit],
    ).fetchall()

    return {
        "total": total,
        "items": [_meal_dict(r) for r in rows],
        "pagination": offset_pagination_meta(page, limit, total),
    }


def _sums_select(prefix: str = "") -> str:
    return ", ".join(
        f"COALESCE(SUM({prefix}{col}), 0) AS total_{col}" for col in SUM_COLUMNS
    )


def _sums_from_row(row) -> dict:
    # fiber/sugar were documented by the old Swagger spec but never totalled by
    # the JS reduce; they are included here because the columns exist.
    return {f"total_{col}": _round(row[f"total_{col}"]) for col in SUM_COLUMNS}


def get_daily_summary(conn, date: str) -> dict:
    totals = conn.execute(
        f"SELECT COUNT(*) AS meal_count, {_sums_select()} FROM meals WHERE date = ?",
        (date,),
    ).fetchone()
    meals = conn.execute(
        "SELECT * FROM meals WHERE date = ? ORDER BY time ASC", (date,)
    ).fetchall()
    return {
        "date": date,
        "meal_count": totals["meal_count"],
        **_sums_from_row(totals),
        "meals": [_meal_dict(m) for m in meals],
    }


def get_weekly_summary(conn, end_date: str, days: int = 7) -> dict:
    """Daily totals for the `days` ending on `end_date` (inclusive).

    One grouped query over the whole range instead of the Express backend's
    one query per day (N+1); days with no meals are filled with zeros.
    """
    # A falsy `days` falls back to the 7-day default before clamping, matching
    # the Express backend (`parseInt(days) || 7`).
    days = min(MAX_WEEKLY_DAYS, max(MIN_WEEKLY_DAYS, int(days or 7)))
    end = parse_date(end_date)
    start = end - timedelta(days=days - 1)

    rows = conn.execute(
        f"SELECT date, COUNT(*) AS meal_count, {_sums_select()} FROM meals"
        " WHERE date BETWEEN ? AND ? GROUP BY date",
        (_date_str(start), _date_str(end)),
    ).fetchall()
    by_date = {r["date"]: r for r in rows}

    empty = {f"total_{col}": 0.0 for col in SUM_COLUMNS}
    summaries = []
    for offset in range(days):
        d = _date_str(start + timedelta(days=offset))
        row = by_date.get(d)
        totals = _sums_from_row(row) if row else dict(empty)
        summaries.append({
            "date": d,
            "meal_count": row["meal_count"] if row else 0,
            **totals,
        })

    totals = {
        col: sum(s[f"total_{col}"] for s in summaries) for col in SUM_COLUMNS
    }
    return {
        "end_date": end_date,
        "days": days,
        "summaries": summaries,
        "averages": {col: _round(totals[col] / days) for col in SUM_COLUMNS},
    }
