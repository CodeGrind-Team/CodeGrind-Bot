#!/usr/bin/env bash
# Dump the `bot` database to ./backups and prune dumps older than KEEP_DAYS.
# Backups stay on the instance's boot volume (no extra paid storage).
#
# Cron example (daily 04:00):
#   0 4 * * * /path/to/CodeGrind-Bot/scripts/backup-mongo.sh >> /path/to/CodeGrind-Bot/backups/backup.log 2>&1
#
# Restore:
#   docker exec -i codegrind-mongo mongorestore --archive --gzip --drop < backups/bot-YYYYMMDD-HHMMSS.archive.gz
set -euo pipefail
umask 077 # dumps contain user data: owner-only access

KEEP_DAYS="${KEEP_DAYS:-14}"
if ! [[ "$KEEP_DAYS" =~ ^[0-9]+$ ]]; then
  echo "KEEP_DAYS must be a non-negative integer, got '$KEEP_DAYS'" >&2
  exit 1
fi

cd "$(dirname "$0")/.."
mkdir -p backups

# Never run two backups at once (e.g. a slow run overlapping the next cron).
exec 9> backups/.backup.lock
if ! flock -n 9; then
  echo "$(date -Is) another backup is already running, skipping" >&2
  exit 1
fi

out="backups/bot-$(date +%Y%m%d-%H%M%S).archive.gz"
tmp="$out.tmp"
trap 'rm -f "$tmp"' EXIT

docker exec codegrind-mongo mongodump --quiet --db=bot --archive --gzip > "$tmp"

if [[ ! -s "$tmp" ]]; then
  echo "$(date -Is) mongodump produced an empty file, aborting" >&2
  exit 1
fi

mv "$tmp" "$out"
echo "$(date -Is) wrote $out ($(du -h "$out" | cut -f1))"

# Only prune after a successful dump, so a broken backup job never deletes
# the last good backups.
find backups -maxdepth 1 -name 'bot-*.archive.gz' -mtime +"$KEEP_DAYS" -delete
