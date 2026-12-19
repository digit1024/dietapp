-- 01_slice.sql — OFF world-gate slice for the dietapp import pipeline.
-- Executed by scripts/off/01_slice.py with data/off/venv duckdb (>=1.2, tested 2.0.1).
-- Placeholders substituted by the driver: {{PARQUET}} {{EAN_CSV}} {{SLICE}}
-- Predicates are the P1-rehearsal set (/tmp/opencode/tv3_p1_gate.sql, base count
-- 3,389,290 on the 2026-12-15/16 dump) with the two established corrections:
--   * plausibility keeps legitimate zero-energy foods: 0 <= kcal100 <= 900
--     (NOT kcal100 > 0) and enforces kcal=0 => every macro = 0;
--   * nutrition_data_per='serving' rows are ACCEPTED: the Parquet "100g" column
--     is upstream-normalized per 100 g (ground-truthed 2026-12-16 against 16
--     live OFF API products — all 16 agree within rounding).
-- Energy fallback: rows WITHOUT energy-kcal but WITH energy-kj per 100g
-- (4,939 on the reference dump) join the base with energy_src='kj'; the
-- plausibility gate then runs on kcal derived as kj/4.184.
-- Market tagging generalizes the PL union rule (countries_tags ∋ facet OR EAN
-- prefix), with N10 GTIN width normalization before prefix matching (see
-- [MARKETS]: 14-digit -> strip indicator digit, 12-digit UPC-A -> 0-prefixed).
-- main_countries_tags is empty across the whole dump (measured), so
-- nothing here reads it; is_primary resolution happens in 02_normalize from
-- facet_isos/market_isos + ean_prefixes.csv priority.

-- [SETUP] ----------------------------------------------------------------------
CREATE OR REPLACE VIEW food AS SELECT * FROM read_parquet('{{PARQUET}}');

-- [EAN] market map (see scripts/off/ean_prefixes.csv).
CREATE OR REPLACE TEMP TABLE ean AS
SELECT * FROM read_csv('{{EAN_CSV}}', comment='#',
                       types={'prefix_lo': 'INTEGER', 'prefix_hi': 'INTEGER',
                              'width': 'INTEGER', 'priority': 'INTEGER'});

-- [BASE] all4 macros per 100g (energy = kcal, else kj), a non-empty name,
-- not obsolete. nutriments are flattened to columns so 02_normalize never
-- re-parses the struct list.
CREATE OR REPLACE TEMP TABLE base AS
SELECT
    code, lang,
    product_name, generic_name, ingredients_text,
    list_filter(nutriments, n -> n.name = 'energy-kcal'    AND n."100g" IS NOT NULL)[1]."100g" AS kcal100,
    list_filter(nutriments, n -> n.name = 'energy-kj'      AND n."100g" IS NOT NULL)[1]."100g" AS kj100,
    list_filter(nutriments, n -> n.name = 'proteins'       AND n."100g" IS NOT NULL)[1]."100g" AS prot100,
    list_filter(nutriments, n -> n.name = 'carbohydrates'  AND n."100g" IS NOT NULL)[1]."100g" AS carb100,
    list_filter(nutriments, n -> n.name = 'fat'            AND n."100g" IS NOT NULL)[1]."100g" AS fat100,
    list_filter(nutriments, n -> n.name = 'fiber'          AND n."100g" IS NOT NULL)[1]."100g" AS fiber100,
    list_filter(nutriments, n -> n.name = 'sugars'         AND n."100g" IS NOT NULL)[1]."100g" AS sugar100,
    list_filter(nutriments, n -> n.name = 'salt'           AND n."100g" IS NOT NULL)[1]."100g" AS salt100,
    nutrition_data_per, serving_size, serving_quantity,
    quantity, product_quantity, product_quantity_unit,
    nutriscore_grade, nova_group,
    allergens_tags, ingredients_analysis_tags, categories_tags,
    stores_tags, labels_tags, additives_tags, brands,
    countries_tags,
    unique_scans_n, popularity_key, completeness, rev, last_modified_t,
    -- P2 close-out: r (the PER-IMAGE revision) rides along — the CDN only
    -- serves selected images as <key>.<rev>.<size>.jpg, so 02_normalize can
    -- emit origin_data.image_files [{key, rev}] without a second dump pass.
    list_transform(images, i -> {
        k: i."key",
        s2: i.sizes."200" IS NOT NULL,
        sf: i.sizes."full" IS NOT NULL,
        r: i.rev
    }) AS images_s
FROM food
WHERE len(list_filter(nutriments, n -> n.name = 'proteins'      AND n."100g" IS NOT NULL)) > 0
  AND len(list_filter(nutriments, n -> n.name = 'carbohydrates' AND n."100g" IS NOT NULL)) > 0
  AND len(list_filter(nutriments, n -> n.name = 'fat'           AND n."100g" IS NOT NULL)) > 0
  AND (   len(list_filter(nutriments, n -> n.name = 'energy-kcal' AND n."100g" IS NOT NULL)) > 0
       OR len(list_filter(nutriments, n -> n.name = 'energy-kj'   AND n."100g" IS NOT NULL)) > 0)
  AND product_name IS NOT NULL
  AND len(list_filter(product_name, x -> coalesce(x.text, '') <> '')) > 0
  AND obsolete IS NOT TRUE;

-- [MARKETS] facet union leg + EAN-prefix leg (both keyed by code).
-- N10: prefix matching runs on a GTIN-13-normalized key, NOT the raw code:
-- 14-digit GTIN-14 = packaging indicator digit + GTIN-13 -> strip the
-- indicator; 12-digit UPC-A is a 0-prefixed GTIN-13 -> add the leading zero.
-- Without this, a 590-prefaced Polish GTIN-14 matches on prefix "505"→GB and
-- a UPC-A "012345678905" never reaches the width-3 US/CA band. (Measured on
-- the 2026-12-16 slice: 4,599 14-digit and 2 12-digit codes; zero GTIN-14s
-- carry indicator 0, so stripping cannot invent a 0-prefixed US match.)
CREATE OR REPLACE TEMP TABLE mkt AS
WITH keyed AS (
    SELECT code,
           CASE WHEN length(code) = 14 THEN substr(code, 2)
                WHEN length(code) = 12 THEN '0' || code
                ELSE code END AS gtin
    FROM base
),
hits AS (
    SELECT f.code, e.iso, e.priority, TRUE AS via_facet
    FROM (SELECT code, UNNEST(countries_tags) AS c FROM base) f
    JOIN ean e ON f.c = e.facet
    UNION ALL
    SELECT k.code, e.iso, e.priority, FALSE AS via_facet
    FROM keyed k
    JOIN ean e
      ON length(k.gtin) >= e.width
     AND try_cast(left(k.gtin, e.width) AS INTEGER) BETWEEN e.prefix_lo AND e.prefix_hi
)
SELECT code, iso, min(priority) AS priority, bool_or(via_facet) AS via_facet
FROM hits
GROUP BY code, iso;

-- [MARKETLIST] collapse to one row per code: sorted deduped iso list.
CREATE OR REPLACE TEMP TABLE mktl AS
SELECT code,
       list(iso ORDER BY priority, iso) AS market_isos,
       list(iso ORDER BY priority, iso) FILTER (WHERE via_facet) AS facet_isos
FROM mkt
GROUP BY code;

-- [GATE] corrected plausibility, evaluated on the effective per-100g kcal.
-- reject_reason keeps the FIRST failing rule so the funnel below is a true
-- waterfall and 02's rejected.csv could group by it if ever exported.
CREATE OR REPLACE TEMP TABLE gated AS
SELECT b.*,
       CASE WHEN b.kcal100 IS NOT NULL THEN 'kcal' ELSE 'kj' END AS energy_src,
       coalesce(b.kcal100, round(b.kj100 / 4.184, 3)) AS kcal_eff,
       coalesce(m.market_isos, []) AS market_isos,
       coalesce(m.facet_isos, []) AS facet_isos,
       CASE
         WHEN coalesce(b.kcal100, round(b.kj100 / 4.184, 3)) < 0
           OR coalesce(b.kcal100, round(b.kj100 / 4.184, 3)) > 900 THEN 'kcal_range'
         WHEN b.prot100 + b.carb100 + b.fat100 > 105 THEN 'macro_sum'
         WHEN coalesce(b.kcal100, round(b.kj100 / 4.184, 3)) = 0
              AND (b.prot100 <> 0 OR b.carb100 <> 0 OR b.fat100 <> 0) THEN 'zero_kcal_macros'
       END AS reject_reason
FROM base b
LEFT JOIN mktl m USING (code);

-- [FUNNEL.total] dump rows (cross-check vs 4,857,069).
SELECT count(*) AS rows_total,
       count(*) FILTER (WHERE obsolete IS NOT TRUE) AS not_obsolete
FROM food;

-- [FUNNEL.gates] waterfall: base (all4+name+not-obsolete) and per-rule rejects.
SELECT
    count(*) AS base_rows,
    count(*) FILTER (WHERE energy_src = 'kcal') AS base_kcal,
    count(*) FILTER (WHERE energy_src = 'kj')   AS base_kj_only,
    count(*) FILTER (WHERE reject_reason = 'kcal_range') AS rej_kcal_range,
    count(*) FILTER (WHERE reject_reason = 'macro_sum')  AS rej_macro_sum,
    count(*) FILTER (WHERE reject_reason = 'zero_kcal_macros') AS rej_zero_rule,
    count(*) FILTER (WHERE reject_reason IS NULL) AS passed
FROM gated;

-- [FUNNEL.ndp] nutrition_data_per distribution inside the PASSED set
-- (ground truth: '100g' column is normalized per-100g even for 'serving').
SELECT coalesce(nutrition_data_per, '(null)') AS ndp, count(*) AS n
FROM gated WHERE reject_reason IS NULL
GROUP BY 1 ORDER BY n DESC;

-- [FUNNEL.markets] per-market tagged counts (facet leg vs EAN leg) + untagged.
SELECT iso,
       count(*) AS products,
       count(*) FILTER (WHERE via_facet) AS via_facet,
       count(*) FILTER (WHERE NOT via_facet) AS via_ean_only
FROM mkt
GROUP BY iso ORDER BY products DESC;

-- [FUNNEL.tagging] tagged vs world-only in the passed set.
SELECT count(*) AS base_rows,
       count(*) FILTER (WHERE len(market_isos) > 0) AS tagged,
       count(*) FILTER (WHERE len(market_isos) = 0) AS world_only
FROM gated WHERE reject_reason IS NULL;

-- [FUNNEL.qty] quantity parse surface (clean "N g/ml" vs everything else).
SELECT
    count(*) FILTER (WHERE coalesce(quantity,'') = '') AS qty_empty,
    count(*) FILTER (WHERE regexp_matches(quantity, '^[0-9]+([.,][0-9]+)?\s?(g|kg|ml|l)$')) AS qty_clean,
    count(*) FILTER (WHERE coalesce(quantity,'') <> ''
        AND NOT regexp_matches(quantity, '^[0-9]+([.,][0-9]+)?\s?(g|kg|ml|l)$')) AS qty_dirty,
    count(*) FILTER (WHERE coalesce(serving_size,'') <> '') AS serving_present
FROM gated WHERE reject_reason IS NULL;

-- [FUNNEL.dups] duplicate codes inside the passed set (02_normalize keeps the
-- best-scanned row per code and rejects the rest with reason duplicate_code).
SELECT count(*) AS dup_codes, coalesce(sum(n) - count(*), 0) AS extra_rows
FROM (SELECT code, count(*) AS n FROM gated WHERE reject_reason IS NULL
      GROUP BY code HAVING count(*) > 1);

-- [SLICE] materialize: passed rows only, ordered by code so 02_normalize can
-- dedupe adjacent duplicates in a streaming pass.
COPY (
    SELECT * EXCLUDE (reject_reason)
    FROM gated
    WHERE reject_reason IS NULL
    ORDER BY code
) TO '{{SLICE}}' (FORMAT PARQUET, COMPRESSION ZSTD);
