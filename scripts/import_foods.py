#!/usr/bin/env python3
"""Import USDA Food Data Central JSON into the Postgres food tables.

Supports the Foundation Foods, SR Legacy and Survey (FNDDS) JSON distributions.
Since migration 0007 a food is a ``foods`` PRODUCT row (source='fdc',
source_id=str(fdcId), macros per 100 g, canonical portions, origin_data
extras) plus one ``food_texts`` row per language (name=description). Rows are
inserted ON CONFLICT (source, source_id) on the product and ON CONFLICT
(food_id, lang) on the text — the direct replacement of the old
``ON CONFLICT (fdc_id, language)`` — so re-running is safe: "skipped" still
counts ``(fdc_id, language)`` pairs already present, and importing the same
USDA dump under a new ``--language`` adds only the missing text row.

The target database is migrated to head first (same startup path the server
uses), so the script works against an empty database.

MACRO PRECEDENCE NOTE: when a product row already exists (imported earlier in
another language), this script keeps the FIRST-SEEN macros/origin_data and
merges the new text in — unlike migration 0007's in-place transform, which
prefers the 'en' row explicitly. Both orders agree for single-language or
en-first imports; importing the same fdcId twice with different macro values
is a source-data bug either way.

TRANSLATION PASSES: because an existing product's nutrients are never re-read,
a ``--language`` pass does not need the full dump — a file of the same top-level
key holding only ``{"fdcId": …, "description": …}`` lands exactly the missing
``food_texts`` row. scripts/translate_food_names.py emits that shape. Feed only
fdcIds already present (that script selects them from the database), otherwise a
new product would be created with NULL macros.

Usage:
    python3 scripts/import_foods.py /path/to/FoodData_Central_foundation_food_json.json
    python3 scripts/import_foods.py FoodData_Central_sr_legacy_food_json_2018-04.json
    python3 scripts/import_foods.py data.json --language pl
    python3 scripts/import_foods.py data.json --database-url postgresql://user:pw@host:5432/dietapp
"""
import argparse
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "server"))

import psycopg  # noqa: E402
from psycopg import sql as pg_sql  # noqa: E402
from psycopg.types.json import Jsonb  # noqa: E402

# USDA appends this one parenthetical to 57 SR Legacy descriptions ("Pears,
# raw, bosc (Includes foods for USDA's Food Distribution Program)"). It is a
# sourcing note, not part of the name: on a phone it wraps, in the trigram
# index it dilutes the match. Other trailing parentheticals mean something
# ("Alaska Native", "2% milkfat", "Includes mini-muffins") and are kept, so
# this is an exact-string drop rather than a general bracket rule.
DISTRIBUTION_NOTE = "(Includes foods for USDA's Food Distribution Program)"

# "NFS" = not further specified — USDA's internal catch-all marker (253 FNDDS
# descriptions). It means nothing to a user and it reads like a product code at
# the top of a search list ("Kiełbasa, NFS"), so a comma-part that is exactly one
# of these tokens is dropped. Parts that merely START with it keep their
# parenthesis ("NFS (45-59% cacao solids 90%; …)" → "(…)"), and the join tidies
# the punctuation the removals leave behind.
JARGON_PARTS = ("NFS", "NNS", "NDE")
_JARGON_ONLY = re.compile(r"^(?:%s)\.?$" % "|".join(JARGON_PARTS))
_JARGON_PREFIX = re.compile(r"^(?:%s)\.?\s+" % "|".join(JARGON_PARTS))


def clean_description(raw):
    """User-facing name from a USDA description (see the two notes above)."""
    text = (raw or "").replace(DISTRIBUTION_NOTE, "").strip()
    parts = []
    for part in text.split(","):
        bit = part.strip()
        if not bit or _JARGON_ONLY.match(bit):
            continue
        if _JARGON_PREFIX.match(bit):
            bit = _JARGON_PREFIX.sub("", bit).strip()
            if not bit:
                continue
        parts.append(bit)
    return ", ".join(parts).replace(", (", " (").strip(" ,")


# USDA nutrient number -> foods column.
NUTRIENT_MAP = {
    "208": "calories",  # Energy (kcal)
    "203": "protein",   # Protein
    "205": "carbs",     # Carbohydrate, by difference
    "204": "fat",       # Total lipid (fat)
}

# Legacy FDC fields that live inside foods.origin_data since 0007.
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

FOOD_INSERT_SQL = (
    "INSERT INTO foods (source, source_id, calories, protein, carbs, fat,"
    " portions, origin_data)"
    " VALUES ('fdc', %s, %s, %s, %s, %s, CAST(%s AS jsonb), CAST(%s AS jsonb))"
    " ON CONFLICT (source, source_id) DO NOTHING RETURNING id"
)
TEXT_INSERT_SQL = (
    "INSERT INTO food_texts (food_id, lang, name)"
    " VALUES (%s, %s, %s)"
    " ON CONFLICT (food_id, lang) DO NOTHING"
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
    if isinstance(data.get("SRLegacyFoods"), list):
        # SR Legacy (April 2018, frozen, CC0): the 7,793-item generic/raw
        # ingredient layer OFF does not carry — "Oranges, raw", "Egg, whole",
        # "Bread, rye". Same record shape as Foundation, so only the key and
        # the fallback dataType differ.
        return data["SRLegacyFoods"], "SR Legacy", "SR Legacy"
    if isinstance(data.get("SurveyFoods"), list):
        return data["SurveyFoods"], "Survey Foods", "Survey (FNDDS)"
    raise SystemExit(
        "Invalid JSON structure: no FoundationFoods, SRLegacyFoods or "
        "SurveyFoods array was found"
    )


def build_record(food, fallback_data_type, language):
    macros = extract_common_nutrients(food.get("foodNutrients") or [])
    return {
        "fdc_id": food["fdcId"],
        "ndb_number": food.get("ndbNumber"),  # Survey foods have none
        "description": clean_description(food.get("description")),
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


def write_record(conn, record):
    """Land one mapped USDA food as product + text rows.

    Returns True when this (fdc_id, language) pair was new — the direct
    equivalent of the old per-row INSERT count. An existing product keeps its
    first-seen macros (translations of one product share them by design).
    """
    from app.portions import canonical_portions

    source_id = str(record["fdc_id"])
    origin = {key: record.get(key) for key in ORIGIN_KEYS}
    portions = canonical_portions(record["food_portions"])

    # Plain tuple rows here (the script never sets dict_row): id is column 0.
    row = conn.execute(
        FOOD_INSERT_SQL,
        (
            source_id,
            record["calories"],
            record["protein"],
            record["carbs"],
            record["fat"],
            Jsonb(portions),
            Jsonb(origin),
        ),
    ).fetchone()
    if row is None:  # product exists (another language was imported first)
        row = conn.execute(
            "SELECT id FROM foods WHERE source = 'fdc' AND source_id = %s",
            (source_id,),
        ).fetchone()
    cur = conn.execute(
        TEXT_INSERT_SQL, (row[0], record["language"], record["description"])
    )
    return cur.rowcount > 0


def import_foods(conn, foods, fallback_data_type, language):
    imported = skipped = errors = 0
    for i, food in enumerate(foods, start=1):
        try:
            record = build_record(food, fallback_data_type, language)
            if write_record(conn, record):
                imported += 1
            else:
                skipped += 1
        except (KeyError, TypeError, ValueError) as exc:
            print(f"  ! skipping fdcId={food.get('fdcId')!r}: {exc}")
            errors += 1

        # No `continue` on the error path: the commit boundary must fire on
        # EVERY iteration index. A malformed LAST record used to skip the
        # `i == len(foods)` commit, so the trailing partial batch (up to
        # BATCH_SIZE-1 rows) was never committed — the in-transaction
        # COUNT(*) below still saw it and reported success, then conn.close()
        # rolled every uncommitted row away (B2 regression).
        if i % BATCH_SIZE == 0 or i == len(foods):
            conn.commit()
            print(f"  {i / len(foods) * 100:5.1f}%  imported={imported} skipped={skipped} errors={errors}")
    return imported, skipped, errors


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("json_path", help="path to the Food Data Central JSON file (required)")
    ap.add_argument("--language", default="en",
                    help="language tag for the imported rows (default: en)")
    ap.add_argument("--database-url",
                    help="Postgres DSN (default: the server's DATABASE_URL setting)")
    args = ap.parse_args(argv)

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
