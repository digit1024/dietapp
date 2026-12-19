"""P0 of the OFF integration plan (migration 0007) — the exit-criteria proof,
re-pinned at P3b for the bridge retirement (migration 0008):

* the DATA TRANSFORM itself, exercised on a throwaway database held at 0006
  with real old-shape foods rows (the session test DB is provisioned at head,
  so this is the only place 0007's migration logic runs against data);
* while the probe DB sits AT 0007, the ``foods_legacy`` compat view exposes
  EXACTLY one row per product (the 'en'-preferring display row) and keeps the
  byte-identical legacy wire contract — including the JSON key ORDER and int
  ``fdc_id``; upgrading to head (0008) then proves the bridge is retired (view
  + three FDC-only indexes gone, zero data touched), and downgrading back
  proves 0008's recreate reproduces 0007's view rows EXACTLY;
* the ``food_texts`` trigram index exists, is built on ``fold()``, and the
  planner really uses it. The two product-level partial ``origin_data`` GINs
  0007 added for the legacy view's UNION branches are gone again — 0008 drops
  them with the bridge, because ``app/foods.py`` has matched
  ``fold(food_texts.name)`` only since P2 (pinned by
  ``test_the_domain_matches_names_only``), so no runtime expression needs an
  FDC-side per-field candidate branch anymore;
* one OFF-shaped product (barcode TEXT incl. an internal ``200…`` code,
  per-100 g doubles, text[] arrays, portions jsonb, bigint popularity)
  round-trips, and OFF rows never leak into the legacy view;
* downgrade restores the old ``(fdc_id, language)`` shape — the merge is
  re-expanded — and the upgrade then runs again over real data (cycle smoke).

The probe-database lifecycle mirrors tests/test_schema.py's ephemeral fixture.
"""

import decimal
import json
import os
import re

import psycopg
import pytest
from conftest import (
    DB_SCHEMA,
    TEST_DATABASE_URL,
    _with_dbname,
    seed_foods,
    sync_conn,
)
from psycopg import sql as pg_sql
from psycopg.rows import dict_row

from app.config import Settings
from app.db import EXIT_DATA, _alembic_config

PROBE_DB = f"dietapp_p0_probe_{os.getpid()}"
PROBE_SCHEMA = "probe0007"

LEGACY_WIRE_KEYS = [
    "id", "fdc_id", "ndb_number", "description", "food_class", "food_category",
    "scientific_name", "calories", "protein", "carbs", "fat", "all_nutrients",
    "food_portions", "nutrient_conversion_factors", "data_type",
    "publication_date", "is_historical_reference", "created_at", "updated_at",
]

# The P2 additive block, in wire order — imported FROM the domain so the
# freeze is single-sourced, then shape-checked here.
from app.foods import ADDITIONAL_KEYS as ADDITIONAL_WIRE_KEYS  # noqa: E402


@pytest.fixture
def probe_url():
    """Throwaway database for the from-0006 migration run, dropped after."""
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


# Legacy (fdc_id, language) rows: fdc 777 exists THREE times (the merge case —
# en + pl + de; the duplicate rows carry a sentinel 999/888 kcal that must NOT
# survive the en-preferring merge), plus a single-language product.
# all_nutrients is DOUBLE-ENCODED on the en row — exactly the junk the old
# import produced — so the transform's raw preservation is tested, not just
# the happy path.
_LEGACY_ROWS = [
    {
        "fdc_id": 777, "language": "en", "description": "Bagel, plain",
        "ndb_number": 18415, "food_class": "FinalFood",
        "food_category": "Cereals and Cereal-Products",
        "scientific_name": None, "calories": 250.0, "protein": 9.99,
        "carbs": 49.2, "fat": 3.2, "data_type": "Foundation",
        "publication_date": "4/1/2019", "is_historical_reference": False,
        "all_nutrients": json.dumps(json.dumps(
            [{"id": 1003, "name": "Protein", "amount": 9.99}]
        )),
        "food_portions": json.dumps(
            [{"id": 22067, "amount": 1, "size": "1 bagel", "gramWeight": 97.0}]
        ),
        "nutrient_conversion_factors": None,
    },
    {
        "fdc_id": 777, "language": "pl", "description": "Bajgi, zwykłe",
        "ndb_number": 18415, "food_class": "FinalFood",
        "food_category": "Zboża i produkty zbożowe",
        "scientific_name": None, "calories": 999.0, "protein": None,
        "carbs": None, "fat": None, "data_type": "Foundation",
        "publication_date": "4/1/2019", "is_historical_reference": True,
        "all_nutrients": None,
        "food_portions": json.dumps(
            [{"id": 22068, "amount": 100, "gramWeight": 100.0}]
        ),
        "nutrient_conversion_factors": None,
    },
    {
        "fdc_id": 777, "language": "de", "description": "Bagel, mit Sesam",
        "ndb_number": 18415, "food_class": "FinalFood",
        "food_category": None,
        "scientific_name": None, "calories": 888.0, "protein": None,
        "carbs": None, "fat": None, "data_type": "Foundation",
        "publication_date": None, "is_historical_reference": False,
        "all_nutrients": None, "food_portions": None,
        "nutrient_conversion_factors": None,
    },
    {
        "fdc_id": 888, "language": "en", "description": "Olive oil",
        "ndb_number": None, "food_class": "FinalFood",
        "food_category": "Sweets and Desserts",
        "scientific_name": "Olea europaea", "calories": 884.0,
        "protein": 0.0, "carbs": 0.0, "fat": 100.0,
        "data_type": "Foundation", "publication_date": None,
        "is_historical_reference": False,
        "all_nutrients": json.dumps([]),
        "food_portions": json.dumps([]),
        "nutrient_conversion_factors": json.dumps(json.dumps(
            [{"type": ".CalorieConversionFactor", "amount": 8.22}]
        )),
    },
]

_LEGACY_JSON_COLUMNS = ("all_nutrients", "food_portions", "nutrient_conversion_factors")


def _insert_legacy_foods(conn):
    ids = []
    for row in _LEGACY_ROWS:
        placeholders = ", ".join(
            "CAST(%s AS jsonb)" if key in _LEGACY_JSON_COLUMNS else "%s"
            for key in row
        )
        inserted = conn.execute(
            f"INSERT INTO foods ({', '.join(row)}) VALUES ({placeholders})"
            " RETURNING id",
            list(row.values()),
        ).fetchone()
        ids.append(inserted["id"])
    return ids


def test_0007_transform_merge_and_downgrade_cycle(probe_url):
    from alembic import command

    settings = Settings(database_url=probe_url, db_schema=PROBE_SCHEMA)
    cfg = _alembic_config(settings)
    command.upgrade(cfg, "0006")

    with _probe_conn(probe_url) as conn:
        en_id, pl_id, de_id, single_id = _insert_legacy_foods(conn)
        assert len({en_id, pl_id, de_id}) == 3  # the old model was one row per language
        # Recipe lines pinned to BOTH loser rows: the transform must follow.
        recipe = conn.execute(
            "INSERT INTO recipes (name, servings) VALUES ('Probe recipe', 1)"
            " RETURNING id"
        ).fetchone()
        conn.execute(
            "INSERT INTO recipe_ingredients (recipe_id, food_id, grams, position)"
            " VALUES (%s, %s, 100, 0)",
            (recipe["id"], pl_id),
        )
        conn.execute(
            "INSERT INTO recipe_ingredients (recipe_id, food_id, grams, position)"
            " VALUES (%s, %s, 50, 1)",
            (recipe["id"], de_id),
        )

    command.upgrade(cfg, "0007")

    with _probe_conn(probe_url) as conn:
        # 1. Merge: fdc 777 is ONE product now, keyed on the EN row's id;
        #    macros come from the en row (250, not the pl sentinel 999).
        products = conn.execute(
            "SELECT id, source, source_id, calories, portions, origin_data"
            " FROM foods WHERE source = 'fdc' AND source_id = '777'"
        ).fetchall()
        assert [p["id"] for p in products] == [en_id]
        assert products[0]["calories"] == 250.0
        live_ids = {r["id"] for r in conn.execute("SELECT id FROM foods").fetchall()}
        assert pl_id not in live_ids
        assert de_id not in live_ids
        assert single_id in live_ids  # single-language ids stay untouched

        # 2. Translations survive as food_texts rows on the survivor, all
        # THREE languages of the merged group.
        texts = conn.execute(
            "SELECT lang, name FROM food_texts WHERE food_id = %s ORDER BY lang",
            (en_id,),
        ).fetchall()
        assert [(t["lang"], t["name"]) for t in texts] == [
            ("de", "Bagel, mit Sesam"),
            ("en", "Bagel, plain"),
            ("pl", "Bajgi, zwykłe"),
        ]

        # 3. Recipe references followed the merge instead of dangling/aborting.
        remapped = conn.execute(
            "SELECT food_id FROM recipe_ingredients WHERE recipe_id = %s ORDER BY position",
            (recipe["id"],),
        ).fetchall()
        assert [r["food_id"] for r in remapped] == [en_id, en_id]

        # 4. Canonical portions: {"amount":1,"size":"1 bagel","gramWeight":97}
        #    → label "1 1 bagel" (amount + size, the original text-ish fields),
        #    grams 97 (never fabricated); the raw array stays under origin_data.
        assert products[0]["portions"] == [
            {"key": "usda", "label": "1 1 bagel", "grams": 97.0}
        ]
        assert products[0]["origin_data"]["food_portions"] == [
            {"id": 22067, "amount": 1, "size": "1 bagel", "gramWeight": 97.0}
        ]
        assert products[0]["origin_data"]["ndb_number"] == 18415
        # Double-encoded all_nutrients was PRESERVED as stored: the compat
        # reader decodes it at read time again, exactly like before 0007.
        preserved = conn.execute(
            "SELECT jsonb_typeof(origin_data->'all_nutrients') AS t"
            " FROM foods WHERE id = %s",
            (en_id,),
        ).fetchone()
        assert preserved["t"] == "string"

        # 5. At 0007 (pre-0008): EXACTLY ONE display row per product (B1
        # collapse: 'en' first, then lowest lang), old columns rebuilt from
        # origin_data. P3b note: the view itself is retired at head; this
        # section pins 0007's shape WHILE the probe is held there, and 6b
        # proves 0008's downgrade recreates these exact rows.
        legacy = conn.execute(
            "SELECT * FROM foods_legacy WHERE fdc_id = 777"
        ).fetchall()
        assert len(legacy) == 1, "the compat view must expose one row per product"
        en_row = legacy[0]
        assert en_row["language"] == "en"
        assert en_row["description"] == "Bagel, plain"
        assert en_row["fdc_id"] == 777 and isinstance(en_row["fdc_id"], int)
        assert en_row["calories"] == 250.0
        assert en_row["food_class"] == "FinalFood"
        assert en_row["food_category"] == "Cereals and Cereal-Products"
        assert json.loads(en_row["all_nutrients"]) == [
            {"id": 1003, "name": "Protein", "amount": 9.99}
        ]
        assert en_row["is_historical_reference"] is False
        # A pl-only token finds the product through the name branch, but the
        # item row is the display row — search and detail can never disagree.
        pl_named = conn.execute(
            "SELECT f.id FROM foods_legacy f"
            " JOIN food_texts t ON t.food_id = f.id"
            " WHERE fold(t.name) LIKE '%zwyk%'"
        ).fetchall()
        assert [r["id"] for r in pl_named] == [en_id]
        single_row = conn.execute(
            "SELECT * FROM foods_legacy WHERE fdc_id = 888"
        ).fetchone()
        assert single_row["scientific_name"] == "Olea europaea"

        # 5b. P5 (promised by the P4 checklist): capture the CANONICAL parse
        # of 0007's own view text. pg_get_viewdef renders what Postgres
        # actually stored (comments and source formatting gone, names
        # qualified), so comparing this against 0008's downgrade recreate
        # below is a SEMANTIC equivalence test — strictly stronger than the
        # textual pin in test_off_normalize (which can only ever compare
        # source strings).
        viewdef_0007 = conn.execute(
            "SELECT pg_get_viewdef('foods_legacy'::regclass, true)"
        ).fetchone()["pg_get_viewdef"]

        # 6. New identity + vocabulary constraints are live.
        with pytest.raises(psycopg.errors.UniqueViolation):
            conn.execute(
                "INSERT INTO foods (source, source_id) VALUES ('fdc', '777')"
            )
        conn.execute(
            "INSERT INTO foods (source, source_id) VALUES ('off', '777')"
        )  # a different source may reuse the key
        with pytest.raises(psycopg.errors.CheckViolation):
            conn.execute(
                "INSERT INTO foods (source, source_id) VALUES ('bogus', 'x')"
            )

    # 6b. P3b (0008) head cycle: upgrading to head RETIRES the bridge — view
    # and its three FDC-only indexes gone, NOT ONE row of data touched — and
    # downgrading back to 0007 RECREATES it verbatim: the section-5 view rows
    # must come back byte-equal (the escape hatch still works).
    with _probe_conn(probe_url) as conn:
        counts_before = {
            t: conn.execute(f"SELECT count(*) AS n FROM {t}").fetchone()["n"]
            for t in ("foods", "food_texts", "product_markets")
        }
    command.upgrade(cfg, "0010")
    with _probe_conn(probe_url) as conn:
        assert conn.execute(
            "SELECT count(*) AS n FROM information_schema.views"
            " WHERE table_schema = %s AND table_name = 'foods_legacy'",
            (PROBE_SCHEMA,),
        ).fetchone()["n"] == 0, "0008 must drop the compat view"
        idx = {
            r["indexname"]
            for r in conn.execute(
                "SELECT indexname FROM pg_indexes WHERE schemaname = %s",
                (PROBE_SCHEMA,),
            ).fetchall()
        }
        assert not {
            "ix_foods_source_fdc",
            "ix_foods_category_legacy_trgm",
            "ix_foods_scientific_name_legacy_trgm",
        } & idx, "0008 must drop the three FDC-only bridge indexes"
        assert "ix_foods_source_id_off" in idx  # P2 surface untouched
        after = {
            t: conn.execute(f"SELECT count(*) AS n FROM {t}").fetchone()["n"]
            for t in counts_before
        }
        assert after == counts_before, "bridge drop must not touch any row"

    command.downgrade(cfg, "0007")
    with _probe_conn(probe_url) as conn:
        idx = {
            r["indexname"]
            for r in conn.execute(
                "SELECT indexname FROM pg_indexes WHERE schemaname = %s",
                (PROBE_SCHEMA,),
            ).fetchall()
        }
        assert {
            "ix_foods_source_fdc",
            "ix_foods_category_legacy_trgm",
            "ix_foods_scientific_name_legacy_trgm",
        } <= idx, "0008's downgrade recreates the indexes verbatim"
        again = conn.execute(
            "SELECT * FROM foods_legacy WHERE fdc_id = 777"
        ).fetchall()
        assert len(again) == 1
        assert again[0] == en_row, "recreated view differs from 0007's rows"

        # 6c. P5 pg_get_viewdef fidelity (README "P5 checklist", promised at
        # P4): the view 0008's downgrade RE-CREATED must equal 0007's stored
        # parse — whitespace-normalized, because Postgres' canonical renderer
        # should already be byte-equal and this test is about SEMANTIC drift
        # (a reordered CASE arm, a lost ORDER BY key) that the textual source
        # pin can normalize away. Row equality above only proves behaviour on
        # THIS data; the viewdef comparison proves the definition itself.
        viewdef_0008 = conn.execute(
            "SELECT pg_get_viewdef('foods_legacy'::regclass, true)"
        ).fetchone()["pg_get_viewdef"]
        squash = lambda t: re.sub(r"\s+", " ", t).strip()  # noqa: E731
        assert squash(viewdef_0008) == squash(viewdef_0007), (
            "0008's recreated foods_legacy parses DIFFERENTLY from 0007's:\n"
            f"--- 0007 ---\n{viewdef_0007}\n--- 0008 ---\n{viewdef_0008}")

    # 7. Downgrade: old columns + old (fdc_id, language) granularity back (the
    #    merged translations are re-expanded under fresh ids with the merged
    #    product's values; single-language rows round-trip exactly), view gone.
    command.downgrade(cfg, "0006")
    with _probe_conn(probe_url) as conn:
        back = conn.execute(
            "SELECT id, fdc_id, language, description, calories, food_category,"
            " jsonb_typeof(all_nutrients) AS t, is_historical_reference"
            " FROM foods WHERE fdc_id = 777 ORDER BY language"
        ).fetchall()
        assert [(r["language"], r["description"]) for r in back] == [
            ("de", "Bagel, mit Sesam"),
            ("en", "Bagel, plain"),
            ("pl", "Bajgi, zwykłe"),
        ]
        assert [r["t"] for r in back] == ["string"] * 3  # storage round-tripped
        assert [r["calories"] for r in back] == [250.0] * 3  # merged, primary
        assert [r["is_historical_reference"] for r in back] == [False] * 3
        assert {back[0]["id"], back[2]["id"]} & {pl_id, de_id} == set()
        # N4 pin: it is the SURVIVOR — the row that kept the original en row's
        # id — that carries the display rule's language. A flipped display
        # rule still re-expands the full de/en/pl triple above (the re-insert
        # copies every text row), so only the id↔language binding catches it.
        by_id = {r["id"]: r for r in back}
        assert en_id in by_id
        assert by_id[en_id]["language"] == "en"
        assert by_id[en_id]["description"] == "Bagel, plain"
        lines = conn.execute(
            "SELECT food_id FROM recipe_ingredients WHERE recipe_id = %s",
            (recipe["id"],),
        ).fetchall()
        assert [r["food_id"] for r in lines] == [en_id, en_id]
        index_names = {
            r["indexname"]
            for r in conn.execute(
                "SELECT indexname FROM pg_indexes WHERE schemaname = %s",
                (PROBE_SCHEMA,),
            ).fetchall()
        }
        assert "uq_foods_fdc_id_language" in index_names
        assert "ix_foods_description_trgm" in index_names
        objects = {
            r["table_name"]
            for r in conn.execute(
                "SELECT table_name FROM information_schema.tables"
                " WHERE table_schema = %s",
                (PROBE_SCHEMA,),
            ).fetchall()
        }
        assert not {
            "food_texts", "product_markets", "scan_misses", "import_runs",
        } & objects
        assert "foods_legacy" not in objects

    # 8. Re-upgrade over REAL data: the transform is re-runnable end to end,
    #    landing at 0009 — bridge still retired (0008), aliases table added
    #    (0009), cleanly, over real data.
    command.upgrade(cfg, "0010")
    with _probe_conn(probe_url) as conn:
        again = conn.execute(
            "SELECT id, calories FROM foods WHERE source = 'fdc' AND source_id = '777'"
        ).fetchall()
        assert [r["id"] for r in again] == [en_id]
        assert again[0]["calories"] == 250.0
        counted = conn.execute(
            "SELECT COUNT(*) AS n FROM food_texts WHERE food_id = %s", (en_id,)
        ).fetchone()
        assert counted["n"] == 3
        assert conn.execute(
            "SELECT version_num FROM alembic_version"
        ).fetchone()["version_num"] == "0010"  # head AT PLAN TIME (0010 is data-only; P6a's 0011/0012 walks live in test_migration_p6a.py — these files stage rows under the PRE-P6a object names)
        assert conn.execute(
            "SELECT count(*) AS n FROM information_schema.views"
            " WHERE table_schema = %s AND table_name = 'foods_legacy'",
            (PROBE_SCHEMA,),
        ).fetchone()["n"] == 0


# ---------------------------------------------------------------------------
# Session-database checks (the schema the app actually runs on).
# ---------------------------------------------------------------------------


def test_legacy_wire_contract_survives_the_restructure(client, auth):
    """/foods/{id} keeps the legacy columns FIRST, in the legacy ORDER, with
    the legacy values — the P2 freeze extends the contract by appending the
    additive block AFTER it (asserted exactly here), so an old client's key
    walk is byte-identical while new fields are opt-in reads."""
    [food_id] = seed_foods([{
        "fdc_id": 610001,
        "ndb_number": 6100,
        "description": "Kefir, plain",
        "food_class": "FinalFood",
        "food_category": "Dairy and Egg Products",
        "scientific_name": None,
        "calories": 60.0,
        "protein": 3.0,
        "carbs": 4.7,
        "fat": 2.0,
        "all_nutrients": [{"id": 1051, "name": "Water"}],
        "food_portions": [{"id": 9, "amount": 1, "size": "1 cup", "gramWeight": 214.0}],
        "nutrient_conversion_factors": [{"type": ".CalorieConversionFactor"}],
        "data_type": "Foundation",
        "publication_date": "4/1/2019",
        "is_historical_reference": False,
    }])
    body = client.get(
        f"/api/v1/foods/{food_id}?includeNutrients=1", headers=auth
    ).json()
    assert list(body.keys())[:len(LEGACY_WIRE_KEYS)] == LEGACY_WIRE_KEYS
    assert list(body.keys())[len(LEGACY_WIRE_KEYS):] == list(ADDITIONAL_WIRE_KEYS)
    assert body["fdc_id"] == 610001
    assert body["ndb_number"] == 6100
    assert body["description"] == "Kefir, plain"
    assert body["food_class"] == "FinalFood"
    assert body["food_category"] == "Dairy and Egg Products"
    assert body["scientific_name"] is None
    assert body["all_nutrients"] == [{"id": 1051, "name": "Water"}]
    assert body["food_portions"] == [
        {"id": 9, "amount": 1, "size": "1 cup", "gramWeight": 214.0}
    ]
    assert body["nutrient_conversion_factors"] == [{"type": ".CalorieConversionFactor"}]
    assert body["data_type"] == "Foundation"
    assert body["publication_date"] == "4/1/2019"
    assert body["is_historical_reference"] is False
    # The sqlite-era plain UTC timestamp string, unchanged by the move.
    assert re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}", body["created_at"])
    # P2 changed the B1 "never on the wire" rule for `language` deliberately:
    # the display row is now per-user (fallback chain), so P3 must be able to
    # LABEL which language it is showing (journey invariant #4). FDC-only
    # legacy data (all 'en') keeps resolving to language='en' — the value
    # this endpoint's view already picked, now visible instead of implicit.
    assert body["language"] == "en"
    # FDC rows through the new path: source metadata present, OFF fields null.
    assert body["source"] == "fdc" and body["source_id"] == "610001"
    assert body["image_base"] is None and body["popularity"] is None
    assert body["image_keys"] is None and body["image_urls"] is None
    assert body["provenance"] == {
        "source": "fdc", "source_updated_at": None, "import_batch": None,
    }
    assert body["markets"] == []


def test_food_texts_trigram_index_exists_and_fold_used(client):
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT indexdef FROM pg_indexes WHERE schemaname = %s"
            " AND indexname = 'ix_food_texts_name_trgm'",
            (DB_SCHEMA,),
        ).fetchone()
    assert row is not None, "0007 must leave a fold()-based trigram index"
    assert "gin" in row["indexdef"]
    assert "fold(" in row["indexdef"]
    assert "gin_trgm_ops" in row["indexdef"]

    seed_foods([
        {"fdc_id": 9101, "description": "Mięso mielone wołowe", "calories": 250.0},
        {"fdc_id": 9102, "description": "Łosoś atlantycki", "calories": 208.0},
    ])
    # Functional: the folded predicate matches text typed WITHOUT the Polish
    # diacritics — the unaccent guarantee fold() encodes.
    with sync_conn() as conn:
        hit = conn.execute(
            "SELECT name FROM food_texts WHERE fold(name) LIKE %s", ("%mieso%",)
        ).fetchone()
    assert hit["name"] == "Mięso mielone wołowe"

    # Planner-level: with sequential scans disallowed, the folded predicate is
    # served by the GIN index (tiny tables otherwise prefer a seq scan).
    with sync_conn() as conn:
        conn.execute("BEGIN")
        conn.execute("SET LOCAL enable_seqscan = off")
        plan = conn.execute(
            "EXPLAIN SELECT name FROM food_texts WHERE fold(name) LIKE %s",
            ("%losos%",),
        ).fetchall()
        conn.execute("ROLLBACK")
    assert "ix_food_texts_name_trgm" in "\n".join(r["QUERY PLAN"] for r in plan)


def test_off_shaped_product_roundtrip(client, auth):
    """The row shape P1 will COPY millions of, at realistic values: variable
    length barcode TEXT with leading zero, an internal 200… weight code, bigint
    popularity (OFF popularity_key can reach 2**48), char(1) nutriscore,
    text[] arrays, portions jsonb, epoch-second source_updated_at."""
    with sync_conn() as conn:
        food = conn.execute(
            "INSERT INTO foods (source, source_id, brands, quantity_g, quantity_raw,"
            " calories, protein, carbs, fat, fiber, sugar, salt, nutriscore_grade,"
            " nova_group, vegan, vegetarian, allergens, stores, categories, portions,"
            " image_keys, popularity, completeness, source_rev, source_updated_at,"
            " import_batch, origin_data)"
            " VALUES ('off', '5901234500001', 'Kofita', 900, '900 g',"
            " 250.0, 15.5, 48.0, 2.1, 7.0, 1.2, 1.1, 'a', 4, true, true,"
            " ARRAY['en:gluten', 'en:soybeans'], ARRAY['Biedronka', 'Lidl'],"
            " ARRAY['en:breakfasts', 'en:cereals-and-cereal-products'],"
            " CAST(%s AS jsonb), ARRAY['2', '7', 'front_pl', 'nutrition_pl'],"
            " 281474976710656, 0.875, 79, to_timestamp(1773414047),"
            " 'off-2026-12-16', CAST(%s AS jsonb)) RETURNING id",
            (
                json.dumps([{"key": "package", "label": "900 g", "grams": 900.0}]),
                json.dumps({"additives_tags": ["en:e1420"], "labels_tags": ["en:halal"],
                            # P2 close-out: the image-rev sidecar (pipeline
                            # output shape; front_pl is whitelisted, "2"/"7"
                            # raw ids are not and never build a URL).
                            "image_files": [
                                {"key": "2", "rev": None},
                                {"key": "7", "rev": 4},
                                {"key": "front_pl", "rev": 231},
                                {"key": "nutrition_pl", "rev": 97},
                            ]}),
            ),
        ).fetchone()
        conn.execute(
            "INSERT INTO food_texts (food_id, lang, name, ingredients_text)"
            " VALUES (%s, 'pl', %s, %s)",
            (food["id"], "Musli z owocami", "płatki owsiane, rodzynki"),
        )
        conn.execute(
            "INSERT INTO product_markets (food_id, country, is_primary)"
            " VALUES (%s, 'PL', true), (%s, 'DE', false)",
            (food["id"], food["id"]),
        )
        # Internal weight-code barcode (200…): text keeps every digit.
        inner = conn.execute(
            "INSERT INTO foods (source, source_id, quantity_raw)"
            " VALUES ('off', '2001234500000', '120 g') RETURNING id, source_id"
        ).fetchone()
        row = conn.execute(
            "SELECT * FROM foods WHERE id = %s", (food["id"],)
        ).fetchone()
        markets = conn.execute(
            "SELECT country, is_primary FROM product_markets WHERE food_id = %s"
            " ORDER BY country",
            (food["id"],),
        ).fetchall()
        food_id, inner_id = food["id"], inner["id"]

    assert row["source_id"] == "5901234500001"
    assert inner["source_id"] == "2001234500000"
    assert row["nutriscore_grade"] == "a"
    assert row["nova_group"] == 4
    assert (row["vegan"], row["vegetarian"]) == (True, True)
    assert row["allergens"] == ["en:gluten", "en:soybeans"]
    assert row["stores"] == ["Biedronka", "Lidl"]
    assert row["categories"] == ["en:breakfasts", "en:cereals-and-cereal-products"]
    assert row["portions"] == [{"key": "package", "label": "900 g", "grams": 900.0}]
    assert row["image_keys"] == ["2", "7", "front_pl", "nutrition_pl"]
    assert row["popularity"] == 281474976710656  # > int4 max, stored exactly
    assert decimal.Decimal("0.875") == row["completeness"]
    assert decimal.Decimal("900") == row["quantity_g"]
    assert row["source_rev"] == 79
    assert row["source_updated_at"].year == 2026
    assert row["source_updated_at"].tzinfo is not None
    assert row["origin_data"]["additives_tags"] == ["en:e1420"]
    # the image-rev sidecar survives the jsonb roundtrip untouched:
    assert row["origin_data"]["image_files"][2] == {"key": "front_pl", "rev": 231}
    assert markets == [
        {"country": "DE", "is_primary": False},
        {"country": "PL", "is_primary": True},
    ]

    # P3b re-pin: the old gate here counted OFF ids visible through
    # foods_legacy (the view was FDC-filtered, so "OFF never leaks into the
    # legacy shape" was a view property). The view is retired with 0008 and
    # no FDC-only read surface exists anymore — the surviving runtime
    # invariant is the SAME guarantee on the wire: OFF products carry a NULL
    # fdc_id (asserted on the detail body below) and the bridge object itself
    # must no longer be present in the schema:
    with sync_conn() as conn:
        bridge = conn.execute(
            "SELECT count(*) AS c FROM information_schema.views"
            " WHERE table_schema = %s AND table_name = 'foods_legacy'",
            (DB_SCHEMA,),
        ).fetchone()
    assert bridge["c"] == 0
    # …but P2's real reads serve OFF products directly: the pl text row is
    # the only one this product has, so an 'en' request still displays it
    # (fallback chain), with the OFF metadata alongside.
    detail = client.get(f"/api/v1/foods/{food_id}", headers=auth).json()
    assert detail["id"] == food_id and detail["source"] == "off"
    assert detail["fdc_id"] is None and detail["source_id"] == "5901234500001"
    assert detail["description"] == "Musli z owocami"
    assert detail["language"] == "pl"
    assert detail["nutriscore_grade"] == "a" and detail["popularity"] == 281474976710656
    assert detail["vegan"] is True and detail["allergens"] == ["en:gluten", "en:soybeans"]
    assert detail["portion_options"] == [
        {"key": "package", "label": "900 g", "grams": 900.0}
    ]
    assert detail["image_keys"] == ["2", "7", "front_pl", "nutrition_pl"]
    assert detail["image_base"] == (
        "https://images.openfoodfacts.org/images/products/590/123/450/0001/"
    )
    # image_urls (P2 close-out): slots built from image_base + <key>.<rev>
    # for the WHITELISTED prefixes only; raw ids "2"/"7" never build a URL,
    # ingredients_400 is null (no ingredients image).
    assert detail["image_urls"] == {
        "front_400": detail["image_base"] + "front_pl.231.400.jpg",
        "front_200": detail["image_base"] + "front_pl.231.200.jpg",
        "nutrition_400": detail["image_base"] + "nutrition_pl.97.400.jpg",
        "ingredients_400": None,
    }
    assert detail["markets"] == ["PL", "DE"]  # PL was inserted first (primary)
    assert detail["quantity_g"] == 900.0 and detail["quantity_raw"] == "900 g"
    assert detail["provenance"]["import_batch"] == "off-2026-12-16"
    # A text-less OFF product (the 200… inner-code row) stays invisible:
    assert client.get(f"/api/v1/foods/{inner_id}", headers=auth).status_code == 404

    # Bookkeeping tables carry their documented defaults.
    with sync_conn() as conn:
        conn.execute("INSERT INTO import_runs (batch, dump_sha) VALUES ('b1', 'sha1')")
        run = conn.execute(
            "SELECT swapped, started_at, finished_at FROM import_runs"
            " WHERE batch = 'b1'"
        ).fetchone()
        conn.execute(
            "INSERT INTO scan_misses (code, derived_market)"
            " VALUES ('5900000000009', 'PL')"
        )
        miss = conn.execute(
            "SELECT code, derived_market, created_at FROM scan_misses"
            " WHERE code = '5900000000009'"
        ).fetchone()
    assert run["swapped"] is False and run["finished_at"] is None
    assert run["started_at"].tzinfo is not None
    assert miss["derived_market"] == "PL" and miss["created_at"].tzinfo is not None


def test_downgrade_preflight_aborts_with_words_and_rolls_back(probe_url, capsys):
    """The three data shapes the old table cannot express abort the downgrade
    through the env.py handler: a worded operator message on stderr and exit
    EXIT_DATA — not a MigrationDataError traceback — plus a full rollback;
    after repairing the data, the same downgrade completes even against
    malformed origin_data values (the backfill reuses the view's guarded
    idioms: regex CASE for ndb_number, jsonb equality for the bool).

    P3b/P4a re-pin: head has moved (now 0010, data-only above 0009), and the
    whole 0010/0009→0008→0007→0006
    chain shares one rollback unit, so the preflight state is staged
    EXPLICITLY: first the 0009+0008 downgrades run (search_aliases dropped,
    the bridge recreated — the test's later foods_legacy assertions then read
    the recreated view), only then does the 0007→0006 attempt hit 0007's
    preflight."""
    from alembic import command

    settings = Settings(database_url=probe_url, db_schema=PROBE_SCHEMA)
    cfg = _alembic_config(settings)
    command.upgrade(cfg, "0010")
    command.downgrade(cfg, "0007")  # 0008's recreate: view + FDC indexes back

    with _probe_conn(probe_url) as conn:
        # (a) an fdc product with no food_texts row at all;
        conn.execute(
            "INSERT INTO foods (source, source_id) VALUES ('fdc', '42')"
        )
        # (c) an OFF product a recipe line references (downgrade deletes it).
        off = conn.execute(
            "INSERT INTO foods (source, source_id) VALUES ('off', '5900000000009')"
            " RETURNING id"
        ).fetchone()
        conn.execute(
            "INSERT INTO food_texts (food_id, lang, name) VALUES (%s, 'pl', %s)",
            (off["id"], "Bułka z ziarnami"),
        )
        rid = conn.execute(
            "INSERT INTO recipes (name, servings) VALUES ('R', 1) RETURNING id"
        ).fetchone()["id"]
        conn.execute(
            "INSERT INTO recipe_ingredients (recipe_id, food_id, grams, position)"
            " VALUES (%s, %s, 10, 0)",
            (rid, off["id"]),
        )

        # Driven through the alembic env, the MigrationDataError is handled
        # there: SystemExit(EXIT_DATA) with the operator message printed, no
        # traceback anywhere in the output (repo-wide rule for worded
        # migration failures — same treatment as the privilege error).
        with pytest.raises(SystemExit) as first:
            command.downgrade(cfg, "0006")
        assert first.value.code == EXIT_DATA
        err = capsys.readouterr().err
        assert "food_texts" in err
        assert "stays at 0007" in err
        assert "Traceback" not in err
        assert "psycopg" not in err

        # Full rollback: schema and both probe products are untouched.
        rev = conn.execute("SELECT version_num FROM alembic_version").fetchone()
        assert rev["version_num"] == "0007"
        assert conn.execute("SELECT COUNT(*) AS c FROM foods_legacy").fetchone()["c"] == 0
        leaked = conn.execute(
            "SELECT COUNT(*) AS c FROM foods WHERE id = ANY(%s)", ([off["id"]],)
        ).fetchone()
        assert leaked["c"] == 1

        # Repair (a): (c) now aborts with its own worded message.
        fdc42 = conn.execute(
            "SELECT id FROM foods WHERE source = 'fdc' AND source_id = '42'"
        ).fetchone()
        conn.execute(
            "INSERT INTO food_texts (food_id, lang, name) VALUES (%s, 'en', 'Fixed 42')",
            (fdc42["id"],),
        )
        with pytest.raises(SystemExit) as second:
            command.downgrade(cfg, "0006")
        assert second.value.code == EXIT_DATA
        err = capsys.readouterr().err
        assert "recipe_ingredients" in err
        assert str(off["id"]) in err
        assert "Traceback" not in err

        # Repair (c) too, and poison the 'fdc' 42 row's origin_data while at
        # it: with the backfill still using raw ::integer / ::boolean casts,
        # the now-otherwise-clean downgrade would die on a cast DataError
        # traceback HERE. The guarded view idioms must survive the junk.
        conn.execute("DELETE FROM recipe_ingredients WHERE recipe_id = %s", (rid,))
        conn.execute(
            "UPDATE foods SET origin_data = CAST(%s AS jsonb)"
            " WHERE source = 'fdc' AND source_id = '42'",
            (json.dumps({
                "ndb_number": "not-a-number",
                "is_historical_reference": "yes please",
            }),),
        )

    command.downgrade(cfg, "0006")
    with _probe_conn(probe_url) as conn:
        fixed = conn.execute(
            "SELECT fdc_id, description, ndb_number, is_historical_reference"
            " FROM foods WHERE fdc_id = 42"
        ).fetchone()
        assert fixed is not None
        assert fixed["description"] == "Fixed 42"
        assert fixed["ndb_number"] is None  # garbage -> NULL, no exception
        assert fixed["is_historical_reference"] is False  # non-true -> False
        gone = conn.execute("SELECT id FROM foods WHERE id = %s", (off["id"],)).fetchone()
        assert gone is None  # the unreferenced OFF row is dropped by design


def test_upgrade_preflight_rejects_unexpressable_fdc_ids(probe_url, capsys):
    """0007's own transform-side guard: a hand-written 0006 table with fdc_id
    0 / negative / a 10-digit legal-int4 value CANNOT be expressed as a
    ck_foods_fdc_source_id source_id. Without the preflight the step-5 CHECK
    rejects the transform's own output MID-migration — a raw CheckViolation
    traceback after the per-row work already ran. With it: worded message +
    EXIT_DATA, database untouched at 0006, and after deleting the junk the
    same upgrade completes clean."""
    from alembic import command

    settings = Settings(database_url=probe_url, db_schema=PROBE_SCHEMA)
    cfg = _alembic_config(settings)
    command.upgrade(cfg, "0006")

    with _probe_conn(probe_url) as conn:
        for fdc_id, name in ((0, "Zero id"), (-5, "Negative id"),
                             (2_000_000_000, "Ten-digit int4")):
            conn.execute(
                "INSERT INTO foods (fdc_id, description) VALUES (%s, %s)",
                (fdc_id, name),
            )

    with pytest.raises(SystemExit) as raised:
        command.upgrade(cfg, "0010")
    assert raised.value.code == EXIT_DATA
    err = capsys.readouterr().err
    assert "3 legacy food row(s)" in err
    assert "stays at 0006" in err
    assert "Traceback" not in err

    with _probe_conn(probe_url) as conn:
        # Nothing half-applied: still 0006, old columns intact, junk intact.
        assert conn.execute(
            "SELECT version_num FROM alembic_version"
        ).fetchone()["version_num"] == "0006"
        assert conn.execute("SELECT COUNT(*) AS c FROM foods").fetchone()["c"] == 3
        assert conn.execute(
            "SELECT COUNT(*) AS c FROM foods WHERE fdc_id <= 0 OR fdc_id > 999999999"
        ).fetchone()["c"] == 3
        conn.execute("DELETE FROM foods")  # operator's repair

    command.upgrade(cfg, "0010")  # and now the migration runs clean
    with _probe_conn(probe_url) as conn:
        assert conn.execute(
            "SELECT version_num FROM alembic_version"
        ).fetchone()["version_num"] == "0010"
        # Head is 0010 (0009 + the data-only legacy-Sample re-tag, a no-op on
        # this probe's Foundation rows): the chain completes through the
        # bridge retirement and leaves the aliases table in place.
        gone = conn.execute(
            "SELECT (to_regclass(%s) IS NULL) AS gone",
            (f"{PROBE_SCHEMA}.foods_legacy",),
        ).fetchone()
        assert gone["gone"]


# ---------------------------------------------------------------------------
# B1 regression: the collapsed view against the live endpoints.
# ---------------------------------------------------------------------------


def test_merged_products_page_stably_and_items_equal_detail(client, auth):
    """Search over products where several texts match the same token (the
    pre-collapse duplicate trigger): every product appears ONCE, total counts
    PRODUCTS, paging over two halves is disjoint and complete, repeats are
    identical, and every item equals its /foods/{id} row."""
    seed_foods([
        {"fdc_id": 710001, "description": "Sesame bun", "calories": 260.0},
        {"fdc_id": 710001, "description": " sezamowa bułka", "language": "pl"},
        {"fdc_id": 710002, "description": "Plain bun", "calories": 240.0},
        {"fdc_id": 710002, "description": "Bun, bułka", "language": "pl"},
        {"fdc_id": 710003, "description": "Bun, rye", "calories": 250.0},
        {"fdc_id": 710004, "description": "Bun, multigrain", "calories": 245.0},
        {"fdc_id": 710004, "description": "Bun, wieloziarnista", "language": "pl"},
        {"fdc_id": 710004, "description": "Bun, multi-de", "language": "de"},
    ])  # 4 products, 8 matching text rows
    page1 = client.get("/api/v1/foods/search?q=bun&limit=2", headers=auth).json()
    assert page1["total"] == 4, "total counts products, not text rows"
    ids1 = [i["id"] for i in page1["items"]]
    page2 = client.get(
        "/api/v1/foods/search?q=bun&limit=2&page=2", headers=auth
    ).json()
    ids2 = [i["id"] for i in page2["items"]]
    assert len(ids1) == len(ids2) == 2
    assert not set(ids1) & set(ids2), f"page overlap: {ids1} / {ids2}"
    assert len(set(ids1 + ids2)) == 4  # pages cover every product exactly once
    # Deterministic order across repeated requests.
    again = client.get("/api/v1/foods/search?q=bun&limit=2", headers=auth).json()
    assert [i["id"] for i in again["items"]] == ids1
    # Every item IS the detail row (same collapsed display row, same fields).
    for item in page1["items"] + page2["items"]:
        detail = client.get(f"/api/v1/foods/{item['id']}", headers=auth).json()
        assert item == detail, f"search/detail disagree for {item['id']}"
    # The merged product keeps its English display text (the deterministic pick).
    merged = client.get("/api/v1/foods/search?q=bun&limit=50", headers=auth).json()
    by_fdc = {i["fdc_id"]: i["description"] for i in merged["items"]}
    assert by_fdc[710001] == "Sesame bun"
    assert by_fdc[710004] == "Bun, multigrain"


def test_fdc_identity_check_and_view_cast_guards(client, auth):
    """Hardened compat read path: ck_foods_fdc_source_id rejects junk FDC
    ids BEFORE they can poison the int back-cast, and malformed origin_data
    values decode to NULL/false instead of raising. P3b re-pin: the guard
    degradation was asserted through the foods_legacy view; 0008 retired it,
    and the surviving carrier of the same CASE-guarded back-casts is the
    app.foods projection — copied from the view VERBATIM (see the comment
    above ``_item_columns``) — so the invariant moves onto the live read
    paths: DETAIL and SEARCH must degrade the junk, never 500.
    (0007's probe cycle keeps the recreated view itself byte-faithful:
    tests/test_off_foods_schema 6b + test_off_normalize's retirement pins.)"""
    with sync_conn() as conn:
        with pytest.raises(psycopg.errors.CheckViolation):
            conn.execute(
                "INSERT INTO foods (source, source_id) VALUES ('fdc', '99999999999')"
            )  # oversized: could not fit the legacy fdc_id integer
        with pytest.raises(psycopg.errors.CheckViolation):
            conn.execute(
                "INSERT INTO foods (source, source_id) VALUES ('fdc', '12A77')"
            )
        with pytest.raises(psycopg.errors.CheckViolation):
            conn.execute(
                "INSERT INTO foods (source, source_id, nutriscore_grade)"
                " VALUES ('off', '5900000000001', 'z')"
            )  # outside the a..f vocabulary
        off_ok = conn.execute(
            "INSERT INTO foods (source, source_id, nutriscore_grade)"
            " VALUES ('off', '5900000000002', 'f') RETURNING id"
        ).fetchone()  # 'f' is vocabulary-legal (reserved for future grades)
        big = conn.execute(
            "INSERT INTO foods (source, source_id) VALUES ('off', '9999999999999999')"
            " RETURNING id"
        ).fetchone()  # non-FDC rows keep the free-text barcode right
    assert off_ok["id"] and big["id"]

    # Malformed origin_data on an FDC product: the DETAIL path must survive
    # exactly like the old view did (same guarded expressions, now live).
    [food_id] = seed_foods([{"fdc_id": 720001, "description": "Cast guard probe",
                             "calories": 10.0}])
    with sync_conn() as conn:
        conn.execute(
            "UPDATE foods SET origin_data = CAST(%s AS jsonb) WHERE id = %s",
            (json.dumps({
                "ndb_number": "not-a-number",
                "is_historical_reference": "yes please",
                "food_category": {"nested": "object"},
            }), food_id),
        )
        bridge = conn.execute(
            "SELECT count(*) AS c FROM information_schema.views"
            " WHERE table_schema = %s AND table_name = 'foods_legacy'",
            (DB_SCHEMA,),
        ).fetchone()
    assert bridge["c"] == 0, "the bridge is retired; the projection is the guard"
    d = client.get(f"/api/v1/foods/{food_id}", headers=auth)
    assert d.status_code == 200, d.text
    assert d.json()["fdc_id"] == 720001  # valid digits still cast fine
    assert d.json()["ndb_number"] is None  # garbage -> NULL, no exception
    assert d.json()["is_historical_reference"] is False  # non-true -> False
    assert d.json()["food_category"] == '{"nested": "object"}'  # ->> of a jsonb object
    # …and the P2 name-path answers on a product carrying that same malformed
    # origin_data (200, never a 500) — the back-cast guards hold on the read
    # path the way they used to through the view: the product is found by its
    # NAME token and the junk fields degrade to NULL/False on the wire.
    r = client.get("/api/v1/foods/search?q=guard", headers=auth)
    assert r.status_code == 200, r.text
    assert [i["id"] for i in r.json()["items"]] == [food_id]
    hit = r.json()["items"][0]
    assert hit["ndb_number"] is None and hit["is_historical_reference"] is False
    assert hit["food_category"] == '{"nested": "object"}'  # ->> of a jsonb object
