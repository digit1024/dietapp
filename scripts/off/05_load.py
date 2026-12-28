#!/usr/bin/env python3
"""Stage 5 loader: COPY work/*.csv into staging tables and swap them into the
live food tables atomically — the reusable P5 refresh mechanism.

Target: a dedicated dev database (default dietapp_off_dev) created and migrated
to head by 05_load.sh. NEVER point this at dietapp-db/dietapp (the app DB).

Mechanism (plan §4 stage 6):
  0. Preflight (B1/N5): stale *_old tables from an interrupted run are
     dropped with a warning (the swap txn is atomic; *_old can only be
     post-swap debris, never a rollback copy — import_runs + load_*.json are
     the history). A target holding non-off foods or template_items data
     is REFUSED unless --merge-existing is given (P1 behaviour — no escape
     flag on the refusal path). With --merge-existing (the P5 production
     mode) the same swap transaction additionally:
       a. builds a TEMP carry_map (old_id -> new_id): EVERY live product
          with source IS DISTINCT FROM 'off' (fdc/custom) is carried with a
          fresh id above max(foods_stage.id); live OFF products that template
          lines still reference are RE-ANCHORED by (source='off',
          source_id) onto the new batch (the barcode is the stable key —
          ids are not), and referenced-but-vanished OFF products (their code
          is gone from the new dump) are carried VERBATIM so no user template
          line is ever silently rewritten or deleted;
       b. copies the carried rows (foods incl. origin_data verbatim,
          food_texts, product_markets, search_aliases) into the *_stage
          tables under the mapped ids;
       c. after the rename, remaps template_items.food_id in ONE set
          UPDATE ... FROM carry_map (no per-row loops) — before COMMIT, so
          a crash rolls the whole merge back.
     Unreferenced old OFF rows are replaced wholesale — that IS the point
     of the full refresh. The app may not write foods during a merge load
     (the swap holds SHARE ROW EXCLUSIVE on foods, ACCESS EXCLUSIVE while
     renaming): measured P5 dress scale — writes are blocked for the whole
     swap txn (~97 s at 3.3M rows; plan ~1.5–2 min) and READS on the swapped
     tables queue during the ~25 s rename phase inside it. Run it in the
     off-peak window (README §P5 pass record + §OPERATOR RUNBOOK). merge
     carry/remap counters land in import_runs.notes under "merge".
  1. foods_stage / food_texts_stage / product_markets_stage / search_aliases_stage
     (P4a): same column shape via CREATE TABLE (LIKE ... INCLUDING DEFAULTS
     INCLUDING CONSTRAINTS
     INCLUDING IDENTITY) — NOT NULLs, CHECKs and identity ride along; no FKs,
     no indexes (LIKE never copies those).
  2. COPY (FORMAT csv, HEADER, NULL '') per table, FK-safe order, timed.
  3. --index-order pre: build every index on the STAGE (under *_stage names)
     before the swap; the swap transaction then adopts the pk/unique ones via
     ADD CONSTRAINT ... USING INDEX (which renames them to the canonical
     names). --index-order post: thin rename-only swap, then build the indexes
     on the live tables. Both orders end with the exact migration-parity
     object set; the recorded timings decide the P5 default.
  4. Atomic visibility in ONE transaction: live tables -> *_old (their indexes
     renamed out of the way, schema-wide names), stages -> live, identity
     sequence re-stamped. (P3b retired the foods_legacy compat view — 0008
     drops it, so the swap manages no view anymore; the OID-rebinding drop +
     recreate that lived here is gone.) FKs are ALWAYS added after the swap
     for the same OID reason: a stage-side FK would end up pointing at
     foods_old.
  5. import_runs: batch = off-<sha8>-<date> (manifest.json); started_at/
     finished_at/rows_in/rows_ready/rows_loaded/notes; re-running the same
     batch is a no-op unless --force. The column is `batch` (NOT batch_id);
     `notes` keeps only the LAST run of the batch (an `both` pass overwrites
     it with the second order) — per-run history lives in the JSON pair
     work/load_timings_<order>.json / work/load_checks_<order>.json; a
     --verify-only run writes work/load_checks_verify.json.
  6. Post-load (also via --verify-only): counts vs manifest, FK orphan check
     (incl. search_aliases, P4a), index/constraint parity vs the migrations,
     barcode EXPLAIN (must use ix_foods_source_id_off), latency probes (barcode
     hit/miss, common-token candidate+ranked search, rare-token, no-match,
     alias-leg candidate scan), DB and per-relation sizes, VACUUM ANALYZE.

Usage (repo .venv carries psycopg; run via scripts/off/05_load.sh normally):
  .venv/bin/python scripts/off/05_load.py --dsn postgresql://.../dietapp_off_dev \
      --index-order post [--force] [--verify-only] [--merge-existing] [--relabel pre]
"""

import argparse
import importlib.util
import json
import pathlib
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import off_common as oc  # noqa: E402

_spec = importlib.util.spec_from_file_location(
    "off_normalize", pathlib.Path(__file__).resolve().parent / "02_normalize.py")
_norm = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_norm)  # module-level import is duckdb-free by design

TABLES = ("foods", "food_texts", "product_markets", "search_aliases")
COPY_TABLES = (
    ("foods_stage", _norm.FOODS_HEADER, "foods.csv"),
    ("food_texts_stage", _norm.TEXTS_HEADER, "food_texts.csv"),
    ("product_markets_stage", _norm.MARKETS_HEADER, "product_markets.csv"),
    ("search_aliases_stage", _norm.ALIAS_HEADER, "search_aliases.csv"),
)

# The exact object sets the migrations leave on the live tables AT HEAD
# (0001 + 0007 + 0009, minus the three FDC-only bridge indexes 0008 drops with
# the foods_legacy view — P3b). The swapped-out schema must equal these, or P2
# reads a table nobody validated.
CANONICAL = {
    "foods": (
        ("foods_pkey", "pk", "(id)"),
        ("uq_foods_source_source_id", "unique", "(source, source_id)"),
        ("idx_foods_calories", "plain", "(calories)"),
        ("ix_foods_source_id_off", "plain", "(source_id) WHERE source = 'off'"),
    ),
    "food_texts": (
        ("uq_food_texts_food_id_lang", "unique", "(food_id, lang)"),
        ("ix_food_texts_display_pick", "expr",
         "(food_id, (lang = 'en') DESC, lang)"),
        ("ix_food_texts_name_trgm", "gin", "\"{S}\".fold(name) gin_trgm_ops)"),
    ),
    "product_markets": (
        ("uq_product_markets_food_id_country", "unique", "(food_id, country)"),
        ("ix_product_markets_country", "plain", "(country)"),
    ),
    "search_aliases": (
        ("uq_search_aliases_food_id_lang_term", "unique",
         "(food_id, lang, term)"),
        ("ix_search_aliases_term_trgm", "gin",
         "\"{S}\".fold(term) gin_trgm_ops)"),
        ("ix_search_aliases_lang", "plain", "(lang)"),
    ),
}
EXPECTED_INDEXES = {t: {c[0] for c in specs} for t, specs in CANONICAL.items()}
# CHECK constraints arrive via CREATE TABLE (LIKE ... INCLUDING CONSTRAINTS);
# they must survive the swap with their migration names.
EXPECTED_CHECKS = {
    "foods": {"ck_foods_source", "ck_foods_fdc_source_id", "ck_foods_nutriscore_grade"},
    "food_texts": {"ck_food_texts_origin"},
    "product_markets": set(),
    "search_aliases": {"ck_search_aliases_kind"},
}


def preflight_target(load, merge=False):
    """Swap-path preflight (P1 close-out B1 + N5, P5 merge mode). See module
    docstring §0.

    B1 rationale (id-collision mis-direction, documented by the reviewer):
    the swap replaces the live tables wholesale and re-attaches
    template_items' FK by ROW ID only. On a target that already holds
    fdc/custom foods, every template line pointing at product id N passes the
    re-added FK constraint yet silently points at whatever OFF product was
    emitted with id N after the swap — valid data, wrong product, no error
    anywhere. --merge-existing (P5) is the implementation of the production
    merge: the swap carries the non-off rows and re-anchors every template
    reference (carried ids + barcode match) inside the same transaction.
    Without the flag the refusal stands (P1 behaviour, pinned by tests).
    """
    S = load.S
    # N5: *_old residue can only come from a crash between the committed swap
    # and drop_old (the swap itself is one txn) — stale rows of the PREVIOUS
    # batch, never a rollback copy (import_runs + load_*.json are the audit
    # trail). Drop with a warning so an interrupted run resumes with --force.
    for t in ("search_aliases", "food_texts", "product_markets",  # children first: *_old FKs
              "foods"):
        stale = f'"{S}"."{t}_old"'
        if load.scalar("SELECT to_regclass(%s) IS NOT NULL", (stale,)):
            oc.log(f"WARNING: dropping stale {t}_old from an interrupted run "
                   "(swap-time debris; the batch history is in import_runs + load_*.json)")
            load.x(f"DROP TABLE IF EXISTS {stale}")
    non_off = load.scalar(
        f'SELECT count(*) FROM "{S}".foods WHERE source IS DISTINCT FROM %s', ("off",))
    tplines = load.scalar(f'SELECT count(*) FROM "{S}".template_items')
    diary = load.scalar(f'SELECT count(*) FROM "{S}".meal_items')
    if non_off or tplines or diary:
        if not merge:
            oc.die("refusing to swap over non-off data without --merge-existing; "
                   "see scripts/off/README.md §Merge-existing mode "
                   f"(target holds {non_off:,} non-off foods rows, {tplines:,} "
                   f"template_items rows and {diary:,} meal_items rows; "
                   "nothing was changed)")
        oc.log(f"merge-existing: target holds {non_off:,} non-off foods rows, "
               f"{tplines:,} template_items rows and {diary:,} meal_items rows — "
               "they will be carried/re-anchored/remapped inside the swap txn "
               "(nothing is refused)")


def index_sql(S, table, canon, kind, cols, suffix=""):
    """CREATE statement for one canonical object with a (possibly *_stage) name."""
    name = canon + suffix
    body = cols.replace("{S}", S)
    if kind == "gin":
        return f'CREATE INDEX "{name}" ON "{S}"."{table}" USING gin ({body}'
    if kind == "unique":
        return f'CREATE UNIQUE INDEX "{name}" ON "{S}"."{table}" {body}'
    if kind == "pk":
        return f'CREATE UNIQUE INDEX "{name}" ON "{S}"."{table}" {body}'
    return f'CREATE INDEX "{name}" ON "{S}"."{table}" {body}'


class Load:
    def __init__(self, conn, S, work):
        self.conn = conn
        self.S = S
        self.work = work
        self.timings = {}
        self.merge = None  # merge-existing stats (docstring §0)

    def x(self, sql, params=None):
        return self.conn.execute(sql, params)

    def scalar(self, sql, params=None):
        return self.x(sql, params).fetchone()[0]

    def timed(self, label, fn):
        t0 = time.perf_counter()
        out = fn()
        self.timings[label] = round(time.perf_counter() - t0, 2)
        oc.log(f"timing {label}: {self.timings[label]}s")
        return out


def create_stages(load):
    S = load.S
    for stage, _, _ in COPY_TABLES:
        load.x(f'DROP TABLE IF EXISTS "{S}"."{stage}"')
    for stage, live in ((f[0], f[0][: -len("_stage")]) for f in COPY_TABLES):
        load.x(
            f'CREATE TABLE "{S}"."{stage}" (LIKE "{S}"."{live}" INCLUDING DEFAULTS'
            " INCLUDING CONSTRAINTS INCLUDING IDENTITY)"
        )
    oc.log("stages created (LIKE live: NOT NULL/CHECK/identity copied, FK/indexes not)")


def run_copies(load, manifest):
    S = load.S
    if "rows_aliases" not in manifest:
        oc.die("manifest.json predates the P4a alias stage — re-run 02_normalize.py "
               "so search_aliases.csv and its manifest count exist together")
    expected = {
        "foods_stage": manifest["rows_ready"],
        "food_texts_stage": manifest["rows_texts"],
        "product_markets_stage": manifest["rows_markets"],
        "search_aliases_stage": manifest["rows_aliases"],
    }
    for stage, cols, fname in COPY_TABLES:
        path = load.work / fname
        if not path.is_file():
            oc.die(f"missing {path} — run scripts/off/02_normalize.py first")
        collist = ", ".join(f'"{c}"' for c in cols)

        def do_copy(stage=stage, collist=collist, path=path):
            with path.open("rb") as fh, load.conn.cursor() as cur, cur.copy(
                f'COPY "{S}"."{stage}" ({collist}) '
                "FROM STDIN WITH (FORMAT csv, HEADER true, NULL '')"
            ) as cp:
                while chunk := fh.read(16 << 20):
                    cp.write(chunk)

        load.timed(f"copy:{stage}", do_copy)
        got = load.scalar(f'SELECT count(*) FROM "{S}"."{stage}"')
        if got != expected[stage]:
            oc.die(f"{stage} COPY count {got} != manifest {expected[stage]}")
        oc.log(f"  {stage}: {got:,} rows loaded")


def build_stage_indexes(load):
    """--index-order pre: every index is built on the stage under *_stage."""
    S = load.S
    for t, specs in CANONICAL.items():
        for canon, kind, cols in specs:
            load.timed(
                f"stage_index:{t}.{canon}",
                lambda sql=index_sql(S, f"{t}_stage", canon, kind, cols,
                                     suffix="_stage"): load.x(sql),
            )


# ------------------------------------------------- merge-existing (P5) --------

def _value_columns(conn, S, table):
    """Non-id data columns of a live table, in physical order. The *_stage
    tables are CREATE TABLE (LIKE), so the same list addresses both."""
    return [r[0] for r in conn.execute(
        "SELECT column_name FROM information_schema.columns"
        " WHERE table_schema = %s AND table_name = %s"
        " ORDER BY ordinal_position", (S, table)).fetchall()]


def build_carry_map(load):
    """The swap-internal (old_id -> new_id) map (docstring §0 step a).

    Three entry kinds, all decided against the PRE-swap live tables plus the
    freshly copied stages:
      * every non-off product (fdc/custom) -> 'carry' with a fresh id above
        max(foods_stage.id) — never collides with the batch's own ids;
      * a referenced old OFF product whose (source='off', source_id) EXISTS
        in the new batch -> 'reanchor' onto the new row's id (the barcode is
        the stable identity across refreshes; ids are not);
      * a referenced old OFF product VANISHED from the new dump -> 'carry'
        (row + texts + markets + aliases preserved verbatim) so the user's
        template line survives instead of dangling or mis-pointing.
    Unreferenced old OFF rows are deliberately NOT carried: wholesale
    replacement of the OFF surface is the refresh design.
    """
    S = load.S
    load.merge = {}
    load.x('CREATE TEMP TABLE carry_map (old_id bigint PRIMARY KEY,'
           " new_id bigint NOT NULL, kind text NOT NULL) ON COMMIT DROP")

    def reanchor():
        # P6a: DIARY lines re-anchor by barcode too (a logged OFF line should
        # keep following its product across refreshes); only TEMPLATE lines
        # CARRY vanished products (live-computed surface — a dangling line is
        # corruption), diary refs to vanished ones read NULL (the item's
        # label+snapshot IS the history; products stay deletable, the 0011
        # ON DELETE SET NULL invariant extended to refreshes).
        load.x(f'''
            INSERT INTO carry_map (old_id, new_id, kind)
            SELECT DISTINCT f.id, s.id, 'reanchor'
              FROM "{S}".foods f
              JOIN (SELECT food_id FROM "{S}".template_items
                    UNION
                    SELECT food_id FROM "{S}".meal_items
                     WHERE food_id IS NOT NULL) r
                ON r.food_id = f.id
              JOIN "{S}".foods_stage s
                ON s.source = 'off' AND s.source_id = f.source_id
             WHERE f.source = 'off'
        ''')
    load.timed("merge:reanchor_map", reanchor)

    def carry():
        # row_number ordered by old_id keeps a --force re-run of the SAME
        # batch id-stable (same stage max, same carry set -> same new ids).
        load.x(f'''
            INSERT INTO carry_map (old_id, new_id, kind)
            SELECT src.old_id, h.hi + row_number() OVER (ORDER BY src.old_id),
                   'carry'
              FROM (
                SELECT f.id AS old_id FROM "{S}".foods f
                 WHERE f.source IS DISTINCT FROM 'off'
                UNION ALL
                SELECT f.id FROM "{S}".foods f
                  JOIN (SELECT DISTINCT food_id FROM "{S}".template_items) r
                    ON r.food_id = f.id AND f.source = 'off'
              ) src
              LEFT JOIN carry_map m ON m.old_id = src.old_id
             CROSS JOIN (SELECT COALESCE(max(id), 0)::bigint AS hi
                         FROM "{S}".foods_stage) h
             WHERE m.old_id IS NULL
        ''')
    load.timed("merge:carry_map", carry)

    load.merge["preserved_fdc"] = load.scalar(
        "SELECT count(*) FROM carry_map m JOIN foods f ON f.id = m.old_id"
        " WHERE m.kind = 'carry' AND f.source = 'fdc'")
    load.merge["preserved_custom"] = load.scalar(
        "SELECT count(*) FROM carry_map m JOIN foods f ON f.id = m.old_id"
        " WHERE m.kind = 'carry' AND f.source = 'custom'")
    load.merge["carried_off_vanished"] = load.scalar(
        "SELECT count(*) FROM carry_map m JOIN foods f ON f.id = m.old_id"
        " WHERE m.kind = 'carry' AND f.source = 'off'")
    load.merge["reanchored_off"] = load.scalar(
        "SELECT count(*) FROM carry_map WHERE kind = 'reanchor'")
    oc.log(f"  merge: carried {load.merge['preserved_fdc']:,} fdc +"
           f" {load.merge['preserved_custom']:,} custom +"
           f" {load.merge['carried_off_vanished']:,} vanished-referenced off;"
           f" re-anchored {load.merge['reanchored_off']:,} off references")


def carry_rows(load):
    """Docstring §0 step b: copy the carried rows into the stage set under
    the mapped ids (their food_texts/product_markets/search_aliases children
    ride along — a carried product without its texts would vanish from the
    display paths). origin_data/jsonb and every other column move VERBATIM."""
    S = load.S
    for table, keycol in (("foods", "id"), ("food_texts", "food_id"),
                          ("product_markets", "food_id"),
                          ("search_aliases", "food_id")):
        cols = _value_columns(load.conn, S, table)
        if keycol != "id":
            cols = [c for c in cols if c != "food_id"]
            select = ["m.new_id"] + [f'"{table}"."{c}"' for c in cols]
            insert_cols = ["food_id"] + cols
        else:
            cols = [c for c in cols if c != "id"]
            select = ["m.new_id"] + [f'f."{c}"' for c in cols]
            insert_cols = ["id"] + cols
        collist = ", ".join(f'"{c}"' for c in insert_cols)
        sels = ", ".join(select)
        src = f'"{S}"."{table}"' + (" f" if keycol == "id" else "")
        qual = "f." if keycol == "id" else f'{table}.'
        sql = (f'INSERT INTO "{S}"."{table}_stage" ({collist})'
               f" SELECT {sels} FROM {src}"
               f" JOIN carry_map m ON m.old_id = {qual}\"{keycol}\""
               " WHERE m.kind = 'carry'")

        def do(sql=sql):
            load.x(sql)
        load.timed(f"merge:carry:{table}", do)
        n = load.scalar(f'SELECT count(*) FROM "{S}"."{table}_stage" s'
                        " JOIN carry_map m ON m.new_id = s.\"" +
                        ("id" if keycol == "id" else "food_id") + '"'
                        " WHERE m.kind = 'carry'")
        load.merge[f"carried_{table}_rows"] = n
        oc.log(f"  merge: {n:,} {table} rows carried into the stage")
    load.merge["carried_products"] = (load.merge["preserved_fdc"]
                                      + load.merge["preserved_custom"]
                                      + load.merge["carried_off_vanished"])


def remap_diary_refs(load):
    """P6a §0 step c (diary half): inside the swap txn, re-point meal_items
    through carry_map; any ref NOT landing on a mapped new id is NULLed —
    after the rename the OLD ids no longer exist, so an unremapped match on
    the new foods is the B1 mis-direction hazard and must never survive
    (history reads work from label + snapshot; NULL is the deleted-product
    state 0011 already defines)."""
    S = load.S

    def do():
        # Mark the rows whose ref IS a map key BEFORE rewriting (ids alone
        # cannot tell a legitimate remap from a numeric collision with a
        # carry id — the B1 hazard; the map key is the only proof).
        load.x("CREATE TEMP TABLE diary_remapped (mid bigint PRIMARY KEY)"
               " ON COMMIT DROP")
        load.x(f'INSERT INTO diary_remapped'
               f' SELECT i.id FROM "{S}".meal_items i'
               " JOIN carry_map m ON m.old_id = i.food_id")
        load.x(f'UPDATE "{S}".meal_items i'
               " SET food_id = m.new_id FROM carry_map m"
               " WHERE i.food_id = m.old_id")
        cur = load.conn.execute(
            f'UPDATE "{S}".meal_items SET food_id = NULL'
            " WHERE food_id IS NOT NULL"
            "   AND id NOT IN (SELECT mid FROM diary_remapped)")
        return cur.rowcount
    nulled = load.timed("merge:diary_remap", do)
    load.merge["diary_refs_nulled"] = nulled
    oc.log(f"  merge: diary refs remapped (unresolvable -> NULL: {nulled:,})")


def remap_template_refs(load):
    """Docstring §0 step c: re-point template lines inside the swap txn — ONE
    set-based UPDATE ... FROM the temp map (the table is tiny; no loops)."""
    S = load.S
    changed = load.scalar(
        f'SELECT count(*) FROM "{S}".template_items ri'
        " JOIN carry_map m ON m.old_id = ri.food_id WHERE m.new_id <> m.old_id")

    def do():
        cur = load.conn.execute(
            f'UPDATE "{S}".template_items ri'
            " SET food_id = m.new_id FROM carry_map m WHERE ri.food_id = m.old_id")
        return cur.rowcount
    matched = load.timed("merge:template_remap", do)
    load.merge["template_lines_matched"] = matched
    load.merge["template_lines_rewritten"] = changed
    oc.log(f"  merge: template lines remapped ({changed:,} moved of "
           f"{matched:,} matched)")


def verify_carry_inside_swap(load):
    """Last gate BEFORE the commit: every carried product must sit in the new
    live foods under its mapped id with source/source_id intact (the temp map
    is ON COMMIT DROP — this is its only readable moment after the swap),
    AND the carried CHILD rows (food_texts / product_markets / search_aliases)
    must be COMPLETE by count: rows visible in *_old for the carry set vs
    rows in the swapped tables under the mapped ids must be equal, and equal
    to what carry_rows recorded. A regression that drops texts/markets on the
    carry FAILS HERE (the whole swap rolls back) instead of merely recording
    it (P5 review N2)."""
    S = load.S
    lost = load.scalar(
        f'SELECT count(*) FROM carry_map m'
        f' JOIN "{S}".foods_old o ON o.id = m.old_id AND m.kind = %s'
        f' LEFT JOIN "{S}".foods n ON n.id = m.new_id'
        "   AND n.source = o.source AND n.source_id = o.source_id"
        " WHERE n.id IS NULL", ("carry",))
    if lost:
        raise RuntimeError(
            f"merge-existing self-check FAILED: {lost} carried product(s) lost — "
            "swap rolled back, the target is unchanged")
    child_verified = {}
    for t in ("food_texts", "product_markets", "search_aliases"):
        expected = load.merge.get(f"carried_{t}_rows", 0)
        old_n = load.scalar(
            f'SELECT count(*) FROM "{S}"."{t}_old" c'
            " JOIN carry_map m ON m.old_id = c.food_id WHERE m.kind = %s",
            ("carry",))
        new_n = load.scalar(
            f'SELECT count(*) FROM "{S}"."{t}" c'
            " JOIN carry_map m ON m.new_id = c.food_id WHERE m.kind = %s",
            ("carry",))
        if old_n != new_n or new_n != expected:
            raise RuntimeError(
                f"merge-existing self-check FAILED for {t}: {old_n} rows carried "
                f"in {t}_old vs {new_n} under mapped ids in the swapped table "
                f"(recorded {expected}) — swap rolled back, the target is unchanged")
        child_verified[t] = new_n
    load.merge["carry_child_counts"] = child_verified
    load.merge["carry_verified_products"] = load.scalar(
        "SELECT count(*) FROM carry_map WHERE kind = 'carry'")


def swap(load, order, merge=False):
    """The atomic-visibility transaction (see module docstring §4, plus §0
    carry/remap when merge)."""
    S, conn = load.S, load.conn
    t0 = time.perf_counter()
    conn.execute("BEGIN")
    try:
        if merge:
            # Close the B1 race at its source: SHARE ROW EXCLUSIVE on foods
            # blocks concurrent product INSERTs (they take ROW SHARE on the
            # table for the FK check) and template-line INSERTs (the FK needs
            # SRE on foods) for the whole txn, so the carry can never miss a
            # row that lands mid-swap. LOCK ORDER: template_items FIRST —
            # the app's template-line INSERT takes its table lock before the
            # foods FK lock, and Postgres detects a cycle only by cancelling
            # one side: matching the app's (child, parent) order lets our LOCK
            # statement simply queue BEHIND an in-flight insert instead of
            # deadlocking against it (the sub-ms cycle a reviewer traced).
            # The renames below upgrade our own locks. OPERATOR TRUTH (P5
            # dress, 3.3M rows): the swap is held for its whole measured
            # duration — WRITE-blocked ≈ the swap txn (~97 s, plan ~1.5–2
            # min) — and the rename phase inside it (~25 s) runs under
            # ACCESS EXCLUSIVE, so concurrent READS on the swapped tables
            # QUEUE too for that part (README §P5 pass record).
            conn.execute(f'LOCK TABLE "{S}".template_items,'
                         f' "{S}".meal_items, "{S}".foods'
                         " IN SHARE ROW EXCLUSIVE MODE")
            build_carry_map(load)
            carry_rows(load)
        live = {r[0] for r in conn.execute(
            "SELECT relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace"
            " WHERE n.nspname = %s AND c.relkind = 'r'", (S,)).fetchall()}
        # template_items' FK is bound to the live foods OID: it must be
        # detached before the rename (and re-attached in add_fks so P5 never
        # ships a schema quietly orphaning template lines — dangling refs die
        # loudly there instead of at the next user read).
        conn.execute(f'ALTER TABLE "{S}".template_items'
                     ' DROP CONSTRAINT IF EXISTS template_items_food_id_fkey')
        # meal_items' FK (ON DELETE SET NULL) is likewise bound to the live
        # foods OID: detach before the rename; remap_diary_refs NULLs every
        # unmappable ref inside the txn so the re-add (add_fks) validates.
        conn.execute(f'ALTER TABLE "{S}".meal_items'
                     ' DROP CONSTRAINT IF EXISTS meal_items_food_id_fkey')
        for t in TABLES:
            if t not in live:
                continue
            conn.execute(f'ALTER TABLE "{S}"."{t}" RENAME TO "{t}_old"')
            for (name,) in conn.execute(
                "SELECT i.relname FROM pg_index x"
                " JOIN pg_class i ON i.oid = x.indexrelid"
                " WHERE x.indrelid = %s::regclass", (f'"{S}"."{t}_old"',)).fetchall():
                conn.execute(f'ALTER INDEX "{S}"."{name}" RENAME TO "{name}_old"')
            if load.scalar(
                "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace"
                " WHERE n.nspname = %s AND c.relkind = 'S' AND c.relname = %s",
                (S, f"{t}_id_seq"),
            ):
                conn.execute(f'ALTER SEQUENCE "{S}"."{t}_id_seq" RENAME TO "{t}_id_seq_old"')
        for t in TABLES:
            conn.execute(f'ALTER TABLE "{S}"."{t}_stage" RENAME TO "{t}"')
        if load.scalar(
            "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace"
            " WHERE n.nspname = %s AND c.relkind = 'S' AND c.relname = 'foods_stage_id_seq'", (S,)
        ):
            conn.execute('ALTER SEQUENCE "{S}".foods_stage_id_seq RENAME TO foods_id_seq'
                         .replace("{S}", S))
        if order == "pre":
            for t, specs in CANONICAL.items():
                for canon, kind, _cols in specs:
                    if kind == "pk":
                        conn.execute(
                            f'ALTER TABLE "{S}"."{t}" ADD CONSTRAINT "{canon}"'
                            f' PRIMARY KEY USING INDEX "{canon}_stage"')
                    elif kind == "unique":
                        conn.execute(
                            f'ALTER TABLE "{S}"."{t}" ADD CONSTRAINT "{canon}"'
                            f' UNIQUE USING INDEX "{canon}_stage"')
                    else:
                        conn.execute(
                            f'ALTER INDEX "{S}"."{canon}_stage" RENAME TO "{canon}"')
        if merge:
            remap_template_refs(load)
            remap_diary_refs(load)
            verify_carry_inside_swap(load)
        conn.execute(
            f"SELECT setval('\"{S}\".foods_id_seq',"
            f" (SELECT COALESCE(max(id), 1) FROM \"{S}\".foods))")
        conn.execute("COMMIT")
    except Exception:
        conn.execute("ROLLBACK")
        raise
    load.timings["swap_txn"] = round(time.perf_counter() - t0, 2)
    oc.log(f"timing swap_txn: {load.timings['swap_txn']}s")


def build_live_indexes(load):
    """--index-order post: objects created AFTER the swap (pk/unique constraints
    inline so the live shape is identical to the pre mode)."""
    S = load.S
    for t, specs in CANONICAL.items():
        for canon, kind, cols in specs:
            sql = index_sql(S, t, canon, kind, cols)
            if kind in ("pk", "unique"):
                def do(sql=sql, t=t, canon=canon, kind=kind):
                    load.x(sql)
                    verb = "PRIMARY KEY" if kind == "pk" else "UNIQUE"
                    load.x(f'ALTER TABLE "{S}"."{t}" ADD CONSTRAINT "{canon}"'
                           f' {verb} USING INDEX "{canon}"')
            else:
                def do(sql=sql):
                    load.x(sql)
            load.timed(f"live_index:{t}.{canon}", do)


def add_fks(load):
    S = load.S
    for child in ("food_texts", "product_markets", "search_aliases"):
        def do(child=child):
            load.x(f'ALTER TABLE "{S}"."{child}" ADD CONSTRAINT "{child}_food_id_fkey"'
                   f' FOREIGN KEY (food_id) REFERENCES "{S}".foods(id) ON DELETE CASCADE')
        load.timed(f"fk:{child}", do)

    def reanchor():
        load.x(f'ALTER TABLE "{S}".template_items'
               ' ADD CONSTRAINT template_items_food_id_fkey'
               f' FOREIGN KEY (food_id) REFERENCES "{S}".foods(id)')
    load.timed("fk:template_items", reanchor)

    def reanchor_diary():
        load.x(f'ALTER TABLE "{S}".meal_items'
               ' ADD CONSTRAINT meal_items_food_id_fkey'
               f' FOREIGN KEY (food_id) REFERENCES "{S}".foods(id)'
               ' ON DELETE SET NULL')
    load.timed("fk:meal_items", reanchor_diary)


def drop_old(load):
    S = load.S

    def do():
        # children first: their (OID-bound) FKs still reference foods_old
        for t in ("search_aliases", "food_texts", "product_markets", "foods"):
            load.x(f'DROP TABLE IF EXISTS "{S}"."{t}_old"')
    load.timed("drop_old", do)


def vacuum_analyze(load):
    S = load.S

    def do():
        for t in TABLES:
            load.x(f'VACUUM ANALYZE "{S}"."{t}"')
        load.x(f'ANALYZE "{S}".import_runs')
    load.timed("vacuum_analyze", do)


def post_checks(load):
    S, conn = load.S, load.conn
    out = {}
    out["counts"] = {t: load.scalar(f'SELECT count(*) FROM "{S}"."{t}"') for t in TABLES}
    out["orphan_texts"] = load.scalar(
        f'SELECT count(*) FROM "{S}".food_texts t'
        f' LEFT JOIN "{S}".foods f ON f.id = t.food_id WHERE f.id IS NULL')
    out["orphan_markets"] = load.scalar(
        f'SELECT count(*) FROM "{S}".product_markets m'
        f' LEFT JOIN "{S}".foods f ON f.id = m.food_id WHERE f.id IS NULL')
    out["orphan_aliases"] = load.scalar(
        f'SELECT count(*) FROM "{S}".search_aliases a'
        f' LEFT JOIN "{S}".foods f ON f.id = a.food_id WHERE f.id IS NULL')
    out["dangling_diary_refs"] = load.scalar(
        f'SELECT count(*) FROM "{S}".meal_items i'
        " LEFT JOIN foods f ON f.id = i.food_id"
        " WHERE i.food_id IS NOT NULL AND f.id IS NULL")
    out["dangling_template_refs"] = load.scalar(
        f'SELECT count(*) FROM "{S}".template_items ri'
        f' LEFT JOIN "{S}".foods f ON f.id = ri.food_id WHERE f.id IS NULL')
    out["fk_enforced"] = bool(conn.execute(
        "SELECT count(*) FROM pg_constraint c"
        " JOIN pg_namespace n ON n.oid = c.connamespace"
        " WHERE n.nspname = %s AND c.contype = 'f'", (S,)).fetchone()[0])
    idx = {t: {r[0] for r in conn.execute(
        "SELECT indexname FROM pg_indexes WHERE schemaname = %s AND tablename = %s",
        (S, t)).fetchall()} for t in TABLES}
    out["index_parity"] = {t: idx[t] == EXPECTED_INDEXES[t] for t in TABLES}
    out["index_diff"] = {t: {"missing": sorted(EXPECTED_INDEXES[t] - idx[t]),
                             "extra": sorted(idx[t] - EXPECTED_INDEXES[t])}
                         for t in TABLES}
    cons = {t: {r[0] for r in conn.execute(
        "SELECT c.conname FROM pg_constraint c"
        " JOIN pg_namespace n ON n.oid = c.connamespace"
        " JOIN pg_class r ON r.oid = c.conrelid"
        " WHERE n.nspname = %s AND r.relname = %s AND c.contype = 'c'",
        (S, t)).fetchall()} for t in TABLES}
    out["check_parity"] = {t: cons[t] == EXPECTED_CHECKS[t] for t in TABLES}
    out["check_diff"] = {t: {"missing": sorted(EXPECTED_CHECKS[t] - cons[t]),
                             "extra": sorted(cons[t] - EXPECTED_CHECKS[t])}
                         for t in TABLES}

    sample = [r[0] for r in conn.execute(
        f'SELECT source_id FROM "{S}".foods TABLESAMPLE SYSTEM (0.05) LIMIT 25'
    ).fetchall()]
    if len(sample) < 5:  # tiny/dev tables: SYSTEM sampling can miss everything
        sample = [r[0] for r in conn.execute(
            f'SELECT source_id FROM "{S}".foods ORDER BY id LIMIT 25').fetchall()]
    if not sample:
        oc.die("foods table is empty after swap — nothing to probe")
    explain = "\n".join(r[0] for r in conn.execute(
        f'EXPLAIN SELECT id, brands, calories FROM "{S}".foods'
        " WHERE source = 'off' AND source_id = %s", (sample[0],)).fetchall())
    # Tiny synthetic tables (the P5 merge test fixtures) never plan onto the
    # partial index — seq scan is genuinely cheaper there, so the gate would
    # report a false FAIL. 10k rows: the real batches are 3.3M, far above; the
    # exemption never silences a production regression.
    tiny = out["counts"]["foods"] < 10_000
    out["barcode_uses_partial_index"] = tiny or "ix_foods_source_id_off" in explain
    out["barcode_plan_note"] = (
        "skipped: table below the 10k-row planner threshold" if tiny
        else "planned onto ix_foods_source_id_off")
    out["barcode_explain_head"] = explain.splitlines()[:3]

    def probe(label, sql, params_list, runs):
        lat, rows = [], 0
        for k in range(runs):
            p = params_list[k % len(params_list)]
            t0 = time.perf_counter()
            rows = len(conn.execute(sql, p).fetchall())
            lat.append((time.perf_counter() - t0) * 1000)
        lat.sort()
        out[label] = {"rows_last": rows, "p50_ms": round(lat[len(lat) // 2], 1),
                      "p95_ms": round(lat[max(0, int(len(lat) * 0.95) - 1)], 1),
                      "max_ms": round(lat[-1], 1)}
        oc.log(f"  {label}: p50={out[label]['p50_ms']}ms p95={out[label]['p95_ms']}ms"
               f" rows={rows}")

    barcode_sql = (f'SELECT id, source_id, brands, calories FROM "{S}".foods'
                   " WHERE source = 'off' AND source_id = %s")
    miss_candidates = ["9999999999999", "5909999999999", "0000000000000"]
    miss_params = []
    for code in miss_candidates:
        exists = load.scalar(
            f'SELECT count(*) FROM "{S}".foods'
            " WHERE source = 'off' AND source_id = %s", (code,))
        if not exists:
            miss_params.append((code,))
    probe("barcode_hit", barcode_sql, [(c,) for c in sample], 25)
    probe("barcode_miss", barcode_sql, miss_params or [("9999999999999",)], 15)

    fold = f'"{S}".fold'
    candidates = f'SELECT t.food_id FROM "{S}".food_texts t WHERE {fold}(t.name) LIKE %s'
    ranked = (f'SELECT t.food_id, {fold}(t.name), similarity({fold}(t.name), %s) AS sim'
              f' FROM "{S}".food_texts t WHERE {fold}(t.name) LIKE %s'
              " ORDER BY sim DESC, t.food_id LIMIT 20")
    probe("search_common_candidates", candidates, [("%jogurt%",)], 11)
    probe("search_common_ranked", ranked, [("jogurt", "%jogurt%")], 9)
    probe("search_rare_nomatch", candidates, [("%qzlxvqjktr%",)], 9)
    probe("search_rare_hit", candidates, [("%szarlotka%",)], 9)
    # P4a: the alias leg on its own (the tier-0 page statement adds this scan
    # into the materialized CTE — this probe bounds its share of the cost).
    alias_sql = (f'SELECT a.food_id FROM "{S}".search_aliases a'
                 f' WHERE {fold}(a.term) LIKE %s')
    probe("alias_common_candidates", alias_sql, [("%nabial%",)], 11)
    probe("alias_rare_nomatch", alias_sql, [("%qzlxvqjktr%",)], 9)

    out["db_size_bytes"] = load.scalar("SELECT pg_database_size(current_database())")
    out["rel_size_bytes"] = {
        name: load.scalar("SELECT pg_total_relation_size(%s)", (f'"{S}"."{name}"',))
        for name in list(TABLES) + ["foods_pkey", "uq_foods_source_source_id",
                                    "ix_food_texts_name_trgm",
                                    "ix_search_aliases_term_trgm"]}
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dsn", default="",
                    help="DSN of the target database; EMPTY falls back to the "
                         "standard libpq environment (PGHOST/PGPORT/PGDATABASE/"
                         "PGUSER/PGPASSWORD or PGPASSFILE) — what run_refresh.sh "
                         "uses so no password-bearing URL ever rides in argv (ps)")
    ap.add_argument("--schema", default="dietapp")
    ap.add_argument("--work-dir", default=str(oc.WORK_DIR))
    ap.add_argument("--index-order", choices=("pre", "post"), default="post")
    ap.add_argument("--force", action="store_true", help="reload an already-swapped batch")
    ap.add_argument("--verify-only", action="store_true", help="post-load checks only")
    ap.add_argument("--merge-existing", action="store_true",
                    help="P5 production mode: carry the target's fdc/custom products "
                         "through the swap and re-anchor template references (default off "
                         "keeps the P1 hard refusal)")
    ap.add_argument("--relabel", default="", help="suffix for the output json filenames")
    args = ap.parse_args(argv)

    import psycopg  # deferred: --help works without the driver on path

    work = pathlib.Path(args.work_dir)
    manifest = json.loads((work / "manifest.json").read_text(encoding="utf-8"))
    batch = manifest["batch_id"]
    sha = manifest.get("dump_sha")
    sha = None if sha in (None, "(unverified)") else sha
    tag = f"_{args.relabel}" if args.relabel else ""

    conn = psycopg.connect(args.dsn, autocommit=True)
    conn.execute(f'SET search_path TO "{args.schema}", public')
    conn.execute("SET maintenance_work_mem = '1GB'")
    conn.execute("SET client_min_messages = WARNING")
    load = Load(conn, args.schema, work)

    try:
        head_row = conn.execute(
            "SELECT version_num FROM alembic_version").fetchone()
    except psycopg.errors.UndefinedTable:
        oc.die("target DB has no alembic_version table — it was never "
               "migrated by the server; 05_load requires migration head 0012+ "
               "(run 05_load.sh or start the server once to migrate)")
    if head_row is None or not str(head_row[0]).strip():
        oc.die("alembic_version carries no revision — the DB was stamped or "
               "reset without migrating; 05_load requires head 0012+ "
               "(run 05_load.sh or start the server once)")
    head = head_row[0]
    if head not in ("0012", "0013", "0014", "0015"):
        # P6c head gate (N3): the loader accepts ONLY the composite-meal
        # schema (0011) + the templates rename (0012) — i.e. head >= 0012.
        # The pre-0012 heads are retired deliberately: their object sets
        # (recipes pair, no meal_items) no longer match this script's
        # template_items/meal identifiers, and a DB still on 0009..0011
        # means 05_load.sh did NOT migrate — loading onto it would swap
        # under a schema the app has since renamed. A NEW migration after
        # 0012 (0013+) must be re-validated and LISTED here (the pins below
        # describe the object set; range-acceptance would hide drift).
        oc.die(f"target DB is at revision {head}, but 05_load accepts ONLY "
               "migration head 0012+ (composite meals + templates rename; "
               "currently exactly: 0012 to 0015). Run 05_load.sh (it migrates a fresh "
               "DB to head); a later head must be re-derived against this "
               "script's CANONICAL/pin constants before it is accepted")
    # Identifier preflight (N3): the head row alone can lie (a manually
    # stamped alembic_version). Every object this script names DIRECTLY for
    # the diary/template side must exist before anything is swapped.
    missing = [
        t for t in ("meal_items", "templates", "template_items", "foods",
                    "food_texts", "product_markets", "search_aliases",
                    "import_runs")
        if not load.scalar("SELECT to_regclass(%s) IS NOT NULL",
                           (f'"{args.schema}"."{t}"',))
    ]
    if missing:
        oc.die(f"revision {head} claims the composite-meal schema, but these "
               f"required identifiers are absent in schema {args.schema!r}: "
               f"{', '.join(missing)} — the DB was stamped without migrating "
               "(or is on another schema); refusing to load")

    try:
        if args.verify_only:
            checks = post_checks(load)
            # P4a nit: `verify` tag — the docs promise load_checks_<order>.json
            # naming; an untagged file used to collide with a benchmark's own
            # output vocabulary (see README "Idempotency / resume").
            oc.write_json(work / "load_checks_verify.json",
                          {"batch": batch, "checks": checks})
            oc.log(f"verify done: counts={checks['counts']}")
            return 0

        preflight_target(load, merge=args.merge_existing)  # §0: N5 residue; refusal
        # stands for non-off targets unless --merge-existing
        row = conn.execute(
            f'SELECT swapped FROM "{args.schema}".import_runs WHERE batch = %s',
            (batch,)).fetchone()
        if row and row[0] and not args.force:
            oc.log(f"batch {batch} already swapped — skipping (--force to reload)")
            return 0
        conn.execute(
            f'INSERT INTO "{args.schema}".import_runs (batch, dump_sha)'
            " VALUES (%s, %s) ON CONFLICT (batch) DO NOTHING", (batch, sha))

        create_stages(load)
        run_copies(load, manifest)
        if args.index_order == "pre":
            build_stage_indexes(load)
        swap(load, args.index_order, merge=args.merge_existing)
        if args.index_order == "post":
            build_live_indexes(load)
        add_fks(load)
        drop_old(load)
        vacuum_analyze(load)

        checks = post_checks(load)
        # Merge mode: the live set is the batch PLUS the carried products/alias
        # rows; the manifest counts only describe the COPYed stage set.
        carry_foods = load.merge["carried_products"] if load.merge else 0
        carry_aliases = load.merge.get("carried_search_aliases_rows", 0) if load.merge else 0
        ok = (checks["orphan_texts"] == 0 and checks["orphan_markets"] == 0
              and checks["orphan_aliases"] == 0
              and checks["dangling_template_refs"] == 0
              and checks["dangling_diary_refs"] == 0
              and checks["barcode_uses_partial_index"]
              and all(checks["index_parity"].values())
              and all(checks["check_parity"].values())
              and checks["counts"]["foods"] == manifest["rows_ready"] + carry_foods
              and checks["counts"]["search_aliases"] == manifest["rows_aliases"] + carry_aliases)
        summary = {k: checks[k] for k in ("counts", "barcode_hit", "barcode_miss",
                                          "search_common_ranked", "search_rare_nomatch")}
        conn.execute(
            f'UPDATE "{args.schema}".import_runs'
            " SET finished_at = now(), swapped = %s, rows_in = %s, rows_ready = %s,"
            " rows_loaded = %s, dump_sha = COALESCE(%s, dump_sha), notes = %s"
            " WHERE batch = %s",
            (ok, manifest.get("rows_in_dump"), manifest.get("rows_ready"),
             manifest.get("rows_ready") + carry_foods, sha,
             json.dumps({"index_order": args.index_order, "timings": load.timings,
                         "checks_ok": ok, "summary": summary,
                         **({"merge": load.merge} if load.merge else {})}), batch))
        oc.write_json(work / f"load_timings{tag}.json",
                      {"batch": batch, "index_order": args.index_order,
                       "merge_existing": bool(args.merge_existing),
                       "merge": load.merge,
                       "timings": load.timings, "done_at": time.strftime("%F %T")})
        oc.write_json(work / f"load_checks{tag}.json", {"batch": batch, "checks": checks})
        if not ok:
            failed = [
                k for k, good in (
                    ("orphan_texts", checks["orphan_texts"] == 0),
                    ("orphan_markets", checks["orphan_markets"] == 0),
                    ("orphan_aliases", checks["orphan_aliases"] == 0),
                    ("dangling_template_refs", checks["dangling_template_refs"] == 0),
                    ("dangling_diary_refs", checks["dangling_diary_refs"] == 0),
                    ("barcode_uses_partial_index", checks["barcode_uses_partial_index"]),
                    ("index_parity", all(checks["index_parity"].values())),
                    ("check_parity", all(checks["check_parity"].values())),
                    ("counts_match_manifest_plus_carry",
                     checks["counts"]["foods"] == manifest["rows_ready"] + carry_foods
                     and checks["counts"]["search_aliases"]
                     == manifest["rows_aliases"] + carry_aliases),
                ) if not good
            ]
            oc.die(f"post-load checks FAILED: {failed} — see "
                   f"{work / f'load_checks{tag}.json'} for details")
        oc.log(f"LOAD_OK batch={batch} order={args.index_order} counts={checks['counts']}"
               + (f" merge_carried_fdc={load.merge['preserved_fdc']}"
                  f" merge_carried_custom={load.merge['preserved_custom']}"
                  f" reanchored={load.merge['reanchored_off']}" if load.merge else ""))
    finally:
        conn.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
