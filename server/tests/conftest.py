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
# A developer .env may enable MCP; the suite's default app must not.
os.environ["MCP_ENABLED"] = "false"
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

# The legacy FDC dict keys the inherited tests describe foods with; seed_foods
# maps this vocabulary onto the post-0007 tables (it is also the exact old
# column set, so it doubles as the compat contract reminder).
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
# origin_data mirrors the FDC-only legacy columns 0007 moved off foods (jsonb
# fields keep the value EXACTLY as given, so a raw JSON string stays a JSON
# string inside origin_data — reproducing the double-encoded rows the compat
# reader (app.foods' projection; the foods_legacy view itself retired with
# 0008) must still tolerate).
ORIGIN_KEYS = (
    "ndb_number",
    "food_class",
    "food_category",
    "scientific_name",
    "all_nutrients",
    "food_portions",
    "nutrient_conversion_factors",
    "data_type",
    "publication_date",
    "is_historical_reference",
)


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
            " templates, template_items, meal_items, personal_access_tokens,"
            " user_profile,"
            " food_texts, product_markets, scan_misses, import_runs,"
            " search_aliases"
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


def grant_health_consent(client, headers) -> None:
    """Agree to the current health-data consent, as the app does before setup."""
    from app.profile import HEALTH_CONSENT_VERSION

    r = client.post("/api/v1/me/health-consent", headers=headers,
                    json={"version": HEALTH_CONSENT_VERSION})
    assert r.status_code == 200, r.text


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
    layer's own row mapper).

    P6a: these are deliberately FLAT-ONLY rows (no meal_items) — the exact
    pre-P6 storage shape — so the inherited suite continuously exercises the
    summary read's FLAT FALLBACK arm. API-written v1 bodies DO get an item
    (the compatibility shim); composite seeding goes through
    `seed_meal_v2`/the endpoints."""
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


def seed_meal_items(meal_id: int, items, created_at=None):
    """Insert meal_items rows directly (migration-rehearsal and ranking tests).
    `items`: dicts of label/grams/unit[/food_id/snapshot]; the snapshot follows
    the 0011 backfill convention when not given explicitly: per-100-of-unit =
    flat * 100 / grams."""
    import json as _json

    from app import aggregate

    with sync_conn() as conn:
        row = conn.execute("SELECT created_at, meal_name FROM meals WHERE id = %s",
                           (meal_id,)).fetchone()
        stamp = created_at or row["created_at"]
        for position, item in enumerate(items):
            grams = float(item["grams"])
            snapshot = item.get("snapshot")
            if snapshot is None:
                macros = {
                    key: (None if item.get(key) is None
                          else float(item[key]) * 100.0 / grams)
                    for key in aggregate.SNAPSHOT_MACRO_KEYS
                }
                snapshot = _json.loads(aggregate._snapshot_json(
                    macros, source=item.get("source", "legacy"),
                    origin=item.get("origin", "legacy"),
                ))
            conn.execute(
                "INSERT INTO meal_items (meal_id, position, food_id, label, grams,"
                " unit, macro_snapshot, created_at)"
                " VALUES (%s, %s, %s, %s, %s, %s, CAST(%s AS jsonb), %s)",
                (meal_id, position, item.get("food_id"), item["label"], grams,
                 item.get("unit", "g"), _json.dumps(snapshot), stamp),
            )
        return meal_id


def sample_item(food_id=None, grams=100, label=None, **macros):
    """A valid v2 meal-item payload (per-100 macros for free-text items)."""
    item = {"grams": grams}
    if food_id is not None:
        item["food_id"] = food_id
    if label is not None:
        item["label"] = label
    for key in ("calories", "protein", "carbs", "fat", "fiber", "sugar"):
        if key in macros:
            item[key] = macros.pop(key)
    item.update(macros)  # unit and any remaining keys pass through
    return item


def sample_meal_v2(date="2024-01-15", time="12:30", items=None, **overrides):
    """A valid POST /meals v2 payload."""
    meal = {"date": date, "time": time,
            "items": items if items is not None else [sample_item(grams=100, label="Free text",
                                                                  calories=400)]}
    meal.update(overrides)
    return meal


def seed_foods(rows):
    """Insert foods in the post-0007 shape and return the product ids.

    Callers still pass the legacy FDC-shaped dicts (FOOD_COLUMNS keys): each
    row lands as a ``foods`` product (source='fdc', source_id=str(fdc_id),
    macros, canonical portions, origin_data extras) plus a ``food_texts`` row
    (lang, name=description) — the exact transform migration 0007 applies.
    Rows sharing an fdc_id merge into ONE product (multiple language texts),
    so DUPLICATE PROTECTION moved with the data: re-seeding the same
    (fdc_id, language) violates uq_food_texts_food_id_lang with the same
    UniqueViolation the old uq_foods_fdc_id_language raised.

    JSON blobs accept Python objects (stored natively) or raw strings (stored
    as JSON *strings* inside origin_data, reproducing the legacy double-encoded
    rows the reader must tolerate). No FTS mirror to maintain: the trigram
    index on food_texts.name updates itself.
    """
    from app.portions import canonical_portions, decode_json_value

    with sync_conn() as conn:
        ids = []
        for row in rows:
            source_id = str(row["fdc_id"])
            product = conn.execute(
                "SELECT id FROM foods WHERE source = 'fdc' AND source_id = %s",
                (source_id,),
            ).fetchone()
            if product is None:
                origin = {key: row.get(key) for key in ORIGIN_KEYS}
                origin["is_historical_reference"] = bool(
                    origin["is_historical_reference"]
                )
                portions = canonical_portions(
                    decode_json_value(row.get("food_portions"))
                )
                product = conn.execute(
                    "INSERT INTO foods (source, source_id, calories, protein,"
                    " carbs, fat, portions, origin_data)"
                    " VALUES ('fdc', %s, %s, %s, %s, %s, CAST(%s AS jsonb),"
                    " CAST(%s AS jsonb)) RETURNING id",
                    (
                        source_id,
                        row.get("calories"),
                        row.get("protein"),
                        row.get("carbs"),
                        row.get("fat"),
                        json.dumps(portions),
                        json.dumps(origin),
                    ),
                ).fetchone()
            conn.execute(
                "INSERT INTO food_texts (food_id, lang, name) VALUES (%s, %s, %s)",
                (product["id"], row.get("language") or "en", row.get("description")),
            )
            ids.append(product["id"])
        return ids


def seed_foods_raw(json_columns_as_text: dict, **row):
    """Insert one food whose JSON columns hold the given raw JSON text values
    (native JSONB, single-encoded). Used to distinguish native vs legacy
    double-encoded storage in tests."""
    payload = dict(row)
    payload.update({k: json.loads(v) if isinstance(v, str) else v
                    for k, v in json_columns_as_text.items()})
    return seed_foods([payload])[0]


# --- OFF-shaped seeding (P2 read-path tests) ----------------------------------

# The foods columns a test may set directly on an OFF product (everything the
# pipeline COPYs; id/source are managed here).
_OFF_FOOD_COLUMNS = (
    "brands", "quantity_g", "quantity_raw", "calories", "protein", "carbs",
    "fat", "fiber", "sugar", "salt", "nutriscore_grade", "nova_group",
    "vegan", "vegetarian", "allergens", "stores", "categories", "portions",
    "image_keys", "popularity", "completeness", "source_rev",
    "source_updated_at", "import_batch",
)


def seed_off_product(code: str, texts, markets=(), origin: dict | None = None,
                     **fields):
    """Insert ONE OFF-shaped product and return its id.

    texts: mapping lang -> name (optionally lang -> (name, ingredients_text)).
    markets: country codes; the FIRST is marked is_primary (the pipeline's
        facet winner — a PL user's boost key is just `country`, primary only
        orders the `markets` hint). `main_lang` is a top-level kwarg and lands
        in origin_data (02_normalize writes it there, not a column) — exactly
        what the P2 tier/display SQL reads.
    Only columns the real loader fills are accepted, so a test cannot
    accidentally invent a shape the pipeline would never produce.
    """
    origin_data = dict(origin or {})
    if "main_lang" in fields:
        origin_data["main_lang"] = fields.pop("main_lang")
    unknown = set(fields) - set(_OFF_FOOD_COLUMNS)
    if unknown:
        raise TypeError(f"seed_off_product: unknown columns {sorted(unknown)}")

    cols, vals = ["source", "source_id"], ["off", code]
    for key in _OFF_FOOD_COLUMNS:
        if key in fields:
            cols.append(key)
            vals.append(json.dumps(fields[key]) if key == "portions"
                        else fields[key])
    cols.append("origin_data")
    vals.append(json.dumps(origin_data))
    placeholders = ", ".join(
        "CAST(%s AS jsonb)" if c in ("portions", "origin_data") else "%s"
        for c in cols
    )
    with sync_conn() as conn:
        food = conn.execute(
            f'INSERT INTO foods ({", ".join(cols)}) VALUES ({placeholders})'
            " RETURNING id",
            vals,
        ).fetchone()
        food_id = food["id"]
        for lang, value in (texts or {}).items():
            name, ingredients = (value, None) if isinstance(value, str) else value
            conn.execute(
                "INSERT INTO food_texts (food_id, lang, name, ingredients_text)"
                " VALUES (%s, %s, %s, %s)",
                (food_id, lang, name, ingredients),
            )
        for i, country in enumerate(markets):
            conn.execute(
                "INSERT INTO product_markets (food_id, country, is_primary)"
                " VALUES (%s, %s, %s)",
                (food_id, country, i == 0),
            )
        return food_id


def set_preference(username: str, **preferences) -> None:
    """Merge preferences into the user's settings row DIRECTLY (SQL).

    The API's PreferencesIn allowlist only carries `language: en|pl` today —
    de/fr/uk users exist only after P5 opens those enum entries, so tests for
    the D4 derivation set the stored value the same way the endpoint would,
    bypassing a client-side vocabulary the server rules do not share."""
    with sync_conn() as conn:
        conn.execute(
            "UPDATE user_settings SET preferences ="
            " COALESCE(preferences, '{}'::jsonb) || %s::jsonb"
            " WHERE user_id = (SELECT id FROM users WHERE username = %s)",
            (json.dumps(preferences), username),
        )
