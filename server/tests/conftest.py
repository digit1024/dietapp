import json
import os
import pathlib
import sys

import pytest

SERVER = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SERVER))

# Environment must be set before any app module is imported, because
# get_settings() is lru_cached on first use.
os.environ["SQLITE_PATH"] = str(SERVER / "data" / "test.db")
os.environ["STATIC_DIR"] = str(SERVER / "static")
os.environ["JWT_SECRET"] = "test-secret-0123456789abcdef-0123456789abcdef"
os.environ["JWT_ALG"] = "HS256"
os.environ["JWT_TTL_SECONDS"] = "604800"
os.environ["ADMIN_USER"] = "admin"
os.environ["ADMIN_PASSWORD"] = "test-admin-pass"
os.environ["ADMIN_PASSWORD_HASH"] = ""
# The Express suite relaxed the global limiter under NODE_ENV=test; same here,
# so only the login limiter (tested explicitly) can trip during a run.
os.environ["RATE_LIMIT_MAX"] = "100000"
os.environ["RATE_LIMIT_WINDOW_SECONDS"] = "900"
os.environ["LOGIN_RATE_LIMIT_MAX"] = "5"
os.environ["CORS_ORIGINS"] = ""

from app.config import get_settings  # noqa: E402

get_settings.cache_clear()

from app.db import get_conn, init_db  # noqa: E402
from app.deps import reset_rate_limits  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from app.main import app  # noqa: E402

ADMIN_USER = os.environ["ADMIN_USER"]
ADMIN_PASSWORD = os.environ["ADMIN_PASSWORD"]

FOOD_COLUMNS = (
    "fdc_id",
    "ndb_number",
    "description",
    "food_class",
    "food_category",
    "scientific_name",
    "calories",
    "protein",
    "carbs",
    "fat",
    "all_nutrients",
    "food_portions",
    "nutrient_conversion_factors",
    "data_type",
    "publication_date",
    "is_historical_reference",
)
JSON_COLUMNS = ("all_nutrients", "food_portions", "nutrient_conversion_factors")


@pytest.fixture
def client():
    p = pathlib.Path(os.environ["SQLITE_PATH"])
    if p.exists():
        p.unlink()
    reset_rate_limits()
    init_db()
    with TestClient(app) as c:
        yield c


@pytest.fixture
def auth(client):
    r = client.post(
        "/api/v1/login", json={"username": ADMIN_USER, "password": ADMIN_PASSWORD}
    )
    assert r.status_code == 200, r.text
    return {"Authorization": "Bearer " + r.json()["access_token"]}


def sample_meal(**overrides):
    """A valid meal payload in the canonical snake_case shape."""
    meal = {
        "date": "2024-01-15",
        "time": "12:30",
        "meal_name": "Test Meal",
        "quantity": 1,
        "unit": "serving",
        "calories": 400,
        "protein": 30,
        "carbs": 50,
        "fat": 10,
    }
    meal.update(overrides)
    return meal


def seed_meals(meals):
    """Insert meals straight through the domain layer. Returns the created dicts."""
    from app import aggregate

    conn = get_conn()
    try:
        return [aggregate.create_meal(conn, m) for m in meals]
    finally:
        conn.close()


def seed_foods(rows):
    """Insert foods and mirror them into foods_fts. Returns the generated ids.

    JSON columns accept either Python objects (encoded here) or raw strings,
    which is how the double-encoded fixtures are produced.
    """
    conn = get_conn()
    try:
        ids = []
        for row in rows:
            values = []
            for col in FOOD_COLUMNS:
                value = row.get(col)
                if col in JSON_COLUMNS and value is not None and not isinstance(value, str):
                    value = json.dumps(value)
                values.append(value)
            cur = conn.execute(
                f"INSERT INTO foods ({', '.join(FOOD_COLUMNS)})"
                f" VALUES ({', '.join('?' for _ in FOOD_COLUMNS)})",
                values,
            )
            food_id = cur.lastrowid
            conn.execute(
                "INSERT OR REPLACE INTO foods_fts"
                " (rowid, description, food_category, scientific_name) VALUES (?,?,?,?)",
                (
                    food_id,
                    row.get("description") or "",
                    row.get("food_category") or "",
                    row.get("scientific_name") or "",
                ),
            )
            ids.append(food_id)
        conn.commit()
        return ids
    finally:
        conn.close()
