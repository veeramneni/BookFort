#!/usr/bin/env bash
# Live mode: real Supabase accounts, consent, cloud-saved books, Vertex AI art.
#   scripts/run_dev.sh -d chrome   (or -d macos / an iOS simulator)
set -euo pipefail
cd "$(dirname "$0")/.."
flutter run --dart-define-from-file=.env "$@"
