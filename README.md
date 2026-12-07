# storypals

StoryPals: kids co-author illustrated books

## BookFort release checks

Run these commands from the repository root. Use a clean, unlocked test device
with no BookFort installation. The scripts leave the test app installed.

```sh
./scripts/flutter_local.sh release android emulator-5554 --build-number=5
./scripts/flutter_local.sh release ios IPHONE_UDID --build-number=5
```

Replace the device IDs and build numbers for each submission. Both commands
build with the project .env, launch BookFort, tap **Get Started**, and check
for **Meet your storyteller**. Only upload the file reported by a successful
run under `build/verified/`. A failed run leaves previous successful files
in place. No command uploads to either store.

- Android needs Python 3, the Android SDK, a running emulator and Google's
  `bundletool` CLI or Java with the standalone JAR at
  `~/.local/share/bookfort/bundletool-all.jar` or `$BUNDLETOOL_JAR`. The test installs
  locally signed device splits generated from the upload AAB.
- iOS needs Python 3, Xcode, a connected development iPhone with Developer
  Mode enabled, and signing profiles for the app and XCTest runner. The test
  re-exports the same Release archive with development signing and compares
  bundle ID, version, build number and both Runner and Flutter App binary UUIDs
  with the store IPA before installing. A simulator cannot certify an IPA.

To retest existing artifacts without rebuilding, use
`scripts/smoke_android.sh emulator-5554 build/app/outputs/bundle/release/app-release.aab`
or `scripts/smoke_ios.sh IPHONE_UDID`. For a simulator-only check, build with
`scripts/flutter_local.sh build ios --simulator --debug`, then run
`scripts/smoke_ios.sh SIMULATOR_UDID --simulator` on a booted simulator.

Plain `build` commands skip device testing. Gradle and Xcode still validate the
actual Flutter compiler settings for release builds. They require an HTTPS
`SUPABASE_URL` and a nonempty `SUPABASE_PUBLISHABLE_KEY`, and block demo
authentication bypass and disabled parental gates. These checks do not
authenticate users or verify backend availability.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.
