#!/usr/bin/env python3
"""One-time migration of the legacy Sequelize database into the Postgres schema.

Source : ~/diet.db           table `diet_diary` (Sequelize sqlite, underscored columns)
Target : DATABASE_URL        table `<db_schema>.meals` (server/alembic/versions/0001)

Row ids are preserved (and the identity sequence re-sequenced afterwards) so
nothing that references an id is silently renumbered. Every migrated meal is
attributed to the seeded admin user — meals.user_id is NOT NULL since B1;
per-user attribution arrives with phase B2.

The script prints a verification report (row counts plus a per-date
SUM(calories) comparison over a sample of dates) and exits non-zero if source
and target disagree, or if the legacy table/columns are missing.

Unlike the old sqlite target, Postgres rejects impossible dates/times instead
of storing arbitrary text: such rows are SKIPPED and counted in the report
rather than migrated verbatim.

Usage:
    python3 scripts/migrate_diet_db.py --dry-run      # inspect only, write nothing
    python3 scripts/migrate_diet_db.py                # migrate + verify
    python3 scripts/migrate_diet_db.py --source ~/diet.db \
        --database-url postgresql://user:pw@host:5432/dietapp
"""
import argparse
import pathlib
import re
import sqlite3
import sys
from datetime import datetime, time as time_type, timezone
from typing import NoReturn

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "server"))

OLD_TABLE = "diet_diary"
NEW_TABLE = "meals"

# Columns the legacy Sequelize model defined (see backend/src/models/Meal.js).
OLD_COLUMNS = (
    "id", "date", "time", "meal_name", "quantity", "unit", "calories",
    "protein", "carbs", "fat", "fiber", "sugar", "notes", "created_at",
)
# Dropped by the new schema because it was never a column: meal_type is derived
# from `time` at read time. Nothing to migrate for it. user_id is added at
# write time (the seeded admin).
NEW_COLUMNS = OLD_COLUMNS[1:]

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

INSERT_SQL = (
    f"INSERT INTO {NEW_TABLE} ({', '.join(('id', 'user_id') + NEW_COLUMNS)})"
    f" VALUES ({', '.join('%s' for _ in ('id', 'user_id') + NEW_COLUMNS)})"
)


def fail(message) -> NoReturn:
    print(f"\nERROR: {message}", file=sys.stderr)
    raise SystemExit(1)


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
    """Sequelize TIME stores HH:MM:SS; the target column is a real TIME."""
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


def normalise_timestamp(value, issues, fallback_date):
    """Sequelize wrote e.g. '2024-01-15 08:30:00.000 +00:00'; the target
    column is timestamptz."""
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
    # Unparseable: keep the row, anchor created_at at the meal date (the old
    # script kept the raw text; timestamptz cannot hold arbitrary strings).
    issues["created_at_unparseable"] += 1
    return datetime.combine(fallback_date, time_type(0, 0), tzinfo=timezone.utc)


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
            f"  Refusing to migrate nothing. Check --source points at the\n"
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
        "rows_skipped_invalid_date": 0, "rows_skipped_invalid_time": 0,
        "time_seconds_dropped": 0,
        "created_at_missing": 0, "created_at_normalised": 0, "created_at_unparseable": 0,
    }
    records = []
    for row in rows:
        date = normalise_date(row["date"], issues)
        if date is None:
            continue  # Postgres cannot store the impossible value verbatim
        time = normalise_time(row["time"], issues)
        if time is None:
            continue
        records.append((
            row["id"], date, time, row["meal_name"],
            row["quantity"], row["unit"], row["calories"], row["protein"],
            row["carbs"], row["fat"], row["fiber"], row["sugar"], row["notes"],
            normalise_timestamp(row["created_at"], issues, date),
        ))
    return records, issues


def source_per_date_totals(conn):
    rows = conn.execute(
        f"SELECT substr(date, 1, 10) AS d, COUNT(*) AS n, COALESCE(SUM(calories), 0) AS s"
        f" FROM {OLD_TABLE} GROUP BY substr(date, 1, 10)"
    ).fetchall()
    return {r["d"]: (r["n"], r["s"]) for r in rows}


def dest_per_date_totals(conn):
    rows = conn.execute(
        f"SELECT to_char(date, 'YYYY-MM-DD') AS d, COUNT(*) AS n,"
        f" COALESCE(SUM(calories), 0) AS s FROM {NEW_TABLE} GROUP BY date"
    ).fetchall()
    return {r[0]: (r[1], r[2]) for r in rows}


def sample_dates(dates, count):
    ordered = sorted(d for d in dates if d)
    if len(ordered) <= count:
        return ordered
    half = count // 2
    return ordered[:half] + ordered[-(count - half):]


def ensure_admin(conn, settings) -> int:
    """The meals.user_id every migrated row is attributed to (B1: one user)."""
    from app.security import effective_admin_hash

    row = conn.execute(
        "SELECT id FROM users WHERE username = %s", (settings.admin_user,)
    ).fetchone()
    if row:
        return row[0]
    inserted = conn.execute(
        "INSERT INTO users (username, password_hash, role, status)"
        " VALUES (%s, %s, 'admin', 'active') ON CONFLICT (username) DO NOTHING"
        " RETURNING id",
        (settings.admin_user, effective_admin_hash(settings)),
    ).fetchone()
    if inserted:
        return inserted[0]
    # Lost an insert race: the row exists now, re-read it.
    return conn.execute(
        "SELECT id FROM users WHERE username = %s", (settings.admin_user,)
    ).fetchone()[0]


def write_dest(settings, records, force):
    """Migrate into Postgres in a single transaction.

    Returns (conn, pre_existing_count); the caller closes the connection. A
    non-zero pre_existing_count means nothing was written.
    """
    import psycopg
    from psycopg import sql as pg_sql

    from app.db import run_migrations

    run_migrations(settings)

    conn = psycopg.connect(settings.database_url)
    conn.execute(
        pg_sql.SQL("SET search_path TO {}, public").format(
            pg_sql.Identifier(settings.db_schema)
        )
    )
    existing = conn.execute(f"SELECT COUNT(*) FROM {NEW_TABLE}").fetchone()[0]
    if existing and not force:
        conn.rollback()
        return conn, existing
    try:
        user_id = ensure_admin(conn, settings)
        rows = [(r[0], user_id) + r[1:] for r in records]
        # One transaction: executemany + commit is all-or-nothing, and a
        # failure leaves the target untouched.
        with conn.cursor() as cur:
            cur.executemany(INSERT_SQL, rows)
        # Ids were inserted explicitly; resequence the identity so future
        # inserts do not collide with the preserved legacy ids.
        conn.execute(
            "SELECT setval(pg_get_serial_sequence(%s, 'id'),"
            " COALESCE((SELECT MAX(id) FROM meals), 1))",
            (f"{settings.db_schema}.{NEW_TABLE}",),
        )
        conn.commit()
    except BaseException:
        conn.rollback()
        conn.close()
        raise
    return conn, 0


def print_report(source_path, dest_label, source_rows, records, issues,
                 source_totals, dest_totals, sampled, dest_conn):
    new_count = dest_conn.execute(f"SELECT COUNT(*) FROM {NEW_TABLE}").fetchone()[0]
    old_dates = sorted({r[1].isoformat() for r in records})

    print("\n" + "=" * 68)
    print("MIGRATION VERIFICATION REPORT")
    print("=" * 68)
    print(f"source     : {source_path}  (table `{OLD_TABLE}`)")
    print(f"destination: {dest_label}  (table `{NEW_TABLE}`)")
    print(f"date range : {old_dates[0] if old_dates else '-'} .. "
          f"{old_dates[-1] if old_dates else '-'}")
    print(f"distinct dates: {len(old_dates)}")

    print("\n-- row counts " + "-" * 54)
    print(f"  {OLD_TABLE} (source) : {len(source_rows)}")
    print(f"  {NEW_TABLE} (target)  : {new_count}")
    skipped = issues["rows_skipped_invalid_date"] + issues["rows_skipped_invalid_time"]
    counts_ok = len(source_rows) - skipped == new_count
    print(f"  skipped (impossible date/time): {skipped}")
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
    print(f"  created_at normalised to UTC timestamptz : {issues['created_at_normalised']}")
    print(f"  created_at missing (derived from date)   : {issues['created_at_missing']}")
    print(f"  created_at unparseable (anchored at date): {issues['created_at_unparseable']}")
    print(f"  rows skipped, invalid date               : {issues['rows_skipped_invalid_date']}")
    print(f"  rows skipped, invalid time               : {issues['rows_skipped_invalid_time']}")
    print("  meal_type: not migrated (derived from `time` at read time)")
    print("  user_id: set to the seeded admin user (B1 single-account model)")

    print("\n" + "=" * 68)
    if counts_ok and sums_ok:
        print("RESULT: OK — row counts and all sampled calorie totals match.")
    else:
        print("RESULT: MISMATCH — do NOT delete the legacy database. Investigate first.")
    print("=" * 68)
    return 0 if (counts_ok and sums_ok) else 1


def redact_dsn(url: str) -> str:
    """DSN for display, password masked (never log a secret)."""
    from urllib.parse import urlsplit, urlunsplit

    parts = urlsplit(url)
    netloc = parts.netloc
    if "@" in netloc:
        creds, _, host = netloc.rpartition("@")
        user, _, _ = creds.partition(":")
        netloc = f"{user}:***@{host}"
    return urlunsplit(parts._replace(netloc=netloc))


def main():
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    ap.add_argument("--source", default="~/diet.db", help="legacy Sequelize database")
    ap.add_argument("--database-url",
                    help="target Postgres DSN (default: the server's DATABASE_URL)")
    ap.add_argument("--dry-run", action="store_true", help="inspect and report; write nothing")
    ap.add_argument("--sample-dates", type=int, default=10,
                    help="how many dates to compare per-date SUM(calories) for")
    ap.add_argument("--force", action="store_true",
                    help="migrate into a destination that already holds meals")
    args = ap.parse_args()

    source_path = pathlib.Path(args.source).expanduser()
    if args.sample_dates < 1:
        fail("--sample-dates must be at least 1")

    from app.config import Settings, get_settings

    settings = (
        Settings(database_url=args.database_url) if args.database_url else get_settings()
    )
    dest_label = redact_dsn(settings.database_url) + f" [schema {settings.db_schema}]"

    conn = open_source(source_path)
    try:
        inspect_source(conn)
        source_rows = read_source(conn)
        records, issues = map_rows(source_rows)
        source_totals = source_per_date_totals(conn)
    finally:
        conn.close()

    print(f"source     : {source_path} (table `{OLD_TABLE}`)")
    print(f"destination: {dest_label} (table `{NEW_TABLE}`)")
    print(f"rows read  : {len(source_rows)}")

    if not source_rows:
        print("\nThe legacy table exists but is empty — nothing to migrate.")
        return 0

    if args.dry_run:
        print("\n-- dry run: the destination database was not modified --")
        id_range = (
            f"{records[0][0]}..{records[-1][0]}" if records
            else "(none — every row was skipped)"
        )
        print(f"would insert {len(records)} row(s), preserving original ids {id_range}")
        print("\nfirst mapped row(s) as they would be written:")
        header = ("id",) + NEW_COLUMNS
        for record in records[:3]:
            print("  " + ", ".join(f"{k}={v!r}" for k, v in zip(header, record)))
        print("\nmapping notes:")
        for key, value in issues.items():
            print(f"  {key:<32}: {value}")
        print("\nRe-run without --dry-run to perform the migration.")
        return 0

    import psycopg

    try:
        dest_conn, pre_existing = write_dest(settings, records, args.force)
    except psycopg.IntegrityError as exc:
        fail(f"insert failed, destination rolled back and left unchanged: {exc}")
    except psycopg.Error as exc:
        fail(f"destination database error: {exc}")

    if pre_existing:
        dest_conn.close()
        fail(
            f"destination {dest_label} already contains {pre_existing} meal(s).\n"
            f"  Nothing was written. Re-run with --force to append\n"
            f"  (ids are preserved, so overlapping ids will abort with an integrity error)."
        )

    try:
        dest_totals = dest_per_date_totals(dest_conn)
        # Compare only dates that could actually be migrated; impossible dates
        # are excluded here and reported via the skip counters instead.
        valid_dates = {r[1].isoformat() for r in records}
        comparable = [d for d in source_totals if d in valid_dates]
        sampled = sample_dates(comparable, args.sample_dates)
        return print_report(source_path, dest_label, source_rows, records, issues,
                            source_totals, dest_totals, sampled, dest_conn)
    finally:
        dest_conn.close()


if __name__ == "__main__":
    sys.exit(main())
