"""Pytest harness for the Postgres-backed server.

Test isolation strategy (see docs/STACK.md §9):

* The suite runs against a **dedicated test database** — the `DATABASE_URL`
  database name suffixed with `_test` (override with `TEST_DATABASE_URL`). It
  never touches the dev/prod database; it is created once per session if
  missing, so runs are repeatable with no manual cleanup.
* The schema is migrated once per session through the app's own
  `run_migrations()` — the same code path production startup uses.
* Every test starts from a clean slate: `TRUNCATE ... RESTART IDENTITY
  CASCADE` before the app lifespan re-seeds the admin user, so tests cannot
  see each other's rows and identity sequences restart like the old
  fresh-sqlite-file-per-test harness did.
* Seeding helpers use **sync** psycopg (same package as the async pool) with
  the pool's search_path, so the inherited suite stays plain sync test
  functions; only genuinely concurrent tests drive the async ASGI app.

A reachable Postgres is now a test prerequisite: `docker compose up -d db`
from the repo root provides one (see docs/DEPLOY.md).
"""

import json
import os
import pathlib
import sys
from urllib.parse import urlsplit, urlunsplit

import pytest

SERVER = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SERVER))


def _with_dbname(url: str, dbname: str) -> str:
    parts = urlsplit(url)
    return urlunsplit(parts._replace(path=f"/{dbname}"))


def _dbname_of(url: str) -> str:
    return urlsplit(url).path.lstrip("/") or "postgres"


# Environment must be set before any app module is imported, because
# get_settings() is lru_cached on first use.
DEFAULT_DEV_URL = "postgresql://dietapp:secret@localhost:5432/dietapp"
# `or` (not a get() default): an empty DATABASE_URL= line in a sourced .env
# must fall back, not produce a DSN without a host.
DEV_DATABASE_URL = os.environ.get("DATABASE_URL") or DEFAULT_DEV_URL
TEST_DATABASE_URL = os.environ.get("TEST_DATABASE_URL") or (
    _with_dbname(DEV_DATABASE_URL, _dbname_of(DEV_DATABASE_URL) + "_test")
)
os.environ["DATABASE_URL"] = TEST_DATABASE_URL
os.environ["STATIC_DIR"] = str(SERVER / "static")
os.environ["JWT_SECRET"] = "test-secret-0123456789abcdef-0123456789abcdef"
os.environ["JWT_ALG"] = "HS256"
os.environ["JWT_TTL_SECONDS"] = "604800"
os.environ["ADMIN_USER"] = "admin"
os.environ["ADMIN_PASSWORD"] = "test-admin-pass"
# Precomputed once per session: keeps the 240k-iteration PBKDF2 off the
# per-test admin seeding path (behaviour is identical — same password).
os.environ.setdefault("ADMIN_PASSWORD_HASH", "")
# The Express suite relaxed the global limiter under NODE_ENV=test; same here,
# so only the login limiter (tested explicitly) can trip during a run.
os.environ["RATE_LIMIT_MAX"] = "100000"
os.environ["RATE_LIMIT_WINDOW_SECONDS"] = "900"
os.environ["LOGIN_RATE_LIMIT_MAX"] = "5"
# Equal to the per-IP login budget so the inherited per-IP tests keep tripping
# the IP limiter first; the per-username throttle is tested explicitly with
# multiple client addresses (see test_auth.py).
os.environ["LOGIN_FAIL_THROTTLE_MAX"] = "5"
# Registration is flag-gated and OFF by default; test_registration.py flips a
# settings copy on to exercise the enabled path.
os.environ["REGISTRATION_ENABLED"] = "false"
os.environ["CORS_ORIGINS"] = ""
# PAT minting is throttled per user in production; relax it for the suite so a
# test exercising the active-token cap is not rate-limited first. The throttle
# itself is tested explicitly with a patched settings object.
os.environ["PAT_CREATE_RATE_MAX"] = "100000"
# Small pool: proves request queuing works in the concurrency tests.
os.environ["DB_POOL_MIN_SIZE"] = "1"
os.environ["DB_POOL_MAX_SIZE"] = "4"

import psycopg  # noqa: E402
from psycopg import sql as pg_sql  # noqa: E402
from psycopg.rows import dict_row  # noqa: E402
from psycopg.types.json import Jsonb  # noqa: E402

from app.config import get_settings  # noqa: E402

get_settings.cache_clear()

if not os.environ["ADMIN_PASSWORD_HASH"]:
    from app.security import hash_password

    os.environ["ADMIN_PASSWORD_HASH"] = hash_password(os.environ["ADMIN_PASSWORD"])
    get_settings.cache_clear()

from app.db import run_migrations  # noqa: E402
from app.deps import reset_rate_limits  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from app.main import app  # noqa: E402

ADMIN_USER = os.environ["ADMIN_USER"]
ADMIN_PASSWORD = os.environ["ADMIN_PASSWORD"]
DB_SCHEMA = get_settings().db_schema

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


@pytest.fixture(scope="session", autouse=True)
def _provision_database():
    """Create the test database (once) and migrate it to head (once)."""
    dbname = _dbname_of(TEST_DATABASE_URL)
    admin_url = _with_dbname(TEST_DATABASE_URL, "postgres")
    try:
        with psycopg.connect(admin_url, autocommit=True, connect_timeout=10) as conn:
            exists = conn.execute(
                "SELECT 1 FROM pg_database WHERE datname = %s", (dbname,)
            ).fetchone()
            if not exists:
                conn.execute(pg_sql.SQL("CREATE DATABASE {}").format(pg_sql.Identifier(dbname)))
    except psycopg.OperationalError as exc:
        raise RuntimeError(
            f"Tests need a reachable Postgres for {TEST_DATABASE_URL!r}: {exc}.\n"
            "Start one with `docker compose up -d db` (repo root) or point "
            "TEST_DATABASE_URL at an existing server."
        ) from exc
    run_migrations(get_settings())
    yield


@pytest.fixture
def anyio_backend():
    return "asyncio"


def sync_conn() -> psycopg.Connection:
    """Sync connection pinned to the app schema, mirroring the pool's
    search_path. Usable as a context manager (closes on exit)."""
    conn = psycopg.connect(TEST_DATABASE_URL, autocommit=True, row_factory=dict_row)
    conn.execute(
        pg_sql.SQL("SET search_path TO {}, public").format(pg_sql.Identifier(DB_SCHEMA))
    )
    return conn


def reset_db() -> None:
    with sync_conn() as conn:
        conn.execute(
            "TRUNCATE users, meals, foods, user_settings, admin_audit_log,"
            " recipes, recipe_ingredients, personal_access_tokens, user_profile"
            " RESTART IDENTITY CASCADE"
        )


def admin_id(conn) -> int:
    row = conn.execute("SELECT id FROM users WHERE username = %s", (ADMIN_USER,)).fetchone()
    assert row is not None, "admin user missing — use the `client` fixture first"
    return row["id"]


def user_id_of(conn, username: str) -> int:
    row = conn.execute("SELECT id FROM users WHERE username = %s", (username,)).fetchone()
    assert row is not None, f"no user named {username!r}"
    return row["id"]


DEFAULT_USER_PASSWORD = "user-pass-123"


def create_user(username: str, password: str = DEFAULT_USER_PASSWORD, *,
                role: str = "user", status: str = "active", email: str | None = None) -> int:
    """Insert an account (+ its settings row) directly and return its id.

    Bypasses the API on purpose: tenancy/isolation tests must be able to set
    up ANY account state (pending, suspended, second admin) without depending
    on the endpoints under test. Passwords are hashed with the app's own
    security module — never a second scheme.
    """
    from app.security import hash_password

    with sync_conn() as conn:
        row = conn.execute(
            "INSERT INTO users (username, email, password_hash, role, status)"
            " VALUES (%s, %s, %s, %s, %s) RETURNING id",
            (username, email, hash_password(password), role, status),
        ).fetchone()
        conn.execute(
            "INSERT INTO user_settings (user_id) VALUES (%s) ON CONFLICT (user_id) DO NOTHING",
            (row["id"],),
        )
        return row["id"]


def set_user_field(username: str, **fields) -> None:
    """Direct SQL mutation of account state (suspension, demotion, …) for
    tests that need to change the DB behind a live token's back."""
    assignments = ", ".join(f"{col} = %s" for col in fields)
    with sync_conn() as conn:
        conn.execute(
            f"UPDATE users SET {assignments} WHERE username = %s",
            [*fields.values(), username],
        )


def login_headers(client, username: str, password: str) -> dict:
    """Log in through the real endpoint and return the Authorization header."""
    r = client.post("/api/v1/login", json={"username": username, "password": password})
    assert r.status_code == 200, r.text
    return {"Authorization": "Bearer " + r.json()["access_token"]}


def strict_json(text: str):
    """json.loads a response body the way a strict JSON client would.

    Plain ``json.loads`` ACCEPTS the bare ``NaN`` / ``Infinity`` /
    ``-Infinity`` tokens CPython emits, so ``r.json()`` succeeding proves
    nothing about RFC 8259 compliance — and Starlette's own JSONResponse
    renders with ``allow_nan=False`` precisely because those tokens are not
    JSON. ``parse_constant`` is what makes them fatal, so this helper is the
    only way to assert a body a real client could parse.
    """

    def reject(constant: str):
        raise AssertionError(f"body contains the non-JSON constant {constant!r}: {text[:200]}")

    return json.loads(text, parse_constant=reject)


@pytest.fixture
def client():
    reset_rate_limits()
    reset_db()
    # Lifespan: migration fast-path check, pool open, admin seed. Closing the
    # context returns the pool, so each test gets a fully fresh app stack.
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


def seed_meals(meals, owner_id: int | None = None):
    """Insert meals straight into Postgres, owned by `owner_id` (default: the
    seeded admin). Returns wire-shaped dicts (serialised through the domain
    layer's own row mapper)."""
    from app import aggregate

    with sync_conn() as conn:
        user_id = owner_id if owner_id is not None else admin_id(conn)
        created = []
        for meal in meals:
            values = [user_id] + [meal.get(col) for col in aggregate.MEAL_COLUMNS]
            row = conn.execute(
                "INSERT INTO meals (user_id, date, time, meal_name, quantity, unit, calories,"
                " protein, carbs, fat, fiber, sugar, notes)"
                " VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s) RETURNING *",
                values,
            ).fetchone()
            created.append(aggregate._meal_dict(row))
        return created


def seed_foods(rows):
    """Insert foods and return the generated ids.

    JSON columns accept Python objects (stored natively as JSONB) or raw
    strings (stored as JSON *strings*, reproducing the legacy double-encoded
    rows the reader must tolerate). No FTS mirror to maintain: the trigram
    indexes update themselves.
    """
    columns = FOOD_COLUMNS + ("language",)
    with sync_conn() as conn:
        ids = []
        for row in rows:
            values = []
            for col in columns:
                value = row.get(col)
                if col in JSON_COLUMNS:
                    value = None if value is None else Jsonb(value)
                elif col == "is_historical_reference":
                    value = bool(value) if value is not None else False
                elif col == "language":
                    value = value or "en"
                values.append(value)
            inserted = conn.execute(
                f"INSERT INTO foods ({', '.join(columns)})"
                f" VALUES ({', '.join('%s' for _ in columns)}) RETURNING id",
                values,
            ).fetchone()
            ids.append(inserted["id"])
        return ids


def seed_foods_raw(json_columns_as_text: dict, **row):
    """Insert one food whose JSON columns hold the given raw JSON text values
    (native JSONB, single-encoded). Used to distinguish native vs legacy
    double-encoded storage in tests."""
    payload = dict(row)
    payload.update({k: json.loads(v) if isinstance(v, str) else v
                    for k, v in json_columns_as_text.items()})
    return seed_foods([payload])[0]
