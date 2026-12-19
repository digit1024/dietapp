#!/usr/bin/env bash
# P5 refresh scheduler entry: ONE chain — fetch -> slice -> normalize -> load
# (--merge-existing) -> artifacts -> scan-miss prune — for cron/systemd to run
# weekly. Everything else in scripts/off stays manual; this is the only file
# the schedule should reference.
#
#   scripts/off/run_refresh.sh [--skip-fetch] [--db NAME] [--allow-app-db]
#                              [--recreate] [--no-artifacts] [--no-prune]
#
#   --skip-fetch    slow-line days: reuse the local verified dump (00/00b are
#                   skipped; 01/02 idempotency guards then also skip whenever
#                   nothing changed — a stale work dir loads NOTHING new).
#   --db NAME       target database (default: $OFF_REFRESH_DB or
#                   dietapp_off_dev). NEVER a second Postgres: the bundled
#                   dietapp-db on .env's POSTGRES_PORT (5433).
#   --allow-app-db  REQUIRED (loud, deliberate) when --db names the APP
#                   database from .env's POSTGRES_DB — i.e. the production
#                   refresh itself. Without it the app DB is refused, so a
#                   typo cannot "refresh" the live app mid-service on a host
#                   that also dev-tests here.
#   --recreate      dev only: drop+recreate the target first (the merge then
#                   has an empty set to carry — first deploy path).
#   --no-artifacts  skip 06 (research artifacts; not needed for serving).
#   --no-prune      skip 07 (scan_misses TTL) — off by default in cron shape.
#
# Behaviour contract (all pinned by tests_fetch_behaviour-style runs):
#   * single flock lockfile (data/off/work/refresh.lock): a second schedule
#     tick EXITS 75 immediately instead of stacking a 25-minute load;
#   * every stage logs timestamped lines to stdout AND
#     data/off/work/refresh_<ts>.log (stdout kept for cron's MAILTO / systemd
#     journal capture; the log file survives);
#   * fail-fast: the FIRST failing stage names itself and its exit code and
#     the run ends with that (non-zero) code — nothing downstream runs;
#   * secret hygiene (P5 review N5/N6): NO password-bearing DSN ever appears
#     in a child command line — every DB stage connects from the standard
#     libpq environment (PGHOST/PGPORT/PGUSER/PGPASSWORD/PGDATABASE, or a
#     PGPASSFILE instead of PGPASSWORD if preferred); and the lock fd 9 is
#     closed for every spawned child (`9>&-`), so the flock can never be
#     outheld by a straggler past this script's own lifetime;
#   * disk preflight (P1 review N12): refuse with words unless ~12 GB (override
#     OFF_MIN_FREE_GB) are free on the filesystem holding the data dir —
#     7.9 GB dump + keep + ~4 GB work CSVs + artifacts is the steady state;
#   * memory note: this box runs Postgres (~3.5 GB resident) + duckdb passes
#     + a 1 GB maintenance_work_mem swap; keep refresh the ONLY heavy job in
#     the window (the flock covers pipeline-vs-pipeline; nothing covers
#     backups — schedule 00's fetch away from pg_dump).
#
# Env knobs: OFF_REFRESH_DB (target db name), OFF_ALLOW_STALE_HOURS (when set,
# 00 runs with --allow-stale N; a stalled mirror then degrades to a loud
# WARNING + stale batch instead of failing the chain), OFF_INDEX_ORDER
# (default post — the P1 clean `both` benchmark showed post is the cheaper
# swap AND the shorter total, README "both must use --recreate" record).
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$DIR/data/off/work"
PYV="$DIR/data/off/venv/bin/python"   # duckdb stages (01, 02, 06)
PYR="$DIR/.venv/bin/python"           # psycopg stages (05, 07)
log() { echo "[$(date '+%F %T')] $*"; }

SKIP_FETCH=0 RECREATE=0 ARTIFACTS=1 PRUNE=1 ALLOW_APP_DB=0 DBNAME=""
while [ $# -gt 0 ]; do
  case "$1" in
    --skip-fetch) SKIP_FETCH=1 ;;
    --db) [ $# -ge 2 ] || { echo "--db needs a value"; exit 2; }
          DBNAME="$2"; shift 2; continue ;;
    --allow-app-db) ALLOW_APP_DB=1 ;;
    --recreate) RECREATE=1 ;;
    --no-artifacts) ARTIFACTS=0 ;;
    --no-prune) PRUNE=0 ;;
    *) echo "unknown argument '$1' — see the header comment"; exit 2 ;;
  esac
  shift
done

[ -x "$PYV" ] || { log "FATAL: missing $PYV (duckdb venv — scripts/off/requirements.txt)"; exit 1; }
[ -x "$PYR" ] || { log "FATAL: missing $PYR (repo venv with psycopg)"; exit 1; }
set -a; . "$DIR/.env"; set +a
# --- N5 (P5 review): NO password-bearing DSN ever rides in a child argv --------
# Credentials go to every psycopg child through the STANDARD LIBPQ ENVIRONMENT
# only (PGHOST/PGPORT/PGUSER/PGPASSWORD + PGDATABASE switched per stage); the
# children connect with an EMPTY conninfo. /proc/<pid>/environ is
# owner-readable, `ps`/cmdline is not — verified by the run-record sweep
# (scripts/off/README, §P5 pass record).
export PGHOST=127.0.0.1
export PGPORT="${POSTGRES_PORT:-5433}"
export PGUSER="${POSTGRES_USER:?POSTGRES_USER missing from .env}"
export PGPASSWORD="${POSTGRES_PASSWORD:?POSTGRES_PASSWORD missing from .env}"
SCHEMA="${DB_SCHEMA:-dietapp}"
DBNAME="${DBNAME:-${OFF_REFRESH_DB:-dietapp_off_dev}}"
if [ "$DBNAME" = "${POSTGRES_DB:-dietapp}" ] && [ "$ALLOW_APP_DB" = "0" ]; then
  log "FATAL: '$DBNAME' is the APP database — refusing. Production refreshes" \
      "are intentional: re-run with --allow-app-db (docs/DEPLOY.md §5a runbook)."
  exit 1
fi
if [ "$DBNAME" = "${POSTGRES_DB:-dietapp}" ] && [ "$RECREATE" = "1" ]; then
  log "FATAL: --recreate against the APP database would DROP users/meals/recipes" \
      "with it. --recreate is a dev-only convenience (fresh empty target);" \
      "production refreshes always merge into the existing database."
  exit 1
fi

mkdir -p "$WORK"
# --- disk preflight (P1 review N12) --------------------------------------------
NEED_GB="${OFF_MIN_FREE_GB:-12}"
AVAIL_KB=$(df -Pk "$WORK" | awk 'NR==2 {print $4}')
if [ -z "$AVAIL_KB" ] || [ "$AVAIL_KB" -lt $((NEED_GB * 1024 * 1024)) ]; then
  log "FATAL: disk space — ${NEED_GB} GB free needed on the filesystem holding" \
      "$WORK (dump 7.9 GB + keep copy + ~4 GB work CSVs + artifacts), only" \
      "$((AVAIL_KB / 1024 / 1024)) GB available. Free space or lower" \
      "OFF_MIN_FREE_GB deliberately; nothing was run."
  exit 1
fi

# --- single lockfile -------------------------------------------------------------
# N6 (P5 review): fd 9 would be INHERITED by every child (and by the tee
# subshell below) — a child outliving the script would then also outlive its
# LOCK (the flock is held until the LAST holder closes the fd). Every command
# this script spawns therefore gets `9>&-`, so the lock can never outlive the
# refresh process itself.
exec 9>"$WORK/refresh.lock"
if ! flock -n 9; then
  log "REFRESH_BUSY: another refresh holds $WORK/refresh.lock — exiting 75"
  exit 75
fi

TS="$(date '+%Y%m%d_%H%M%S')"
LOG="$WORK/refresh_${TS}.log"
# Cron-friendly: the whole session mirrors to the log file; stdout stays stdout
# (systemd captures the journal, cron mails it only when MAILTO is set — the
# unit ships MAILTO="" so success is silent and FAILURE is the exit code).
# 9>&- on the tee substitution: the logger subshell must not hold the lock.
exec > >(9>&- tee -a "$LOG") 2>&1
log "refresh start target=$DBNAME schema=$SCHEMA skip_fetch=$SKIP_FETCH log=$LOG"
log "memory note: Postgres resident + duckdb (3 threads) + 1GB maintenance_work_mem;"
log "run this alone in its window (see scripts/off/README, OPERATOR RUNBOOK)."

rc=0
stage() {  # stage <name> <cmd...> — fail-fast, stage named, code preserved
  local name="$1"; shift
  log "=== stage ${name} start ==="
  "$@" 9>&-
  local code=$?
  if [ $code -ne 0 ]; then
    log "=== stage ${name} FAILED rc=${code} — chain aborted (see $LOG) ==="
    exit $code
  fi
  log "=== stage ${name} done ==="
}

# --- provision + migrate (mirrors 05_load.sh, minus its app-db refusal, which
# --- this script gates explicitly via --allow-app-db) ----------------------------
# N5: the admin connection comes from the libpq env with PGDATABASE=postgres
# (inline, env-only); the child argv holds NOTHING secret.
stage provision env PGDATABASE=postgres "$PYR" - "$DBNAME" "$RECREATE" <<'PYEOF'
import sys
import psycopg
from psycopg import sql
dbname, recreate = sys.argv[1], sys.argv[2] == "1"
with psycopg.connect("", autocommit=True, connect_timeout=15) as c:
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

# alembic head from the server package (same startup path the app uses; the
# DSN exists ONLY in this child's environment, never in its argv)
log "=== stage migrate start ==="
( cd "$DIR/server" && DATABASE_URL="postgresql://${PGUSER}:${PGPASSWORD}@${PGHOST}:${PGPORT}/${DBNAME}" \
    DB_SCHEMA="$SCHEMA" JWT_SECRET=unused-for-migrations "$PYR" 9>&- -c "
import sys; sys.path.insert(0, '.')
from app.db import run_migrations
run_migrations()
print('MIGRATED to head')
" )
rc=$?
if [ $rc -ne 0 ]; then log "=== stage migrate FAILED rc=$rc — chain aborted ==="; exit $rc; fi
log "=== stage migrate done ==="

FETCH_ARGS=()
[ -n "${OFF_ALLOW_STALE_HOURS:-}" ] && FETCH_ARGS=(--allow-stale "$OFF_ALLOW_STALE_HOURS")
if [ "$SKIP_FETCH" = "1" ]; then
  log "--- stages 00+00b SKIPPED (--skip-fetch): reusing the local verified dump"
else
  stage 00_fetch bash "$DIR/scripts/off/00_fetch.sh" ${FETCH_ARGS[@]+"${FETCH_ARGS[@]}"}
fi
stage 01_slice "$PYV" "$DIR/scripts/off/01_slice.py"
stage 02_normalize "$PYV" "$DIR/scripts/off/02_normalize.py"
# 05 with NO --dsn: 05_load.py connects via the inherited libpq env
# (PGDATABASE selects the target) — the argv stays secret-free (N5).
stage 05_load env PGDATABASE="$DBNAME" "$PYR" "$DIR/scripts/off/05_load.py" \
  --schema "$SCHEMA" \
  --index-order "${OFF_INDEX_ORDER:-post}" --merge-existing --relabel refresh
if [ "$ARTIFACTS" = "1" ]; then
  stage 06_artifacts "$PYV" "$DIR/scripts/off/06_artifacts.py"
else
  log "--- stage 06 skipped (--no-artifacts)"
fi
if [ "$PRUNE" = "1" ]; then
  # 07 runs against the SAME target as the load: in production the app DB is
  # the target and scan_misses lives there; a dev-box refresh prunes its own
  # copy. `--dsn -` = inherit the libpq env (secret-free argv, N5).
  # (07's own guard refuses DBs below 0007.)
  stage 07_prune env PGDATABASE="$DBNAME" bash "$DIR/scripts/off/07_prune_misses.sh" --dsn -
else
  log "--- stage 07 skipped (--no-prune)"
fi
log "REFRESH_OK target=$DBNAME log=$LOG"
exit 0
