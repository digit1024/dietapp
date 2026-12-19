"""P6a migration rehearsal (0011 backfill + 0012 rename) on an EPHEMERAL db.

The standing drill, automated: build the ladder from EMPTY at 0010, plant
legacy-shaped rows (odd units, NULL macros, the exact float arithmetic the
live 81 rows use), step 0010→0011→0012, and pin:

* the backfill derivation (snapshot = flat * 100 / quantity, NULL-preserving,
  created_at inherited, label/grams/unit verbatim);
* byte-parity of per-day 2-dp sums old-flat vs new-items (the property the
  production-clone rehearsal checked on real rows — here on adversarial ones);
* meals rows are NOT rewritten by the upgrade (byte-identical before/after);
* worded refusals: quantity 0 / > 5000 / NaN and non-finite calories refuse
  the upgrade with the database staying at 0010 and nothing left behind;
* downgrade refusal (>1 item meal) and the exact-restore downgrade;
* 0012 FK/CHECK survival: template line → food NO ACTION delete still blocked;
  ownership CASCADE/SET NULL confdeltype intact; meal_items FK behaviour.

(The full-suite `test_migrations_are_idempotent_and_downgradeable` covers the
empty-ladder walk; this file owns the DATA behaviour. The production-DUMP
replay is a deploy-time runbook step recorded in docs/STACK.md §6a — plan
P6a exit criterion.)
"""

import os

import psycopg
import pytest
from conftest import DB_SCHEMA, TEST_DATABASE_URL, _with_dbname
from psycopg import sql as pg_sql

from app.config import Settings
from app.db import (
    EXIT_DATA,
    _alembic_config,
    _current_revision,
    _head_revision,
)

MIG_DB = f"dietapp_p6a_mig_{os.getpid()}"

# (user, date, time, name, quantity, unit, cal, pro, carb, fat, fiber, sugar)
LEGACY_MEALS = [
    (1, "2024-05-01", "08:00", "Owsianka", 250.0, "g",
     350.5, 12.0, 55.0, 8.0, 6.0, 14.0),
    (1, "2024-05-01", "12:30", "Kefir", 1.0, "sztuka",
     95.0, None, None, None, None, None),
    (1, "2024-05-01", "22:00", "3 eggs", 3.0, "piece",
     430.0, 36.0, 2.0, 28.0, None, None),
    (1, "2024-05-02", "13:00", "Big bowl", 2660.0, "grams",
     1999.99, 100.5, 220.25, 60.125, 12.0, 30.0),
    (2, "2024-05-02", "09:00", "Solo", 0.5, "portion",
     33.333, None, 1.5, None, None, None),
]
_MACRO_KEYS = ("calories", "protein", "carbs", "fat", "fiber", "sugar")


def _settings(url=None):
    return Settings(database_url=url or _db_url(), db_schema=DB_SCHEMA)


def _db_url():
    return _with_dbname(TEST_DATABASE_URL, MIG_DB)


def _admin(sql_text):
    with psycopg.connect(_with_dbname(TEST_DATABASE_URL, "postgres"),
                         autocommit=True) as conn:
        conn.execute(pg_sql.SQL(sql_text).format(pg_sql.Identifier(MIG_DB)))


def _conn(url=None):
    conn = psycopg.connect(url or _db_url(), autocommit=True)
    conn.execute(pg_sql.SQL("SET search_path TO {}, public")
                 .format(pg_sql.Identifier(DB_SCHEMA)))
    return conn


def _to(url, revision):
    from alembic import command

    command.upgrade(_alembic_config(_settings(url)), revision)


def _down(url, steps):
    from alembic import command

    cur = int(_current_revision(_settings(url)))
    # revisions are zero-padded strings (0001..0012)
    command.downgrade(_alembic_config(_settings(url)), f"{cur - steps:04d}")


@pytest.fixture
def mig_db():
    """A dedicated database (never the session test DB) for ladder walks."""
    _admin("DROP DATABASE IF EXISTS {} WITH (FORCE)")
    _admin("CREATE DATABASE {}")
    yield _db_url()
    _admin("DROP DATABASE IF EXISTS {} WITH (FORCE)")


def _plant(url):
    with _conn(url) as conn:
        conn.execute("INSERT INTO users (id, username, password_hash)"
                     " OVERRIDING SYSTEM VALUE"
                     " SELECT unnest(ARRAY[1,2]), unnest(ARRAY['u1','u2']), 'x'")
        for (u, d, t, name, q, unit, cal, pro, carb, fat, fib, sug) in LEGACY_MEALS:
            conn.execute(
                "INSERT INTO meals (user_id, date, time, meal_name, quantity,"
                " unit, calories, protein, carbs, fat, fiber, sugar, notes,"
                " created_at)"
                " VALUES (%s, %s::date, %s::time, %s, %s, %s, %s, %s, %s, %s,"
                "         %s, %s, NULL, '2024-05-01T06:00:00+00')",
                (u, d, t, name, q, unit, cal, pro, carb, fat, fib, sug),
            )


MEAL_COLS = ("id", "user_id", "date", "time", "meal_name", "quantity", "unit",
             "calories", "protein", "carbs", "fat", "fiber", "sugar", "notes",
             "created_at")


def _dump_meals(url):
    with _conn(url) as conn:
        return conn.execute(
            "SELECT " + ", ".join(MEAL_COLS) + " FROM meals ORDER BY id"
        ).fetchall()


def _row_get(row, col):
    return row[MEAL_COLS.index(col)]


def _flat_day_sums(rows):
    """The OLD daily sums: flat columns, NULL-as-0, round(·,2)."""
    days = {}
    for row in rows:
        acc = days.setdefault((_row_get(row, "user_id"),
                               str(_row_get(row, "date"))), [0.0] * 6)
        for i, col in enumerate(_MACRO_KEYS):
            acc[i] += _row_get(row, col) or 0.0
    return {k: [round(v, 2) for v in vals] for k, vals in days.items()}


# ---------------------------------------------------------------------------
# 0011 backfill
# ---------------------------------------------------------------------------


def test_backfill_shape_and_parity(mig_db):
    _to(mig_db, "0010")
    _plant(mig_db)
    before = _dump_meals(mig_db)
    old_days = _flat_day_sums(before)

    _to(mig_db, "0011")
    assert _current_revision(_settings(mig_db)) == "0011"

    with _conn(mig_db) as conn:
        items = conn.execute(
            "SELECT meal_id, position, food_id, label, grams, unit,"
            "       macro_snapshot, created_at FROM meal_items ORDER BY meal_id"
        ).fetchall()
        after = _dump_meals(mig_db)

    assert [i[0] for i in items] == [_row_get(m, "id") for m in before]
    assert all(i[1] == 0 and i[2] is None for i in items)
    # the upgrade does NOT rewrite meals: byte-identical rows
    assert after == before

    new_days = {}
    for item, meal in zip(items, before):
        snap = item[6]
        qty = _row_get(meal, "quantity")
        assert item[3] == _row_get(meal, "meal_name")   # label
        assert item[4] == qty                           # grams
        assert item[5] == _row_get(meal, "unit")        # unit verbatim
        assert item[7] == _row_get(meal, "created_at")  # created_at inherited
        assert snap["source"] == "legacy" and snap["origin"] == "legacy"
        assert snap["food_source_id"] is None and snap["image_base"] is None
        acc = new_days.setdefault((_row_get(meal, "user_id"),
                                   str(_row_get(meal, "date"))), [0.0] * 6)
        for i, key in enumerate(_MACRO_KEYS):
            stored = _row_get(meal, key)
            assert snap[key] == (None if stored is None
                                 else stored * 100.0 / qty)
            acc[i] += (0.0 if snap[key] is None else snap[key]) * qty / 100.0

    # byte-parity of the 2-dp daily sums, items-derived vs old-flat
    assert set(new_days) == set(old_days)
    for key, old in old_days.items():
        assert [round(v, 2) for v in new_days[key]] == old, key


# ---------------------------------------------------------------------------
# preflight refusals (worded, nothing half-applied)
# ---------------------------------------------------------------------------

_BAD_ROWS = {
    "zero": ("INSERT INTO meals (user_id, date, time, meal_name, quantity,"
             " unit, calories) VALUES (1, '2024-05-03', '08:00', 'zero', 0,"
             " 'g', 10)"),
    "huge": ("INSERT INTO meals (user_id, date, time, meal_name, quantity,"
             " unit, calories) VALUES (1, '2024-05-03', '08:00', 'huge', 5001,"
             " 'g', 10)"),
    "nan": ("INSERT INTO meals (user_id, date, time, meal_name, quantity,"
            " unit, calories) VALUES (1, '2024-05-03', '08:00', 'nan',"
            " 'NaN', 'g', 10)"),
    "inf-calories": (
        "INSERT INTO meals (user_id, date, time, meal_name, quantity, unit,"
        " calories) VALUES (1, '2024-05-03', '08:00', 'inf', 100, 'g',"
        " 'Infinity')"),
    "nan-protein": (
        "INSERT INTO meals (user_id, date, time, meal_name, quantity, unit,"
        " calories, protein) VALUES (1, '2024-05-03', '08:00', 'nanpro', 100,"
        " 'g', 10, 'NaN')"),
}


@pytest.mark.parametrize("case", sorted(_BAD_ROWS))
def test_upgrade_refuses_with_words(mig_db, case, capsys):
    _to(mig_db, "0010")
    with _conn(mig_db) as conn:
        conn.execute("INSERT INTO users (id, username, password_hash)"
                     " OVERRIDING SYSTEM VALUE SELECT 1, 'u1', 'x'")
        conn.execute(_BAD_ROWS[case])
    from alembic import command

    # env.py routes MigrationDataError to the operator channel: printed words,
    # exit code EXIT_DATA (3), transaction rolled back (0007/0010 pattern).
    with pytest.raises(SystemExit) as ei:
        command.upgrade(_alembic_config(_settings(mig_db)), "0011")
    assert ei.value.code == EXIT_DATA, case
    err = capsys.readouterr().err
    assert "Cannot upgrade 0011" in err, (case, err)
    assert "Traceback" not in err
    assert _current_revision(_settings(mig_db)) == "0010"
    with _conn(mig_db) as conn:
        # the refusal happened BEFORE any change: no table, no rows touched
        assert conn.execute("SELECT to_regclass('meal_items')").fetchone()[0] is None
        assert conn.execute("SELECT is_nullable FROM information_schema.columns"
                            " WHERE table_schema = %s AND table_name = 'meals'"
                            "   AND column_name = 'quantity'",
                            (DB_SCHEMA,)).fetchone()[0] == "NO"


# ---------------------------------------------------------------------------
# 0012 rename survival + downgrade ladder
# ---------------------------------------------------------------------------


def test_rename_preserves_fks_and_downgrades(mig_db):
    _to(mig_db, "0010")
    with _conn(mig_db) as conn:
        conn.execute("INSERT INTO users (id, username, password_hash)"
                     " OVERRIDING SYSTEM VALUE SELECT 7, 'u7', 'x'")
        conn.execute("INSERT INTO foods (source, source_id, calories)"
                     " VALUES ('fdc', '4242', 100)")
        fid = conn.execute("SELECT id FROM foods WHERE source_id = '4242'") \
            .fetchone()[0]
        conn.execute("INSERT INTO recipes (owner_id, name, servings, created_by)"
                     " VALUES (7, 'Keep me', 2, 7)")
        rid = conn.execute("SELECT id FROM recipes").fetchone()[0]
        conn.execute("INSERT INTO recipe_ingredients (recipe_id, food_id,"
                     " grams, position) VALUES (%s, %s, 100, 0)", (rid, fid))
        conn.execute("INSERT INTO meals (user_id, date, time, meal_name,"
                     " quantity, unit, calories) VALUES (7,"
                     " '2024-05-09', '08:00', 'anchor', 100, 'g', 100)")
    meals_before = _dump_meals(mig_db)

    _to(mig_db, "head")
    assert _current_revision(_settings(mig_db)) == _head_revision(_settings(mig_db))
    with _conn(mig_db) as conn:
        assert conn.execute("SELECT template_id, food_id, grams"
                            " FROM template_items").fetchone() == (rid, fid, 100.0)
        confdel = dict(conn.execute(
            "SELECT conname, confdeltype FROM pg_constraint"
            " WHERE conrelid IN ('template_items'::regclass,"
            "                     'templates'::regclass, 'meal_items'::regclass)"))
        assert confdel["templates_owner_id_fkey"] == "c"       # CASCADE kept
        assert confdel["templates_created_by_fkey"] == "n"     # SET NULL kept
        assert confdel["template_items_food_id_fkey"] == "a"   # NO ACTION kept
        assert confdel["meal_items_meal_id_fkey"] == "c"
        assert confdel["meal_items_food_id_fkey"] == "n"
        assert "ck_templates_servings_positive" in confdel
        assert "ck_template_items_grams_positive" in confdel
        with pytest.raises(psycopg.errors.ForeignKeyViolation):
            conn.execute("DELETE FROM foods WHERE id = %s", (fid,))
        # meal_items -> foods SET NULL: history keeps label + snapshot
        conn.execute("INSERT INTO meal_items (meal_id, position, food_id,"
                     " label, grams, unit, macro_snapshot)"
                     " VALUES ((SELECT max(id) FROM meals), 0, %s, 'x', 10,"
                     " 'g', '{\"calories\": 1}')", (fid,))
        conn.execute("DELETE FROM template_items")
        conn.execute("DELETE FROM foods WHERE id = %s", (fid,))
        assert conn.execute(
            "SELECT food_id FROM meal_items WHERE label = 'x'").fetchone()[0] is None
        # drop the probe line again: the anchor meal must return to the
        # single-item shape the downgrade requires
        conn.execute("DELETE FROM meal_items WHERE label = 'x'")

    _down(mig_db, 1)  # head -> 0011: pure rename undo, data intact
    with _conn(mig_db) as conn:
        # the line was deleted above (the FK probe); the TABLE is back
        assert conn.execute("SELECT recipe_id FROM recipe_ingredients") \
            .fetchall() == []
        assert conn.execute("SELECT name FROM recipes").fetchone()[0] == "Keep me"
        with pytest.raises(psycopg.errors.UndefinedTable):
            conn.execute("SELECT 1 FROM template_items")
    _down(mig_db, 1)  # 0011 -> 0010
    assert _current_revision(_settings(mig_db)) == "0010"
    assert _dump_meals(mig_db) == meals_before  # byte-exact restore


def test_downgrade_refuses_multi_item_meals(mig_db, capsys):
    _to(mig_db, "head")
    with _conn(mig_db) as conn:
        conn.execute("INSERT INTO users (id, username, password_hash)"
                     " OVERRIDING SYSTEM VALUE SELECT 9, 'u9', 'x'")
        conn.execute("INSERT INTO meals (user_id, date, time, meal_name,"
                     " quantity, unit, calories) VALUES (9,"
                     " '2024-05-04', '08:00', 'pair', NULL, NULL, 300)")
        mid = conn.execute("SELECT max(id) FROM meals").fetchone()[0]
        for pos, label in enumerate(("a", "b")):
            conn.execute(
                "INSERT INTO meal_items (meal_id, position, label, grams,"
                " unit, macro_snapshot) VALUES (%s, %s, %s, 100, 'g',"
                " '{\"calories\": 100}'::jsonb)", (mid, pos, label))
    # the walk-down runs 0012 (rename undo) THEN 0011 (item drop) — the
    # preflight fires on the second step and the whole transaction rolls back.
    with pytest.raises(SystemExit) as ei:
        _down(mig_db, 2)
    assert ei.value.code == EXIT_DATA
    err = capsys.readouterr().err
    assert "MORE THAN ONE item" in err
    assert _current_revision(_settings(mig_db)) == "0012"

    # collapse to one line + repair the mirrors -> the walk-down completes
    with _conn(mig_db) as conn:
        conn.execute("DELETE FROM meal_items WHERE meal_id = %s AND position = 1",
                     (mid,))
        conn.execute("UPDATE meals SET quantity = 100, unit = 'g' WHERE id = %s",
                     (mid,))
    _down(mig_db, 2)
    assert _current_revision(_settings(mig_db)) == "0010"
