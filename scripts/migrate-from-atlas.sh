#!/usr/bin/env bash
# One-off: copy the `bot` database from MongoDB Atlas into the self-hosted
# `mongo` container, then verify document counts match. Run on the server.
#
# Usage: ./scripts/migrate-from-atlas.sh
#   Prompts for the Atlas connection string (kept out of shell history).
#   Alternatively set ATLAS_URI in the environment.
#   Refuses to overwrite a non-empty local database unless FORCE=1.
set -euo pipefail
umask 077 # dumps contain user data: owner-only access

cd "$(dirname "$0")/.."

if [[ -z "${ATLAS_URI:-}" ]]; then
  read -rsp "Atlas connection string (mongodb+srv://...): " ATLAS_URI
  echo
fi
[[ -n "$ATLAS_URI" ]] || { echo "No connection string given" >&2; exit 1; }
export ATLAS_URI

mkdir -p backups data/mongo
docker compose up -d --wait mongo

# Run mongosh JS against a URI inside the mongo container. `-e NAME` (no
# value) forwards the variable from this environment, so the URI never
# appears on the docker command line.
mongosh_eval() { # $1 = URI, $2 = JS
  URI="$1" JS="$2" docker compose exec -T -e URI -e JS mongo \
    sh -c 'mongosh --quiet "$URI" --eval "$JS"'
}
LOCAL_URI="mongodb://localhost:27017/"
COUNTS_JS='const d = db.getSiblingDB("bot");
d.getCollectionNames().sort().forEach(c => print(c + " " + d.getCollection(c).countDocuments({})));'

# Guard against clobbering live local data with a stale Atlas copy.
local_collections=$(mongosh_eval "$LOCAL_URI" 'print(db.getSiblingDB("bot").getCollectionNames().length)')
if [[ "$local_collections" != "0" && "${FORCE:-0}" != "1" ]]; then
  echo "Local 'bot' database already has data. Re-run with FORCE=1 to overwrite it." >&2
  exit 1
fi

# Stop the bot so nothing is written to Atlas mid-copy.
docker compose stop app || true

dump="backups/atlas-$(date +%Y%m%d-%H%M%S).archive.gz"
trap 'rm -f "$dump.tmp"' EXIT
echo "Dumping Atlas -> $dump"
docker compose exec -T -e ATLAS_URI mongo \
  sh -c 'mongodump --uri="$ATLAS_URI" --db=bot --archive --gzip' > "$dump.tmp"
[[ -s "$dump.tmp" ]] || { echo "Atlas dump is empty, aborting" >&2; exit 1; }
mv "$dump.tmp" "$dump"

echo "Restoring into local mongo"
docker compose exec -T mongo \
  mongorestore --archive --gzip --drop --nsInclude='bot.*' < "$dump"

echo "Verifying document counts (collection atlas local)"
atlas_counts=$(mongosh_eval "$ATLAS_URI" "$COUNTS_JS")
local_counts=$(mongosh_eval "$LOCAL_URI" "$COUNTS_JS")
LC_ALL=C join <(echo "$atlas_counts") <(echo "$local_counts") | column -t
if [[ "$atlas_counts" != "$local_counts" ]]; then
  echo "MISMATCH between Atlas and local counts. Not starting the bot." >&2
  exit 1
fi

echo "Counts match. Start the bot with: docker compose up -d --build"
