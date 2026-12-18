#!/usr/bin/env bash
# One-off: copy the `bot` database from MongoDB Atlas into the self-hosted
# `mongo` container. Run from the repo root on the server.
#
# Usage: ATLAS_URI='mongodb+srv://user:pass@cluster0.xxx.mongodb.net/' ./scripts/migrate-from-atlas.sh
set -euo pipefail

: "${ATLAS_URI:?Set ATLAS_URI to the Atlas connection string}"
cd "$(dirname "$0")/.."

# Stop the bot so no writes land in Atlas mid-copy.
docker compose stop app || true
docker compose up -d --wait mongo

# Keep a local copy of the Atlas dump as a safety net.
mkdir -p backups
dump="backups/atlas-$(date +%Y%m%d-%H%M%S).archive.gz"
echo "Dumping Atlas -> $dump"
docker compose exec -T mongo mongodump --uri="$ATLAS_URI" --db=bot --archive --gzip > "$dump"

echo "Restoring into local mongo"
docker compose exec -T mongo mongorestore --archive --gzip --drop < "$dump"

echo "Document counts in local mongo:"
docker compose exec -T mongo mongosh --quiet bot --eval \
  'db.getCollectionNames().forEach(c => print(c, db[c].countDocuments()))'

echo "Done. Start the bot with: docker compose up -d --build"
