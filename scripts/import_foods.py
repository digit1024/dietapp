#!/usr/bin/env python3
"""Import USDA Food Data Central JSON into the foods table and its FTS5 index.

Supports both the Foundation Foods and Survey (FNDDS) JSON distributions.
Rows are inserted with INSERT OR IGNORE on fdc_id, so re-running is safe.

Usage:
    python3 scripts/import_foods.py /path/to/FoodData_Central_foundation_food_json.json
    python3 scripts/import_foods.py data.json --db ./data/diet.db
"""
import argparse
import json
import os
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]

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

INSERT_SQL = (
    f"INSERT OR IGNORE INTO foods ({', '.join(COLUMNS)})"
    f" VALUES ({', '.join('?' for _ in COLUMNS)})"
)
# The FTS5 table is external-content, so it has no triggers: every insert must
# mirror itself into the index by rowid.
FTS_SQL = (
    "INSERT OR REPLACE INTO foods_fts (rowid, description, food_category, scientific_name)"
    " VALUES (?, ?, ?, ?)"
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
    wweia = (food.get("wweiaFoodCategory") or {}).get("wweiaFoodCategoryDescription")
    return wweia


def detect_format(data):
    if isinstance(data.get("FoundationFoods"), list):
        return data["FoundationFoods"], "Foundation Foods", "Foundation"
    if isinstance(data.get("SurveyFoods"), list):
        return data["SurveyFoods"], "Survey Foods", "Survey (FNDDS)"
    raise SystemExit(
        "Invalid JSON structure: neither a FoundationFoods nor a SurveyFoods array was found"
    )


def build_record(food, fallback_data_type):
    macros = extract_common_nutrients(food.get("foodNutrients") or [])
    return {
        "fdc_id": food["fdcId"],
        "ndb_number": food.get("ndbNumber"),  # Survey foods have none
        "description": food.get("description") or "",
        "food_class": food.get("foodClass"),
        "food_category": extract_category(food),
        "scientific_name": food.get("scientificName"),
        **macros,
        "all_nutrients": json.dumps(food.get("foodNutrients") or []),
        "food_portions": json.dumps(food.get("foodPortions") or []),
        "nutrient_conversion_factors": json.dumps(food.get("nutrientConversionFactors") or []),
        "data_type": food.get("dataType") or fallback_data_type,
        "publication_date": food.get("publicationDate"),
        "is_historical_reference": 1 if food.get("isHistoricalReference") else 0,
    }


def import_foods(conn, foods, fallback_data_type):
    imported = skipped = errors = 0
    for i, food in enumerate(foods, start=1):
        try:
            record = build_record(food, fallback_data_type)
        except (KeyError, TypeError, ValueError) as exc:
            print(f"  ! skipping fdcId={food.get('fdcId')!r}: {exc}")
            errors += 1
            continue

        cur = conn.execute(INSERT_SQL, [record[c] for c in COLUMNS])
        if cur.rowcount:
            imported += 1
            conn.execute(FTS_SQL, (
                cur.lastrowid,
                record["description"],
                record["food_category"] or "",
                record["scientific_name"] or "",
            ))
        else:
            skipped += 1

        if i % BATCH_SIZE == 0 or i == len(foods):
            conn.commit()
            print(f"  {i / len(foods) * 100:5.1f}%  imported={imported} skipped={skipped} errors={errors}")
    return imported, skipped, errors


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("json_path", help="path to the Food Data Central JSON file (required)")
    ap.add_argument("--db", help="sqlite path (default: the server's SQLITE_PATH / ./data/diet.db)")
    args = ap.parse_args()

    source = pathlib.Path(args.json_path).expanduser()
    if not source.is_file():
        raise SystemExit(f"File not found: {source}")

    if args.db:
        os.environ["SQLITE_PATH"] = str(pathlib.Path(args.db).expanduser())
    sys.path.insert(0, str(ROOT / "server"))
    from app.db import get_conn, init_db  # imported late: honours SQLITE_PATH above

    try:
        data = json.loads(source.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise SystemExit(f"Failed to read {source}: {exc}")

    foods, format_name, fallback_data_type = detect_format(data)
    print(f"Reading {source}")
    print(f"Detected format: {format_name}")
    print(f"Found {len(foods)} foods to import")
    if not foods:
        raise SystemExit("Nothing to import")

    init_db()
    conn = get_conn()
    try:
        imported, skipped, errors = import_foods(conn, foods, fallback_data_type)
        fts_count = conn.execute("SELECT COUNT(*) c FROM foods_fts").fetchone()["c"]
        food_count = conn.execute("SELECT COUNT(*) c FROM foods").fetchone()["c"]
    finally:
        conn.close()

    print("\nImport complete")
    print(f"  imported : {imported}")
    print(f"  skipped  : {skipped} (fdc_id already present)")
    print(f"  errors   : {errors}")
    print(f"  total    : {len(foods)}")
    print(f"  foods rows: {food_count}")
    print(f"  foods_fts entries: {fts_count}")
    if food_count != fts_count:
        print("  ! WARNING: foods_fts is out of sync with foods; re-run to repair the index")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
