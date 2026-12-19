"""Migration 0010 (owner ruling C): the legacy-Sample re-tag contract.

Pins (the live lab DB hit exactly this cohort — INCIDENT.md 2026-12-18):

* the OPERATOR PRE-MIGRATION PATH end to end: legacy rows at 0006 with
  negative fdc_id, the documented renumber UPDATE, then the full
  0006→head chain — the cohort lands source='custom' with the band ids,
  origin_data.legacy_fdc_id = the ORIGINAL negative id and the audit
  reason; real FDC rows never move; recipe lines keep pointing at the
  same rows;
* the flip statements are idempotent (replay changes nothing), and the
  0010 downgrade restores source='fdc' + strips exactly the two added
  keys (upgrade/downgrade/cycle re-tag converges);* the two worded preflights REFUSE (exit EXIT_DATA, database stays at
  0009): a band row whose data_type is not 'Sample', and a custom-row
  collision on (source, source_id); after the repair the migration runs.

Probe-database lifecycle mirrors tests/test_off_foods_schema.py.
"""

import importlib.util
import os
import pathlib

import psycopg
import pytest
from alembic import command
from conftest import TEST_DATABASE_URL, _with_dbname
from psycopg import sql as pg_sql
from psycopg.rows import dict_row

from app.config import Settings
from app.db import EXIT_DATA, _alembic_config

SERVER = pathlib.Path(__file__).resolve().parents[1]
PROBE_DB = f"dietapp_p010_probe_{os.getpid()}"
PROBE_SCHEMA = "probe0010"

_spec = importlib.util.spec_from_file_location(
    "m0010", SERVER / "alembic" / "versions" / "0010_retag_legacy_samples.py")
m0010 = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(m0010)  # module level is op-call-free by design

_BASE = m0010._BASE
_REASON = m0010.REASON

# The live cohort shape: negative-id Sample seeds + real Foundation controls.
_LEGACY_ROWS = [
    {"fdc_id": -1, "language": "en", "description": "Chicken breast, cooked",
     "calories": 165.0, "data_type": "Sample"},
    {"fdc_id": -2, "language": "en", "description": "White rice, cooked",
     "calories": 130.0, "data_type": "Sample"},
    {"fdc_id": -12, "language": "en", "description": "Milk, 2%",
     "calories": 50.0, "data_type": "Sample"},
    {"fdc_id": 777, "language": "en", "description": "Bagel, plain",
     "calories": 250.0, "data_type": "Foundation"},
    {"fdc_id": 161234, "language": "en", "description": "Olive oil, FDC",
     "calories": 884.0, "data_type": "Foundation"},
]


@pytest.fixture
def probe_url():
    admin_url = _with_dbname(TEST_DATABASE_URL, "postgres")

    def _admin(sqltext: str):
        with psycopg.connect(admin_url, autocommit=True) as conn:
            conn.execute(pg_sql.SQL(sqltext).format(pg_sql.Identifier(PROBE_DB)))

    _admin("DROP DATABASE IF EXISTS {} WITH (FORCE)")
    _admin("CREATE DATABASE {}")
    try:
        yield _with_dbname(TEST_DATABASE_URL, PROBE_DB)
    finally:
        _admin("DROP DATABASE IF EXISTS {} WITH (FORCE)")


def _probe_conn(url: str):
    conn = psycopg.connect(url, autocommit=True, row_factory=dict_row)
    conn.execute(
        pg_sql.SQL("SET search_path TO {}, public").format(
            pg_sql.Identifier(PROBE_SCHEMA)
        )
    )
    return conn


def _settings(probe_url: str) -> Settings:
    return Settings(database_url=probe_url, db_schema=PROBE_SCHEMA)


def _seed_legacy(conn):
    ids = {}
    for row in _LEGACY_ROWS:
        inserted = conn.execute(
            "INSERT INTO foods (fdc_id, language, description, calories, "
            "data_type) VALUES (%s, %s, %s, %s, %s) RETURNING id",
            (row["fdc_id"], row["language"], row["description"],
             row["calories"], row["data_type"]),
        ).fetchone()
        ids[row["fdc_id"]] = inserted["id"]
    return ids


def _renumber(conn):
    """The operator's documented repair (0007 preflight message + INCIDENT.md)."""
    cur = conn.execute(
        f"UPDATE foods SET fdc_id = {_BASE} - fdc_id WHERE fdc_id < 0")
    return cur.rowcount


def test_live_path_legacy_seed_renumber_retag_cycle(probe_url):
    settings = _settings(probe_url)
    cfg = _alembic_config(settings)
    command.upgrade(cfg, "0006")

    with _probe_conn(probe_url) as conn:
        ids = _seed_legacy(conn)
        # Recipe lines on two Sample rows (the live shape: demo recipe +
        # the user's real recipe line on "Milk, 2%").
        recipe = conn.execute(
            "INSERT INTO recipes (name, servings) VALUES ('Probe recipe', 1) "
            "RETURNING id").fetchone()
        for fid in (ids[-1], ids[-12]):
            conn.execute(
                "INSERT INTO recipe_ingredients (recipe_id, food_id, grams, "
                "position) VALUES (%s, %s, 100, 1)", (recipe["id"], fid))
        assert _renumber(conn) == 3
        assert conn.execute(
            "SELECT count(*) AS n FROM foods WHERE fdc_id <= 0").fetchone()["n"] == 0

    command.upgrade(cfg, "0010")

    with _probe_conn(probe_url) as conn:
        assert conn.execute("SELECT version_num FROM alembic_version"). \
            fetchone()["version_num"] == "0010"

        cohort = conn.execute(
            "SELECT id, source, source_id, origin_data "
            "FROM foods WHERE source = 'custom' ORDER BY source_id").fetchall()
        assert [r["source_id"] for r in cohort] == [
            str(_BASE + 1), str(_BASE + 2), str(_BASE + 12)]
        assert [r["id"] for r in cohort] == [ids[-1], ids[-2], ids[-12]]
        for r, orig in zip(cohort, (-1, -2, -12)):
            assert r["origin_data"]["legacy_fdc_id"] == orig
            assert r["origin_data"]["retagged_reason"] == _REASON
            assert r["origin_data"]["data_type"] == "Sample"

        # Real FDC rows untouched (control), including wire back-cast fields.
        fdc = conn.execute(
            "SELECT source_id FROM foods WHERE source = 'fdc' "
            "ORDER BY source_id").fetchall()
        assert [r["source_id"] for r in fdc] == ["161234", "777"]

        # Display texts + recipe references survived keyed on the same ids.
        assert conn.execute(
            "SELECT t.name FROM food_texts t JOIN foods f ON f.id = t.food_id "
            "WHERE f.source = 'custom' AND f.source_id = %s",
            (str(_BASE + 12),)).fetchone()["name"] == "Milk, 2%"
        refs = conn.execute(
            "SELECT food_id FROM recipe_ingredients WHERE recipe_id = %s "
            "ORDER BY food_id", (recipe["id"],)).fetchall()
        assert [r["food_id"] for r in refs] == sorted([ids[-1], ids[-12]])
        dangling = conn.execute(
            "SELECT count(*) AS n FROM recipe_ingredients ri "
            "LEFT JOIN foods f ON f.id = ri.food_id WHERE f.id IS NULL"
        ).fetchone()["n"]
        assert dangling == 0


def test_replay_idempotent_and_downgrade_restores(probe_url):
    settings = _settings(probe_url)
    cfg = _alembic_config(settings)
    command.upgrade(cfg, "0006")
    with _probe_conn(probe_url) as conn:
        _seed_legacy(conn)
        assert _renumber(conn) == 3
    command.upgrade(cfg, "0010")

    with _probe_conn(probe_url) as conn:
        before = conn.execute(
            "SELECT md5(string_agg(id::text || source || source_id || "
            "origin_data::text, ',' ORDER BY id)) AS dig FROM foods "
            "WHERE source = 'custom'").fetchone()["dig"]
        # Replay the flip statements directly (an interrupted-rerun analogue):
        # the source='fdc' predicate matches nothing now — zero change.
        for stmt in m0010.upgrade_statements(PROBE_SCHEMA):
            conn.execute(stmt)
        after = conn.execute(
            "SELECT md5(string_agg(id::text || source || source_id || "
            "origin_data::text, ',' ORDER BY id)) AS dig FROM foods "
            "WHERE source = 'custom'").fetchone()["dig"]
        assert after == before
        assert conn.execute("SELECT count(*) AS n FROM foods "
                            "WHERE source = 'custom'").fetchone()["n"] == 3

    command.downgrade(cfg, "0009")
    with _probe_conn(probe_url) as conn:
        rows = conn.execute(
            "SELECT source, count(*) AS n FROM foods GROUP BY source "
            "ORDER BY source").fetchall()
        assert {r["source"]: r["n"] for r in rows} == {"fdc": 5}
        restored = conn.execute(
            "SELECT origin_data FROM foods WHERE source_id = %s",
            (str(_BASE + 1),)).fetchone()
        assert "legacy_fdc_id" not in restored["origin_data"]
        assert "retagged_reason" not in restored["origin_data"]

    command.upgrade(cfg, "0010")
    with _probe_conn(probe_url) as conn:
        assert conn.execute(
            "SELECT count(*) AS n FROM foods WHERE source = 'custom' "
            "AND origin_data->>'legacy_fdc_id' = '-1'").fetchone()["n"] == 1


def _stage_at_0009(cfg, probe_url, rows):
    command.upgrade(cfg, "0009")
    with _probe_conn(probe_url) as conn:
        for r in rows:
            conn.execute(
                "INSERT INTO foods (source, source_id, origin_data, portions) "
                "VALUES (%s, %s, %s::jsonb, '[]'::jsonb)",
                (r["source"], r["source_id"], r["origin_data"]))


def test_band_row_without_sample_marker_refuses(probe_url, capsys):
    settings = _settings(probe_url)
    cfg = _alembic_config(settings)
    _stage_at_0009(cfg, probe_url, [
        {"source": "fdc", "source_id": str(_BASE + 500),
         "origin_data": '{"data_type": "Foundation"}'},
    ])
    with pytest.raises(SystemExit) as ei:
        command.upgrade(cfg, "0010")
    assert ei.value.code == EXIT_DATA
    assert "Cannot upgrade 0010" in capsys.readouterr().err

    with _probe_conn(probe_url) as conn:
        assert conn.execute("SELECT version_num FROM alembic_version") \
            .fetchone()["version_num"] == "0009"
        assert conn.execute(
            "SELECT source FROM foods WHERE source_id = %s",
            (str(_BASE + 500),)).fetchone()["source"] == "fdc"

        conn.execute("DELETE FROM foods")  # the operator's repair
    command.upgrade(cfg, "0010")
    with _probe_conn(probe_url) as conn:
        assert conn.execute("SELECT version_num FROM alembic_version") \
            .fetchone()["version_num"] == "0010"


def test_custom_collision_refuses_then_runs_after_repair(probe_url, capsys):
    band = str(_BASE + 7)
    settings = _settings(probe_url)
    cfg = _alembic_config(settings)
    _stage_at_0009(cfg, probe_url, [
        {"source": "fdc", "source_id": band,
         "origin_data": '{"data_type": "Sample"}'},
        {"source": "custom", "source_id": band, "origin_data": "{}"},
    ])
    with pytest.raises(SystemExit) as ei:
        command.upgrade(cfg, "0010")
    assert ei.value.code == EXIT_DATA
    assert "collide" in capsys.readouterr().err

    with _probe_conn(probe_url) as conn:
        assert conn.execute("SELECT version_num FROM alembic_version") \
            .fetchone()["version_num"] == "0009"
        conn.execute("DELETE FROM foods WHERE source = 'custom'")
    command.upgrade(cfg, "0010")
    with _probe_conn(probe_url) as conn:
        assert conn.execute(
            "SELECT source FROM foods WHERE source_id = %s",
            (band,)).fetchone()["source"] == "custom"


def test_empty_target_is_a_noop(probe_url):
    settings = _settings(probe_url)
    cfg = _alembic_config(settings)
    command.upgrade(cfg, "0010")  # never had a legacy cohort at all
    with _probe_conn(probe_url) as conn:
        assert conn.execute("SELECT version_num FROM alembic_version") \
            .fetchone()["version_num"] == "0010"
        assert conn.execute("SELECT count(*) AS n FROM foods") \
            .fetchone()["n"] == 0
