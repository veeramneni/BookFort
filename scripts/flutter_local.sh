#!/usr/bin/env bash
# Run or build BookFort with the project root's .env.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo 'Usage: scripts/flutter_local.sh [run] [options]
       scripts/flutter_local.sh build <target> [options]
       scripts/flutter_local.sh release <android|ios> <device-id> [options]

Examples:
  scripts/flutter_local.sh -d chrome
  scripts/flutter_local.sh run --release -d DEVICE_ID
  scripts/flutter_local.sh build appbundle --release --build-number=5
  scripts/flutter_local.sh build ipa --release
  scripts/flutter_local.sh release android emulator-5554 --build-number=5
  scripts/flutter_local.sh release ios IPHONE_UDID --build-number=5'
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  run) shift; command=(run) ;;
  release)
    [[ -n "${3:-}" && "$3" != -* ]] || { usage >&2; exit 2; }
    platform=$2
    device=$3
    shift 3
    case "$platform" in
      android) target=appbundle ;;
      ios) target=ipa ;;
      *) usage >&2; exit 2 ;;
    esac
    for arg in "$@"; do
      case "$arg" in
        --build-number=?*|--build-name=?*) ;;
        *) echo 'Release accepts --build-number=N and --build-name=VERSION.' >&2; exit 2 ;;
      esac
    done
    scripts/flutter_local.sh build "$target" --release "$@"
    if [[ "$platform" == android ]]; then
      exec scripts/smoke_android.sh "$device" build/app/outputs/bundle/release/app-release.aab
    fi
    exec scripts/smoke_ios.sh "$device"
    ;;
  build)
    if [[ -z "${2:-}" || "$2" == -* ]]; then
      usage >&2
      exit 2
    fi
    command=(build "$2")
    shift 2
    ;;
  ''|-*) command=(run) ;;
  *) usage >&2; exit 2 ;;
esac

if [[ ! -r .env ]]; then
  echo 'Missing or unreadable .env in the BookFort project root.' >&2
  exit 1
fi

# Check the last assignment for each required key without executing .env.
for key in SUPABASE_URL SUPABASE_PUBLISHABLE_KEY; do
  if ! awk -F= -v key="$key" '
    $1 ~ "^[[:space:]]*" key "[[:space:]]*$" {
      sub(/^[^=]*=/, "")
      sub(/[[:space:]]*#.*/, "")
      present = /[^[:space:]"\047]/
    }
    END { exit !present }
  ' .env; then
    echo "Missing or empty $key in .env." >&2
    exit 1
  fi
done

exec flutter "${command[@]}" --dart-define-from-file=.env "$@"
