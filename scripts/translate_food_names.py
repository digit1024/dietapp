#!/usr/bin/env python3
"""Translate FDC food names into a target language via the `bl` CLI.

The catalog's generic layer (USDA SR Legacy / FNDDS, imported by
scripts/import_foods.py) ships English names only. A Polish user searching
"pomarańcz" cannot trigram-match "Oranges, raw", so an English-only import does
not fix search — the names need a localised ``food_texts`` row. This script
produces them and writes the ``import_foods.py`` translation-pass input.

WHAT IT SELECTS: products of one ``source`` that already carry a name in
``--base-lang`` and have NO row in ``--lang`` — so it is idempotent, and it can
only ever emit fdcIds that exist (a translation pass feeds fdcId + description
alone; import_foods.py keeps the first-seen macros).

TOKEN EFFICIENCY (the whole point of the design):
  * one request per BATCH of names, and the reply carries ONLY the translations
    — no echoed English, no numbering, no prose;
  * names are deduplicated across products and served from an on-disk cache, so
    a re-run costs nothing and an interrupted run resumes where it stopped;
  * ``--enable-thinking false``: qwen3.8-flash otherwise bills reasoning tokens
    per batch (measured: 5,825 completion tokens for 10 names with thinking on,
    ~25 per name with it off);
  * ``--max-tokens`` MUST clear the batch: at the CLI's 4,096 default a 120-name
    batch is CUT OFF mid-reply (~30 out-tokens/name) and the tail silently goes
    untranslated — that truncation, not model flakiness, is what a
    "misaligned batch" looks like;
  * a batch is validated by line count; a mismatch retries once as two halves,
    and names that still fail keep their English row — never a fabricated name.

Usage:
    python3 scripts/translate_food_names.py --lang pl --database-url \
        postgresql://u:p@127.0.0.1:5433/dietapp_p8_scratch --out \
        data/fdc/sr_legacy_pl.json --out-key SRLegacyFoods
    python3 scripts/translate_food_names.py --lang pl --dry-run   # cost preview
"""
import argparse
import json
import os
import pathlib
import re
import subprocess
import sys
import threading
from concurrent.futures import ThreadPoolExecutor, as_completed

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "server"))

import psycopg  # noqa: E402

DEFAULT_MODEL = "qwen3.8-flash"
DEFAULT_BATCH = 100
DEFAULT_MAX_TOKENS = 8192  # 100 names ≈ 3.0k out-tokens, comfortable headroom
# One line in, one line out. Anything else desynchronises the batch, so every
# clause of the contract that matters is stated explicitly.
SYSTEM = (
    "You localise USDA food-composition names for a Polish calorie-tracking "
    "app. Reply with EXACTLY one line per input line, same order, no numbering, "
    "no blank lines, no explanations. Each line = the natural Polish name, "
    "keeping the comma-separated modifier structure "
    "(e.g. 'Jabłka, surowe, ze skórką'). Nominative case, no trailing period. "
    "Keep cultivar and brand words in their original spelling. Never invent "
    "numbers, units or gram weights."
)
# Some models number their lines anyway; that is cosmetic, not a desync.
LEADING_INDEX = re.compile(r"^\s*\d+\s*[.)\-:]\s*")


def bl_path():
    """PATH with the directory holding `bl` first (agents get it via a login shell)."""
    home = pathlib.Path.home()
    for extra in (".local/bin", ".npm-global/bin", ".bun/bin"):
        if (pathlib.Path(home) / extra / "bl").exists():
            return f"{pathlib.Path(home) / extra}:{os.environ.get('PATH', '')}"
    return os.environ.get("PATH", "")


def pending_names(conn, source, lang, base_lang, limit=None):
    """(source_id, base_lang name) for `source` products missing a `lang` row."""
    sql = (
        "SELECT f.source_id, b.name FROM foods f"
        " JOIN food_texts b ON b.food_id = f.id AND b.lang = %s"
        " LEFT JOIN food_texts g ON g.food_id = f.id AND g.lang = %s"
        " WHERE f.source = %s AND g.food_id IS NULL AND b.name <> ''"
        " ORDER BY f.source_id::bigint"
    )
    if limit:
        sql += f" LIMIT {int(limit)}"
    return conn.execute(sql, (base_lang, lang, source)).fetchall()


def load_cache(path):
    if path.is_file():
        return json.loads(path.read_text(encoding="utf-8"))
    return {}


def save_cache(path, cache):
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(cache, ensure_ascii=False, sort_keys=True),
                   encoding="utf-8")
    tmp.replace(path)


def bl_batch(names, model, timeout, env, max_tokens=DEFAULT_MAX_TOKENS):
    """Translate one batch. Returns (lines|None, usage|None)."""
    cmd = [
        "bl", "text", "chat", "--model", model, "--no-stream",
        "--enable-thinking", "false", "--temperature", "0",
        "--max-tokens", str(max_tokens), "--output", "json",
        "--system", SYSTEM, "--message", "\n".join(names),
    ]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True,
                              timeout=timeout, env=env)
    except (subprocess.TimeoutExpired, OSError) as exc:
        print(f"    ! call failed: {exc}", flush=True)
        return None, None
    try:
        data = json.loads(proc.stdout)
    except ValueError:
        print(f"    ! unparseable reply: {proc.stdout[:180]!r}", flush=True)
        return None, None
    if "error" in data:
        print(f"    ! api error: {data['error'].get('message')}", flush=True)
        return None, None
    usage = data.get("usage") or {}
    content = ((data.get("choices") or [{}])[0]
               .get("message", {}).get("content") or "")
    lines = [LEADING_INDEX.sub("", ln).strip() for ln in content.strip().splitlines()]
    lines = [ln for ln in lines if ln]
    return (lines if len(lines) == len(names) else None), usage


def run_batch(names, model, timeout, env, stats, max_tokens=DEFAULT_MAX_TOKENS):
    """Translate `names`; split-retry once on a length mismatch."""
    def account(usage):
        if usage:
            with stats["lock"]:
                stats["requests"] += 1
                stats["in"] += int(usage.get("prompt_tokens") or 0)
                stats["out"] += int(usage.get("completion_tokens") or 0)

    lines, usage = bl_batch(names, model, timeout, env, max_tokens)
    account(usage)
    if lines:
        return dict(zip(names, lines))
    if len(names) == 1:
        return {}  # one bad line: leave that name in English
    print(f"    batch of {len(names)} misaligned, retrying as halves", flush=True)
    mid = len(names) // 2
    fixed = {}
    for half in (names[:mid], names[mid:]):
        lines, usage = bl_batch(half, model, timeout, env, max_tokens)
        account(usage)
        if lines:
            fixed.update(dict(zip(half, lines)))
    return fixed


def main(argv=None):
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--lang", default="pl", help="target language tag")
    ap.add_argument("--base-lang", default="en", help="language of the source names")
    ap.add_argument("--source", default="fdc", help="foods.source to translate")
    ap.add_argument("--model", default=DEFAULT_MODEL)
    ap.add_argument("--batch-size", type=int, default=DEFAULT_BATCH)
    ap.add_argument("--max-tokens", type=int, default=DEFAULT_MAX_TOKENS)
    ap.add_argument("--jobs", type=int, default=3, help="concurrent requests")
    ap.add_argument("--limit", type=int, help="translate at most N products")
    ap.add_argument("--database-url", help="default: the server's DATABASE_URL")
    ap.add_argument("--cache", help="default: data/fdc/names_<lang>.json")
    ap.add_argument("--out", help="write the import_foods.py input JSON here")
    ap.add_argument("--out-key", default="SRLegacyFoods",
                    help="top-level key of the emitted JSON")
    ap.add_argument("--timeout", type=int, default=600, help="seconds per request")
    ap.add_argument("--dry-run", action="store_true", help="count and stop")
    args = ap.parse_args(argv)

    from app.config import Settings, get_settings
    settings = (Settings(database_url=args.database_url) if args.database_url
                else get_settings())
    cache_path = pathlib.Path(args.cache or
                              ROOT / "data" / "fdc" / f"names_{args.lang}.json")
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    cache = load_cache(cache_path)

    conn = psycopg.connect(settings.database_url)
    try:
        conn.execute(f'SET search_path TO "{settings.db_schema}", public')
        rows = pending_names(conn, args.source, args.lang, args.base_lang,
                             args.limit)
    finally:
        conn.close()

    distinct = sorted({name for _fid, name in rows})
    todo = [n for n in distinct if n not in cache]
    chars = sum(len(n) for n in todo)
    batches = [todo[i:i + args.batch_size]
               for i in range(0, len(todo), args.batch_size)]
    print(f"products needing {args.lang!r}: {len(rows)}   distinct names: "
          f"{len(distinct)}   not cached: {len(todo)}")
    print(f"~{chars:,} chars ≈ {chars // 4:,} input tokens · {len(batches)} "
          f"batches of {args.batch_size} on {args.model} "
          f"(thinking off, max-tokens {args.max_tokens}, {args.jobs} workers)")
    if args.dry_run:
        return 0

    env = {**os.environ, "PATH": bl_path(), "NO_COLOR": "1",
           # Attribution for a reusable script file (bailian-protocol).
           "BAILIAN_CALLER_TYPE": "script", "BAILIAN_CALLER_NAME": "opencode"}
    stats = {"requests": 0, "in": 0, "out": 0, "lock": threading.Lock()}
    lock = threading.Lock()

    def work(batch):
        return run_batch(batch, args.model, args.timeout, env, stats,
                         args.max_tokens)

    with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
        futures = [pool.submit(work, b) for b in batches]
        for done, _fut in enumerate(as_completed(futures), start=1):
            with lock:
                cache.update(_fut.result())
                save_cache(cache_path, cache)
            print(f"  batch {done}/{len(batches)} · cached={len(cache)} · "
                  f"req={stats['requests']} in={stats['in']:,} "
                  f"out={stats['out']:,}", flush=True)
    save_cache(cache_path, cache)

    out_rows, missing = [], 0
    for fdc_id, name in rows:
        val = cache.get(name)
        if not val:
            missing += 1
            continue
        out_rows.append({"fdcId": int(fdc_id), "description": val})
    if args.out:
        out = pathlib.Path(args.out)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(json.dumps({args.out_key: out_rows}, ensure_ascii=False),
                       encoding="utf-8")
        print(f"wrote {out} ({len(out_rows)} records, key {args.out_key!r})")

    print(f"\ntranslated products: {len(out_rows)}   left in English: {missing}")
    print(f"spend: {stats['requests']} requests, {stats['in']:,} in / "
          f"{stats['out']:,} out tokens")
    return 0


if __name__ == "__main__":
    sys.exit(main())
