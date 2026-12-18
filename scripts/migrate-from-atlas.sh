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
# Tolerate common paste mistakes: CR/whitespace, a `MONGODB_URI=` prefix
# copied from .env, and surrounding quotes.
ATLAS_URI="${ATLAS_URI//$'\r'/}"
ATLAS_URI="$(printf '%s' "$ATLAS_URI" | sed -E 's/^[[:space:]]+|[[:space:]]+$//g')"
ATLAS_URI="${ATLAS_URI#MONGODB_URI=}"
ATLAS_URI="${ATLAS_URI#[\"\']}"
ATLAS_URI="${ATLAS_URI%[\"\']}"
if [[ ! "$ATLAS_URI" =~ ^mongodb(\+srv)?:// ]]; then
  echo "That doesn't look like a MongoDB URI (must start with mongodb+srv:// or mongodb://)." >&2
  echo "Got: ${ATLAS_URI:0:14}... (${#ATLAS_URI} chars)" >&2
  exit 1
fi

mkdir -p backups data/mongo
docker compose up -d --wait mongo

# Run a command inside the mongo container with a URI read from stdin as $U,
# so the URI never appears on the docker command line and we don't depend on
# `docker compose exec -e` forwarding behaviour (varies across versions).
with_uri() { # $1 = URI, $2 = shell snippet using "$U" (and "$1"), $3.. = args
  local uri="$1" snippet="$2"; shift 2
  printf '%s\n' "$uri" | docker compose exec -T mongo \
    sh -c "IFS= read -r U; $snippet" sh "$@"
}
# shellcheck disable=SC2016 # $U/$1 expand inside the container, on purpose
mongosh_eval() { # $1 = URI, $2 = JS
  with_uri "$1" 'exec mongosh --quiet "$U" --eval "$1"' "$2"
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

# Fail fast on a bad URI/password/network before stopping the bot.
echo "Checking Atlas connection"
if ! mongosh_eval "$ATLAS_URI" 'db.adminCommand({ ping: 1 }).ok' >/dev/null; then
  echo "Could not connect to Atlas with that URI (check password / Atlas IP access list)." >&2
  exit 1
fi

# Stop the bot so nothing is written to Atlas mid-copy.
docker compose stop app || true

dump="backups/atlas-$(date +%Y%m%d-%H%M%S).archive.gz"
trap 'rm -f "$dump.tmp"' EXIT
echo "Dumping Atlas -> $dump"
# shellcheck disable=SC2016 # $U expands inside the container, on purpose
with_uri "$ATLAS_URI" 'exec mongodump --uri="$U" --db=bot --archive --gzip' > "$dump.tmp"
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
