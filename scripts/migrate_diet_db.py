#!/usr/bin/env python3
"""One-time migration of the legacy Sequelize database into the new schema.

Source : ~/diet.db           table `diet_diary` (Sequelize, underscored columns)
Target : ./data/diet.db      table `meals`      (server/app/db.py SCHEMA)

Row ids are preserved so nothing that references an id is silently renumbered.
The script prints a verification report (row counts plus a per-date SUM(calories)
comparison over a sample of dates) and exits non-zero if source and target
disagree, or if the legacy table/columns are missing.

Usage:
    python3 scripts/migrate_diet_db.py --dry-run      # inspect only, write nothing
    python3 scripts/migrate_diet_db.py                # migrate + verify
    python3 scripts/migrate_diet_db.py --source ~/diet.db --dest ./data/diet.db
"""
import argparse
import os
import pathlib
import re
import sqlite3
import sys
from datetime import datetime, timezone
from typing import NoReturn

ROOT = pathlib.Path(__file__).resolve().parents[1]

OLD_TABLE = "diet_diary"
NEW_TABLE = "meals"

# Columns the legacy Sequelize model defined (see backend/src/models/Meal.js).
OLD_COLUMNS = (
    "id", "date", "time", "meal_name", "quantity", "unit", "calories",
    "protein", "carbs", "fat", "fiber", "sugar", "notes", "created_at",
)
# Dropped by the new schema because it was never a column: meal_type is derived
# from `time` at read time. Nothing to migrate for it.
NEW_COLUMNS = OLD_COLUMNS[1:]

DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
OUT_TS = "%Y-%m-%dT%H:%M:%S"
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

INSERT_SQL = (
    f"INSERT INTO {NEW_TABLE} ({', '.join(('id',) + NEW_COLUMNS)})"
    f" VALUES ({', '.join('?' for _ in ('id',) + NEW_COLUMNS)})"
)


def fail(message) -> NoReturn:
    print(f"\nERROR: {message}", file=sys.stderr)
    raise SystemExit(1)


def normalise_date(value, issues):
    """DATEONLY -> YYYY-MM-DD."""
    text = str(value or "").strip()[:10]
    if not DATE_RE.match(text):
        issues["invalid_date"] += 1
    return text


def normalise_time(value, issues):
    """Sequelize TIME stores HH:MM:SS; the API contract is HH:MM."""
    text = str(value or "").strip()
    parts = text.split(":")
    if len(parts) >= 2 and parts[0].isdigit() and parts[1].isdigit():
        if len(parts) >= 3 and parts[2] not in ("", "00"):
            issues["time_seconds_dropped"] += 1
        return f"{int(parts[0]):02d}:{int(parts[1]):02d}"
    issues["invalid_time"] += 1
    return text


def normalise_timestamp(value, issues, fallback_date):
    """Sequelize wrote e.g. '2024-01-15 08:30:00.000 +00:00'; the new schema
    stores '%Y-%m-%dT%H:%M:%S' in UTC."""
    if value is None or str(value).strip() == "":
        issues["created_at_missing"] += 1
        return f"{fallback_date}T00:00:00"
    if isinstance(value, (int, float)):
        return datetime.fromtimestamp(value, timezone.utc).strftime(OUT_TS)
    text = str(value).strip()
    for fmt in IN_TS_FORMATS:
        try:
            parsed = datetime.strptime(text, fmt)
        except ValueError:
            continue
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=timezone.utc)
        issues["created_at_normalised"] += 1
        return parsed.astimezone(timezone.utc).strftime(OUT_TS)
    # Keep the original text rather than lose the row; flag it in the report.
    issues["created_at_unparseable"] += 1
    return text


def open_source(path):
    if not path.is_file():
        fail(f"source database not found: {path}")
    try:
        # Read-only URI: the legacy database is never modified by this script.
        conn = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    except sqlite3.Error as exc:
        fail(f"cannot open source database {path}: {exc}")
    conn.row_factory = sqlite3.Row
    return conn


def inspect_source(conn):
    tables = {
        r["name"] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")
    }
    if OLD_TABLE not in tables:
        found = ", ".join(sorted(tables)) or "(none)"
        fail(
            f"legacy table `{OLD_TABLE}` is not present in the source database.\n"
            f"  Tables found: {found}\n"
            f"  Refusing to create an empty target database. Check --source points at the\n"
            f"  Sequelize database (backend/src/config/database.js used ~/diet.db)."
        )
    columns = {r["name"] for r in conn.execute(f"PRAGMA table_info({OLD_TABLE})")}
    missing = [c for c in OLD_COLUMNS if c not in columns]
    if missing:
        fail(
            f"legacy table `{OLD_TABLE}` is missing expected column(s): {', '.join(missing)}\n"
            f"  Columns found: {', '.join(sorted(columns)) or '(none)'}\n"
            f"  Refusing to migrate a partial schema."
        )


def read_source(conn):
    return conn.execute(
        f"SELECT {', '.join(OLD_COLUMNS)} FROM {OLD_TABLE} ORDER BY id"
    ).fetchall()


def map_rows(rows):
    issues = {
        "invalid_date": 0, "invalid_time": 0, "time_seconds_dropped": 0,
        "created_at_missing": 0, "created_at_normalised": 0, "created_at_unparseable": 0,
    }
    records = []
    for row in rows:
        date = normalise_date(row["date"], issues)
        values = (
            row["id"], date, normalise_time(row["time"], issues), row["meal_name"],
            row["quantity"], row["unit"], row["calories"], row["protein"], row["carbs"],
            row["fat"], row["fiber"], row["sugar"], row["notes"],
            normalise_timestamp(row["created_at"], issues, date),
        )
        records.append(values)
    return records, issues


def per_date_totals(conn, table, date_expr="date"):
    rows = conn.execute(
        f"SELECT {date_expr} AS d, COUNT(*) AS n, COALESCE(SUM(calories), 0) AS s"
        f" FROM {table} GROUP BY {date_expr}"
    ).fetchall()
    return {r["d"]: (r["n"], r["s"]) for r in rows}


def sample_dates(dates, count):
    ordered = sorted(d for d in dates if d)
    if len(ordered) <= count:
        return ordered
    half = count // 2
    return ordered[:half] + ordered[-(count - half):]


def write_dest(dest_path, records, force):
    """Create the target schema via the server's own db module (so the DDL is
    never duplicated here) and insert every row in one transaction.

    Returns (conn, pre_existing_count); the caller closes the connection. A
    non-zero pre_existing_count means nothing was written.
    """
    os.environ["SQLITE_PATH"] = str(dest_path)
    sys.path.insert(0, str(ROOT / "server"))
    from app.config import get_settings
    from app.db import get_conn, init_db

    get_settings.cache_clear()
    init_db()

    conn = get_conn()
    existing = conn.execute(f"SELECT COUNT(*) c FROM {NEW_TABLE}").fetchone()["c"]
    if existing and not force:
        return conn, existing
    try:
        # sqlite3 opens the transaction implicitly; executemany + commit is
        # therefore all-or-nothing and a failure leaves the target untouched.
        conn.executemany(INSERT_SQL, records)
        conn.commit()
    except BaseException:
        conn.rollback()
        conn.close()
        raise
    return conn, 0


def print_report(source_path, dest_path, source_rows, records, issues,
                 source_totals, dest_totals, sampled, dest_conn):
    new_count = dest_conn.execute(f"SELECT COUNT(*) c FROM {NEW_TABLE}").fetchone()["c"]
    old_dates = sorted({r[1] for r in records if r[1]})

    print("\n" + "=" * 68)
    print("MIGRATION VERIFICATION REPORT")
    print("=" * 68)
    print(f"source     : {source_path}  (table `{OLD_TABLE}`)")
    print(f"destination: {dest_path}  (table `{NEW_TABLE}`)")
    print(f"date range : {old_dates[0] if old_dates else '-'} .. "
          f"{old_dates[-1] if old_dates else '-'}")
    print(f"distinct dates: {len(old_dates)}")

    print("\n-- row counts " + "-" * 54)
    print(f"  {OLD_TABLE} (source) : {len(source_rows)}")
    print(f"  {NEW_TABLE} (target)  : {new_count}")
    counts_ok = len(source_rows) == new_count
    print(f"  match               : {'YES' if counts_ok else 'NO  <-- DATA LOSS'}")

    print(f"\n-- per-date SUM(calories) over {len(sampled)} sampled date(s) " + "-" * 24)
    print(f"  {'date':<12} {'old n':>6} {'new n':>6} {'old kcal':>12} {'new kcal':>12}  ok")
    sums_ok = True
    for d in sampled:
        old_n, old_s = source_totals.get(d, (0, 0.0))
        new_n, new_s = dest_totals.get(d, (0, 0.0))
        ok = old_n == new_n and abs(float(old_s) - float(new_s)) < 0.01
        sums_ok = sums_ok and ok
        print(f"  {d or '(blank)':<12} {old_n:>6} {new_n:>6} {float(old_s):>12.2f} "
              f"{float(new_s):>12.2f}  {'YES' if ok else 'NO'}")

    print("\n-- field mapping notes " + "-" * 47)
    print(f"  time HH:MM:SS -> HH:MM (seconds dropped) : {issues['time_seconds_dropped']}")
    print(f"  created_at normalised to UTC ISO         : {issues['created_at_normalised']}")
    print(f"  created_at missing (derived from date)   : {issues['created_at_missing']}")
    print(f"  created_at unparseable (kept verbatim)   : {issues['created_at_unparseable']}")
    print(f"  invalid date values                      : {issues['invalid_date']}")
    print(f"  invalid time values                      : {issues['invalid_time']}")
    print("  meal_type: not migrated (derived from `time` at read time)")

    print("\n" + "=" * 68)
    if counts_ok and sums_ok:
        print("RESULT: OK — row counts and all sampled calorie totals match.")
    else:
        print("RESULT: MISMATCH — do NOT delete the legacy database. Investigate first.")
    print("=" * 68)
    return 0 if (counts_ok and sums_ok) else 1


def main():
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    ap.add_argument("--source", default="~/diet.db", help="legacy Sequelize database")
    ap.add_argument("--dest", default=str(ROOT / "data" / "diet.db"),
                    help="new database (default: <repo>/data/diet.db)")
    ap.add_argument("--dry-run", action="store_true", help="inspect and report; write nothing")
    ap.add_argument("--sample-dates", type=int, default=10,
                    help="how many dates to compare per-date SUM(calories) for")
    ap.add_argument("--force", action="store_true",
                    help="migrate into a destination that already holds meals")
    args = ap.parse_args()

    source_path = pathlib.Path(args.source).expanduser()
    dest_path = pathlib.Path(args.dest).expanduser()
    if args.sample_dates < 1:
        fail("--sample-dates must be at least 1")

    conn = open_source(source_path)
    try:
        inspect_source(conn)
        source_rows = read_source(conn)
        records, issues = map_rows(source_rows)
        source_totals = per_date_totals(conn, OLD_TABLE, "substr(date, 1, 10)")
    finally:
        conn.close()

    print(f"source     : {source_path} (table `{OLD_TABLE}`)")
    print(f"destination: {dest_path} (table `{NEW_TABLE}`)")
    print(f"rows read  : {len(source_rows)}")

    if not source_rows:
        print("\nThe legacy table exists but is empty — nothing to migrate.")
        print("The destination schema has NOT been created.")
        return 0

    if args.dry_run:
        print("\n-- dry run: no destination file was created or modified --")
        print(f"would insert {len(records)} row(s), preserving original ids "
              f"{records[0][0]}..{records[-1][0]}")
        print("\nfirst mapped row(s) as they would be written:")
        header = ("id",) + NEW_COLUMNS
        for record in records[:3]:
            print("  " + ", ".join(f"{k}={v!r}" for k, v in zip(header, record)))
        print("\nmapping notes:")
        for key, value in issues.items():
            print(f"  {key:<28}: {value}")
        print("\nRe-run without --dry-run to perform the migration.")
        return 0

    if dest_path == source_path:
        fail("--source and --dest must differ")

    try:
        dest_conn, pre_existing = write_dest(dest_path, records, args.force)
    except sqlite3.IntegrityError as exc:
        fail(f"insert failed, destination rolled back and left unchanged: {exc}")
    except sqlite3.Error as exc:
        fail(f"destination database error: {exc}")

    if pre_existing:
        dest_conn.close()
        fail(
            f"destination {dest_path} already contains {pre_existing} meal(s).\n"
            f"  Nothing was written. Move it aside, or re-run with --force to append\n"
            f"  (ids are preserved, so overlapping ids will abort with an integrity error)."
        )

    try:
        dest_totals = per_date_totals(dest_conn, NEW_TABLE)
        sampled = sample_dates(source_totals.keys(), args.sample_dates)
        return print_report(source_path, dest_path, source_rows, records, issues,
                            source_totals, dest_totals, sampled, dest_conn)
    finally:
        dest_conn.close()


if __name__ == "__main__":
    sys.exit(main())
