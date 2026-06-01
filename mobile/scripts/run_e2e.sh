#!/usr/bin/env zsh
set -euo pipefail

# Usage:
#   ./scripts/run_e2e.sh host [api_base_url]     # VM tests (recommended)
#   ./scripts/run_e2e.sh device [id] [api_url]  # On connected Android
#
# Examples:
#   ./scripts/run_e2e.sh host
#   ./scripts/run_e2e.sh host http://127.0.0.1:5000
#   ./scripts/run_e2e.sh device RFCX20H76NY http://127.0.0.1:5000

MODE="${1:-host}"
cd "$(dirname "$0")/.."

check_health() {
  curl -sf "${1%/}/health" >/dev/null || {
    echo "Backend not reachable at $1 — start: cd ../backend && HOST=0.0.0.0 npm run dev"
    exit 1
  }
}

flutter pub get

if [[ "$MODE" == "host" ]]; then
  API_URL="${2:-http://127.0.0.1:5000}"
  echo "Host e2e — API: $API_URL"
  check_health "$API_URL"
  flutter test test/e2e_integration_test.dart \
    --dart-define=API_BASE_URL="$API_URL"
  exit 0
fi

if [[ "$MODE" == "device" ]]; then
  DEVICE="${2:-}"
  API_URL="${3:-http://127.0.0.1:5000}"
  if [[ -z "$DEVICE" ]]; then
    DEVICE=$(flutter devices 2>/dev/null | awk '/• android|• mobile/{print $1; exit}')
  fi
  echo "Device e2e — device: $DEVICE API: $API_URL"
  check_health "$API_URL"
  adb reverse tcp:5000 tcp:5000 2>/dev/null || true
  flutter test integration_test/e2e_flow_test.dart \
    -d "$DEVICE" \
    --dart-define=API_BASE_URL="$API_URL"
  exit 0
fi

echo "Unknown mode: $MODE (use host or device)"
exit 1
