#!/usr/bin/env bash
# Stage 7 ops (P2 slice): prune the N2 scan-miss log past its retention.
#
#   scripts/off/07_prune_misses.sh [--days N] [--dsn URL|-]
#
# N2 contract (plan §2): scan_misses rows are kept 90 days, aggregated for
# admins only, never user-visible — so the TTL is an OPS job, not request-path
# code. This script is cron-ready (P5 schedules it; P2 only ships it); a
# single DELETE is atomic and idempotent, the age range scan uses
# ix_scan_misses_created_at (0007), and every run logs its count. An empty
# table is a logged no-op.
#
# Default target: the app DB per .env (where the miss log lives once the
# product serves OFF data), exactly the DSN shape 05_load.sh builds from the
# bundled dietapp-db. --dsn overrides for a dev instance; `--dsn -` means
# "connect from the INHERITED libpq environment" (PG* vars — what
# run_refresh.sh uses). P5 review N5: the DSN travels to the python worker
# via the DIETAPP_PRUNE_DSN ENVIRONMENT variable, never argv, so a
# password-bearing URL never appears in `ps` output.
# Run it ONLY against a database whose schema is at 0007+.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PY="$DIR/.venv/bin/python"
DAYS=90
DSN=""
while [ $# -gt 0 ]; do
  case "$1" in
    --days)
      if [ $# -lt 2 ]; then echo "--days needs a value"; exit 1; fi
      DAYS="$2"; shift 2 ;;
    --dsn)
      if [ $# -lt 2 ]; then echo "--dsn needs a value"; exit 1; fi
      DSN="$2"; shift 2 ;;
    *) echo "unknown argument '$1' — expected --days N | --dsn URL|-"; exit 1 ;;
  esac
done
if ! [[ "$DAYS" =~ ^[1-9][0-9]*$ ]]; then
  echo "--days must be a positive integer, got '$DAYS'"; exit 1
fi
[ -x "$PY" ] || { echo "missing $PY (repo venv with psycopg)"; exit 1; }
log() { echo "[$(date '+%F %T')] $*"; }

if [ -z "$DSN" ]; then
  set -a; . "$DIR/.env"; set +a
  DSN="postgresql://${POSTGRES_USER}:${POSTGRES_PASSWORD}@127.0.0.1:${POSTGRES_PORT:-5433}/${OFF_DB:-dietapp}"
fi

# N5: environment, not argv ("-" = inherit the libpq env as-is).
DIETAPP_PRUNE_DSN="$DSN" "$PY" - "${DB_SCHEMA:-dietapp}" "$DAYS" <<'PYEOF'
import os
import re
import sys
import time

import psycopg

dsn, schema, days = os.environ.get("DIETAPP_PRUNE_DSN", "-"), sys.argv[1], int(sys.argv[2])
if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", schema):
    sys.exit(f"refusing: {schema!r} is not a plain SQL identifier")
try:
    # connect_timeout: a cron run must exit with a word, not hang on a dead
    # host until the next schedule stacks up.
    with psycopg.connect("" if dsn == "-" else dsn, connect_timeout=15) as conn:
        total = conn.execute(f'SELECT count(*) FROM "{schema}".scan_misses').fetchone()[0]
        t0 = time.perf_counter()
        # days is digits-validated above and the schema is a checked identifier;
        # everything else stays a bound parameter.
        deleted = conn.execute(
            f'DELETE FROM "{schema}".scan_misses WHERE created_at < now() - (%s || \' days\')::interval',
            (days,),
        ).rowcount
        conn.commit()
        dt = (time.perf_counter() - t0) * 1000
except psycopg.Error as exc:
    # Ops script, often on cron: a traceless one-line verdict (non-zero exit),
    # never a raw traceback with libpq detail noise in the mail.
    sys.exit(f"scan_misses prune FAILED: cannot reach the database: {exc}")
print(
    f"scan_misses prune: {deleted} of {total} rows older than {days}d deleted"
    f" ({dt:.1f}ms)"
)
PYEOF
rc=$?
log "07_prune_misses rc=$rc"
exit $rc
