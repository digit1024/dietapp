"""P5 --merge-existing: the production-swap integration test (scratch DB).

Everything runs on a THROWAWAY database (`dietapp_p5_merge_<pid>`, module
fixture, migrated to head 0009 through the app's own alembic path, dropped
after) — the harness DB, `dietapp_off_dev` and the app DB are never touched.
The loader is driven in-process through 05_load.main() against tiny
SYNTHETIC stage CSVs (the real 3.3M batch is a dress-rehearsal run recorded
in scripts/off/README, not a unit test).

Contract pinned here:

* the P1 REFUSAL guard stays ACTIVE without --merge-existing (message +
  nothing changed) — end to end, not only the unit fake in test_off_normalize;
* with --merge-existing, live fdc/custom products (FDC fixture imported via
  scripts/import_foods.py, one custom row, one hand-seeded alias row,
  product_markets, multi-language food_texts) SURVIVE the swap under FRESH
  ids outside the stage-off id range, origin_data verbatim;
* template_items.food_id is re-anchored inside the same transaction:
  carried fdc/custom lines follow their product; an old OFF line moves to
  the new batch's row for the SAME barcode (source_id is the stable key —
  ids are not); a line whose OFF product VANISHED from the new dump keeps
  working against the carried-over product row (never dangling, never
  mis-pointed, never deleted);
* the FDC search wire shape is unchanged after the merge (fdc_id is an
  INT through the real app.foods.search_page path), recipe COUNT and the
  display-rule names are identical, no id collisions, re-running the same
  batch without --force is a no-op, --force converges to byte-identical
  ids, and --verify-only parity stays green.
"""

import asyncio
import csv
import importlib.util
import json
import os
import pathlib
import sys

import psycopg
import pytest
from conftest import TEST_DATABASE_URL, _with_dbname
from psycopg import sql as pg_sql
from psycopg.rows import dict_row

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "server"))

from app import off_rules  # noqa: E402
from app.config import Settings  # noqa: E402
from app.db import _alembic_config  # noqa: E402

_spec = importlib.util.spec_from_file_location(
    "off_load_script_merge_test", REPO / "scripts" / "off" / "05_load.py")
offload = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(offload)
_nspec = importlib.util.spec_from_file_location(
    "off_normalize_script_merge_test", REPO / "scripts" / "off" / "02_normalize.py")
norm = importlib.util.module_from_spec(_nspec)
_nspec.loader.exec_module(norm)
_fspec = importlib.util.spec_from_file_location(
    "import_foods_merge_test", REPO / "scripts" / "import_foods.py")
import_foods = importlib.util.module_from_spec(_fspec)
_fspec.loader.exec_module(import_foods)

SCRATCH_DB = f"dietapp_p5_merge_{os.getpid()}"
SCRATCH_SCHEMA = "dietapp"
SCRATCH_URL = _with_dbname(TEST_DATABASE_URL, SCRATCH_DB)
FIRST_DB = f"dietapp_p5_first_{os.getpid()}"
FIRST_URL = _with_dbname(TEST_DATABASE_URL, FIRST_DB)

# Stage-off codes (batch A / B). X1 SURVIVES batch B with a renamed product
# AND a different stage id (row order shift): the re-anchor case — a recipe
# line on old id 1 must follow the BARCODE to the new row, not the numerically
# identical id 1 which now holds X3 (exactly the B1 mis-direction scenario).
# X2 vanishes while a recipe line still references it (carried-product case);
# X5 vanishes UNreferenced (wholesale replacement — must be gone).
A_CODES = ["5901234100001", "5901234100002", "5901234100003",
           "5901234100004", "5901234100005"]
B_CODES = ["5901234100003", "5901234100004", "5901234100006",
           "5901234100001"]
VANISHED_CODE = A_CODES[1]
DROPPED_CODE = A_CODES[4]
REANCHOR_CODE = A_CODES[0]

_FDC_JSON = {
    "FoundationFoods": [
        {
            "fdcId": 1001, "description": "Yogurt, plain", "ndbNumber": 1001,
            "foodClass": "FinalFood",
            "foodCategory": {"description": "Dairy and Egg Products"},
            "dataType": "Foundation", "publicationDate": "1/1/2019",
            "foodNutrients": [
                {"nutrient": {"number": 208}, "amount": 61.0},
                {"nutrient": {"number": 203}, "amount": 3.5},
                {"nutrient": {"number": 205}, "amount": 4.7},
                {"nutrient": {"number": 204}, "amount": 3.3},
            ],
            "foodPortions": [{"id": 1, "amount": 1, "size": "8 oz",
                              "gramWeight": 227.0}],
        },
        {
            "fdcId": 1002, "description": "Ketchup, red", "ndbNumber": 1002,
            "foodClass": "FinalFood", "dataType": "Foundation",
            "foodNutrients": [{"nutrient": {"number": 208}, "amount": 101.0}],
        },
        {
            "fdcId": 1003, "description": "Sardines in oil", "ndbNumber": 1003,
            "foodClass": "FinalFood", "dataType": "Foundation",
            "isHistoricalReference": True,
            "foodNutrients": [{"nutrient": {"number": 208}, "amount": 208.0}],
        },
    ]
}


def _conn(url=None, autocommit=True):
    conn = psycopg.connect(url or SCRATCH_URL, autocommit=autocommit,
                           row_factory=dict_row)
    conn.execute(pg_sql.SQL("SET search_path TO {}, public").format(
        pg_sql.Identifier(SCRATCH_SCHEMA)))
    return conn


@pytest.fixture(scope="module")
def scratch_db():
    admin_url = _with_dbname(TEST_DATABASE_URL, "postgres")
    with psycopg.connect(admin_url, autocommit=True) as c:
        for name in (SCRATCH_DB, FIRST_DB):
            c.execute(pg_sql.SQL("DROP DATABASE IF EXISTS {} WITH (FORCE)").format(
                pg_sql.Identifier(name)))
            c.execute(pg_sql.SQL("CREATE DATABASE {}").format(
                pg_sql.Identifier(name)))
    try:
        settings = Settings(database_url=SCRATCH_URL, db_schema=SCRATCH_SCHEMA)
        from alembic import command
        command.upgrade(_alembic_config(settings), "head")
        yield SCRATCH_URL
    finally:
        with psycopg.connect(admin_url, autocommit=True) as c:
            for name in (SCRATCH_DB, FIRST_DB):
                c.execute(pg_sql.SQL("DROP DATABASE IF EXISTS {} WITH (FORCE)").format(
                    pg_sql.Identifier(name)))


# ------------------------------------------------------------------ stage CSVs --

def _write_batch(work: pathlib.Path, batch: str, codes_names):
    foods, texts, markets, aliases = [], [], [], []
    for fid, (code, name) in enumerate(codes_names, start=1):
        food = {c: "" for c in norm.FOODS_HEADER}
        food.update({
            "id": str(fid), "source": "off", "source_id": code,
            "brands": "Testmarka", "calories": "100", "protein": "5",
            "carbs": "10", "fat": "4", "nova_group": "4",
            "portions": json.dumps([{"key": "100g", "label": "100 g",
                                     "grams": 100.0}]),
            "origin_data": json.dumps({"main_lang": "pl"}),
            "import_batch": batch,
        })
        foods.append(food)
        texts.append({"food_id": str(fid), "lang": "pl", "name": name,
                      "generic_name": "", "ingredients_text": "",
                      "origin": "dump"})
        markets.append({"food_id": str(fid), "country": "PL", "is_primary": "true"})
        aliases.append({"food_id": str(fid), "lang": "pl", "term": "Nabial",
                        "kind": "category"})
    files = {
        "foods.csv": (norm.FOODS_HEADER, foods),
        "food_texts.csv": (norm.TEXTS_HEADER, texts),
        "product_markets.csv": (norm.MARKETS_HEADER, markets),
        "search_aliases.csv": (norm.ALIAS_HEADER, aliases),
    }
    for fname, (header, rows) in files.items():
        with (work / fname).open("w", newline="", encoding="utf-8") as fh:
            w = csv.DictWriter(fh, fieldnames=list(header))
            w.writeheader()
            w.writerows(rows)
    (work / "manifest.json").write_text(json.dumps({
        "batch_id": batch, "dump_sha": "(unverified)", "rows_in_dump": 9999,
        "rows_ready": len(foods), "rows_texts": len(texts),
        "rows_markets": len(markets), "rows_aliases": len(aliases),
    }), encoding="utf-8")
    return len(foods)


def _load(work: pathlib.Path, *extra, order="post", url=None):
    argv = ["--dsn", url or SCRATCH_URL, "--schema", SCRATCH_SCHEMA,
            "--work-dir", str(work), "--index-order", order, *extra]
    return offload.main(argv)


# ------------------------------------------------------------------ assertions --

def _non_off_products(conn):
    return {r["source_id"]: r for r in conn.execute(
        "SELECT id, source, source_id, origin_data FROM foods"
        " WHERE source IS DISTINCT FROM 'off'").fetchall()}


def _display_name(conn, food_id):
    """The display-row pick, verbatim through the shared rule source."""
    row = conn.execute(
        "SELECT t.name FROM food_texts t WHERE t.food_id = %s"
        f" ORDER BY {off_rules.legacy_display_order_sql('t')} LIMIT 1",
        (food_id,)).fetchone()
    return row["name"] if row else None


def _template_lines(conn, template_id):
    return conn.execute(
        "SELECT ri.position, ri.food_id, f.source, f.source_id,"
        f" (SELECT t.name FROM food_texts t WHERE t.food_id = f.id"
        f"  ORDER BY {off_rules.legacy_display_order_sql('t')} LIMIT 1) AS name"
        f" FROM \"{SCRATCH_SCHEMA}\".template_items ri"
        f" JOIN \"{SCRATCH_SCHEMA}\".foods f ON f.id = ri.food_id"
        " WHERE ri.template_id = %s ORDER BY ri.position", (template_id,)).fetchall()


def _seed_user_pl(conn):
    uid = conn.execute(
        "INSERT INTO users (username, password_hash, role, status)"
        " VALUES ('p5merge', 'x', 'user', 'active') RETURNING id").fetchone()["id"]
    conn.execute("INSERT INTO user_settings (user_id, preferences)"
                 " VALUES (%s, %s::jsonb)", (uid, json.dumps({"language": "pl"})))
    return uid


def _search_first_item(user_id, q):
    """One search_page call on the scratch DB through the REAL domain path."""
    from app import foods

    async def run():
        async with await psycopg.AsyncConnection.connect(
                SCRATCH_URL, row_factory=dict_row) as conn:
            await conn.execute(pg_sql.SQL("SET search_path TO {}, public").format(
                pg_sql.Identifier(SCRATCH_SCHEMA)))
            return await foods.search_page(conn, user_id, q)
    items, total = asyncio.run(run())
    assert total >= 1 and items, f"query {q!r} found nothing on the scratch DB"
    return items[0]


# ---------------------------------------------------------------------- tests --

def test_refusal_without_flag_survives_end_to_end(scratch_db, tmp_path, capsys):
    """P1 behaviour pin at the REAL database: a target holding FDC-imported
    products is refused WITHOUT --merge-existing, loudly, nothing changed."""
    fdc_path = tmp_path / "fdc_fixture.json"
    fdc_path.write_text(json.dumps(_FDC_JSON), encoding="utf-8")
    assert import_foods.main([str(fdc_path), "--database-url", SCRATCH_URL]) == 0

    with _conn() as conn:
        pre = _non_off_products(conn)
        assert {"1001", "1002", "1003"} <= set(pre)

    _write_batch(tmp_path, "off-synA-20261217",
                 [(c, f"Produkt {c}") for c in A_CODES])
    with pytest.raises(SystemExit) as exc:
        _load(tmp_path)
    assert exc.value.code != 0
    assert "refusing to swap over non-off data without --merge-existing" \
        in capsys.readouterr().err

    with _conn() as conn:
        assert _non_off_products(conn) == pre  # refusal touched nothing
        assert conn.execute("SELECT count(*) AS n FROM foods"
                            " WHERE source = 'off'").fetchone()["n"] == 0
        # no debris either: the run died in preflight, before the stages
        assert conn.execute(
            "SELECT count(*) AS n FROM information_schema.tables"
            " WHERE table_schema = %s AND table_name LIKE '%%_stage'",
            (SCRATCH_SCHEMA,)).fetchone()["n"] == 0


def test_merge_existing_carries_preserves_and_reanchors(scratch_db, tmp_path, capsys):
    fdc_path = tmp_path / "fdc_fixture.json"
    fdc_path.write_text(json.dumps(_FDC_JSON), encoding="utf-8")
    assert import_foods.main([str(fdc_path), "--database-url", SCRATCH_URL]) == 0
    # the same dump re-imported in PL: adds TEXT rows only, products survive
    # (ON CONFLICT), so this also proves import_foods idempotence at 0009.
    assert import_foods.main([str(fdc_path), "--database-url", SCRATCH_URL,
                              "--language", "pl"]) == 0

    with _conn() as conn:
        uid = _seed_user_pl(conn)
        products = _non_off_products(conn)
        orig_ids = {sid: r["id"] for sid, r in products.items()}
        assert set(orig_ids) == {"1001", "1002", "1003"}
        assert all(i <= 3 for i in orig_ids.values())  # fresh identity ids

        # one custom product (the app's future write surface) + texts + market
        custom = conn.execute(
            "INSERT INTO foods (source, source_id, calories, portions, origin_data)"
            " VALUES ('custom', 'manual-domowy-1', 123.4, '[]'::jsonb,"
            " '{\"note\":\"reczny\"}'::jsonb) RETURNING id").fetchone()["id"]
        for lang, name in (("pl", "Domowy sos"), ("en", "Homemade sauce")):
            conn.execute("INSERT INTO food_texts (food_id, lang, name, origin)"
                         " VALUES (%s, %s, %s, 'manual')", (custom, lang, name))
        conn.execute("INSERT INTO product_markets (food_id, country, is_primary)"
                     " VALUES (%s, 'PL', false)", (custom,))
        # hand-seeded alias on an FDC product: proves search_aliases carries too
        conn.execute("INSERT INTO search_aliases (food_id, lang, term, kind)"
                     " VALUES (%s, 'pl', 'Nabial', 'category')", (orig_ids["1001"],))

        recipe = conn.execute(
            "INSERT INTO templates (owner_id, name, servings) VALUES (%s,"
            " 'P5 merge template', 2) RETURNING id", (uid,)).fetchone()["id"]

        def line(food_id, position, grams=100.0):
            conn.execute("INSERT INTO template_items"
                         " (template_id, food_id, grams, position) VALUES (%s,%s,%s,%s)",
                         (recipe, food_id, grams, position))

        line(orig_ids["1001"], 0)
        line(custom, 1)
        display_before = {sid: _display_name(conn, orig_ids[sid])
                          for sid in orig_ids}
        display_before["custom"] = _display_name(conn, custom)
        custom_origin_before = conn.execute(
            "SELECT origin_data AS o FROM foods WHERE id = %s", (custom,)).fetchone()["o"]

    # ---- batch A (first merge load): fdc/custom carried, ids re-keyed ----
    n_a = _write_batch(tmp_path, "off-synA-20261217",
                       [(c, f"Produkt {c}") for c in A_CODES])
    assert _load(tmp_path, "--merge-existing") == 0

    with _conn() as conn:
        carried = _non_off_products(conn)
        assert set(carried) == {"1001", "1002", "1003", "manual-domowy-1"}
        assert all(carried[s]["id"] > n_a for s in carried)  # outside the off range
        off_ids = [r["id"] for r in conn.execute(
            "SELECT id FROM foods WHERE source = 'off' ORDER BY id").fetchall()]
        assert off_ids == list(range(1, n_a + 1))
        assert not set(off_ids) & {r["id"] for r in carried.values()}  # no collisions
        # origin_data verbatim (jsonb preserved through the SQL copy)
        assert carried["1001"]["origin_data"]["food_class"] == "FinalFood"
        assert carried["manual-domowy-1"]["origin_data"] == custom_origin_before
        # display rule unchanged (en-first, then lowest lang)
        assert _display_name(conn, carried["1001"]["id"]) == display_before["1001"]
        assert (_display_name(conn, carried["manual-domowy-1"]["id"])
                == display_before["custom"])
        # recipe lines followed the CARRIED ids (same products, new ids)
        ids_after_a = [r["food_id"] for r in _template_lines(conn, recipe)]
        assert ids_after_a == [carried["1001"]["id"], carried["manual-domowy-1"]["id"]]
        # the hand-seeded FDC alias row rode along
        assert conn.execute("SELECT count(*) AS n FROM search_aliases WHERE food_id = %s",
                            (carried["1001"]["id"],)).fetchone()["n"] == 1
        # the OFF surface arrived complete
        assert conn.execute("SELECT count(*) AS n FROM foods WHERE source = 'off'"
                            ).fetchone()["n"] == n_a
        # import_runs notes carry the merge counts (P5 deliverable)
        notes = json.loads(conn.execute(
            "SELECT notes FROM import_runs WHERE batch = %s",
            ("off-synA-20261217",)).fetchone()["notes"])
        assert notes["merge"]["preserved_fdc"] == 3
        assert notes["merge"]["preserved_custom"] == 1
        assert notes["merge"]["carried_off_vanished"] == 0
        assert notes["merge"]["template_lines_rewritten"] == 2
        assert notes["checks_ok"] is True

        # recipe lines ON OFF PRODUCTS: X1 (reanchor case) + X2 (vanish case)
        x1 = conn.execute("SELECT id FROM foods WHERE source = 'off' AND source_id = %s",
                          (REANCHOR_CODE,)).fetchone()["id"]
        x2 = conn.execute("SELECT id FROM foods WHERE source = 'off' AND source_id = %s",
                          (VANISHED_CODE,)).fetchone()["id"]
        line(x1, 2, 50.0)
        line(x2, 3, 75.0)

        # P6a DIARY lines (meal_items): frozen-snapshot history riding the
        # swap. Four cases across batch B: an fdc ref (CARRIED -> remap), the
        # reanchor barcode (remap), the carried-vanished X2 (remap) and the
        # UNreferenced vanished X5 (NOT carried -> the ref must read NULL,
        # never mis-point onto whatever id 5 became).
        x5 = conn.execute("SELECT id FROM foods WHERE source = 'off'"
                          " AND source_id = %s", (DROPPED_CODE,)).fetchone()["id"]
        meal = conn.execute(
            "INSERT INTO meals (user_id, date, time, meal_name, calories)"
            " VALUES (%s, '2026-12-01', '08:00', 'merge diary', 10)"
            " RETURNING id", (uid,)).fetchone()["id"]
        diary_targets = {}
        for pos, (label, fid) in enumerate((
                ("yog", carried["1002"]["id"]), ("x1", x1), ("x2", x2), ("x5", x5))):
            conn.execute(
                "INSERT INTO meal_items (meal_id, position, food_id, label,"
                " grams, unit, macro_snapshot)"
                " VALUES (%s, %s, %s, %s, 100, 'g',"
                " '{\"calories\": 100}')", (meal, pos, fid, label))
            diary_targets[label] = fid
        conn.execute("UPDATE meals SET quantity = 1, unit = 'g' WHERE id = %s",
                     (meal,))  # v1-shape mirror parity is irrelevant here

    # ---- batch B (the REFRESH case): reanchor / carry-vanished / replace ------
    codes_b = [(c, f"Produkt {c}") for c in B_CODES]
    codes_b[3] = (REANCHOR_CODE, "Produkt zmienny")  # same barcode, NEW name+id
    n_b = _write_batch(tmp_path, "off-synB-20261218", codes_b)
    capsys.readouterr()
    assert _load(tmp_path, "--merge-existing") == 0

    with _conn() as conn:
        carried = _non_off_products(conn)
        assert set(carried) == {"1001", "1002", "1003", "manual-domowy-1"}
        assert all(carried[s]["id"] > n_b for s in carried)
        # stage rows + the ONE carried vanished OFF product (X2): the off count
        # is len(B_CODES) + carried_off_vanished, and the vanished row is the
        # only B-absent code that survives.
        off_rows = conn.execute("SELECT source_id FROM foods"
                                " WHERE source = 'off'").fetchall()
        assert len(off_rows) == len(B_CODES) + 1
        assert [r["source_id"] for r in off_rows if r["source_id"] not in B_CODES] \
            == [VANISHED_CODE]
        assert conn.execute("SELECT 1 FROM foods WHERE source_id = %s",
                            (DROPPED_CODE,)).fetchone() is None  # gone, by design

        lines = _template_lines(conn, recipe)
        assert len(lines) == 4  # recipe ingredient COUNT preserved
        by_pos = {r["position"]: r for r in lines}
        # 0/1: fdc/custom re-carried; display names byte-identical
        assert (by_pos[0]["source"], by_pos[0]["source_id"]) == ("fdc", "1001")
        assert by_pos[1]["source"] == "custom"
        assert by_pos[0]["name"] == display_before["1001"]
        assert by_pos[1]["name"] == display_before["custom"]
        # 2: RE-ANCHORED — same barcode, batch B's row, the NEW batch name visible
        assert by_pos[2]["source_id"] == REANCHOR_CODE
        assert by_pos[2]["name"] == "Produkt zmienny"
        # 3: barcode VANISHED — the OLD product row carried VERBATIM; the line
        # neither dangles nor silently mis-points onto another product.
        assert by_pos[3]["source"] == "off" and by_pos[3]["source_id"] == VANISHED_CODE
        assert by_pos[3]["name"] == f"Produkt {VANISHED_CODE}"
        # no id collisions across the merged table
        ids = [r["id"] for r in conn.execute("SELECT id FROM foods").fetchall()]
        assert len(ids) == len(set(ids))
        notes = json.loads(conn.execute(
            "SELECT notes FROM import_runs WHERE batch = %s",
            ("off-synB-20261218",)).fetchone()["notes"])
        assert notes["merge"]["preserved_fdc"] == 3
        assert notes["merge"]["preserved_custom"] == 1
        assert notes["merge"]["carried_off_vanished"] == 1  # X2
        assert notes["merge"]["reanchored_off"] == 1        # X1 (id MOVED 1 -> 4)
        assert notes["merge"]["template_lines_rewritten"] == 2  # X1 + X2 lines moved
        # P6a diary refs: exactly ONE unresolvable link NULLed (X5, not
        # carried — the snapshot IS the history), the other three followed
        # their products (fdc carry, barcode reanchor, X2 carry).
        assert notes["merge"]["diary_refs_nulled"] == 1
        assert notes["checks_ok"] is True

        # re-point the diary refs by label and read them back
        diary_rows = conn.execute(
            "SELECT i.label, i.food_id, f.source, f.source_id, t.name"
            " FROM meal_items i LEFT JOIN foods f ON f.id = i.food_id"
            " LEFT JOIN LATERAL (SELECT t2.name FROM food_texts t2"
            "   WHERE t2.food_id = f.id"
            "   ORDER BY (t2.lang = 'en') DESC, t2.lang LIMIT 1) t ON TRUE"
            " ORDER BY i.position").fetchall()
        d = {r["label"]: r for r in diary_rows}
        assert d["yog"]["source"] == "fdc" and d["yog"]["source_id"] == "1002"
        assert d["x1"]["source_id"] == REANCHOR_CODE
        assert d["x1"]["name"] == "Produkt zmienny"   # follows the NEW row
        assert d["x2"]["source"] == "off" and d["x2"]["source_id"] == VANISHED_CODE
        assert d["x5"]["food_id"] is None             # NULL, not mis-pointed
        # the snapshot never moved
        assert all(r for r in conn.execute(
            "SELECT macro_snapshot->>'calories' = '100' FROM meal_items"
        ).fetchall())

    # ---- idempotence: same batch re-runs are a no-op / converge ---------------
    with _conn() as conn:
        snapshot = conn.execute(
            "SELECT id, source, source_id FROM foods ORDER BY id").fetchall()
        snap_lines = [r["food_id"] for r in _template_lines(conn, recipe)]
    capsys.readouterr()  # flush batch-B output so the skip assertion is exact
    assert _load(tmp_path, "--merge-existing") == 0  # no --force: skipped
    assert "already swapped — skipping" in capsys.readouterr().out
    with _conn() as conn:
        assert conn.execute("SELECT id, source, source_id FROM foods ORDER BY id"
                            ).fetchall() == snapshot
        assert _load(tmp_path, "--merge-existing", "--force") == 0
        again = conn.execute(
            "SELECT id, source, source_id FROM foods ORDER BY id").fetchall()
        assert again == snapshot  # deterministic carry ids: byte-stable re-run
        assert [r["food_id"] for r in _template_lines(conn, recipe)] == snap_lines

    # ---- verify-only parity stays green with carry rows in place --------------
    capsys.readouterr()
    assert _load(tmp_path, "--merge-existing", "--verify-only") == 0
    checks = json.loads((tmp_path / "load_checks_verify.json").read_text())["checks"]
    assert all(checks["index_parity"].values())
    assert all(checks["check_parity"].values())
    assert (checks["orphan_texts"] == checks["orphan_markets"]
            == checks["orphan_aliases"] == checks["dangling_template_refs"]
            == checks["dangling_diary_refs"] == 0)

    # ---- same batch, pre index-order reload (both orders must merge) ---------
    capsys.readouterr()
    assert _load(tmp_path, "--merge-existing", "--force", order="pre") == 0
    with _conn() as conn:
        assert conn.execute(
            "SELECT id, source, source_id FROM foods ORDER BY id").fetchall() == snapshot
        assert [r["food_id"] for r in _template_lines(conn, recipe)] == snap_lines

    # ---- FDC/custom wire shape unchanged after the merge -----------------------
    custom_item = _search_first_item(uid, "Domowy")
    assert custom_item["fdc_id"] is None
    assert custom_item["source"] == "custom"
    # pl user: the user-language display row wins (tier order), NOT the old
    # legacy en-first rule — the contract P2 shipped, unchanged by the merge.
    assert custom_item["description"] == "Domowy sos"
    fdc_item = _search_first_item(uid, "Yogurt")
    assert isinstance(fdc_item["fdc_id"], int) and fdc_item["fdc_id"] == 1001
    assert fdc_item["source"] == "fdc"
    assert fdc_item["description"] == "Yogurt, plain"


def test_merge_recarries_across_generations_and_evicts_when_unreferenced(
    scratch_db, tmp_path,
):
    """PERMANENT regression for the tester's 3-generation trace (P5 final
    round). The phantom OFF product carried at generation B must SURVIVE a
    THIRD merge (still referenced, still absent from the dumps — re-carried,
    the recipe line keeps following it), and must be EVICTED the moment it
    stops being referenced between generations (unreferenced vanished rows
    are replaced, not preserved forever)."""
    with _conn() as conn:
        phantom_id = conn.execute(
            "SELECT id FROM foods WHERE source = 'off' AND source_id = %s",
            (VANISHED_CODE,)).fetchone()["id"]
        recipe = conn.execute("SELECT id FROM templates ORDER BY id LIMIT 1"
                              ).fetchone()["id"]
        line3 = conn.execute("SELECT food_id FROM template_items"
                             " WHERE template_id = %s AND position = 3",
                             (recipe,)).fetchone()["food_id"]
        assert line3 == phantom_id

    # ---- generation C: still referenced, still vanished -> RE-CARRIED --------
    n_c = _write_batch(tmp_path, "off-synC-20261219",
                       [(c, f"Produkt {c}") for c in B_CODES])
    assert _load(tmp_path, "--merge-existing") == 0
    with _conn() as conn:
        ph = conn.execute("SELECT id FROM foods WHERE source = 'off'"
                          " AND source_id = %s", (VANISHED_CODE,)).fetchone()
        assert ph is not None  # survived the third merge
        assert conn.execute("SELECT food_id FROM template_items"
                            " WHERE template_id = %s AND position = 3",
                            (recipe,)).fetchone()["food_id"] == ph["id"]
        assert _display_name(conn, ph["id"]) == f"Produkt {VANISHED_CODE}"
        notes = json.loads(conn.execute(
            "SELECT notes FROM import_runs WHERE batch = %s",
            ("off-synC-20261219",)).fetchone()["notes"])
        assert notes["merge"]["carried_off_vanished"] == 1
        # 9 carried texts = 3 fdc x (en+pl) + custom x2 + phantom x1 (N2 gate)
        assert notes["merge"]["carry_child_counts"]["food_texts"] == 9
        assert notes["merge"]["carry_child_counts"]["product_markets"] == 2
        # 2 carried aliases = fdc1001's hand-seeded row + the phantom's
        # stage-alias row carried with it at generation B
        assert notes["merge"]["carry_child_counts"]["search_aliases"] == 2
        assert conn.execute("SELECT count(*) AS n FROM template_items"
                            ).fetchone()["n"] == 4
        assert len(conn.execute("SELECT id FROM foods WHERE source = 'off'"
                                ).fetchall()) == n_c + 1  # stage + phantom

    # ---- eviction: un-reference the line, THEN the next refresh may drop it --
    with _conn() as conn:
        conn.execute("DELETE FROM template_items WHERE template_id = %s"
                     " AND position = 3", (recipe,))
    assert _write_batch(tmp_path, "off-synD-20261220",
                        [(c, f"Produkt {c}") for c in B_CODES])
    assert _load(tmp_path, "--merge-existing") == 0
    with _conn() as conn:
        assert conn.execute("SELECT 1 FROM foods WHERE source_id = %s",
                            (VANISHED_CODE,)).fetchone() is None  # evicted
        notes = json.loads(conn.execute(
            "SELECT notes FROM import_runs WHERE batch = %s",
            ("off-synD-20261220",)).fetchone()["notes"])
        assert notes["merge"]["carried_off_vanished"] == 0
        assert notes["merge"]["preserved_fdc"] == 3  # fdc/custom untouched
        assert notes["merge"]["preserved_custom"] == 1
        assert conn.execute("SELECT count(*) AS n FROM template_items"
                            ).fetchone()["n"] == 3
        # (the phantom's old id may be REUSED by another row in the fresh
        # stage/carry — ids are not stable keys, which is exactly why the
        # merge re-anchors by (source, source_id); the absence assert above
        # is the eviction proof.)


def test_merge_flag_on_empty_target_is_the_plain_swap(scratch_db, tmp_path):
    """Production FIRST DEPLOY path: --merge-existing on a freshly migrated,
    empty target is exactly the plain swap (empty carry map, counts == the
    manifest) — the flag can be baked into the schedule without special-
    casing the first run."""
    from alembic import command
    settings = Settings(database_url=FIRST_URL, db_schema=SCRATCH_SCHEMA)
    command.upgrade(_alembic_config(settings), "head")

    n = _write_batch(tmp_path, "off-synFirst-20261217",
                     [(c, f"Produkt {c}") for c in A_CODES])
    assert _load(tmp_path, "--merge-existing", url=FIRST_URL) == 0
    with _conn(FIRST_URL) as conn:
        assert conn.execute("SELECT count(*) AS n FROM foods").fetchone()["n"] == n
        notes = json.loads(conn.execute(
            "SELECT notes FROM import_runs WHERE batch = %s",
            ("off-synFirst-20261217",)).fetchone()["notes"])
        assert notes["merge"]["preserved_fdc"] == 0
        assert notes["merge"]["preserved_custom"] == 0
        assert notes["merge"]["carried_products"] == 0
        assert notes["checks_ok"] is True


# ---------------------------------------------------------------- head gate --


def test_head_gate_refuses_pre_composite_revisions(scratch_db, tmp_path, capsys):
    """P6c N3: 05_load accepts ONLY 0012+; a pre-composite head refuses with
    words, before any CSV work happens."""
    _write_batch(tmp_path, "off-gateA-20261219", [("4000000000017", "Gate")])
    with psycopg.connect(SCRATCH_URL, autocommit=True) as c:
        c.execute("UPDATE alembic_version SET version_num = '0011'"
                  " WHERE version_num = '0012'")
    with pytest.raises(SystemExit) as exc:
        _load(tmp_path)
    assert exc.value.code != 0
    err = capsys.readouterr().err
    assert "accepts ONLY" in err and "0012+" in err, err
    with psycopg.connect(SCRATCH_URL, autocommit=True) as c:
        c.execute("UPDATE alembic_version SET version_num = '0012'"
                  " WHERE version_num = '0011'")
    # the SAME command with the accepted head sails past the gate — the next
    # failure (verify-only stops before any write) proves the gate spoke only
    # for 0011
    try:
        offload.main(["--dsn", SCRATCH_URL, "--schema", SCRATCH_SCHEMA,
                      "--work-dir", str(tmp_path), "--verify-only"])
    except SystemExit as e2:
        assert e2.code in (0, None), e2
    assert "accepts ONLY" not in capsys.readouterr().err


def test_identifier_preflight_catches_a_stamped_head(scratch_db, tmp_path,
                                                     capsys):
    """P6c N3: alembic_version alone is not trusted — the identifiers the
    swap names directly (meal_items, templates pair) must EXIST; a manually
    stamped DB refuses with the named missing set."""
    _write_batch(tmp_path, "off-gateB-20261219", [("4000000000017", "Gate")])
    with psycopg.connect(SCRATCH_URL, autocommit=True) as c:
        c.execute(f'DROP TABLE "{SCRATCH_SCHEMA}".meal_items CASCADE')
    with pytest.raises(SystemExit) as exc:
        _load(tmp_path)
    assert exc.value.code != 0
    err = capsys.readouterr().err
    assert "required identifiers are absent" in err, err
    assert "meal_items" in err, err



def test_head_check_refuses_missing_or_empty_revision_wordedly(
        scratch_db, tmp_path, capsys):
    """P6c item 9: no alembic_version ROW/table must be a worded refusal —
    never an IndexError or a traceback."""
    _write_batch(tmp_path, "off-gateC-20261219", [("4000000000017", "Gate")])
    with psycopg.connect(SCRATCH_URL, autocommit=True) as c:
        c.execute(f'DELETE FROM "{SCRATCH_SCHEMA}".alembic_version')
    with pytest.raises(SystemExit) as exc:
        _load(tmp_path)
    assert exc.value.code != 0
    err = capsys.readouterr().err
    assert "carries no revision" in err
    assert "Traceback" not in err
    with psycopg.connect(SCRATCH_URL, autocommit=True) as c:
        c.execute(f'DROP TABLE "{SCRATCH_SCHEMA}".alembic_version')
    with pytest.raises(SystemExit) as exc:
        _load(tmp_path)
    assert exc.value.code != 0
    err = capsys.readouterr().err
    assert "no alembic_version table" in err
    assert "Traceback" not in err
