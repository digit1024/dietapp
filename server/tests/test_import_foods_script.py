"""scripts/import_foods.py — the USDA JSON importer against the new schema.

Mirrors the migrate_legacy_sqlite harness: build a synthetic FDC JSON file,
drive the script through ``main()`` against the shared test Postgres
(conftest provisions/migrates it, ``reset_db`` truncates per test), and assert
the post-0007 write shape — a products/texts split with pair-level
idempotency and text-only language additions.
"""

import importlib.util
import json
import pathlib

import pytest
from conftest import TEST_DATABASE_URL, reset_db, sync_conn

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "scripts" / "import_foods.py"


@pytest.fixture(autouse=True)
def _clean_db():
    reset_db()
    yield


@pytest.fixture
def cli():
    spec = importlib.util.spec_from_file_location("import_foods_script", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    yield module


def _food(fdc_id, description, **over):
    base = {
        "fdcId": fdc_id,
        "ndbNumber": fdc_id - 1000,
        "description": description,
        "foodClass": "Foundation",
        "foodCategory": {"description": "Breakfasts"},
        "scientificName": None,
        "dataType": "Foundation",
        "publicationDate": "4/1/2019",
        "isHistoricalReference": False,
        "foodNutrients": [
            {"nutrient": {"number": "208"}, "amount": 250.0},
            {"nutrient": {"number": "203"}, "amount": 10.0},
            {"nutrient": {"number": "205"}, "amount": 48.0},
            {"nutrient": {"number": "204"}, "amount": 2.5},
        ],
        "foodPortions": [
            {"id": 1, "amount": 1, "size": "1 bagel", "gramWeight": 97.0}
        ],
        "nutrientConversionFactors": [
            {"type": ".CalorieConversionFactor", "amount": 8.22}
        ],
    }
    base.update(over)
    return base


def _write_fdc(tmp_path, foods):
    path = tmp_path / "fdc.json"
    path.write_text(json.dumps({"FoundationFoods": foods}), encoding="utf-8")
    return path


def _run(cli, path, *extra):
    return cli.main([
        str(path),
        "--database-url", TEST_DATABASE_URL,
        *extra,
    ])


def _counts():
    with sync_conn() as conn:
        return (
            conn.execute("SELECT COUNT(*) AS n FROM foods").fetchone()["n"],
            conn.execute("SELECT COUNT(*) AS n FROM food_texts").fetchone()["n"],
        )


def test_import_lands_product_and_text_rows(cli, tmp_path, capsys, client, auth):
    path = _write_fdc(tmp_path, [
        _food(2001, "Bagel, whole-wheat"),
        _food(2002, "Cereal, plain", foodPortions=[]),
    ])
    assert _run(cli, path) == 0
    out = capsys.readouterr().out
    assert "imported : 2" in out
    assert "skipped  : 0" in out
    assert _counts() == (2, 2)

    with sync_conn() as conn:
        product = conn.execute(
            "SELECT f.*, t.lang, t.name FROM foods f"
            " JOIN food_texts t ON t.food_id = f.id"
            " WHERE f.source = 'fdc' AND f.source_id = '2001'"
        ).fetchone()
    assert product["source"] == "fdc"
    assert product["calories"] == 250.0  # mapped from nutrient 208
    assert product["protein"] == 10.0
    assert product["portions"] == [
        {"key": "usda", "label": "1 1 bagel", "grams": 97.0}
    ]  # canonical rule, key documented for P2/P3 renderers
    origin = product["origin_data"]
    assert origin["ndb_number"] == 1001
    assert origin["food_category"] == "Breakfasts"
    assert origin["data_type"] == "Foundation"
    assert origin["publication_date"] == "4/1/2019"
    assert origin["is_historical_reference"] is False
    # Native jsonb arrays (the old double-stringify bug is not reproduced):
    assert origin["all_nutrients"][0]["nutrient"]["number"] == "208"
    assert origin["nutrient_conversion_factors"] == [
        {"type": ".CalorieConversionFactor", "amount": 8.22}
    ]

    # P3b re-pin: the old gate read the row back "in the legacy shape" through
    # the foods_legacy bridge. 0008 retired the view; the legacy column set now
    # exists ONLY on the wire, produced by app.foods' projection, which carries
    # the view's CASE-guarded back-casts VERBATIM (and the storage-level facts
    # — source_id, origin_data — were asserted above). So the surviving runtime
    # invariant is the detail endpoint returning what the bridge would have:
    with sync_conn() as conn:
        [product_id] = conn.execute(
            "SELECT id FROM foods WHERE source = 'fdc' AND source_id = '2001'"
        ).fetchone().values()
    body = client.get(f"/api/v1/foods/{product_id}", headers=auth).json()
    assert body["fdc_id"] == 2001  # int back-cast, as the view exposed
    assert body["description"] == "Bagel, whole-wheat"
    assert body["language"] == "en"
    assert body["food_portions"] == [
        {"id": 1, "amount": 1, "size": "1 bagel", "gramWeight": 97.0}
    ]


def test_pair_idempotency_and_language_adds_text_only(cli, tmp_path, capsys):
    path = _write_fdc(tmp_path, [_food(2101, "Oat porridge")])

    assert _run(cli, path) == 0
    assert "imported : 1" in capsys.readouterr().out
    first_products, first_texts = _counts()
    assert (first_products, first_texts) == (1, 1)

    # Same language re-run: every pair already present -> skipped, no growth.
    assert _run(cli, path) == 0
    out = capsys.readouterr().out
    assert "imported : 0" in out and "skipped  : 1" in out
    assert _counts() == (1, 1)

    # New --language: the product row stays (first-seen macros win), only a
    # text row is added — the direct successor of the old per-(fdc, language)
    # row inserts.
    with sync_conn() as conn:
        before = conn.execute(
            "SELECT id, calories FROM foods WHERE source='fdc' AND source_id='2101'"
        ).fetchone()
    assert _run(cli, path, "--language", "pl") == 0
    assert "imported : 1" in capsys.readouterr().out
    assert _counts() == (1, 2)
    with sync_conn() as conn:
        after = conn.execute(
            "SELECT id, calories FROM foods WHERE source='fdc' AND source_id='2101'"
        ).fetchone()
        langs = {
            r["lang"]
            for r in conn.execute(
                "SELECT lang FROM food_texts WHERE food_id = %s", (before["id"],)
            ).fetchall()
        }
    assert after["id"] == before["id"]  # same product, not a second row
    assert after["calories"] == before["calories"]  # first-seen macros win
    assert langs == {"en", "pl"}

    # Re-run pl too: skipped again.
    assert _run(cli, path, "--language", "pl") == 0
    assert "imported : 0" in capsys.readouterr().out
    assert _counts() == (1, 2)


def test_sr_legacy_format_and_distribution_note_strip(cli, tmp_path, capsys):
    # SR Legacy (frozen April 2018, the 7,793-item generic/raw layer OFF does not
    # carry) ships under its own top-level key. USDA also appends a sourcing
    # parenthetical to 57 of its descriptions — that is metadata, not a name, so
    # it is stripped; every OTHER bracket means something and must survive.
    noisy = _food(
        167800,
        "Pears, raw, bartlett (Includes foods for USDA's Food Distribution Program)",
        dataType=None,
    )
    kept = _food(167801, "Potatoes, raw, skin (Alaska Native)", dataType=None)
    muffin = _food(167802, "Muffins, blueberry (Includes mini-muffins)", dataType=None)
    jargon = _food(167803, "Sausage, kielbasa, NFS", dataType=None)
    path = tmp_path / "sr.json"
    path.write_text(json.dumps({"SRLegacyFoods": [noisy, kept, muffin, jargon]}),
                    encoding="utf-8")

    assert _run(cli, path) == 0
    out = capsys.readouterr().out
    assert "Detected format: SR Legacy" in out
    assert "imported : 4" in out

    with sync_conn() as conn:
        rows = conn.execute(
            "SELECT f.source_id AS sid, t.name AS name,"
            "       f.origin_data->>'data_type' AS dt"
            "  FROM foods f JOIN food_texts t ON t.food_id = f.id"
            " WHERE f.source = 'fdc' ORDER BY sid"
        ).fetchall()
    assert [r["name"] for r in rows] == [
        "Pears, raw, bartlett",
        "Potatoes, raw, skin (Alaska Native)",
        "Muffins, blueberry (Includes mini-muffins)",
        "Sausage, kielbasa",  # USDA's "not further specified" is not a name
    ]
    # A record with no dataType falls back to the format label, not NULL.
    assert {r["dt"] for r in rows} == {"SR Legacy"}


def test_malformed_food_is_counted_not_fatal(cli, tmp_path, capsys):
    # A food dict without fdcId raises KeyError in build_record: counted as an
    # error, the rest of the file still imports (legacy behaviour, pinned).
    path = _write_fdc(tmp_path, [{"description": "no id"}, _food(2201, "Rye bun")])
    assert _run(cli, path) == 0
    out = capsys.readouterr().out
    assert "imported : 1" in out and "errors   : 1" in out
    assert _counts() == (1, 1)


# B2 regression: the malformed path used to `continue` PAST the batch-commit
# check, so a malformed LAST record skipped the `i == len(foods)` commit. The
# in-transaction COUNT(*) verification printed the uncommitted rows as success,
# then conn.close() rolled them back. These pin the REVERSED order (bad record
# LAST) with COMMITTED counts read on a fresh connection — the exact shape the
# pre-fix loop silently lost. Both orders must report the same truth.


def test_malformed_last_record_still_commits(cli, tmp_path, capsys):
    # Reversed order of test_malformed_food_is_counted_not_fatal: the ONLY
    # commit boundary is i == len(foods), which lands on the malformed record.
    # Pre-fix that skipped conn.commit() entirely: printed "imported : 1" and
    # "foods rows: 1" while the fresh-connection count was (0, 0).
    path = _write_fdc(tmp_path, [_food(2301, "Rye bun"), {"description": "no id"}])
    assert _run(cli, path) == 0
    out = capsys.readouterr().out
    assert "imported : 1" in out and "errors   : 1" in out
    assert "foods rows: 1" in out
    assert _counts() == (1, 1)  # fresh connection: the row is really committed


def test_malformed_last_record_loses_no_partial_batch(cli, tmp_path, capsys):
    # BATCH_SIZE+1 good rows then the malformed one: pre-fix the full batch at
    # i == BATCH_SIZE committed, but the tail (row BATCH_SIZE+1) rode on the
    # skipped final boundary and conn.close() rolled it back — "up to
    # BATCH_SIZE-1 silently lost rows", here provable with exactly one.
    n = cli.BATCH_SIZE + 1
    foods = [_food(2400 + k, f"Batch tail food {k}") for k in range(n)]
    path = _write_fdc(tmp_path, [*foods, {"description": "no id"}])
    assert _run(cli, path) == 0
    out = capsys.readouterr().out
    assert f"imported : {n}" in out and "errors   : 1" in out
    assert f"foods rows: {n}" in out
    assert _counts() == (n, n)
