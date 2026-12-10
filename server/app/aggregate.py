"""Meals domain — pure business logic (async, psycopg3 over Postgres).

Every function here takes an open async connection plus plain values and
returns plain dicts/lists/scalars. Nothing in this module imports FastAPI or
pydantic; routers do the HTTP translation. Business functions accept `data` as
a dict so the pydantic schemas stay an HTTP-boundary concern.

Temporal columns are real Postgres types (date/time/timestamptz); the wire
contract is unchanged — `_meal_dict` serialises them back to the exact strings
the sqlite TEXT columns used to produce.
"""

import math
from datetime import date as date_type
from datetime import datetime, time as time_type, timedelta, timezone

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

# Upper bound for `page`. Every paged query computes OFFSET as
# (page - 1) * limit, and an unbounded Python int overflows Postgres' bigint
# there — a NumericValueOutOfRange 500 instead of an empty page. One million
# pages of the maximum limit is 100M rows deep, far past any real collection,
# and clamping (rather than rejecting) matches how `limit` and `days` already
# behave on this API. clamp_pagination is the single funnel every paged
# endpoint goes through, so bounding it here bounds all of them.
MAX_PAGE = 1_000_000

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

# Per-row ceiling applied INSIDE the SQL aggregate. Input bounds (models) keep
# new meals small, but pre-existing rows may hold a finite-but-huge value (or a
# NaN/Infinity predating FiniteFloat) that overflows `sum(double precision)` and
# turns every later summary into a 500. Clamping each term here keeps the sum
# finite even then; the cap is far above any real daily/weekly aggregate yet
# tiny relative to float max, so no realistic row count can overflow the total.
# Postgres orders NaN above every number and Infinity above that, so both hit
# the `> cap` arm; NULL falls through to 0.
SUM_CAP = 1e15


def now_utc() -> datetime:
    return datetime.now(timezone.utc)


def iso(dt: datetime) -> str:
    return dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S")


def today() -> str:
    return _date_str(now_utc())


def _date_str(d) -> str:
    return d.strftime("%Y-%m-%d")


def parse_date(value: str) -> date_type:
    """Strict YYYY-MM-DD -> date. Raises ValueError on anything else, including
    a well-formed but non-existent date such as 2024-02-30."""
    return datetime.strptime(value, "%Y-%m-%d").date()


def parse_time(value: str) -> time_type:
    """Strict HH:MM -> time (the API never accepts seconds)."""
    return datetime.strptime(value, "%H:%M").time()


def _coerce(col: str, value):
    """Bound-parameter adaptation for the temporal columns: send real
    date/time objects so Postgres never has to guess a text cast."""
    if value is None:
        return None
    if col == "date" and isinstance(value, str):
        return parse_date(value)
    if col == "time" and isinstance(value, str):
        return parse_time(value)
    return value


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
    """Row -> wire dict. `user_id` stays internal (not part of the API
    contract), `meal_type` is derived, and temporal values are serialised
    exactly as the sqlite TEXT contract did."""
    meal = dict(row)
    meal.pop("user_id", None)
    if isinstance(meal.get("date"), date_type):
        meal["date"] = meal["date"].strftime("%Y-%m-%d")
    if isinstance(meal.get("time"), time_type):
        meal["time"] = meal["time"].strftime("%H:%M")
    if isinstance(meal.get("created_at"), datetime):
        meal["created_at"] = iso(meal["created_at"])
    meal["meal_type"] = meal_type_for_time(meal.get("time"))
    return meal


def _round(value) -> float:
    """Round an aggregate to 2dp, never emitting a non-finite number.

    ``SUM_CAP`` already keeps the SQL total finite, but this is the last line of
    defence: ``JSONResponse`` renders with ``allow_nan=False``, so one inf/nan
    reaching here would 500 every summary for that user. A non-finite value
    degrades to a finite endpoint instead.
    """
    try:
        number = float(value or 0.0)
    except (TypeError, ValueError):
        return 0.0
    if not math.isfinite(number):
        return SUM_CAP if number > 0 else 0.0
    return round(number, 2)


# TENANCY RULE (B2): every function below takes the authenticated requester's
# `user_id` and EVERY query filters by it — reads, writes, and deletes. A meal
# belonging to another user is indistinguishable from a nonexistent one: the
# function returns None/empty and the router answers 404 (never 403, which
# would leak the record's existence). `user_id` sits directly after `conn` in
# every signature so a missing scope argument is a loud TypeError, not a
# silent cross-tenant leak. There is no "any user" variant, and admins get no
# privileged path: an admin calling these sees exactly their own meals.


async def create_meal(conn, user_id: int, data: dict, now=None) -> dict:
    now = now or now_utc()
    values = [_coerce(col, data.get(col)) for col in MEAL_COLUMNS]
    cur = await conn.execute(
        "INSERT INTO meals (user_id, date, time, meal_name, quantity, unit, calories, protein,"
        " carbs, fat, fiber, sugar, notes, created_at)"
        " VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s) RETURNING *",
        [user_id] + values + [now],
    )
    return _meal_dict(await cur.fetchone())


async def get_meal(conn, user_id: int, meal_id: int) -> dict | None:
    cur = await conn.execute(
        "SELECT * FROM meals WHERE id = %s AND user_id = %s", (meal_id, user_id)
    )
    row = await cur.fetchone()
    return _meal_dict(row) if row else None


async def update_meal(conn, user_id: int, meal_id: int, data: dict) -> dict | None:
    if await get_meal(conn, user_id, meal_id) is None:
        return None
    fields = [col for col in MEAL_COLUMNS if col in data]
    if fields:
        assignments = ", ".join(f"{col} = %s" for col in fields)
        await conn.execute(
            f"UPDATE meals SET {assignments} WHERE id = %s AND user_id = %s",
            [_coerce(col, data[col]) for col in fields] + [meal_id, user_id],
        )
    return await get_meal(conn, user_id, meal_id)


async def delete_meal(conn, user_id: int, meal_id: int) -> bool:
    cur = await conn.execute(
        "DELETE FROM meals WHERE id = %s AND user_id = %s", (meal_id, user_id)
    )
    return cur.rowcount > 0


def clamp_pagination(page, limit):
    page = min(MAX_PAGE, max(1, int(page or 1)))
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


async def list_meals(conn, user_id: int, date: str | None = None, page: int = 1,
                     limit: int = DEFAULT_LIMIT, after: int | None = None) -> dict:
    """Paged meal list for ONE user, newest date first and chronological
    within a date.

    `after` is a cursor (id > after) layered on top of offset paging. `total`
    reflects the user + date filter only, not the cursor — matching the
    Express backend, which counted the whole filtered set.
    """
    page, limit = clamp_pagination(page, limit)

    # The tenancy filter is unconditional and always the first predicate.
    where = ["user_id = %s"]
    params: list = [user_id]
    if date:
        # An unparseable filter matched nothing when the column was TEXT; a
        # NULL bind parameter reproduces that instead of raising a cast error.
        where.append("date = %s")
        try:
            params.append(parse_date(date))
        except ValueError:
            params.append(None)
    if after is not None:
        where.append("id > %s")
        params.append(after)
    clause = "WHERE " + " AND ".join(where)

    cur = await conn.execute(f"SELECT COUNT(*) AS c FROM meals {clause}", params)
    total = (await cur.fetchone())["c"]
    cur = await conn.execute(
        f"SELECT * FROM meals {clause} ORDER BY date DESC, time ASC LIMIT %s OFFSET %s",
        params + [limit, (page - 1) * limit],
    )
    rows = await cur.fetchall()

    return {
        "total": total,
        "items": [_meal_dict(r) for r in rows],
        "pagination": offset_pagination_meta(page, limit, total),
    }


def _sums_select(prefix: str = "") -> str:
    def guarded(col: str) -> str:
        expr = f"{prefix}{col}"
        return (
            f"COALESCE(SUM(CASE WHEN {expr} > {SUM_CAP} THEN {SUM_CAP}"
            f" WHEN {expr} < 0 THEN 0 ELSE COALESCE({expr}, 0) END), 0)"
            f" AS total_{col}"
        )

    return ", ".join(guarded(col) for col in SUM_COLUMNS)


def _sums_from_row(row) -> dict:
    # fiber/sugar were documented by the old Swagger spec but never totalled by
    # the JS reduce; they are included here because the columns exist.
    return {f"total_{col}": _round(row[f"total_{col}"]) for col in SUM_COLUMNS}


async def get_daily_summary(conn, user_id: int, date: str) -> dict:
    d = parse_date(date)
    cur = await conn.execute(
        f"SELECT COUNT(*) AS meal_count, {_sums_select()} FROM meals"
        " WHERE user_id = %s AND date = %s",
        (user_id, d),
    )
    totals = await cur.fetchone()
    cur = await conn.execute(
        "SELECT * FROM meals WHERE user_id = %s AND date = %s ORDER BY time ASC",
        (user_id, d),
    )
    meals = await cur.fetchall()
    return {
        "date": date,
        "meal_count": totals["meal_count"],
        **_sums_from_row(totals),
        "meals": [_meal_dict(m) for m in meals],
    }


async def get_weekly_summary(conn, user_id: int, end_date: str, days: int = 7) -> dict:
    """Daily totals for the `days` ending on `end_date` (inclusive), for ONE
    user.

    One grouped query over the whole range instead of the Express backend's
    one query per day (N+1); days with no meals are filled with zeros.
    """
    # A falsy `days` falls back to the 7-day default before clamping, matching
    # the Express backend (`parseInt(days) || 7`).
    days = min(MAX_WEEKLY_DAYS, max(MIN_WEEKLY_DAYS, int(days or 7)))
    end = parse_date(end_date)
    start = end - timedelta(days=days - 1)

    cur = await conn.execute(
        f"SELECT date, COUNT(*) AS meal_count, {_sums_select()} FROM meals"
        " WHERE user_id = %s AND date BETWEEN %s AND %s GROUP BY date",
        (user_id, start, end),
    )
    rows = await cur.fetchall()
    by_date = {r["date"]: r for r in rows}  # keyed by datetime.date

    empty = {f"total_{col}": 0.0 for col in SUM_COLUMNS}
    summaries = []
    for offset in range(days):
        d = start + timedelta(days=offset)
        row = by_date.get(d)
        totals = _sums_from_row(row) if row else dict(empty)
        summaries.append({
            "date": _date_str(d),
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
