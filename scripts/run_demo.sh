#!/usr/bin/env bash
# Offline demo: on-device data, sample book, no AI calls, no parental gate.
set -euo pipefail
cd "$(dirname "$0")/.."
flutter run --dart-define=BYPASS_AUTH=true --dart-define=PARENTAL_GATES=false "$@"
