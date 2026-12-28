#!/usr/bin/env bash
# Build the Diet Tracker Flutter web app and sync it into the server's static
# mount. After this, `docker compose up -d --build` (or uvicorn from server/)
# serves the app at / alongside the API at /api/v1.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/develop/flutter/bin:$PATH"

echo "==> flutter build web (release)"
# Every server serves its own policy at /privacy (server/app/legal/).
( cd app && flutter build web --release \
    --dart-define=PRIVACY_URL="${PRIVACY_URL:-/privacy}" )

echo "==> sync build/web -> server/static"
# --exclude=.gitkeep: the tracked placeholder must survive --delete, or a fresh
# clone would have no server/static/ for the Dockerfile to COPY (STACK.md §9).
rsync -a --delete --exclude=.gitkeep app/build/web/ server/static/
echo "done. $(find server/static -maxdepth 1 -name '*.js' -o -maxdepth 1 -name 'index.html' | wc -l) top-level assets."
