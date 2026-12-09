#!/usr/bin/env python3
"""Import USDA Food Data Central JSON into the Postgres foods table.

Supports both the Foundation Foods and Survey (FNDDS) JSON distributions.
Rows are inserted with ON CONFLICT (fdc_id, language) DO NOTHING, so re-running
is safe. JSON columns are stored natively as JSONB; the trigram search indexes
maintain themselves (no FTS mirror to sync).

The target database is migrated to head first (same startup path the server
uses), so the script works against an empty database.

Usage:
    python3 scripts/import_foods.py /path/to/FoodData_Central_foundation_food_json.json
    python3 scripts/import_foods.py data.json --language pl
    python3 scripts/import_foods.py data.json --database-url postgresql://user:pw@host:5432/dietapp
"""
import argparse
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "server"))

import psycopg  # noqa: E402
from psycopg import sql as pg_sql  # noqa: E402
from psycopg.types.json import Jsonb  # noqa: E402

# USDA nutrient number -> foods column.
NUTRIENT_MAP = {
    "208": "calories",  # Energy (kcal)
    "203": "protein",   # Protein
    "205": "carbs",     # Carbohydrate, by difference
    "204": "fat",       # Total lipid (fat)
}

COLUMNS = (
    "fdc_id",
    "ndb_number",
    "description",
    "food_class",
    "food_category",
    "scientific_name",
    "language",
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

INSERT_SQL = (
    f"INSERT INTO foods ({', '.join(COLUMNS)})"
    f" VALUES ({', '.join('%s' for _ in COLUMNS)})"
    " ON CONFLICT (fdc_id, language) DO NOTHING"
)

BATCH_SIZE = 50


def extract_nutrient(nutrients, number):
    for entry in nutrients:
        nutrient = entry.get("nutrient") or {}
        if str(nutrient.get("number")) == number:
            return entry.get("amount")
    return None


def extract_common_nutrients(nutrients):
    if not isinstance(nutrients, list):
        return {field: None for field in NUTRIENT_MAP.values()}
    return {field: extract_nutrient(nutrients, number) for number, field in NUTRIENT_MAP.items()}


def extract_category(food):
    """Foundation foods use foodCategory; Survey foods use wweiaFoodCategory."""
    category = (food.get("foodCategory") or {}).get("description")
    if category:
        return category
    wweia = food.get("wweiaFoodCategory") or {}
    return wweia.get("wweiaFoodCategoryDescription")


def detect_format(data):
    if isinstance(data.get("FoundationFoods"), list):
        return data["FoundationFoods"], "Foundation Foods", "Foundation"
    if isinstance(data.get("SurveyFoods"), list):
        return data["SurveyFoods"], "Survey Foods", "Survey (FNDDS)"
    raise SystemExit(
        "Invalid JSON structure: neither a FoundationFoods nor a SurveyFoods array was found"
    )


def build_record(food, fallback_data_type, language):
    macros = extract_common_nutrients(food.get("foodNutrients") or [])
    return {
        "fdc_id": food["fdcId"],
        "ndb_number": food.get("ndbNumber"),  # Survey foods have none
        "description": food.get("description") or "",
        "food_class": food.get("foodClass"),
        "food_category": extract_category(food),
        "scientific_name": food.get("scientificName"),
        "language": language,
        **macros,
        # Native Python objects: psycopg's Jsonb wrapper stores them as JSONB.
        "all_nutrients": food.get("foodNutrients") or [],
        "food_portions": food.get("foodPortions") or [],
        "nutrient_conversion_factors": food.get("nutrientConversionFactors") or [],
        "data_type": food.get("dataType") or fallback_data_type,
        "publication_date": food.get("publicationDate"),
        "is_historical_reference": bool(food.get("isHistoricalReference")),
    }


def row_values(record):
    return [
        Jsonb(record[c]) if c in JSON_COLUMNS else record[c]
        for c in COLUMNS
    ]


def import_foods(conn, foods, fallback_data_type, language):
    imported = skipped = errors = 0
    for i, food in enumerate(foods, start=1):
        try:
            record = build_record(food, fallback_data_type, language)
        except (KeyError, TypeError, ValueError) as exc:
            print(f"  ! skipping fdcId={food.get('fdcId')!r}: {exc}")
            errors += 1
            continue

        cur = conn.execute(INSERT_SQL, row_values(record))
        if cur.rowcount:
            imported += 1
        else:
            skipped += 1

        if i % BATCH_SIZE == 0 or i == len(foods):
            conn.commit()
            print(f"  {i / len(foods) * 100:5.1f}%  imported={imported} skipped={skipped} errors={errors}")
    return imported, skipped, errors


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("json_path", help="path to the Food Data Central JSON file (required)")
    ap.add_argument("--language", default="en",
                    help="language tag for the imported rows (default: en)")
    ap.add_argument("--database-url",
                    help="Postgres DSN (default: the server's DATABASE_URL setting)")
    args = ap.parse_args()

    source = pathlib.Path(args.json_path).expanduser()
    if not source.is_file():
        raise SystemExit(f"File not found: {source}")

    from app.config import Settings, get_settings
    from app.db import run_migrations

    settings = (
        Settings(database_url=args.database_url) if args.database_url else get_settings()
    )

    try:
        data = json.loads(source.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise SystemExit(f"Failed to read {source}: {exc}")

    foods, format_name, fallback_data_type = detect_format(data)
    print(f"Reading {source}")
    print(f"Detected format: {format_name}")
    print(f"Found {len(foods)} foods to import (language={args.language!r})")
    if not foods:
        raise SystemExit("Nothing to import")

    print("Applying migrations (idempotent)...")
    run_migrations(settings)

    conn = psycopg.connect(settings.database_url)
    try:
        conn.execute(
            pg_sql.SQL("SET search_path TO {}, public").format(
                pg_sql.Identifier(settings.db_schema)
            )
        )
        imported, skipped, errors = import_foods(conn, foods, fallback_data_type, args.language)
        food_count = conn.execute("SELECT COUNT(*) FROM foods").fetchone()[0]
    finally:
        conn.close()

    print("\nImport complete")
    print(f"  imported : {imported}")
    print(f"  skipped  : {skipped} (fdc_id, language already present)")
    print(f"  errors   : {errors}")
    print(f"  total    : {len(foods)}")
    print(f"  foods rows: {food_count}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
