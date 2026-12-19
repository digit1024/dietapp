"""scripts/migrate_legacy_sqlite.py — the legacy SQLite -> Postgres migration.

Each test builds a throwaway SQLite file mirroring the retired Node app's schema
and drives the script through ``main()`` against the shared test Postgres
(conftest provisions/migrates it and ``reset_db`` truncates it per test).
"""

import importlib.util
import json
import pathlib
import sqlite3
import sys

import pytest

from conftest import DB_SCHEMA, TEST_DATABASE_URL, create_user, reset_db, sync_conn

from app import off_rules

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "scripts" / "migrate_legacy_sqlite.py"

DIARY_SCHEMA = """
CREATE TABLE diet_diary (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    date DATE NOT NULL,
    time TIME NOT NULL,
    meal_name VARCHAR(255) NOT NULL,
    quantity FLOAT NOT NULL,
    unit VARCHAR(255) NOT NULL,
    calories INTEGER NOT NULL,
    protein FLOAT,
    carbs FLOAT,
    fat FLOAT,
    fiber FLOAT,
    sugar FLOAT,
    notes TEXT,
    created_at DATETIME NOT NULL
)
"""

FOODS_SCHEMA = """
CREATE TABLE foods (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    fdc_id INTEGER NOT NULL UNIQUE,
    ndb_number INTEGER,
    description TEXT NOT NULL,
    food_class TEXT,
    food_category TEXT,
    scientific_name TEXT,
    calories REAL,
    protein REAL,
    carbs REAL,
    fat REAL,
    all_nutrients TEXT,
    food_portions TEXT,
    nutrient_conversion_factors TEXT,
    data_type TEXT DEFAULT 'Foundation',
    publication_date TEXT,
    is_historical_reference BOOLEAN DEFAULT 0,
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    updated_at DATETIME DEFAULT CURRENT_TIMESTAMP
)
"""


@pytest.fixture(autouse=True)
def _clean_db():
    reset_db()
    yield


@pytest.fixture
def cli():
    spec = importlib.util.spec_from_file_location("migrate_legacy_sqlite", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    sys.modules["migrate_legacy_sqlite"] = module
    spec.loader.exec_module(module)
    yield module
    sys.modules.pop("migrate_legacy_sqlite", None)


def _meal_row(n: int, **overrides):
    base = {
        "date": "2026-10-08",
        "time": "10:00",
        "meal_name": f"Meal {n}",
        "quantity": 1.0,
        "unit": "serving",
        "calories": 400 + n,
        "protein": 20.0,
        "carbs": 50.0,
        "fat": 10.0,
        "fiber": 5.0,
        "sugar": 4.0,
        "notes": None,
        "created_at": "2026-10-08 19:04:42.837 +00:00",
    }
    base.update(overrides)
    return base


def _double_encode(value) -> str:
    """Reproduce the legacy storage: a JSON string whose content is JSON."""
    return json.dumps(json.dumps(value))


def _food_row(n: int, **overrides):
    nutrients = [{"type": "FoodNutrient", "amount": 100 + n}]
    base = {
        "fdc_id": 300000 + n,
        "ndb_number": 16000 + n,
        "description": f"Food {n}",
        "food_class": "FinalFood",
        "food_category": "Legumes",
        "scientific_name": None,
        "calories": 200.0 + n,
        "protein": 7.0,
        "carbs": 14.0,
        "fat": 17.0,
        "all_nutrients": _double_encode(nutrients),
        "food_portions": _double_encode([{"id": n, "value": 2}]),
        "nutrient_conversion_factors": _double_encode([{"type": ".CalorieConversionFactor"}]),
        "data_type": "Foundation",
        "publication_date": "4/1/2019",
        "is_historical_reference": 0,
        "created_at": "2026-10-08 18:28:56.465 +00:00",
        "updated_at": "2026-10-08 18:28:56.465 +00:00",
    }
    base.update(overrides)
    return base


def _make_sqlite(path: pathlib.Path, meals=(), foods=()) -> pathlib.Path:
    conn = sqlite3.connect(path)
    try:
        conn.executescript(DIARY_SCHEMA + ";" + FOODS_SCHEMA)
        for meal in meals:
            conn.execute(
                "INSERT INTO diet_diary (date, time, meal_name, quantity, unit, calories,"
                " protein, carbs, fat, fiber, sugar, notes, created_at)"
                " VALUES (:date, :time, :meal_name, :quantity, :unit, :calories,"
                " :protein, :carbs, :fat, :fiber, :sugar, :notes, :created_at)",
                meal,
            )
        for food in foods:
            conn.execute(
                "INSERT INTO foods (fdc_id, ndb_number, description, food_class,"
                " food_category, scientific_name, calories, protein, carbs, fat,"
                " all_nutrients, food_portions, nutrient_conversion_factors, data_type,"
                " publication_date, is_historical_reference, created_at, updated_at)"
                " VALUES (:fdc_id, :ndb_number, :description, :food_class,"
                " :food_category, :scientific_name, :calories, :protein, :carbs, :fat,"
                " :all_nutrients, :food_portions, :nutrient_conversion_factors,"
                " :data_type, :publication_date, :is_historical_reference,"
                " :created_at, :updated_at)",
                food,
            )
        conn.commit()
    finally:
        conn.close()
    return path


def _run(cli, sqlite_path: pathlib.Path, *extra):
    return cli.main([
        "--sqlite", str(sqlite_path),
        "--database-url", TEST_DATABASE_URL,
        "--schema", DB_SCHEMA,
        *extra,
    ])


def _count(table: str, where: str = "", params=()) -> int:
    clause = f" WHERE {where}" if where else ""
    with sync_conn() as conn:
        return conn.execute(f"SELECT COUNT(*) AS n FROM {table}{clause}", params).fetchone()["n"]


def test_creates_user_attributes_meals_without_id_collision(cli, tmp_path, capsys):
    # A pre-existing meal for another user occupies id 1; migrated rows must
    # not collide with it (no id preservation).
    other_id = create_user("other", "other-pass-123")
    with sync_conn() as conn:
        conn.execute(
            "INSERT INTO meals (user_id, date, time, meal_name, quantity, unit, calories)"
            " VALUES (%s, '2026-01-01', '08:00', 'Existing', 1, 'serving', 100)",
            (other_id,),
        )

    sqlite_path = _make_sqlite(
        tmp_path / "diet.db",
        meals=[_meal_row(1), _meal_row(2, date="2026-10-09", calories=500)],
    )
    assert _run(cli, sqlite_path, "--user-password", "user-pass-123") == 0
    out = capsys.readouterr().out
    assert "RESULT: OK" in out

    with sync_conn() as conn:
        user = conn.execute(
            "SELECT id, role, status FROM users WHERE username = 'digit1024'"
        ).fetchone()
        assert user is not None
        assert user["role"] == "user" and user["status"] == "active"
        assert _count("meals") == 3  # 1 pre-existing + 2 migrated
        migrated = conn.execute(
            "SELECT id, date, time, calories, created_at FROM meals"
            " WHERE user_id = %s ORDER BY date, id",
            (user["id"],),
        ).fetchall()
    assert [m["calories"] for m in migrated] == [401, 500]
    assert migrated[0]["created_at"].tzinfo is not None
    # Pre-existing row is untouched and migrated ids differ from it.
    assert migrated[0]["id"] != 1


def test_foods_json_decoded_and_conflict_deduped(cli, tmp_path, capsys):
    sqlite_path = _make_sqlite(
        tmp_path / "diet.db",
        foods=[_food_row(1), _food_row(2)],
    )
    assert _run(cli, sqlite_path, "--no-meals") == 0
    capsys.readouterr()

    # P3b re-pin (the foods_legacy bridge is retired by 0008): the script's
    # write shape is asserted directly on its surviving homes. What the view
    # surfaced — decoded jsonb, the int back-cast of fdc_id, the display-row
    # language — are exactly ``origin_data->'…'`` (the view's own expression),
    # the CHECK-guarded ``source_id`` cast, and the legacy display pick over
    # food_texts built from the SAME off_rules fragment recipes.py uses. The
    # wire-level legacy shape is pinned by the endpoint tests.
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT CASE WHEN source_id ~ '^[0-9]+$'"
            "     THEN source_id::integer END AS fdc_id,"
            " jsonb_typeof(origin_data->'all_nutrients') AS t,"
            " (origin_data->'all_nutrients'->0->>'type') AS kind,"
            " jsonb_typeof(origin_data->'food_portions') AS p,"
            " (SELECT tt.lang FROM food_texts tt WHERE tt.food_id = foods.id"
            f"   ORDER BY {off_rules.legacy_display_order_sql('tt')} LIMIT 1)"
            " AS language"
            " FROM foods WHERE source = 'fdc' AND source_id = '300001'"
        ).fetchone()
    assert row["language"] == "en"
    assert row["fdc_id"] == 300001
    assert row["t"] == "array"
    assert row["kind"] == "FoodNutrient"
    assert row["p"] == "array"
    assert _count("foods") == 2

    # The canonical portions bridge: legacy {"id":…,"value":…} items carry no
    # amount/size/gramWeight, so portions must be the empty-but-valid list
    # (never fabricated grams) while the raw array survives in origin_data.
    with sync_conn() as conn:
        product = conn.execute(
            "SELECT portions, origin_data->'food_portions' AS raw"
            " FROM foods WHERE source = 'fdc' AND source_id = '300001'"
        ).fetchone()
    assert product["portions"] == []
    assert product["raw"] == [{"id": 1, "value": 2}]

    # Re-run: ON CONFLICT (source, source_id) + (food_id, lang) keep the
    # tables stable.
    assert _run(cli, sqlite_path, "--no-meals") == 0
    out = capsys.readouterr().out
    assert "inserted             : 0" in out
    assert _count("foods") == 2


def test_dry_run_writes_nothing(cli, tmp_path, capsys):
    sqlite_path = _make_sqlite(
        tmp_path / "diet.db",
        meals=[_meal_row(1)],
        foods=[_food_row(1)],
    )
    assert _run(cli, sqlite_path, "--dry-run", "--user-password", "user-pass-123") == 0
    out = capsys.readouterr().out
    assert "DRY RUN" in out
    assert "would insert : 1" in out
    assert _count("users") == 0
    assert _count("meals") == 0
    assert _count("foods") == 0


def test_abort_without_force_then_force_replaces(cli, tmp_path, capsys):
    sqlite_path = _make_sqlite(tmp_path / "diet.db", meals=[_meal_row(1), _meal_row(2)])
    assert _run(cli, sqlite_path, "--user-password", "user-pass-123") == 0
    capsys.readouterr()
    assert _count("meals") == 2

    # Second run without --force must abort and leave the rows untouched.
    assert _run(cli, sqlite_path) == 1
    err = capsys.readouterr().err
    assert "already has 2 meal(s)" in err
    assert _count("meals") == 2

    # --force replaces (not appends) the user's meals.
    assert _run(cli, sqlite_path, "--force") == 0
    out = capsys.readouterr().out
    assert "replaced (--force)   : 2 old row(s) deleted" in out
    assert _count("meals") == 2


def test_invalid_rows_skipped_and_counted(cli, tmp_path, capsys):
    sqlite_path = _make_sqlite(
        tmp_path / "diet.db",
        meals=[
            _meal_row(1),
            _meal_row(2, date="not-a-date"),
            _meal_row(3, time="99:99"),
        ],
    )
    assert _run(cli, sqlite_path, "--user-password", "user-pass-123", "--no-foods") == 0
    out = capsys.readouterr().out
    assert "skipped (invalid)    : 2" in out
    assert "rows_skipped_invalid_date     : 1" in out
    assert "rows_skipped_invalid_time     : 1" in out
    assert _count("meals") == 1

    with sync_conn() as conn:
        created = conn.execute("SELECT created_at FROM meals").fetchone()["created_at"]
    assert created.year == 2026 and created.tzinfo is not None


def test_no_create_user_aborts_when_missing(cli, tmp_path, capsys):
    sqlite_path = _make_sqlite(tmp_path / "diet.db", meals=[_meal_row(1)])
    assert _run(cli, sqlite_path, "--no-create-user") == 1
    assert "does not exist" in capsys.readouterr().err
    assert _count("meals") == 0
