#!/usr/bin/env bash
# P4a (close-out B2, round-2 C/D fixes): fetch the OFF taxonomy inputs the
# pipeline reads.
# The files are NOT in git (data/off is gitignored) — 02_normalize's alias
# stage needs categories.txt, and the later P stages (labels/allergens/...)
# need the rest, so fetch them all from the pinned repo ref, verify shape,
# and record provenance in work/fetch_meta.json ("taxonomies" key).
#
#   scripts/off/00b_fetch_taxonomies.sh            # fetch/update + record
#   OFF_TAXO_REF=<branch-or-sha>                   # pin a different ref
#   OFF_TAXO_BASE_URL=<base>                       # override origin (tests)
#   OFF_TAXO_DIR=<dir>                             # override target dir (tests)
#
# Trust model (round-2 C):
# * a file is SKIPPED only when its sha matches the record AND the record is
#   NOT flagged needs_reverify;
# * a download success always records source "downloaded" (D: provenance
#   truth — first-ever fetch of a pre-existing unrecorded file is a
#   VERIFIED match, not "existing-unrecorded");
# * remote unreachable + local present: the shape/MIN_BYTES gate runs on
#   the local file, but shape can never confirm CONTENT against the pinned
#   ref — the copy is unverifiable, so the record is written WITH
#   needs_reverify:true (and shape_failed:true when even the gate fails, a
#   loud WARNING). Later runs refuse to trust it and re-fetch once the
#   remote answers, clearing the flag. No corrupt-or-unverifiable file is
#   ever pinned as truth.
# * remote unreachable + no local file: fatal (02 would die anyway, loudly
#   here instead of mid-run).
# Called by 00_fetch.sh at the end of a successful parquet pass; runs
# standalone too. NEVER touches the databases.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OFF="${OFF_TAXO_DIR:-$DIR/data/off}"
META="${OFF}/work/fetch_meta.json"
PY="$DIR/data/off/venv/bin/python"
[ -x "$PY" ] || PY="$(command -v python3)"
REF="${OFF_TAXO_REF:-main}"
# Home of the OFF taxonomies: the openfoodfacts-server repo (there is NO
# openfoodfacts/taxonomies repo — probed 2026-12-17 close-out). categories
# lives under food/, the other four at the taxonomies/ root.
BASE="${OFF_TAXO_BASE_URL:-https://raw.githubusercontent.com/openfoodfacts/openfoodfacts-server/${REF}/taxonomies}"
FILES="categories.txt labels.txt nutrients.txt allergens.txt additives.txt"
MIN_BYTES=10240   # the smallest of the five is far above this
log() { echo "[$(date '+%F %T')] $*"; }

remote_path() {   # local name -> repo-relative path under taxonomies/
  case "$1" in
    categories.txt) echo "food/categories.txt" ;;
    *) echo "$1" ;;
  esac
}

shape_ok() {  # $1 = file path
  local f="$1" size
  [ -f "$f" ] || return 1
  size=$(wc -c < "$f" | tr -d ' ')
  [ "$size" -ge "$MIN_BYTES" ] || return 1
  head -c 4096 "$f" | grep -qE '^[a-z][a-z_]{1,7}:|^##|^<' || return 1
  return 0
}

read_rec() {  # $1 name $2 field -> recorded value ("" when absent)
  "$PY" - "$META" "$1" "$2" <<'PYEOF'
import json, sys, pathlib
meta_path, name, field = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    m = json.loads(pathlib.Path(meta_path).read_text())
except Exception:
    m = {}
t = (m.get("taxonomies") or {}).get(name) or {}
v = t.get(field)
print("" if v is None else ("1" if v is True else str(v)))
PYEOF
}

mkdir -p "$OFF/work"
declare -A STATE=()
for name in $FILES; do
  url="$BASE/$(remote_path "$name")"
  out="$OFF/$name"
  rec="" needs=""
  [ -f "$out" ] && { rec="$(read_rec "$name" sha256)"; needs="$(read_rec "$name" needs_reverify)"; }
  if [ -n "$rec" ] && [ "$needs" != "1" ] \
     && [ "$rec" = "$(sha256sum "$out" | cut -d' ' -f1)" ]; then
    log "$name: up to date vs verified record (sha ${rec:0:12}...) — skip"
    STATE[$name]="skip:$rec"
    continue
  fi
  if [ -n "$rec" ] && [ "$needs" = "1" ] \
     && [ "$rec" = "$(sha256sum "$out" | cut -d' ' -f1)" ]; then
    log "$name: sha matches but record says needs_reverify — re-fetching"
  fi
  tmp="$(mktemp "${TMPDIR:-/tmp}/taxo.XXXXXX")"
  if curl -fsSL --retry 3 --retry-delay 2 --max-time 120 -o "$tmp" "$url"; then
    size=$(wc -c < "$tmp" | tr -d ' ')
    if [ "$size" -lt "$MIN_BYTES" ]; then
      rm -f "$tmp"
      log "FATAL: $name download only $size bytes (shape check failed)"
      exit 1
    fi
    # taxonomies are text files with `ll:` lines; refuse an HTML error page
    if ! shape_ok "$tmp"; then
      rm -f "$tmp"
      log "FATAL: $name download failed the taxonomy shape gate"
      exit 1
    fi
    sha="$(sha256sum "$tmp" | cut -d' ' -f1)"
    if [ -f "$out" ] && [ "$(sha256sum "$out" | cut -d' ' -f1)" = "$sha" ]; then
      log "$name: remote MATCHES local — record verified (sha ${sha:0:12}...)"
      rm -f "$tmp"
      STATE[$name]="verified:$sha"
    else
      mv "$tmp" "$out"
      log "$name: fetched from $url (sha ${sha:0:12}..., $size bytes)"
      STATE[$name]="downloaded:$sha"
    fi
  else
    rm -f "$tmp"
    if [ -f "$out" ]; then
      cur="$(sha256sum "$out" | cut -d' ' -f1)"
      if shape_ok "$out"; then
        log "WARNING: $name remote unreachable; keeping the shape-valid local copy UNVERIFIED (needs_reverify=true)"
        STATE[$name]="unverifiable:$cur"
      else
        log "WARNING: $name remote unreachable AND the local copy fails the shape gate — needs_reverify=true, shape_failed=true"
        STATE[$name]="broken:$cur"
      fi
    else
      log "FATAL: $name missing locally AND $url unreachable"
      exit 1
    fi
  fi
done

args=()
for name in $FILES; do args+=("$name=${STATE[$name]}"); done
"$PY" - "$META" "$REF" "$BASE" "${args[@]}" <<'PYEOF'
import json, sys, time, pathlib
meta_path, ref, base = sys.argv[1], sys.argv[2], sys.argv[3]
pairs = [a.split("=", 1) for a in sys.argv[4:] if "=" in a]
try:
    meta = json.loads(pathlib.Path(meta_path).read_text())
except FileNotFoundError:
    meta = {}
tax = meta.setdefault("taxonomies", {})
SOURCES = {
    "skip": ("skip-unchanged", False, False),
    "verified": ("downloaded-match", False, False),
    "downloaded": ("downloaded", False, False),
    "unverifiable": ("local-unverified", True, False),
    "broken": ("local-shape-failed", True, True),
}
for name, val in pairs:
    mode, _, sha = val.partition(":")
    source, needs, shape_failed = SOURCES[mode]
    if mode == "skip":
        continue  # existing verified record stays byte-identical
    prev = tax.get(name) or {}
    tax[name] = {"sha256": sha or None,
                 "ref": ref, "url_base": base,
                 "recorded_at": time.strftime("%F %T"),
                 "source": source,
                 "needs_reverify": needs,
                 "shape_failed": shape_failed,
                 "previous_sha256": prev.get("sha256")}
pathlib.Path(meta_path).write_text(json.dumps(meta, indent=2))
print("TAXONOMIES_OK ref=%s recorded=%s" % (ref, sorted(tax)))
PYEOF
