#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

KEY_FILE="${STORYPALS_VERTEX_KEY:-$HOME/.config/storypals/vertex-key.json}"
if [[ ! -f "$KEY_FILE" ]]; then
  echo "Missing Vertex service account key at $KEY_FILE" >&2
  exit 1
fi

supabase secrets set \
  GCP_SERVICE_ACCOUNT_JSON="$(cat "$KEY_FILE")" \
  GCP_PROJECT="storypals-dev-514813" \
  VERTEX_LOCATION="global" \
  VERTEX_TEXT_MODEL="gemini-3.8-flash" \
  VERTEX_IMAGE_MODEL="gemini-nano-banana-3" \
  VERTEX_TTS_MODEL="gemini-3.8-flash-tts"

for fn in story-helper moderate-text character-generate page-illustrate page-narrate delete-book delete-account sync-subscription; do
  supabase functions deploy "$fn"
done

# RevenueCat webhook verifies its own shared secret header (REVENUECAT_WEBHOOK_SECRET).
supabase functions deploy revenuecat-webhook --no-verify-jwt

# Scheduled maintenance sweep verifies SUPABASE_SERVICE_ROLE_KEY or MAINTENANCE_SECRET.
supabase functions deploy storage-maintenance --no-verify-jwt

echo "All 10 BookFort Edge Functions deployed."
