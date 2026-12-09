import os
import sqlite3

from .config import get_settings

# Plain tables and indexes. Applied with executescript(), so every statement
# must be idempotent (IF NOT EXISTS). init_db() can therefore run on every boot.
SCHEMA = """
CREATE TABLE IF NOT EXISTS meals (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    date TEXT NOT NULL,
    time TEXT NOT NULL,
    meal_name TEXT NOT NULL,
    quantity REAL NOT NULL,
    unit TEXT NOT NULL,
    calories REAL NOT NULL,
    protein REAL,
    carbs REAL,
    fat REAL,
    fiber REAL,
    sugar REAL,
    notes TEXT,
    created_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_meals_date ON meals (date);

CREATE TABLE IF NOT EXISTS foods (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    fdc_id INTEGER UNIQUE NOT NULL,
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
);
CREATE INDEX IF NOT EXISTS idx_foods_fdc_id ON foods(fdc_id);
CREATE INDEX IF NOT EXISTS idx_foods_category ON foods(food_category);
CREATE INDEX IF NOT EXISTS idx_foods_calories ON foods(calories);
"""

# FTS5 external-content index over foods. Kept out of SCHEMA and applied with a
# single execute() so the virtual table's own IF NOT EXISTS path is the only
# thing deciding idempotency — executescript() wraps statements in implicit
# transaction handling that virtual tables do not need.
FTS_SCHEMA = """
CREATE VIRTUAL TABLE IF NOT EXISTS foods_fts USING fts5(
    description,
    food_category,
    scientific_name,
    content='foods',
    content_rowid='id'
)
"""

# Append-only. Each entry is an ALTER TABLE applied to already-deployed DBs; a
# new column belongs in SCHEMA above *and* here. sqlite3.OperationalError means
# the column is already present.
MIGRATIONS: list[str] = []


def get_conn() -> sqlite3.Connection:
    settings = get_settings()
    os.makedirs(os.path.dirname(settings.sqlite_path) or ".", exist_ok=True)
    conn = sqlite3.connect(settings.sqlite_path)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    return conn


def init_db() -> None:
    conn = get_conn()
    try:
        conn.executescript(SCHEMA)
        conn.execute(FTS_SCHEMA)
        for m in MIGRATIONS:
            try:
                conn.execute(m)
            except sqlite3.OperationalError:
                pass  # column already present
        conn.commit()
    finally:
        conn.close()
