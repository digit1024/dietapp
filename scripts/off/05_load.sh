#!/usr/bin/env bash
# Stage 5 orchestration: fresh dev DB dietapp_off_dev (NEVER the app DB),
# alembic head with current code, then the COPY+swap load (05_load.py).
#
#   scripts/off/05_load.sh [post|pre|both] [--recreate] [--force] [--verify-only]
#                          [--merge-existing]
#
# The order word and the flags may come in ANY arrangement (and at most one
# order word); anything else fails with words. Env from .env: uses the bundled
# dietapp-db server (127.0.0.1:5433) and only the NEW database
# dietapp_off_dev — dietapp-db/dietapp and nextcloud-db are never migrated
# or written.
#
# Flags:
#   --recreate   drop + recreate dietapp_off_dev first (fresh head (0012+), no FDC)
#   --force      reload even if import_runs shows this batch swapped
#   --verify-only  skip loading, just re-run post-load checks/probes
#   --merge-existing  P5: carry the target's fdc/custom products through the
#       swap + re-anchor recipe references (without it a non-off target is
#       REFUSED — the P1 guard; pass it for production refresh runs)
#
# "both" runs the full load twice (post order, then pre order) so the timing
# files document which index-build order wins; each run writes
# work/load_timings_<order>.json + work/load_checks_<order>.json. With
# --recreate, each order gets its OWN freshly dropped+migrated DB: the two
# measurements then start from identical state and neither swaps over (nor
# warms the cache of) the other — the clean methodology behind the P5 order
# recommendation. Without --recreate the second run swaps over the first's
# tables: fine for a reload, NOT fine for benchmarking.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PY="$DIR/.venv/bin/python"
WORK="$DIR/data/off/work"
DBNAME="${OFF_DEV_DB:-dietapp_off_dev}"
ORDER="" RECREATE=0 FORCE=0 VERIFY=0 MERGE=0
for a in "$@"; do
  case "$a" in
    --recreate) RECREATE=1 ;;
    --force) FORCE=1 ;;
    --verify-only) VERIFY=1 ;;
    --merge-existing) MERGE=1 ;;
    post|pre|both)
      [ -z "$ORDER" ] || { echo "two order words given ($ORDER and $a)"; exit 1; }
      ORDER="$a" ;;
    *) echo "unknown argument '$a' — expected post|pre|both plus any of --recreate --force --verify-only --merge-existing (any order)"
       exit 1 ;;
  esac
done
ORDER="${ORDER:-post}"
[ -x "$PY" ] || { echo "missing $PY (repo venv with psycopg)"; exit 1; }

set -a; . "$DIR/.env"; set +a
PGHOST=127.0.0.1
ADMIN_URL="postgresql://${POSTGRES_USER}:${POSTGRES_PASSWORD}@${PGHOST}:${POSTGRES_PORT:-5433}/postgres"
DEV_URL="postgresql://${POSTGRES_USER}:${POSTGRES_PASSWORD}@${PGHOST}:${POSTGRES_PORT:-5433}/${DBNAME}"
export DATABASE_URL="$DEV_URL" DB_SCHEMA="${DB_SCHEMA:-dietapp}" JWT_SECRET=unused-for-migrations
log() { echo "[$(date '+%F %T')] $*"; }

if [ "$DBNAME" = "dietapp" ]; then echo "refusing: DBNAME must not be the app DB"; exit 1; fi

provision_and_migrate() {  # $1: 1 = drop the DB first (fresh head (0012+), no FDC)
  local recreate="$1"
  "$PY" - "$ADMIN_URL" "$DBNAME" "$recreate" <<'PYEOF'
import sys
import psycopg
from psycopg import sql
admin_url, dbname, recreate = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
with psycopg.connect(admin_url, autocommit=True) as c:
    if recreate:
        c.execute(sql.SQL("DROP DATABASE IF EXISTS {} WITH (FORCE)")
                  .format(sql.Identifier(dbname)))
        print(f"dropped {dbname}")
    if not c.execute("SELECT 1 FROM pg_database WHERE datname = %s", (dbname,)).fetchone():
        c.execute(sql.SQL("CREATE DATABASE {}").format(sql.Identifier(dbname)))
        print(f"created {dbname}")
    else:
        print(f"{dbname} exists")
PYEOF
  [ $? -eq 0 ] || { log "FATAL: database provisioning failed"; exit 1; }
  if [ "$VERIFY" = "0" ]; then
    log "migrating $DBNAME to head (no FDC import)"
    ( cd "$DIR/server" && "$PY" -c "
import sys; sys.path.insert(0, '.')
from app.db import run_migrations
run_migrations()
print('MIGRATED to head')
" ) || { log "FATAL: migration failed"; exit 1; }
  fi
}

extra=""
[ "$FORCE" = "1" ] && extra="--force"
[ "$VERIFY" = "1" ] && extra="$extra --verify-only"
[ "$MERGE" = "1" ] && extra="$extra --merge-existing"
run_one() {
  local order="$1"
  log "=== load run: index-order=$order ==="
  "$PY" "$DIR/scripts/off/05_load.py" --dsn "$DEV_URL" --schema "${DB_SCHEMA:-dietapp}" \
      --work-dir "${OFF_WORK_DIR:-$WORK}" --index-order "$order" --relabel "$order" $extra
}
if [ "$ORDER" = "both" ] && [ "$RECREATE" = 1 ]; then
  # Clean both-mode methodology: one pre-drop per order, so neither run
  # swaps over the other's tables nor inherits its cache state.
  provision_and_migrate 1
  run_one post || exit 1
  provision_and_migrate 1
  run_one pre || exit 1
  rc=0
else
  provision_and_migrate "$RECREATE"
  case "$ORDER" in
    both) run_one post && run_one pre ;;
    *) run_one "$ORDER" ;;
  esac
  rc=$?
fi
log "05_load done rc=$rc (timings: work/load_timings_*.json)"
exit $rc
