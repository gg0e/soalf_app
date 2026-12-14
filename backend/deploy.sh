#!/usr/bin/env bash
# Deploys the Soalef backend (rules, indexes, functions) from Google Cloud Shell.
#   bash deploy.sh test     → App Check off, for test builds installed outside the App Store
#   bash deploy.sh release  → App Check enforced (required before publishing)
set -euo pipefail
cd "$(dirname "$0")"
MODE="${1:-test}"
PROJECT="$(python3 -c 'import json;print(json.load(open(".firebaserc"))["projects"]["default"])')"
FB="npx -y firebase-tools@latest"

echo "▶ Project: $PROJECT  mode: $MODE"
gcloud config set project "$PROJECT" >/dev/null
gcloud services enable vision.googleapis.com secretmanager.googleapis.com cloudfunctions.googleapis.com \
  cloudbuild.googleapis.com artifactregistry.googleapis.com run.googleapis.com eventarc.googleapis.com \
  pubsub.googleapis.com cloudscheduler.googleapis.com firebaseappcheck.googleapis.com --project "$PROJECT"

# Optional keys: until the real ones are set, calls use STUN only and ring by notification.
for s in CLOUDFLARE_TURN_KEY_ID CLOUDFLARE_TURN_API_TOKEN APNS_KEY_ID APNS_TEAM_ID APNS_AUTH_KEY; do
  gcloud secrets describe "$s" --project "$PROJECT" >/dev/null 2>&1 \
    || printf unset | gcloud secrets create "$s" --data-file=- --project "$PROJECT" >/dev/null
done

if [ "$MODE" = release ]; then echo "APP_CHECK=on" > "functions/.env.$PROJECT"; else echo "APP_CHECK=off" > "functions/.env.$PROJECT"; fi

bash scripts/fetch-apple-certs.sh
(cd functions && npm ci --no-audit --no-fund)

$FB deploy --project "$PROJECT" --only firestore,storage,functions --force --non-interactive
echo "✅ Deployed ($MODE)"
