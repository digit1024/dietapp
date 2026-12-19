"""Shared helpers for the scripts/off pipeline (stdlib only).

Import by path from the stage scripts (`import off_common` with the scripts/off
directory on sys.path). Nothing here touches Postgres or duckdb — stage scripts
own their connections.
"""

import hashlib
import json
import pathlib
import sys
import time

# Repo layout: scripts/off/off_common.py -> repo root is two levels up.
ROOT = pathlib.Path(__file__).resolve().parents[2]
OFF_DIR = ROOT / "data" / "off"
PARQUET = OFF_DIR / "food.parquet"
WORK_DIR = OFF_DIR / "work"
SLICE_PARQUET = OFF_DIR / "slice_world.parquet"
EAN_CSV = pathlib.Path(__file__).resolve().parent / "ean_prefixes.csv"

# The columns every stage reads. A dump missing any of these has drifted and
# MUST NOT be loaded (00_fetch asserts this list; 01_slice relies on it).
REQUIRED_COLUMNS = (
    "code",
    "product_name",
    "generic_name",
    "ingredients_text",
    "nutriments",
    "nutrition_data_per",
    "serving_size",
    "serving_quantity",
    "quantity",
    "product_quantity",
    "product_quantity_unit",
    "nutriscore_grade",
    "nova_group",
    "allergens_tags",
    "ingredients_analysis_tags",
    "categories_tags",
    "brands",
    "stores_tags",
    "labels_tags",
    "additives_tags",
    "countries_tags",
    "lang",
    "obsolete",
    "images",
    "unique_scans_n",
    "popularity_key",
    "completeness",
    "rev",
    "last_modified_t",
    "schema_version",
)

# Known per-product export schema versions of the OFF parquet dump
# (verified against the 2026-12-15/16 dump, 4,857,069 rows: these five values
# are the complete observed set). A HIGHER value means OFF changed the export
# schema: every gate in 01_slice must be re-validated by hand first, so the
# pipeline fails loudly instead of importing a reinterpreted dump.
SCHEMA_VERSION_CEILING = 1004
SCHEMA_VERSION_KNOWN = frozenset({999, 1001, 1002, 1003, 1004})

# Expected product count of the dump the gates were validated against; the
# fetch assertion accepts +-10% so a nightly growth never trips it but a
# truncated/truncated-shaped file does.
EXPECTED_PRODUCTS = 4_857_069
EXPECTED_COLUMNS = 111


def log(msg: str) -> None:
    """Timestamped progress line to stdout (flushed: stages are long-running)."""
    print(f"[{time.strftime('%F %T')}] {msg}", flush=True)


class Timer:
    """Cumulative wall-clock recorder: with Timer(d, 'name') as t: ... adds
    elapsed seconds under d['name'] and logs it."""

    def __init__(self, store: dict, name: str):
        self.store = store
        self.name = name

    def __enter__(self):
        self.t0 = time.perf_counter()
        return self

    def __exit__(self, *exc):
        dt = time.perf_counter() - self.t0
        self.store[self.name] = round(dt, 2)
        log(f"timing {self.name}: {dt:.2f}s")
        return False


def write_json(path: pathlib.Path, payload: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def sha256_file(path: pathlib.Path, chunk: int = 8 << 20) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        while True:
            block = fh.read(chunk)
            if not block:
                break
            h.update(block)
    return h.hexdigest()


def cached_dump_sha(work_dir: pathlib.Path = WORK_DIR) -> str | None:
    """Read the sha recorded by 00_fetch (work/fetch_meta.json). None = unknown."""
    meta = work_dir / "fetch_meta.json"
    try:
        return json.loads(meta.read_text(encoding="utf-8")).get("sha256")
    except (OSError, ValueError):
        return None


def batch_id(dump_sha: str | None, date: str) -> str:
    """Import batch stamp (plan §4 stage 6): off-<sha8>-<yyyymmdd>."""
    tag = (dump_sha or "unknown")[:8]
    return f"off-{tag}-{date}"


def die(msg: str, code: int = 1) -> None:
    print(f"[{time.strftime('%F %T')}] FATAL: {msg}", file=sys.stderr, flush=True)
    raise SystemExit(code)
