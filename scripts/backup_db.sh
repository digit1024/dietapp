#!/usr/bin/env bash
# Dump one schema of a Postgres that runs in a container, and delete dumps that
# have reached their retention age. For a daily timer; see docs/PLAY_DEPLOY.md.
#
#   scripts/backup_db.sh --container nextcloud-db --db dietapp --schema dietapp \
#     --dir /srv/dietapp-backups [--keep-days 14]
#
# No password is needed or printed: pg_dump runs inside the container as its own
# POSTGRES_USER over the local socket. The dumps contain health data, so the
# directory and files are readable by their owner only.
set -euo pipefail
umask 077

CONTAINER="" DB="" SCHEMA="" DIR="" KEEP_DAYS=14
die() { echo "backup_db: $*" >&2; exit 1; }
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || die "$1 needs a value"
  case "$1" in
    --container) CONTAINER="$2" ;;
    --db) DB="$2" ;;
    --schema) SCHEMA="$2" ;;
    --dir) DIR="$2" ;;
    --keep-days) KEEP_DAYS="$2" ;;
    *) die "unknown argument '$1'" ;;
  esac
  shift 2
done
[ -n "$CONTAINER" ] && [ -n "$DB" ] && [ -n "$SCHEMA" ] && [ -n "$DIR" ] ||
  die "--container, --db, --schema and --dir are required"
[[ "$KEEP_DAYS" =~ ^[1-9][0-9]*$ ]] || die "--keep-days must be a positive integer"

mkdir -p "$DIR"
chmod 700 "$DIR"

# Expire first: the promise to delete old copies must hold even if today's dump
# fails. Only this script's own files are touched.
find "$DIR" -maxdepth 1 -type f \( -name 'dietapp-*.dump' -o -name 'dietapp-*.partial' \) \
  -mmin "+$((KEEP_DAYS * 1440 - 60))" -print -delete

out="$DIR/dietapp-$(date +%Y%m%dT%H%M%S)"
trap 'rm -f "$out.partial"' EXIT
docker exec "$CONTAINER" sh -c \
  'exec pg_dump -U "$POSTGRES_USER" -Fc -n "$2" -d "$1"' sh "$DB" "$SCHEMA" > "$out.partial"
# A dump that cannot be listed cannot be restored.
docker exec -i "$CONTAINER" pg_restore --list < "$out.partial" > /dev/null ||
  die "the dump is not readable"
mv "$out.partial" "$out.dump"
echo "$out.dump ($(du -h "$out.dump" | cut -f1))"
