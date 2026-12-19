#!/usr/bin/env python3
"""Stage 1 driver: run 01_slice.sql over the OFF dump, write slice_world.parquet.

Produces:
  data/off/slice_world.parquet   — gated world slice (import-ready products)
  data/off/work/slice_stats.json — funnel tables + per-statement timings

Idempotent: with a matching slice_meta.json (same dump sha, same SQL text) the
stage is skipped unless --force. Requires duckdb (use data/off/venv).

Usage: data/off/venv/bin/python scripts/off/01_slice.py [--force]
"""

import argparse
import hashlib
import pathlib
import re
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import off_common as oc  # noqa: E402


def split_statements(sql_text: str):
    """Split the .sql file into (label, statement) pairs. Labels come from
    `-- [NAME]` comments preceding each statement (same scheme as the P1 gate
    rehearsal runner); statements without one get an index label."""
    blocks, cur = [], []
    label = None
    for line in sql_text.splitlines():
        if not line.strip() and not cur:
            continue  # blank lines between statements must not start a block
        m = re.match(r"\s*--\s*\[([A-Za-z0-9_.]+)\]", line)
        if m and not cur:
            label = m.group(1)
        if line.strip().startswith("--") and not cur:
            continue
        if line.strip().startswith("--"):
            continue  # inline comments inside a statement are dropped
        cur.append(line)
        if line.rstrip().endswith(";"):
            stmt = "\n".join(cur).strip().rstrip(";").strip()
            if stmt:
                blocks.append((label or f"stmt{len(blocks)}", stmt))
            cur, label = [], None
            continue
    if any(x.strip() for x in cur):
        blocks.append((label or "tail", "\n".join(cur).strip()))
    return blocks


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--force", action="store_true", help="re-slice even if inputs unchanged")
    args = ap.parse_args(argv)

    import duckdb

    oc.WORK_DIR.mkdir(parents=True, exist_ok=True)
    sql_path = pathlib.Path(__file__).resolve().parent / "01_slice.sql"
    sql_text = sql_path.read_text(encoding="utf-8")
    sql_digest = hashlib.sha256(sql_text.encode()).hexdigest()[:12]

    if not oc.PARQUET.is_file():
        oc.die(f"{oc.PARQUET} missing — run scripts/off/00_fetch.sh first")
    dump_sha = oc.cached_dump_sha() or "(unverified)"

    meta_path = oc.WORK_DIR / "slice_meta.json"
    if not args.force and meta_path.is_file() and oc.SLICE_PARQUET.is_file():
        try:
            meta = __import__("json").loads(meta_path.read_text(encoding="utf-8"))
        except ValueError:
            meta = {}
        if (
            meta.get("dump_sha") == dump_sha
            and meta.get("sql_digest") == sql_digest
            and meta.get("slice_size") == oc.SLICE_PARQUET.stat().st_size
        ):
            oc.log(f"slice up to date ({meta.get('slice_rows')} rows) — skipping (use --force)")
            return 0

    con = duckdb.connect()
    con.execute("SET threads=4")
    con.execute("SET lambda_syntax='ENABLE_SINGLE_ARROW'")
    con.execute("SET temp_directory='/tmp/opencode/p1_duckdb_tmp'")
    con.execute("SET enable_progress_bar=false")
    pathlib.Path("/tmp/opencode/p1_duckdb_tmp").mkdir(parents=True, exist_ok=True)

    substitutions = {
        "{{PARQUET}}": str(oc.PARQUET),
        "{{EAN_CSV}}": str(oc.EAN_CSV),
        "{{SLICE}}": str(oc.SLICE_PARQUET),
    }
    timings, funnels = {}, {}
    t_all = time.perf_counter()
    for label, stmt in split_statements(sql_text):
        for ph, val in substitutions.items():
            stmt = stmt.replace(ph, val)
        t0 = time.perf_counter()
        res = con.execute(stmt)
        dt = round(time.perf_counter() - t0, 2)
        timings[label] = dt
        if res.description:
            cols = [d[0] for d in res.description]
            rows = [dict(zip(cols, r)) for r in res.fetchall()]
            funnels[label] = rows
            oc.log(f"[{label}] {dt}s -> {len(rows)} row(s)")
        else:
            oc.log(f"[{label}] {dt}s")
    total = round(time.perf_counter() - t_all, 2)
    timings["total"] = total

    slice_size = oc.SLICE_PARQUET.stat().st_size
    n_rows = con.execute(
        f"SELECT count(*) FROM read_parquet('{oc.SLICE_PARQUET}')"
    ).fetchone()[0]

    stats = {
        "dump_sha": dump_sha,
        "sql_digest": sql_digest,
        "slice_rows": n_rows,
        "slice_bytes": slice_size,
        "timings_s": timings,
        "funnels": funnels,
        "done_at": time.strftime("%F %T"),
    }
    oc.write_json(oc.WORK_DIR / "slice_stats.json", stats)
    base = (funnels.get("FUNNEL.gates") or [{}])[0]
    get = lambda k: f"{int(base.get(k) or 0):,}"  # noqa: E731
    oc.log(
        f"slice_world.parquet: {n_rows:,} rows, {slice_size / 1e6:.1f} MB, total {total}s "
        f"(base={get('base_rows')} rej={get('rej_kcal_range')}/{get('rej_macro_sum')}/"
        f"{get('rej_zero_rule')})"
    )
    if n_rows < 3_000_000:
        # no meta write: a failed slice must never become the skip-if-done state
        oc.die(f"slice unexpectedly small: {n_rows} rows (expected ~3.3M)")
    oc.write_json(meta_path, {
        "dump_sha": dump_sha,
        "sql_digest": sql_digest,
        "slice_size": slice_size,
        "slice_rows": n_rows,
    })
    oc.log("SLICE_OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
