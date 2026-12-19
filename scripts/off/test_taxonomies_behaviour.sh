#!/usr/bin/env bash
# Trust-model pins for 00b_fetch_taxonomies.sh (round-2 C/D). Fake origin via
# file:// BASE override; nothing touches the repo data/off or any database.
# T1 fresh fetch -> source "downloaded" (D); T2 skip; T3 corrupt local + dead
# remote -> needs_reverify, never trusted; T4 good remote re-fetches despite a
# sha-matching-but-flagged record (C); T5 unreachable + VALID local -> still
# unverifiable, then verified-match clears the flag.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/taxo-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
ok=0 fail=0
chk() { if [ "$2" = "$3" ]; then ok=$((ok+1)); echo "PASS $1"; else fail=$((fail+1))
        echo "FAIL $1: got '$2' want '$3'"; fi; }

mk_src() {  # $1 dir -> ~12KB plausible taxonomy files
  mkdir -p "$1/food"
  for f in "$1/categories.txt" "$1/food/categories.txt" "$1/labels.txt" \
           "$1/nutrients.txt" "$1/allergens.txt" "$1/additives.txt"; do
    { echo "## test taxonomy"; python3 -c "
for i in range(400):
    print(f'en: Test Entry {i}'); print(f'pl: Wpis testowy {i}')"
    } > "$f"
  done
}
meta_get() { python3 -c "
import json,sys
m=json.load(open('$1')); t=(m.get('taxonomies') or {}).get('$2') or {}
print(t.get('$3',''))"; }

run() { OFF_TAXO_DIR="$T/off" OFF_TAXO_BASE_URL="$1" \
        bash "$DIR/scripts/off/00b_fetch_taxonomies.sh" > "$T/log.$2" 2>&1; }

# T1: first fetch records provenance = downloaded (NOT existing-unrecorded)
mk_src "$T/good"
mkdir -p "$T/off/work"
run "file://$T/good" t1; rc=$?
chk "T1 rc" "$rc" "0"
chk "T1 source" "$(meta_get "$T/off/work/fetch_meta.json" categories.txt source)" "downloaded"
chk "T1 needs_reverify" "$(meta_get "$T/off/work/fetch_meta.json" categories.txt needs_reverify)" "False"

# T2: unchanged re-run skips
run "file://$T/good" t2
chk "T2 still downloaded-then-skip" "$(meta_get "$T/off/work/fetch_meta.json" categories.txt source)" "downloaded"
grep -q "skip" "$T/log.t2" && chk "T2 skipped" "yes" "yes" || chk "T2 skipped" "no" "yes"

# T3: corrupt categories.txt + unreachable remote -> flagged, WARNING, no fatal
head -c 64 /dev/urandom > "$T/off/categories.txt"
run "file://$T/nonexistent-origin" t3; rc=$?
chk "T3 rc (warn not fatal)" "$rc" "0"
chk "T3 needs_reverify" "$(meta_get "$T/off/work/fetch_meta.json" categories.txt needs_reverify)" "True"
chk "T3 shape_failed" "$(meta_get "$T/off/work/fetch_meta.json" categories.txt shape_failed)" "True"
grep -q "WARNING" "$T/log.t3" && chk "T3 warned" "yes" "yes" || chk "T3 warned" "no" "yes"

# T4: good remote back: flagged record must REFUSE skip and re-fetch
run "file://$T/good" t4; rc=$?
chk "T4 rc" "$rc" "0"
chk "T4 refetched" "$(meta_get "$T/off/work/fetch_meta.json" categories.txt needs_reverify)" "False"
chk "T4 content repaired" "$(sha256sum "$T/off/categories.txt" | cut -d' ' -f1)" \
                              "$(sha256sum "$T/good/categories.txt" | cut -d' ' -f1)"

# T5: valid local but NO record + unreachable remote -> unverifiable flag
# (nothing is pinned as truth from an unverifiable copy); remote returns
# matching -> cleared with verified-match provenance
rm -f "$T/off/work/fetch_meta.json"
run "file://$T/nonexistent-origin" t5; rc=$?
chk "T5 rc (warn)" "$rc" "0"
chk "T5 unverifiable flagged" "$(meta_get "$T/off/work/fetch_meta.json" labels.txt needs_reverify)" "True"
chk "T5 source" "$(meta_get "$T/off/work/fetch_meta.json" labels.txt source)" "local-unverified"
run "file://$T/good" t5b
chk "T5b cleared" "$(meta_get "$T/off/work/fetch_meta.json" labels.txt needs_reverify)" "False"
chk "T5b provenance" "$(meta_get "$T/off/work/fetch_meta.json" labels.txt source)" "downloaded-match"

echo "TAXO_TESTS ok=$ok fail=$fail"
[ "$fail" = "0" ]
