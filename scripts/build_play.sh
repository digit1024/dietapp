#!/usr/bin/env bash
# Build the signed Android App Bundle for Google Play. Uploads nothing.
#
#   PRIVACY_URL=https://example.com/privacy.html scripts/build_play.sh
#
# The app's default server is https://diet.digit1024.win; set DIET_SERVER to
# another public https:// origin to override it.
#
# Needs app/android/key.properties (see key.properties.example). Before the
# upload key exists, verify the build itself with:
#
#   scripts/build_play.sh --unsigned-check
#
# That mode signs with the debug key and may use a placeholder URL, so its output
# is NOT uploadable: Google Play rejects debug-signed bundles.
set -euo pipefail

usage() { sed -n '2,15s/^# \{0,1\}//p' "$0"; }
die() { echo "build_play: $*" >&2; exit 1; }

CHECK=0
case "${1:-}" in
  "") ;;
  --unsigned-check) CHECK=1 ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; die "unknown argument '$1'" ;;
esac
[ $# -le 1 ] || die "too many arguments"

cd "$(dirname "$0")/.."
ANDROID=app/android
AAB=app/build/app/outputs/bundle/release/app-release.aab

# A public https origin. Anything else would ship an app that works only on the
# developer's network, or not at all: release builds refuse http.
check_url() { # name value allow-path
  python3 - "$@" <<'PY' || exit 1
import ipaddress, sys
from urllib.parse import urlsplit

name, value, allow_path = sys.argv[1], sys.argv[2], sys.argv[3] == "1"

def fail(why):
    sys.exit(f"build_play: {name} {why}: {value!r}")

if not value:
    sys.exit(f"build_play: {name} is not set; it must be a public https:// URL")
if value != value.strip() or any(c.isspace() for c in value):
    fail("contains whitespace")
try:
    url = urlsplit(value)
    host = (url.hostname or "").rstrip(".").lower()
    url.port
except ValueError as exc:
    fail(f"is not a valid URL ({exc})")
if url.scheme != "https":
    fail("must start with https://")
if not host or url.username or url.password:
    fail("must be https://<host> without credentials")
if not allow_path and (url.path.strip("/") or url.query or url.fragment):
    fail("must be an origin without a path")
try:
    ip = ipaddress.ip_address(host)
except ValueError:
    if "." not in host or host.endswith((".localhost", ".local", ".lan", ".internal", ".home.arpa")):
        fail("is not a public host name")
    if host.replace(".", "").isdigit():
        fail("is not a valid host")
else:
    if not ip.is_global:  # loopback, 10.0.2.2, RFC 1918, link-local, CGNAT, ...
        fail("is a private or local address")
PY
}

DIET_SERVER="${DIET_SERVER:-https://diet.digit1024.win}"
if [ "$CHECK" = 1 ]; then
  PRIVACY_URL="${PRIVACY_URL:-https://diet.example.com/privacy.html}"
else
  [ -f "$ANDROID/key.properties" ] ||
    die "$ANDROID/key.properties is missing. Create it from key.properties.example," \
      "or run with --unsigned-check to verify the build only."
fi
check_url DIET_SERVER "$DIET_SERVER" 0
check_url PRIVACY_URL "${PRIVACY_URL:-}" 1
if [ "$CHECK" = 0 ]; then
  case "$DIET_SERVER $PRIVACY_URL" in
    *example.com*) die "replace the example.com placeholders with the real URLs" ;;
  esac
fi

command -v flutter >/dev/null || die "flutter is not on PATH"
if [ -n "${JAVA_HOME:-}" ]; then PATH="$JAVA_HOME/bin:$PATH"; fi
for tool in jarsigner keytool; do
  command -v "$tool" >/dev/null || die "$tool not found; set JAVA_HOME to a JDK"
done

echo "==> flutter build appbundle --release"
echo "    DIET_SERVER=$DIET_SERVER"
echo "    PRIVACY_URL=$PRIVACY_URL"
rm -f "$AAB"   # a failed build must not leave an old bundle to be uploaded
( cd app && flutter build appbundle --release \
    --dart-define=DIET_SERVER="$DIET_SERVER" \
    --dart-define=PRIVACY_URL="$PRIVACY_URL" )
[ -f "$AAB" ] || die "the build produced no $AAB"

echo "==> checking the signature"
# Captured, not piped into `grep -q`: with pipefail an early grep exit would
# look like a jarsigner failure. LC_ALL=C and user.language pin the wording.
verified=$(LC_ALL=C jarsigner -J-Duser.language=en -verify "$AAB" 2>&1) || true
case "$verified" in
  *"jar verified."*) ;;
  *) die "the bundle is NOT signed correctly:"$'\n'"$verified" ;;
esac
cert=$(LC_ALL=C keytool -J-Duser.language=en -printcert -jarfile "$AAB")
case "$cert" in
  *"SHA256:"*) ;;
  *) die "cannot read the signing certificate:"$'\n'"$cert" ;;
esac
debug=0
case "$cert" in *"CN=Android Debug"*) debug=1 ;; esac

if [ "$CHECK" = 1 ]; then
  echo "CHECK ONLY: $AAB builds. Do NOT upload it (debug-signed=$debug)."
  exit 0
fi
[ "$debug" = 0 ] || die "signed with the Android DEBUG certificate; check key.properties"
printf '%s\n' "$cert" | grep -E 'Owner:|SHA256:|Valid from'
echo "ready: $AAB ($(grep '^version:' app/pubspec.yaml))"
