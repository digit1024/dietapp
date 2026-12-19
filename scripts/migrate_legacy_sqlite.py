#!/usr/bin/env python3
"""One-time migration of the retired Node app's SQLite database into Postgres.

Source : a legacy `diet.db` (the retired Node app)
    * ``diet_diary`` -> ``<schema>.meals``   attributed to one user account
    * ``foods``       -> ``<schema>.foods``  the global ingredient reference
Target : DATABASE_URL / DB_SCHEMA (the same settings the server uses).

Unlike ``scripts/migrate_diet_db.py`` (which preserved ids for the B1
single-user cut-over), this script:
    * attributes every diary row to a named account, creating it if necessary;
    * lets Postgres assign fresh meal ids (the target may already contain other
      users' meals, so preserving legacy ids would collide);
    * migrates the food reference into the post-0007 product shape: one
      ``foods`` row per fdc_id (source='fdc', source_id=str(fdcId), macros,
      canonical ``portions``, legacy extras in ``origin_data``) plus a
      ``food_texts`` row per language. Idempotency moved with the data —
      ``ON CONFLICT (source, source_id)`` + ``ON CONFLICT (food_id, lang)``
      replace the old ``(fdc_id, language)`` conflict target, so the counted
      "inserted" is exactly the number of new ``(fdc_id, language)`` pairs;
    * **decodes the legacy double-encoded JSON** in the three foods JSON
      columns (the SQLite TEXT held a JSON string whose content is itself a
      JSON array) and stores real ``jsonb`` under ``origin_data``.

Safety:
    * meals are guarded: a target user that already has meals aborts unless
      ``--force``, which deletes that user's meals first and reports the count;
    * foods are never deleted or altered — only missing ``(fdc_id, language)``
      pairs are inserted;
    * ``--dry-run`` writes nothing at all (not even the schema);
    * every write runs in one transaction and is rolled back on any validation
      or verification failure, so the target is never left half-migrated.

The script prints a verification report (source vs migrated/skipped, a
per-date ``SUM(calories)`` comparison for the target user over every date, and
foods inserted/skipped/invalid) and exits non-zero on mismatch.

Usage:
    python3 scripts/migrate_legacy_sqlite.py --dry-run
    python3 scripts/migrate_legacy_sqlite.py --username digit1024
    python3 scripts/migrate_legacy_sqlite.py --sqlite ~/diet.db \
        --username digit1024 --user-password 'a-strong-password'
"""
import argparse
import json
import os
import pathlib
import re
import secrets
import sqlite3
import sys
from datetime import datetime, time as time_type, timezone
from typing import NoReturn
from urllib.parse import urlsplit, urlunsplit

ROOT = pathlib.Path(__file__).resolve().parents[1]

MEAL_SOURCE_TABLE = "diet_diary"
FOOD_SOURCE_TABLE = "foods"

MEAL_SOURCE_COLUMNS = (
    "id", "date", "time", "meal_name", "quantity", "unit", "calories",
    "protein", "carbs", "fat", "fiber", "sugar", "notes", "created_at",
)
FOOD_SOURCE_COLUMNS = (
    "id", "fdc_id", "ndb_number", "description", "food_class", "food_category",
    "scientific_name", "calories", "protein", "carbs", "fat", "all_nutrients",
    "food_portions", "nutrient_conversion_factors", "data_type",
    "publication_date", "is_historical_reference", "created_at", "updated_at",
)

MEAL_INSERT_COLUMNS = (
    "user_id", "date", "time", "meal_name", "quantity", "unit", "calories",
    "protein", "carbs", "fat", "fiber", "sugar", "notes", "created_at",
)
# Post-0007 write shape: the legacy (fdc_id, language) row becomes a foods
# PRODUCT plus one food_texts row per language.
FOOD_INSERT_COLUMNS = (
    "source", "source_id", "calories", "protein", "carbs", "fat",
    "portions", "origin_data", "created_at", "updated_at",
)
# Legacy fields kept inside origin_data (as decoded jsonb — the script already
# decodes the double-encoded TEXT; canonical portions derive from it).
ORIGIN_KEYS = (
    "ndb_number", "food_class", "food_category", "scientific_name",
    "all_nutrients", "food_portions", "nutrient_conversion_factors",
    "data_type", "publication_date", "is_historical_reference",
)
FOOD_JSON_COLUMNS = ("all_nutrients", "food_portions", "nutrient_conversion_factors")

MEAL_INSERT_SQL = (
    f"INSERT INTO meals ({', '.join(MEAL_INSERT_COLUMNS)})"
    f" VALUES ({', '.join('%s' for _ in MEAL_INSERT_COLUMNS)})"
)
FOOD_INSERT_SQL = (
    f"INSERT INTO foods ({', '.join(FOOD_INSERT_COLUMNS)})"
    f" VALUES ('fdc', %s, %s, %s, %s, %s, CAST(%s AS jsonb), CAST(%s AS jsonb),"
    " %s, %s)"
    " ON CONFLICT (source, source_id) DO NOTHING RETURNING id"
)
FOOD_TEXT_INSERT_SQL = (
    "INSERT INTO food_texts (food_id, lang, name)"
    " VALUES (%s, %s, %s)"
    " ON CONFLICT (food_id, lang) DO NOTHING"
)

DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
IN_TS_FORMATS = (
    "%Y-%m-%dT%H:%M:%S.%f%z",
    "%Y-%m-%dT%H:%M:%S%z",
    "%Y-%m-%d %H:%M:%S.%f %z",
    "%Y-%m-%d %H:%M:%S %z",
    "%Y-%m-%dT%H:%M:%S.%f",
    "%Y-%m-%dT%H:%M:%S",
    "%Y-%m-%d %H:%M:%S.%f",
    "%Y-%m-%d %H:%M:%S",
)


class MigrationError(Exception):
    """A user-presentable failure. The message is printed; nothing else is."""


def fail(message) -> NoReturn:
    raise MigrationError(message)


def _bootstrap_app_path() -> None:
    """Make ``import app`` work both from the repo and inside the server image.

    * Repo checkout: ``app`` lives at ``<repo>/server/app``.
    * ``dietapp-server`` image: ``app`` is already importable from ``/srv``
      (``PYTHONPATH=/srv``); nothing needs adding.
    * Override: ``DIETAPP_SERVER_PATH`` points at the directory containing an
      ``app`` package.

    Candidates are inserted in reverse so the first one ends up first on
    ``sys.path``. Inserting a directory that already resolves ``app`` is
    harmless (same package).
    """
    candidates = []
    override = os.environ.get("DIETAPP_SERVER_PATH")
    if override:
        candidates.append(pathlib.Path(override))
    candidates.append(ROOT / "server")
    for candidate in reversed(candidates):
        if (candidate / "app").is_dir():
            sys.path.insert(0, str(candidate))
    try:
        import app.config  # noqa: F401
    except ModuleNotFoundError as exc:
        fail(
            "cannot import the server 'app' package. Run this from a repo "
            "checkout, set DIETAPP_SERVER_PATH to the directory containing "
            f"'app', or use the dietapp-server image. ({exc})"
        )


def _build_parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(
        prog="migrate_legacy_sqlite.py",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    ap.add_argument("--sqlite", default="~/diet.db", help="legacy SQLite database path")
    ap.add_argument(
        "--database-url", help="target Postgres DSN (default: the server's DATABASE_URL)"
    )
    ap.add_argument("--schema", help="target schema (default: the server's DB_SCHEMA)")
    ap.add_argument("--username", default="digit1024", help="account that owns the meals")
    ap.add_argument(
        "--user-password",
        default=None,
        help="password to set if the account must be created (else one is generated)",
    )
    ap.add_argument(
        "--no-create-user", action="store_true", help="abort instead of creating the account"
    )
    ap.add_argument("--language", default="en", help="foods language tag (default: en)")
    ap.add_argument(
        "--meals", action=argparse.BooleanOptionalAction, default=True,
        help="migrate diary rows into meals (default: on)",
    )
    ap.add_argument(
        "--foods", action=argparse.BooleanOptionalAction, default=True,
        help="migrate the food/ingredient reference (default: on)",
    )
    ap.add_argument("--dry-run", action="store_true", help="report; write nothing")
    ap.add_argument(
        "--force", action="store_true",
        help="delete the target user's existing meals before re-inserting",
    )
    return ap


def _build_settings(args):
    from pydantic import ValidationError

    from app.config import Settings, get_settings

    overrides = {}
    if args.database_url:
        overrides["database_url"] = args.database_url
    if args.schema:
        overrides["db_schema"] = args.schema
    if not overrides:
        return get_settings()
    try:
        return Settings(**overrides)
    except ValidationError as exc:
        first = exc.errors()[0]
        field = ".".join(str(p) for p in first["loc"]) or "settings"
        fail(f"invalid {field}: {first['msg']}")


def redact_dsn(url: str) -> str:
    """DSN for display, password masked (never log a secret)."""
    parts = urlsplit(url)
    netloc = parts.netloc
    if "@" in netloc:
        creds, _, host = netloc.rpartition("@")
        user, _, _ = creds.partition(":")
        netloc = f"{user}:***@{host}"
    return urlunsplit(parts._replace(netloc=netloc))


def open_source(path: pathlib.Path):
    if not path.is_file():
        fail(f"source database not found: {path}")
    try:
        # Read-only URI: the legacy database is never modified by this script.
        conn = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    except sqlite3.Error as exc:
        fail(f"cannot open source database {path}: {exc}")
    conn.row_factory = sqlite3.Row
    return conn


def inspect_source(conn, need_meals: bool, need_foods: bool) -> None:
    tables = {
        r["name"] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")
    }
    checks = []
    if need_meals:
        checks.append((MEAL_SOURCE_TABLE, MEAL_SOURCE_COLUMNS))
    if need_foods:
        checks.append((FOOD_SOURCE_TABLE, FOOD_SOURCE_COLUMNS))
    found = ", ".join(sorted(tables)) or "(none)"
    for table, columns in checks:
        if table not in tables:
            fail(
                f"legacy table `{table}` is not present in the source database.\n"
                f"  Tables found: {found}\n"
                f"  Refusing to migrate a partial schema."
            )
        present = {r["name"] for r in conn.execute(f"PRAGMA table_info({table})")}
        missing = [c for c in columns if c not in present]
        if missing:
            fail(
                f"legacy table `{table}` is missing expected column(s): "
                f"{', '.join(missing)}\n"
                f"  Columns found: {', '.join(sorted(present)) or '(none)'}"
            )


def read_meals(conn):
    return conn.execute(
        f"SELECT {', '.join(MEAL_SOURCE_COLUMNS)} FROM {MEAL_SOURCE_TABLE} ORDER BY id"
    ).fetchall()


def read_foods(conn):
    return conn.execute(
        f"SELECT {', '.join(FOOD_SOURCE_COLUMNS)} FROM {FOOD_SOURCE_TABLE} ORDER BY id"
    ).fetchall()


def to_float(value):
    if value is None:
        return None
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def to_int(value):
    if value is None or (isinstance(value, str) and value.strip() == ""):
        return None
    try:
        return int(value)
    except (TypeError, ValueError):
        return None


def to_bool(value) -> bool:
    if value is None:
        return False
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return value != 0
    return str(value).strip().lower() in ("1", "true", "t", "yes", "y")


def normalise_date(value, issues):
    """DATEONLY text -> datetime.date, or None when impossible (row skipped)."""
    text = str(value or "").strip()[:10]
    if not DATE_RE.match(text):
        issues["rows_skipped_invalid_date"] += 1
        return None
    try:
        return datetime.strptime(text, "%Y-%m-%d").date()
    except ValueError:
        issues["rows_skipped_invalid_date"] += 1
        return None


def normalise_time(value, issues):
    """Legacy TIME -> ``datetime.time`` truncated to HH:MM."""
    text = str(value or "").strip()
    parts = text.split(":")
    if len(parts) >= 2 and parts[0].isdigit() and parts[1].isdigit():
        if len(parts) >= 3 and parts[2] not in ("", "00"):
            issues["time_seconds_dropped"] += 1
        try:
            return time_type(int(parts[0]), int(parts[1]))
        except ValueError:
            issues["rows_skipped_invalid_time"] += 1
            return None
    issues["rows_skipped_invalid_time"] += 1
    return None


def _parse_timestamp(value, fallback):
    """Parse the legacy timestamp formats, falling back to ``fallback``."""
    if value is None or str(value).strip() == "":
        return fallback
    if isinstance(value, (int, float)):
        return datetime.fromtimestamp(value, timezone.utc)
    text = str(value).strip()
    for fmt in IN_TS_FORMATS:
        try:
            parsed = datetime.strptime(text, fmt)
        except ValueError:
            continue
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=timezone.utc)
        return parsed.astimezone(timezone.utc)
    return fallback


def normalise_timestamp(value, issues, fallback_date):
    if value is None or str(value).strip() == "":
        issues["created_at_missing"] += 1
        return datetime.combine(fallback_date, time_type(0, 0), tzinfo=timezone.utc)
    if isinstance(value, (int, float)):
        return datetime.fromtimestamp(value, timezone.utc)
    text = str(value).strip()
    for fmt in IN_TS_FORMATS:
        try:
            parsed = datetime.strptime(text, fmt)
        except ValueError:
            continue
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=timezone.utc)
        issues["created_at_normalised"] += 1
        return parsed.astimezone(timezone.utc)
    issues["created_at_unparseable"] += 1
    return datetime.combine(fallback_date, time_type(0, 0), tzinfo=timezone.utc)


def map_meals(rows):
    issues = {
        "rows_skipped_invalid_date": 0,
        "rows_skipped_invalid_time": 0,
        "rows_skipped_missing_field": 0,
        "time_seconds_dropped": 0,
        "created_at_missing": 0,
        "created_at_normalised": 0,
        "created_at_unparseable": 0,
    }
    records = []
    for row in rows:
        date = normalise_date(row["date"], issues)
        if date is None:
            continue
        meal_time = normalise_time(row["time"], issues)
        if meal_time is None:
            continue
        name = (row["meal_name"] or "").strip()
        unit = (row["unit"] or "").strip()
        quantity = to_float(row["quantity"])
        calories = to_float(row["calories"])
        if not name or not unit or quantity is None or calories is None:
            issues["rows_skipped_missing_field"] += 1
            continue
        records.append({
            "date": date,
            "time": meal_time,
            "meal_name": name,
            "quantity": quantity,
            "unit": unit,
            "calories": calories,
            "protein": to_float(row["protein"]),
            "carbs": to_float(row["carbs"]),
            "fat": to_float(row["fat"]),
            "fiber": to_float(row["fiber"]),
            "sugar": to_float(row["sugar"]),
            "notes": row["notes"],
            "created_at": normalise_timestamp(row["created_at"], issues, date),
        })
    return records, issues


def decode_json_field(value):
    """Decode a legacy (possibly double-encoded) JSON TEXT value.

    The retired app stored e.g. ``'"[{\\"type\\": ...}]"'``: the SQLite TEXT is
    a JSON string whose content is itself a JSON array. Parse once; if the
    result is still a string, parse again. Only a dict/list is accepted (a
    scalar or unparseable value becomes SQL NULL rather than a JSON string).
    """
    if isinstance(value, (dict, list)):
        return value
    if value is None:
        return None
    if isinstance(value, bytes):
        value = value.decode("utf-8", "replace")
    text = str(value).strip()
    if not text:
        return None
    try:
        parsed = json.loads(text)
    except (TypeError, ValueError):
        return None
    if isinstance(parsed, str):
        try:
            parsed = json.loads(parsed)
        except (TypeError, ValueError):
            return None
    if isinstance(parsed, (dict, list)):
        return parsed
    return None


def map_foods(rows):
    now = datetime.now(timezone.utc)
    records = []
    invalid = 0
    for row in rows:
        fdc_id = to_int(row["fdc_id"])
        description = row["description"]
        if fdc_id is None or fdc_id <= 0 or description is None or not str(description).strip():
            invalid += 1
            continue
        records.append({
            "fdc_id": fdc_id,
            "ndb_number": to_int(row["ndb_number"]),
            "description": str(description),
            "food_class": row["food_class"],
            "food_category": row["food_category"],
            "scientific_name": row["scientific_name"],
            "calories": to_float(row["calories"]),
            "protein": to_float(row["protein"]),
            "carbs": to_float(row["carbs"]),
            "fat": to_float(row["fat"]),
            "all_nutrients": decode_json_field(row["all_nutrients"]),
            "food_portions": decode_json_field(row["food_portions"]),
            "nutrient_conversion_factors": decode_json_field(
                row["nutrient_conversion_factors"]
            ),
            "data_type": row["data_type"],
            "publication_date": row["publication_date"],
            "is_historical_reference": to_bool(row["is_historical_reference"]),
            "created_at": _parse_timestamp(row["created_at"], now),
            "updated_at": _parse_timestamp(row["updated_at"], now),
        })
    return records, invalid


def _connect(settings):
    import psycopg
    from psycopg import sql as pg_sql

    conn = psycopg.connect(settings.database_url)
    conn.execute(
        pg_sql.SQL("SET search_path TO {}, public").format(
            pg_sql.Identifier(settings.db_schema)
        )
    )
    return conn


def _table_exists(conn, schema: str, table: str) -> bool:
    row = conn.execute(
        "SELECT 1 FROM information_schema.tables"
        " WHERE table_schema = %s AND table_name = %s",
        (schema, table),
    ).fetchone()
    return row is not None


def ensure_user(conn, username: str, password_arg, allow_create: bool):
    """Return ``(user_id, generated_password)``; idempotent when the user exists."""
    from app.security import hash_password
    from app.users import MIN_PASSWORD_LENGTH

    row = conn.execute("SELECT id FROM users WHERE username = %s", (username,)).fetchone()
    if row is not None:
        return row[0], None
    if not allow_create:
        fail(
            f"user {username!r} does not exist and --no-create-user was given. "
            "Create it first or allow this script to create it."
        )
    generated = password_arg is None
    password = secrets.token_urlsafe(24) if generated else password_arg
    if len(password) < MIN_PASSWORD_LENGTH:
        fail(f"--user-password must be at least {MIN_PASSWORD_LENGTH} characters")
    inserted = conn.execute(
        "INSERT INTO users (username, password_hash, role, status, approved_at)"
        " VALUES (%s, %s, 'user', 'active', now())"
        " ON CONFLICT (username) DO NOTHING RETURNING id",
        (username, hash_password(password)),
    ).fetchone()
    if inserted is None:  # lost a race: the row exists now
        row = conn.execute(
            "SELECT id FROM users WHERE username = %s", (username,)
        ).fetchone()
        return row[0], None
    user_id = inserted[0]
    conn.execute(
        "INSERT INTO user_settings (user_id) VALUES (%s) ON CONFLICT (user_id) DO NOTHING",
        (user_id,),
    )
    return user_id, (password if generated else None)


def _meal_values(user_id: int, record: dict):
    return (
        user_id, record["date"], record["time"], record["meal_name"],
        record["quantity"], record["unit"], record["calories"], record["protein"],
        record["carbs"], record["fat"], record["fiber"], record["sugar"],
        record["notes"], record["created_at"],
    )


def insert_meals(conn, user_id: int, records) -> int:
    if not records:
        return 0
    with conn.cursor() as cur:
        cur.executemany(MEAL_INSERT_SQL, [_meal_values(user_id, r) for r in records])
    return len(records)


def _food_product_values(record: dict):
    """Bound parameters for FOOD_INSERT_SQL (product row) of one legacy record."""
    from psycopg.types.json import Jsonb

    from app.portions import canonical_portions

    origin = {key: record.get(key) for key in ORIGIN_KEYS}
    return [
        str(record["fdc_id"]),  # source_id
        record["calories"],
        record["protein"],
        record["carbs"],
        record["fat"],
        Jsonb(canonical_portions(record["food_portions"])),  # portions
        Jsonb(origin),  # origin_data (already decoded by map_foods)
        record["created_at"],
        record["updated_at"],
    ]


def insert_foods(conn, records, language: str) -> int:
    """Insert product + text rows; returns the number of NEW
    (fdc_id, language) pairs — the metric the old per-row insert counted."""
    inserted = 0
    for record in records:
        # _connect() returns plain tuple rows (this script never sets dict_row).
        row = conn.execute(FOOD_INSERT_SQL, _food_product_values(record)).fetchone()
        food_id = row[0] if row else conn.execute(
            "SELECT id FROM foods WHERE source = 'fdc' AND source_id = %s",
            (str(record["fdc_id"]),),
        ).fetchone()[0]
        cur = conn.execute(
            FOOD_TEXT_INSERT_SQL, (food_id, language, record["description"])
        )
        inserted += cur.rowcount or 0
    return inserted


def source_meal_totals(records):
    totals = {}
    for record in records:
        key = record["date"].isoformat()
        count, calories = totals.get(key, (0, 0.0))
        totals[key] = (count + 1, calories + float(record["calories"] or 0))
    return totals


def target_meal_totals(conn, user_id: int):
    rows = conn.execute(
        "SELECT to_char(date, 'YYYY-MM-DD') AS d, COUNT(*) AS n,"
        " COALESCE(SUM(calories), 0) AS s"
        " FROM meals WHERE user_id = %s GROUP BY date",
        (user_id,),
    ).fetchall()
    totals = {row[0]: (row[1], float(row[2])) for row in rows}
    return totals, sum(row[1] for row in rows)


def _totals_match(source, target) -> bool:
    for date in sorted(set(source) | set(target)):
        old_n, old_s = source.get(date, (0, 0.0))
        new_n, new_s = target.get(date, (0, 0.0))
        if old_n != new_n or round(float(old_s), 2) != round(float(new_s), 2):
            return False
    return True


def _food_stats(conn, language: str, records):
    # Post-0007 the (fdc_id, language) pair reads as product JOIN text row; the
    # decoded jsonb arrays live under origin_data, so 'double-encoded' here
    # means a legacy JSON *string* value inside origin_data (must stay 0).
    expected_ids = sorted({str(r["fdc_id"]) for r in records})
    if not expected_ids:
        return 0, 0, 0
    pair_filter = (
        " FROM foods f JOIN food_texts t ON t.food_id = f.id"
        " WHERE t.lang = %s AND f.source = 'fdc' AND f.source_id = ANY(%s)"
    )
    present = conn.execute(
        f"SELECT COUNT(*){pair_filter}", (language, expected_ids)
    ).fetchone()[0]
    double_encoded = conn.execute(
        f"SELECT COUNT(*){pair_filter} AND ("
        " jsonb_typeof(f.origin_data->'all_nutrients') = 'string'"
        " OR jsonb_typeof(f.origin_data->'food_portions') = 'string'"
        " OR jsonb_typeof(f.origin_data->'nutrient_conversion_factors')"
        " = 'string')",
        (language, expected_ids),
    ).fetchone()[0]
    return len(expected_ids), present, double_encoded


def _report_header(source_path, dest_label, args, source_meals, source_foods):
    print(f"source     : {source_path}")
    if args.meals:
        print(f"  {MEAL_SOURCE_TABLE}: {source_meals} row(s)")
    if args.foods:
        print(f"  {FOOD_SOURCE_TABLE}: {source_foods} row(s)")
    print(f"destination: {dest_label}")
    print(f"user       : {args.username!r}   foods language: {args.language!r}")


def _print_meal_table(source, target, limit=None):
    dates = sorted(set(source) | set(target))
    if limit is not None:
        dates = dates[:limit]
    print(f"  {'date':<12} {'old n':>6} {'new n':>6} {'old kcal':>12} {'new kcal':>12}  ok")
    ok = True
    for date in dates:
        old_n, old_s = source.get(date, (0, 0.0))
        new_n, new_s = target.get(date, (0, 0.0))
        match = old_n == new_n and round(float(old_s), 2) == round(float(new_s), 2)
        ok = ok and match
        print(
            f"  {date:<12} {old_n:>6} {new_n:>6} {float(old_s):>12.2f} "
            f"{float(new_s):>12.2f}  {'YES' if match else 'NO'}"
        )
    return ok


def _dry_run(settings, dest_label, source_path, args, source_meals,
             meal_records, meal_issues, source_foods, food_records, food_invalid):
    conn = _connect(settings)
    try:
        user_id = None
        if _table_exists(conn, settings.db_schema, "users"):
            row = conn.execute(
                "SELECT id FROM users WHERE username = %s", (args.username,)
            ).fetchone()
            user_id = row[0] if row else None
        existing_meals = 0
        if (
            args.meals and user_id is not None
            and _table_exists(conn, settings.db_schema, "meals")
        ):
            existing_meals = conn.execute(
                "SELECT COUNT(*) FROM meals WHERE user_id = %s", (user_id,)
            ).fetchone()[0]
        existing_foods = set()
        if (
            args.foods and food_records
            and _table_exists(conn, settings.db_schema, "foods")
            and _table_exists(conn, settings.db_schema, "food_texts")
        ):
            # (source_id, lang) pairs that already exist (post-0007 shape).
            fdc_ids = sorted({str(r["fdc_id"]) for r in food_records})
            existing_foods = {
                r[0] for r in conn.execute(
                    "SELECT f.source_id FROM foods f"
                    " JOIN food_texts t ON t.food_id = f.id"
                    " WHERE t.lang = %s AND f.source = 'fdc'"
                    " AND f.source_id = ANY(%s)",
                    (args.language, fdc_ids),
                ).fetchall()
            }
    finally:
        conn.rollback()
        conn.close()

    print("\n" + "=" * 68)
    print("MIGRATION DRY RUN — nothing was written")
    print("=" * 68)
    _report_header(source_path, dest_label, args, source_meals, source_foods)

    if args.meals:
        skipped = sum(meal_issues.values()) - (
            meal_issues["time_seconds_dropped"]
            + meal_issues["created_at_missing"]
            + meal_issues["created_at_normalised"]
            + meal_issues["created_at_unparseable"]
        )
        print("\n-- meals " + "-" * 58)
        if user_id is None:
            if args.no_create_user:
                print(f"  user: would ABORT — {args.username!r} does not exist")
            else:
                print(f"  user: would CREATE {args.username!r} (role=user, status=active)")
        else:
            print(f"  user: exists (id={user_id})")
        if existing_meals and not args.force:
            print(
                f"  would ABORT — user already has {existing_meals} meal(s);"
                " re-run with --force"
            )
        else:
            if existing_meals and args.force:
                print(f"  would DELETE {existing_meals} existing meal(s) for the user")
            print(f"  would insert : {len(meal_records)}")
        print(f"  skipped (invalid/impossible): {skipped}")
        for key, value in meal_issues.items():
            print(f"    {key:<30}: {value}")

    if args.foods:
        would_skip = sum(1 for r in food_records if str(r["fdc_id"]) in existing_foods)
        print("\n-- foods " + "-" * 58)
        print(f"  would insert        : {len(food_records) - would_skip}")
        print(f"  would skip (exists) : {would_skip}")
        print(f"  invalid             : {food_invalid}")

    print("\nRESULT: dry run complete. Re-run without --dry-run to migrate.")
    print("=" * 68)
    return 0


def _apply(settings, dest_label, source_path, args, source_meals, meal_records,
           meal_issues, source_foods, food_records, food_invalid):
    from app.db import run_migrations

    run_migrations(settings)
    conn = _connect(settings)
    try:
        user_id, generated_password = ensure_user(
            conn, args.username, args.user_password, not args.no_create_user
        )
        meal_deleted = 0
        meals_inserted = 0
        if args.meals:
            existing = conn.execute(
                "SELECT COUNT(*) FROM meals WHERE user_id = %s", (user_id,)
            ).fetchone()[0]
            if existing and not args.force:
                conn.rollback()
                fail(
                    f"user {args.username!r} already has {existing} meal(s). "
                    "Nothing was written. Re-run with --force to replace them."
                )
            if existing and args.force:
                conn.execute("DELETE FROM meals WHERE user_id = %s", (user_id,))
                meal_deleted = existing
            meals_inserted = insert_meals(conn, user_id, meal_records)
        foods_inserted = 0
        if args.foods:
            foods_inserted = insert_foods(conn, food_records, args.language)

        source_totals = source_meal_totals(meal_records)
        target_totals, target_meal_count = ({}, 0)
        if args.meals:
            target_totals, target_meal_count = target_meal_totals(conn, user_id)
        food_expected = food_present = food_double = 0
        if args.foods:
            food_expected, food_present, food_double = _food_stats(
                conn, args.language, food_records
            )

        meals_ok = (not args.meals) or (
            target_meal_count == len(meal_records)
            and _totals_match(source_totals, target_totals)
        )
        foods_ok = (not args.foods) or (
            food_present == food_expected and food_double == 0
        )
        ok = meals_ok and foods_ok
        if ok:
            conn.commit()
        else:
            conn.rollback()
    except BaseException:
        conn.rollback()
        conn.close()
        raise
    conn.close()

    if generated_password:
        print(
            f"\nCreated user {args.username!r}. Generated password (shown once): "
            f"{generated_password}"
        )

    skipped_meals = sum(meal_issues.values()) - (
        meal_issues["time_seconds_dropped"]
        + meal_issues["created_at_missing"]
        + meal_issues["created_at_normalised"]
        + meal_issues["created_at_unparseable"]
    )

    print("\n" + "=" * 68)
    print("MIGRATION VERIFICATION REPORT")
    print("=" * 68)
    _report_header(source_path, dest_label, args, source_meals, source_foods)
    print(f"target user id: {user_id}")

    if args.meals:
        print("\n-- meals " + "-" * 58)
        print(f"  source rows          : {source_meals}")
        print(f"  migrated             : {meals_inserted}")
        print(f"  skipped (invalid)    : {skipped_meals}")
        if meal_deleted:
            print(f"  replaced (--force)   : {meal_deleted} old row(s) deleted")
        print(f"  target meal count    : {target_meal_count} (user {user_id})")
        print(f"  counts match         : {'YES' if target_meal_count == len(meal_records) else 'NO'}")
        print("\n  per-date SUM(calories) over all dates:")
        _print_meal_table(source_totals, target_totals)
        for key, value in meal_issues.items():
            print(f"  {key:<30}: {value}")

    if args.foods:
        print("\n-- foods " + "-" * 58)
        print(f"  source rows          : {source_foods}")
        print(f"  inserted             : {foods_inserted}")
        print(f"  skipped (exists)     : {len(food_records) - foods_inserted}")
        print(f"  invalid              : {food_invalid}")
        print(f"  present (language {args.language!r}): {food_present} / {food_expected}")
        print(f"  double-encoded jsonb : {food_double} (must be 0)")

    print("\n" + "=" * 68)
    if ok:
        print("RESULT: OK — counts, per-date calorie totals and JSONB all match.")
    else:
        print("RESULT: MISMATCH — the transaction was rolled back. Investigate first.")
    print("=" * 68)
    return 0 if ok else 1


def run(args) -> int:
    if not args.meals and not args.foods:
        fail("both --no-meals and --no-foods were given — nothing to migrate")
    source_path = pathlib.Path(args.sqlite).expanduser()
    settings = _build_settings(args)
    dest_label = redact_dsn(settings.database_url) + f" [schema {settings.db_schema}]"

    conn = open_source(source_path)
    try:
        inspect_source(conn, args.meals, args.foods)
        meal_rows = read_meals(conn) if args.meals else []
        food_rows = read_foods(conn) if args.foods else []
    finally:
        conn.close()

    meal_records, meal_issues = map_meals(meal_rows)
    food_records, food_invalid = map_foods(food_rows) if args.foods else ([], 0)

    if args.dry_run:
        return _dry_run(
            settings, dest_label, source_path, args, len(meal_rows),
            meal_records, meal_issues, len(food_rows), food_records,
            food_invalid,
        )
    return _apply(
        settings, dest_label, source_path, args, len(meal_rows), meal_records,
        meal_issues, len(food_rows), food_records, food_invalid,
    )


def main(argv=None) -> int:
    args = _build_parser().parse_args(argv)
    # Resolve ``app`` regardless of how main() was reached (repo script, the
    # server image, or an importer). ``--help`` exits during parse_args first.
    _bootstrap_app_path()
    try:
        return run(args)
    except MigrationError as exc:
        print(f"\nERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
