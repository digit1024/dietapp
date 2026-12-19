#!/usr/bin/env python3
"""Regenerate the PL research artifacts from the current dump (supplement.py,
repaired):

  data/off/good_pl.csv.gz    — the struct-text defect is fixed: nutriments and
                               ingredients_text are serialized with to_json()
                               so the CSV column holds real JSON, not duckdb's
                               {'name': ..., ...} record text. good_pl.parquet
                               keeps native structs (no defect there) and is
                               rewritten too, so the pair stays consistent.
  data/off/translation_tail.csv.gz — the P4 work list, now:
                               * excludes rows with NO name at all (nothing to
                                 translate; 411 on the 2026-12-15 dump, 410 on
                                 the 2026-12-16 re-run — the drift is the
                                 nightly dump regeneration, the count depends
                                 on the dump day, not on this script),
                               * adds the columns P4 needs: langs_present
                                 (JSON array of product_name languages),
                                 market (primary ISO via facet ∪ EAN map,
                                 'world' when untagged), name, name_source
                                 (en | main_or_other — there is NO name_en
                                 column: the tail name falls back to the PL
                                 display name when English is absent).

Gates mirror supplement.py exactly (PL union slice, usable-PL-name definition,
all4 macros per 100 g, not obsolete, tail = no PL name AND scans >= 1).

Usage: data/off/venv/bin/python scripts/off/06_artifacts.py
"""

import pathlib
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import off_common as oc  # noqa: E402

OUT = oc.OFF_DIR


def main():
    import duckdb

    con = duckdb.connect()
    con.execute("SET threads=4")
    con.execute("SET lambda_syntax='ENABLE_SINGLE_ARROW'")
    con.execute(f"CREATE VIEW food AS SELECT * FROM read_parquet('{oc.PARQUET}')")
    con.execute(f"CREATE TEMP TABLE ean AS SELECT * FROM read_csv('{oc.EAN_CSV}',"
                " comment='#', types={'prefix_lo': 'INTEGER', 'prefix_hi': 'INTEGER',"
                " 'width': 'INTEGER', 'priority': 'INTEGER'})")

    t0 = time.perf_counter()
    con.execute("""
        CREATE TEMP TABLE pl AS
        SELECT code, lang, product_name, generic_name, ingredients_text,
               nutriments, nutrition_data_per, serving_size, serving_quantity,
               quantity, product_quantity, product_quantity_unit,
               nutriscore_grade, nova_group, allergens_tags, ingredients_analysis_tags,
               categories, categories_tags, brands, stores, stores_tags, labels_tags, additives_tags,
               countries_tags, unique_scans_n, popularity_key, completeness,
               obsolete, last_modified_t, images, rev
        FROM food
        WHERE list_contains(countries_tags, 'en:poland')
           OR starts_with(code, '590') OR starts_with(code, '591')
    """)
    oc.log(f"PL slice materialized in {time.perf_counter() - t0:.1f}s "
           f"({con.execute('SELECT count(*) FROM pl').fetchone()[0]:,} rows)")

    PL_NAME = ("(len(list_filter(product_name, x -> x.lang = 'pl' AND coalesce(x.text,'') <> '')) > 0"
               " OR (lang = 'pl' AND len(list_filter(product_name, x -> x.lang IN ('main','xx')"
               " AND coalesce(x.text,'') <> '')) > 0))")
    PL_DISPLAY = ("(coalesce(list_filter(product_name, x -> x.lang = 'pl')[1],"
                  " list_filter(product_name, x -> x.lang IN ('main','xx'))[1],"
                  " product_name[1])).text")
    EN_DISPLAY = "list_filter(product_name, x -> x.lang = 'en')[1].text"
    def NUT(name):
        return (f"len(list_filter(nutriments, n -> n.name = '{name}'"
                ' AND n."100g" IS NOT NULL)) > 0')
    N400, NPRO, NCAR, NFAT = NUT("energy-kcal"), NUT("proteins"), NUT("carbohydrates"), NUT("fat")
    macros = f"{N400} AND {NPRO} AND {NCAR} AND {NFAT}"

    con.execute(f"""CREATE TEMP TABLE good AS SELECT * FROM pl
        WHERE {PL_NAME} AND {macros} AND obsolete IS NOT TRUE""")
    con.execute(f"""CREATE TEMP TABLE tail AS SELECT * FROM pl
        WHERE NOT {PL_NAME} AND {macros} AND obsolete IS NOT TRUE
          AND unique_scans_n >= 1 AND coalesce({EN_DISPLAY}, {PL_DISPLAY}) IS NOT NULL""")

    # primary-market resolution for the tail rows (facet ∪ EAN, priority order).
    # P5 carry (P4 follow-up): the EAN leg runs on the SAME GTIN-13-normalised
    # key as 01_slice [MARKETS] — 14-digit GTIN-14 loses its packaging
    # indicator digit, 12-digit UPC-A gets its leading zero back. Matching the
    # raw code here would (and did) put a 590-prefaced GTIN-14 in the wrong
    # market and keep UPC-A codes out of the US/CA band.
    con.execute("""
        CREATE TEMP TABLE tail_market AS
        WITH hits AS (
            SELECT f.code, e.iso, e.priority
            FROM (SELECT code, UNNEST(countries_tags) AS c FROM tail) f
            JOIN ean e ON f.c = e.facet
            UNION ALL
            SELECT g.code, e.iso, e.priority
            FROM (SELECT code,
                         CASE WHEN length(code) = 14 THEN substr(code, 2)
                              WHEN length(code) = 12 THEN '0' || code
                              ELSE code END AS gtin
                  FROM tail) g
            JOIN ean e
              ON length(g.gtin) >= e.width
             AND try_cast(left(g.gtin, e.width) AS INTEGER) BETWEEN e.prefix_lo AND e.prefix_hi
        )
        SELECT code, list(iso ORDER BY priority, iso) AS isos
        FROM (SELECT DISTINCT code, iso, priority FROM hits) GROUP BY code
    """)

    n_good = con.execute("SELECT count(*) FROM good").fetchone()[0]
    n_tail = con.execute("SELECT count(*) FROM tail").fetchone()[0]
    tail_all = con.execute(f"""SELECT count(*) FROM pl WHERE NOT {PL_NAME} AND {macros}
        AND obsolete IS NOT TRUE AND unique_scans_n >= 1""").fetchone()[0]
    oc.log(f"good={n_good:,} tail_kept={n_tail:,} (dropped {tail_all - n_tail:,} no-name rows)")

    con.execute(f"""
        COPY (
          SELECT code, lang,
            ({PL_DISPLAY}) AS name_pl,
            (list_filter(product_name, x -> x.lang='pl')[1]).text AS name_pl_tagged,
            brands, quantity, product_quantity, product_quantity_unit,
            serving_size, serving_quantity,
            to_json(list_transform(nutriments,
              n -> {{'name': n.name, 'per100g': n."100g", 'unit': n.unit}})) AS nutriments,
            nutrition_data_per, nutriscore_grade, nova_group,
            allergens_tags, ingredients_analysis_tags, categories_tags, stores_tags,
            labels_tags, additives_tags, countries_tags, unique_scans_n, popularity_key,
            completeness, last_modified_t, rev,
            list_transform(images, i -> i."key") AS image_keys,
            to_json(ingredients_text) AS ingredients_text
          FROM good
        ) TO '{OUT / "good_pl.csv.gz"}' (FORMAT CSV, COMPRESSION gzip)
    """)
    con.execute(f"""
        COPY (
          SELECT code, lang,
            ({PL_DISPLAY}) AS name_pl,
            (list_filter(product_name, x -> x.lang='pl')[1]).text AS name_pl_tagged,
            brands, quantity, product_quantity, product_quantity_unit,
            serving_size, serving_quantity,
            list_transform(nutriments,
              n -> {{'name': n.name, 'per100g': n."100g", 'unit': n.unit}}) AS nutriments,
            nutrition_data_per, nutriscore_grade, nova_group,
            allergens_tags, ingredients_analysis_tags, categories_tags, stores_tags,
            labels_tags, additives_tags, countries_tags, unique_scans_n, popularity_key,
            completeness, last_modified_t, rev,
            list_transform(images, i -> i."key") AS image_keys,
            ingredients_text
          FROM good
        ) TO '{OUT / "good_pl.parquet"}' (FORMAT PARQUET, COMPRESSION ZSTD)
    """)
    con.execute(f"""
        COPY (
          SELECT t.code,
            coalesce({EN_DISPLAY}, {PL_DISPLAY}) AS name,
            CASE WHEN {EN_DISPLAY} IS NOT NULL THEN 'en' ELSE 'main_or_other' END AS name_source,
            to_json(list_transform(t.product_name, x -> x.lang)) AS langs_present,
            coalesce(m.isos[1], 'world') AS market,
            t.brands, t.quantity, t.categories_tags, t.unique_scans_n
          FROM tail t LEFT JOIN tail_market m USING (code)
        ) TO '{OUT / "translation_tail.csv.gz"}' (FORMAT CSV, COMPRESSION gzip)
    """)
    for f in ("good_pl.csv.gz", "good_pl.parquet", "translation_tail.csv.gz"):
        oc.log(f"{f}: {(OUT / f).stat().st_size / 1e6:.1f} MB")
    oc.log("ARTIFACTS_OK")


if __name__ == "__main__":
    main()
