#!/usr/bin/env bash
# Runs the Flutter tests in offline-demo mode (no Supabase, no parental gates).
set -euo pipefail
cd "$(dirname "$0")/.."
flutter test --dart-define=BYPASS_AUTH=true --dart-define=PARENTAL_GATES=false "$@"
