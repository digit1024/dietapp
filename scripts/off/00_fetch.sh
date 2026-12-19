#!/usr/bin/env bash
# Stage 0: fetch the OFF dump via data/off/get_parquet.sh (resume + sha +
# non-destructive keep), then ASSERT the dump is what the pipeline was
# validated against before any stage reads it (plan §4.1 / §8 schema drift):
#   1. local size == HF tree API size, sha256 == tree API oid (cached by
#      size+mtime in work/fetch_meta.json and by the .verified marker)
#   2. duckdb opens the file, column_count == 111, required column set present
#   3. row count ~ 4,857,069 (+-10%)
#   4. max(schema_version) <= 1004 — anything higher means OFF drifted the
#      export schema: re-validate the gates in 01_slice.sql before importing.
#
# Usage:
#   scripts/off/00_fetch.sh [--force] [--allow-stale HOURS]
#
#   --force          recompute the sha even when the cache looks fresh
#   --allow-stale N  if the remote regenerated but a VERIFIED local dump is
#                    at most N hours old, use it instead of chasing freshness
#                    (loud warning; fetch_meta.json + the batch id record the
#                    actual dump sha, so a stale run is a distinct batch).
#                    A stalled mirror must never block the whole pipeline.
#
# Writes data/off/work/fetch_meta.json {size, sha256, rows, ncols, smax,
# sset, stale, stale_age_h}.
# Test hook: OFF_SKIP_ASSERT=1 stops after the sha/stale decision (fetch-layer
# unit verification); OFF_DATA_DIR/OFF_TREE_API/OFF_PARQUET_URL pass through.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OFF="${OFF_DATA_DIR:-$DIR/data/off}"
WORK="$OFF/work"
OUT="$OFF/food.parquet"
VER="$OUT.verified"
PY="$DIR/data/off/venv/bin/python"
[ -x "$PY" ] || { echo "missing $PY (duckdb venv) — see scripts/off/requirements.txt"; exit 1; }
mkdir -p "$WORK"
FORCE=0 STALE_MAX=-1
while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE=1 ;;
    --allow-stale)
      # N12 (P1 review leftover): the old form swallowed the NEXT flag as the
      # value (`--allow-stale --force` silently disabled BOTH) and an empty/
      # non-numeric value silently became "no stale tolerance". Demand a real
      # non-negative integer or die with words.
      [ $# -ge 2 ] || { echo "usage: $0 [--force] [--allow-stale HOURS] (--allow-stale needs a value)"; exit 2; }
      STALE_MAX="$2"; shift 2; continue ;;
    *) echo "usage: $0 [--force] [--allow-stale HOURS]"; exit 2 ;;
  esac
  shift
done
if [ "$STALE_MAX" != "-1" ] && ! [[ "$STALE_MAX" =~ ^[0-9]+$ ]]; then
  echo "--allow-stale HOURS must be a non-negative integer, got '$STALE_MAX'"; exit 2
fi

log() { echo "[$(date '+%F %T')] $*"; }

# --- remote truth from the HF tree API (size + lfs oid) -----------------------
read -r RSIZE RSHA <<< "$(curl -s --max-time 60 \
  "${OFF_TREE_API:-https://huggingface.co/api/datasets/openfoodfacts/product-database/tree/main}" \
  | python3 -c '
import json,sys
try:
    for e in json.load(sys.stdin):
        if e.get("path")=="food.parquet":
            print(e.get("size",0), (e.get("lfs") or {}).get("oid","")); break
    else: print(0,"")
except Exception: print(0,"")
' )"
Lsize=$(stat -c%s "$OUT" 2>/dev/null || echo 0)
log "remote: size=${RSIZE:-0} sha=${RSHA:-unavailable}; local: size=$Lsize"

# --- verified-marker state -----------------------------------------------------
VSIZE= VSHA= VAGE=
if [ -f "$VER" ]; then read -r VSIZE VSHA VAGE < "$VER" 2>/dev/null || true; fi
NOW=$(date +%s)
STALE=0 STALE_AGE_H=0
if [ "$STALE_MAX" -ge 0 ] 2>/dev/null && [ "$Lsize" != "${RSIZE:-0}" ] \
   && [ -n "$VSIZE" ] && [ "$Lsize" = "$VSIZE" ] && [ -n "$VSHA" ]; then
  STALE_AGE_H=$(( (NOW - ${VAGE:-0}) / 3600 ))
  if [ "$STALE_AGE_H" -le "$STALE_MAX" ]; then
    STALE=1
    log "*** WARNING: remote dump changed; USING STALE verified dump" \
        "(age ${STALE_AGE_H}h <= ${STALE_MAX}h, sha=${VSHA:0:16}...). Batch id" \
        "will carry THIS dump's sha. P5 cron should page a human on this line."
  fi
fi

# --- fetch (unless stale-accepted or already complete) -------------------------
if [ "$STALE" = "1" ]; then
  log "skipping fetch (--allow-stale)"
elif [ "${RSIZE:-0}" != "0" ] && [ "$Lsize" = "$RSIZE" ]; then
  log "local file already matches remote size ($Lsize) — verifying integrity"
  bash "$DIR/data/off/get_parquet.sh" || { log "FATAL: get_parquet verification failed"; exit 1; }
  Lsize=$(stat -c%s "$OUT" 2>/dev/null || echo 0)
else
  bash "$DIR/data/off/get_parquet.sh" || { log "FATAL: get_parquet.sh failed"; exit 1; }
  Lsize=$(stat -c%s "$OUT" 2>/dev/null || echo 0)
fi
if [ "$STALE" = "0" ] && [ "${RSIZE:-0}" != "0" ] && [ "$Lsize" != "$RSIZE" ]; then
  log "FATAL: size mismatch local=$Lsize remote=$RSIZE"; exit 1
fi

# --- sha resolution: fetch_meta cache > verified marker > compute --------------
META="$WORK/fetch_meta.json"
CACHED_SHA=""
if [ "$STALE" = "1" ]; then
  CACHED_SHA="$VSHA"
elif [ "$FORCE" = "0" ] && [ -f "$META" ]; then
  CACHED_SHA=$("$PY" -c "
import json,os
try:
    m=json.load(open('$META')); st=os.stat('$OUT')
    if m.get('size')==st.st_size and m.get('mtime_ns')==int(st.st_mtime_ns): print(m.get('sha256',''))
except Exception: pass
" )
  [ -n "$CACHED_SHA" ] && log "sha cached: ${CACHED_SHA:0:16}... (size+mtime unchanged)"
fi
if [ -z "$CACHED_SHA" ] && [ -n "${VSHA:-}" ] && [ "$(stat -c%s "$OUT" 2>/dev/null)" = "${VSIZE:-x}" ]; then
  CACHED_SHA="$VSHA"
  log "sha taken from verified marker: ${CACHED_SHA:0:16}..."
fi
if [ -z "$CACHED_SHA" ]; then
  log "computing sha256 of the dump (~minutes)..."
  CACHED_SHA=$(sha256sum "$OUT" | cut -d' ' -f1)
  if [ -n "${RSHA:-}" ] && [ "$STALE" = "0" ] && [ "$CACHED_SHA" != "$RSHA" ]; then
    log "FATAL: sha mismatch got=$CACHED_SHA remote=$RSHA"; exit 1
  fi
  printf '%s %s %s\n' "$Lsize" "$CACHED_SHA" "$NOW" > "$VER"
fi

if [ "${OFF_SKIP_ASSERT:-0}" = "1" ]; then
  log "OFF_SKIP_ASSERT=1 — structural assertions skipped (fetch-layer test mode)"
  if [ "$STALE" = "1" ]; then
    log "FETCH_OK_STALE sha=${CACHED_SHA:0:16}... size=$Lsize"
  else
    log "FETCH_OK sha=${CACHED_SHA:0:16}... size=$Lsize"
  fi
  exit 0
fi

# --- duckdb structural assertions ---------------------------------------------
log "asserting parquet structure..."
"$PY" - "$OUT" "$META" "$CACHED_SHA" "$Lsize" "$DIR" "$STALE" "$STALE_AGE_H" <<'PYEOF'
import json, os, sys, time
import duckdb

path, meta, sha, size, root = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5]
stale, stale_age = sys.argv[6] == "1", int(sys.argv[7])
sys.path.insert(0, f"{root}/scripts/off")
import off_common as oc

os_ = os.stat(path)
con = duckdb.connect()
con.execute("SET threads=3")
con.execute(f"CREATE VIEW food AS SELECT * FROM read_parquet('{path}')")
cols = [r[0] for r in con.execute("DESCRIBE SELECT * FROM food").fetchall()]
if len(cols) != oc.EXPECTED_COLUMNS:
    sys.exit(f"FATAL: column_count={len(cols)} expected {oc.EXPECTED_COLUMNS}")
missing = [c for c in oc.REQUIRED_COLUMNS if c not in cols]
if missing:
    sys.exit(f"FATAL: required columns missing: {missing}")
if "editors_tags" in cols or "editors" not in cols:
    sys.exit("FATAL: `editors` column shape drifted (see data/off/schema_notes.txt)")
rows = con.execute("SELECT count(*) FROM food").fetchone()[0]
lo, hi = int(oc.EXPECTED_PRODUCTS * 0.9), int(oc.EXPECTED_PRODUCTS * 1.1)
if not lo <= rows <= hi:
    sys.exit(f"FATAL: row count {rows} outside [{lo},{hi}] (~{oc.EXPECTED_PRODUCTS})")
vers = [v for (v,) in con.execute(
    "SELECT DISTINCT schema_version FROM food ORDER BY 1").fetchall()]
smax = max(vers)
if smax > oc.SCHEMA_VERSION_CEILING:
    sys.exit(f"FATAL: schema_version {smax} > known ceiling "
             f"{oc.SCHEMA_VERSION_CEILING} (known set {sorted(oc.SCHEMA_VERSION_KNOWN)}) "
             "- OFF export schema drifted, re-validate the gates before loading")
unknown = sorted(set(vers) - set(oc.SCHEMA_VERSION_KNOWN))
json.dump({"size": size, "mtime_ns": int(os_.st_mtime_ns), "sha256": sha,
           "rows": rows, "ncols": len(cols), "schema_versions": vers,
           "schema_version_unknown_below_ceiling": unknown,
           "stale": stale, "stale_age_h": stale_age if stale else None,
           "asserted_at": time.strftime("%F %T")},
          open(meta, "w"), indent=2)
print(f"ASSERT_OK rows={rows} ncols={len(cols)} schema_versions={vers} "
      f"unknown_below_ceiling={unknown} stale={stale}")
PYEOF
[ $? -eq 0 ] || { log "FATAL: parquet assertions failed"; exit 1; }

# --- taxonomy inputs (P4a close-out B2) --------------------------------------
# The 02 alias stage reads categories.txt (later stages: labels/nutrients/
# allergens/additives); data/off is NOT in git — 00b fetches, verifies shape
# and records sha256+ref in fetch_meta.json. Idempotent; warns (not fails)
# when a usable local copy exists and the remote is unreachable.
bash "$(dirname "${BASH_SOURCE[0]}")/00b_fetch_taxonomies.sh" \
  || { log "FATAL: taxonomy fetch failed"; exit 1; }

if [ "$STALE" = "1" ]; then
  log "FETCH_OK_STALE size=$Lsize sha=${CACHED_SHA:0:16}... age_h=$STALE_AGE_H meta=$META"
else
  log "FETCH_OK size=$Lsize sha=${CACHED_SHA:0:16}... meta=$META"
fi
