#!/usr/bin/env bash
# Dump the `bot` database to ./backups and prune old dumps.
# Backups stay on the instance's boot volume (no extra paid storage).
#
# Cron example (daily 04:00):
#   0 4 * * * /path/to/CodeGrind-Bot/scripts/backup-mongo.sh >> /path/to/CodeGrind-Bot/backups/backup.log 2>&1
set -euo pipefail

KEEP_DAYS="${KEEP_DAYS:-14}"
cd "$(dirname "$0")/.."
mkdir -p backups

out="backups/bot-$(date +%Y%m%d-%H%M%S).archive.gz"
docker exec codegrind-mongo mongodump --db=bot --archive --gzip > "$out.tmp"
mv "$out.tmp" "$out"
echo "$(date -Is) wrote $out ($(du -h "$out" | cut -f1))"

find backups -name 'bot-*.archive.gz' -mtime +"$KEEP_DAYS" -delete
