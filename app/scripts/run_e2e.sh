#!/usr/bin/env zsh
set -euo pipefail

# Usage:
#   ./scripts/run_e2e.sh host [api_base_url]        # VM tests (recommended)
#   ./scripts/run_e2e.sh device [device-id] [url]   # on a connected Android device
#
# The server must be running (Postgres-backed, see docs/DEPLOY.md) and
# ADMIN_USER/ADMIN_PASSWORD must match the credentials passed here (env
# vars, defaulting to the documented dev values):
#
#   docker compose up -d db
#   cd server && DATABASE_URL=postgresql://dietapp:<POSTGRES_PASSWORD>@localhost:5433/dietapp \
#     uvicorn app.main:app --port 8000
#   E2E_PASSWORD=testpass ./scripts/run_e2e.sh host
#
# P3b runbook — the e2e scan suite needs OFF data (it probes a REAL barcode).
# An FDC-only/app DB is empty of OFF rows, so seed the server from the
# pipeline's dedicated dev database instead (dietapp_off_dev, migrated to head
# by scripts/off/05_load.sh):
#
#   cd server && DATABASE_URL=postgresql://dietapp:<POSTGRES_PASSWORD>@localhost:5433/dietapp_off_dev \
#     ../.venv/bin/uvicorn app.main:app --port 8000
#   ./scripts/run_e2e.sh host              # then: integration + scan suites run
#
# RELEASE CHECKLIST (P3b): the e2e scan suite must run on a DEVICE before
# market launch — CI never runs it (`flutter test` skips the e2e tag by
# default; dart_test.yaml). Device side = this script's `device` mode for the
# camera journey plus the host-mode scan ladder against the OFF-seeded server.

MODE="${1:-host}"
API_DEFAULT="http://127.0.0.1:8000"
E2E_USER="${E2E_USERNAME:-admin}"
E2E_PASS="${E2E_PASSWORD:-dev-admin-password}"

cd "$(dirname "$0")/.."

check_health() {
  curl -sf "${1%/}/healthz" >/dev/null || {
    echo "Server not reachable at $1 — start it:"
    echo "  cd ../server && DATABASE_URL=postgresql://dietapp:<POSTGRES_PASSWORD>@localhost:5433/dietapp uvicorn app.main:app --port 8000"
    exit 1
  }
}

defines=(
  --dart-define=E2E_USERNAME="$E2E_USER"
  --dart-define=E2E_PASSWORD="$E2E_PASS"
)

flutter pub get

if [[ "$MODE" == "host" ]]; then
  API_URL="${2:-$API_DEFAULT}"
  echo "Host e2e — API: $API_URL as $E2E_USER"
  check_health "$API_URL"
  # --run-skipped: the e2e tag is skipped by default (see dart_test.yaml).
  # P3b: the suite set is BOTH tagged files — the original integration ladder
  # and the OFF scan ladder (e2e_scan_test.dart, seeded from dietapp_off_dev;
  # it self-skips with a note when the server carries no OFF rows).
  flutter test test/e2e_integration_test.dart test/e2e_scan_test.dart \
    --tags e2e --run-skipped \
    --dart-define=API_BASE_URL="$API_URL" \
    "${defines[@]}"
  exit 0
fi

if [[ "$MODE" == "device" ]]; then
  DEVICE="${2:-}"
  API_URL="${3:-$API_DEFAULT}"
  if [[ -z "$DEVICE" ]]; then
    DEVICE=$(flutter devices 2>/dev/null | awk '/• android|• mobile/{print $1; exit}')
  fi
  PORT="${API_URL##*:}"
  echo "Device e2e — device: $DEVICE API: $API_URL"
  check_health "$API_URL"
  adb reverse "tcp:$PORT" "tcp:$PORT" 2>/dev/null || true
  flutter test integration_test/e2e_flow_test.dart \
    -d "$DEVICE" \
    --dart-define=API_BASE_URL="$API_URL" \
    "${defines[@]}"
  exit 0
fi

echo "Unknown mode: $MODE (use host or device)"
exit 1
