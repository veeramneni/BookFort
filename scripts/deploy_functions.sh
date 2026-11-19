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
  VERTEX_TEXT_MODEL="gemini-3.5-flash" \
  VERTEX_IMAGE_MODEL="gemini-3.1-flash-image" \
  VERTEX_TTS_MODEL="gemini-2.5-flash-tts"

for fn in story-helper moderate-text character-generate page-illustrate page-narrate; do
  supabase functions deploy "$fn"
done

echo "All 5 StoryPals Edge Functions deployed with JWT verification enabled."
