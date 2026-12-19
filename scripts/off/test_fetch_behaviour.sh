#!/usr/bin/env bash
# Local behavioural test for the fetch layer (get_parquet.sh + 00_fetch.sh)
# against a fake file:// "remote" — no network, ~40 s:
#
#   T1 verified local LARGER than regenerated remote -> moved to
#      food_<date>.parquet.keep (older keeps pruned), fresh download completes
#   T2 unverified partial (valid prefix)      -> curl -C - resumes, no keep
#   T3 oversized UNVERIFIED partial           -> discarded (never "kept")
#   T4 00_fetch --allow-stale with a verified marker younger than the budget
#                                           -> stale dump used, loud warning
#   T4b same state WITHOUT --allow-stale    -> fresh remote dump wins
#
# Exits non-zero on any FAIL. Usage: scripts/off/test_fetch_behaviour.sh
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
GP="$REPO/data/off/get_parquet.sh"
FETCH="$HERE/00_fetch.sh"
BASE="$(mktemp -d /tmp/off_fetchtest.XXXXXX)"
trap 'rm -rf "$BASE"' EXIT
mkdir -p "$BASE/remote"
NEWSHA=$(python3 - "$BASE/remote" <<'EOF'
import hashlib, json, sys, pathlib
rem = pathlib.Path(sys.argv[1])
new = b"B" * 200
(rem / "food.parquet").write_bytes(new)
sha = hashlib.sha256(new).hexdigest()
json.dump([{"path": "food.parquet", "size": 200, "lfs": {"oid": sha}}],
          open(rem / "tree.json", "w"))
print(sha)
EOF
)
FAILED=0
run_case() { # name, expect-re, setup-fn, cmd...
  local name="$1" expect="$2" setup="$3"; shift 3
  local d="$BASE/$name"; mkdir -p "$d"
  ( "$setup" )
  ( "$@" ) > "$d/log" 2>&1
  local rc=$?
  if grep -qE "$expect" "$d/log"; then
    echo "PASS $name (rc=$rc)"
  else
    echo "FAIL $name (rc=$rc, expected /$expect/)"; sed -n '1,14p' "$d/log"; FAILED=1
  fi
}
remote_env() { echo OFF_DATA_DIR="$BASE/$1" OFF_TREE_API="file://$BASE/remote/tree.json" \
                    OFF_PARQUET_URL="file://$BASE/remote/food.parquet"; }

t1_setup() {
  python3 -c "open('$BASE/T1/food.parquet','wb').write(b'A'*300)"
  printf '300 aaa %s\n' "$(($(date +%s)-3600))" > "$BASE/T1/food.parquet.verified"
  echo old-keep-content > "$BASE/T1/food_20200101.parquet.keep"
}
run_case T1 'DOWNLOAD_COMPLETE' t1_setup env \
  OFF_DATA_DIR="$BASE/T1" OFF_TREE_API="file://$BASE/remote/tree.json" \
  OFF_PARQUET_URL="file://$BASE/remote/food.parquet" bash "$GP"
t1_keep=$(ls "$BASE/T1"/food_*.keep 2>/dev/null | wc -l)
t1_newkeep=$(ls "$BASE/T1"/food_2*.parquet.keep 2>/dev/null | grep -cv 20200101 || true)
t1_vsha=$(cut -d' ' -f2 < "$BASE/T1/food.parquet.verified")
[ "$(stat -c%s "$BASE/T1/food.parquet")" = 200 ] && [ "$t1_keep" = 1 ] \
  && [ "$t1_newkeep" = 1 ] && [ "$t1_vsha" = "$NEWSHA" ] \
  && echo "PASS T1-invariants (keep=1 newest-only, sha recorded, fresh file)" \
  || { echo "FAIL T1-invariants keeps=$t1_keep new=$t1_newkeep sha_ok=$([ "$t1_vsha" = "$NEWSHA" ] && echo y)"; FAILED=1; }

t2_setup() { head -c 100 "$BASE/remote/food.parquet" > "$BASE/T2/food.parquet"; }
run_case T2 'DOWNLOAD_COMPLETE' t2_setup env \
  OFF_DATA_DIR="$BASE/T2" OFF_TREE_API="file://$BASE/remote/tree.json" \
  OFF_PARQUET_URL="file://$BASE/remote/food.parquet" bash "$GP"
[ "$(stat -c%s "$BASE/T2/food.parquet")" = 200 ] && [ -z "$(ls "$BASE/T2"/food_*.keep 2>/dev/null)" ] \
  && echo "PASS T2-invariants (resumed, no keep)" || { echo "FAIL T2-invariants"; FAILED=1; }

t3_setup() { head -c 400 /dev/urandom > "$BASE/T3/food.parquet"; }
run_case T3 'oversized partial .unverified. — discarding' t3_setup env \
  OFF_DATA_DIR="$BASE/T3" OFF_TREE_API="file://$BASE/remote/tree.json" \
  OFF_PARQUET_URL="file://$BASE/remote/food.parquet" bash "$GP"

t4_setup() {
  python3 -c "open('$BASE/T4/food.parquet','wb').write(b'A'*300)"
  local s; s=$(sha256sum "$BASE/T4/food.parquet" | cut -d' ' -f1)
  printf '300 %s %s\n' "$s" "$(($(date +%s)-3600))" > "$BASE/T4/food.parquet.verified"
}
run_case T4 'FETCH_OK_STALE' t4_setup env \
  OFF_SKIP_ASSERT=1 OFF_DATA_DIR="$BASE/T4" OFF_TREE_API="file://$BASE/remote/tree.json" \
  OFF_PARQUET_URL="file://$BASE/remote/food.parquet" bash "$FETCH" --allow-stale 5
[ "$(stat -c%s "$BASE/T4/food.parquet")" = 300 ] \
  && [ "$(grep -c 'WARNING.*STALE' "$BASE/T4/log")" = 1 ] \
  && echo "PASS T4-invariants (stale file untouched, warning shown)" || { echo "FAIL T4-invariants"; FAILED=1; }

t4b_setup() {
  python3 -c "open('$BASE/T4b/food.parquet','wb').write(b'A'*300)"
  local s; s=$(sha256sum "$BASE/T4b/food.parquet" | cut -d' ' -f1)
  printf '300 %s %s\n' "$s" "$(($(date +%s)-3600))" > "$BASE/T4b/food.parquet.verified"
}
run_case T4b 'FETCH_OK ' t4b_setup env \
  OFF_SKIP_ASSERT=1 OFF_DATA_DIR="$BASE/T4b" OFF_TREE_API="file://$BASE/remote/tree.json" \
  OFF_PARQUET_URL="file://$BASE/remote/food.parquet" bash "$FETCH"
[ "$(stat -c%s "$BASE/T4b/food.parquet")" = 200 ] \
  && echo "PASS T4b-invariants (fresh dump won without --allow-stale)" || { echo "FAIL T4b-invariants"; FAILED=1; }

[ "$FAILED" = 0 ] && echo "FETCH_BEHAVIOUR_ALL_PASS"
exit "$FAILED"
