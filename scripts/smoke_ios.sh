#!/usr/bin/env bash
# Use a dedicated device with no existing BookFort installation.
set -euo pipefail
cd "$(dirname "$0")/.."
device=${1:?Usage: smoke_ios.sh UDID [--simulator]}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

case "${2:-}" in
  --simulator)
    platform="iOS Simulator"
    if xcrun simctl get_app_container "$device" app.bookfort >/dev/null 2>&1; then
      echo 'Use a clean simulator. BookFort is already installed.' >&2
      exit 1
    fi
    xcrun simctl install "$device" build/ios/iphonesimulator/Runner.app
    ;;
  '')
    platform=iOS
    cp build/ios/ipa/bookfort.ipa "$tmp/store.ipa"
    unzip -q "$tmp/store.ipa" 'Payload/Runner.app/*' -d "$tmp/store"
    # App Store signing cannot be used for a local install. Re-export the
    # Release archive with development signing, without recompiling the app.
    plutil -create xml1 "$tmp/options.plist"
    plutil -insert method -string debugging "$tmp/options.plist"
    plutil -insert manageAppVersionAndBuildNumber -bool NO "$tmp/options.plist"
    xcodebuild -exportArchive -archivePath build/ios/archive/Runner.xcarchive \
      -exportOptionsPlist "$tmp/options.plist" -exportPath "$tmp/export"
    unzip -q "$tmp"/export/*.ipa 'Payload/Runner.app/*' -d "$tmp/test"
    app="$tmp/test/Payload/Runner.app"
    store="$tmp/store/Payload/Runner.app"
    for key in CFBundleIdentifier CFBundleShortVersionString CFBundleVersion; do
      expected=$(plutil -extract "$key" raw "$store/Info.plist")
      actual=$(plutil -extract "$key" raw "$app/Info.plist")
      [[ "$expected" == "$actual" ]] || { echo "Mismatch: $key" >&2; exit 1; }
    done
    for binary in Runner Frameworks/App.framework/App; do
      expected=$(xcrun dwarfdump --uuid "$store/$binary" | awk '/^UUID:/ {print $2}')
      actual=$(xcrun dwarfdump --uuid "$app/$binary" | awk '/^UUID:/ {print $2}')
      [[ -n "$expected" && "$expected" == "$actual" ]] || {
        echo "Release binaries differ: $binary" >&2
        exit 1
      }
    done
    xcrun devicectl device info apps --device "$device" --bundle-id app.bookfort \
      --json-output "$tmp/apps.json"
    python3 - "$tmp/apps.json" <<'PY'
import json, sys
with open(sys.argv[1]) as stream:
    apps = json.load(stream)['result']['apps']
if apps:
    sys.exit('Use a clean iPhone. BookFort is already installed.')
PY
    xcrun devicectl device install app --device "$device" "$app"
    ;;
  *) echo 'Expected a device UDID and optional --simulator' >&2; exit 2 ;;
esac

# Independent XCTest target launches the installed app by bundle ID.
xcodebuild -project ios/ReleaseSmoke/ReleaseSmoke.xcodeproj -scheme ReleaseSmoke \
  -destination "platform=$platform,id=$device" -parallel-testing-enabled NO \
  -only-testing:ReleaseSmoke/WelcomeTests/testWelcome \
  -derivedDataPath "$tmp/derived" test | tee "$tmp/result.log"
grep -q 'Executed 1 test, with 0 failures' "$tmp/result.log" || {
  echo 'Welcome test did not run successfully.' >&2
  exit 1
}
if [[ "$platform" == iOS ]]; then
  mkdir -p build/verified
  mv "$tmp/store.ipa" build/verified/bookfort.ipa
  echo 'Welcome and onboarding passed: build/verified/bookfort.ipa'
else
  echo 'Simulator check only. No release IPA verified.'
fi
