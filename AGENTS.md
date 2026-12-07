# BookFort Agent Guidelines

Project-level engineering rules and pre-handoff verification checklist for BookFort (Flutter + Supabase + Vertex AI).

## Verification Commands

Always run both before handing off code changes:

```bash
flutter analyze
./scripts/test.sh
```

Note: `./scripts/test.sh` runs `flutter test --dart-define=BYPASS_AUTH=true --dart-define=PARENTAL_GATES=false`. Do not run bare `flutter test` without those defines when evaluating full suite pass/fail.

## Flutter Widget & State Machine Safety

1. **Never notify parents synchronously during build/update:**
   - Do not invoke parent callbacks (`onPageChanged`, `onChanged`, `notifyListeners`, etc.) synchronously inside `initState`, `didUpdateWidget`, or `build`.
   - Clamp internal state immediately for the current frame, then defer parent notifications to a deduplicated `WidgetsBinding.instance.addPostFrameCallback` (checking `mounted` and ensuring no newer commit superseded it).
2. **Validate all animation/drag endpoints on dynamic list changes:**
   - Whenever `itemCount` or backing lists shrink in `didUpdateWidget`, validate **every** stored index (`current`, `committed`, `from`, `to`, drag targets), not just the resting index. Cancel in-flight drags/animations whose endpoints disappeared before `build` runs.
3. **Separate manual gesture state from animation status listeners:**
   - Never let an `AnimationController` status listener (`completed` / `dismissed`) finalize or clear an active drag while the pointer is still down (e.g., when a full-width drag reaches `1.0`). Commit through one shared path for swipes, programmatic turns, and jumps.
4. **Keep primary controls outside scrollable content:**
   - Place primary actions (replay, navigation, save/publish, toggles) in fixed chrome rather than inside scrollable story text so they remain visible and tappable without scrolling on short phones (`390×600`) and the default test viewport (`800×600`).
   - Avoid interpolating between incompatible `BoxDecoration` shapes (e.g., `BoxShape.circle` vs. `BorderRadius.circular(999)`) inside `AnimatedContainer` across responsive width breakpoints.
5. **Respect Reduce Motion & avoid per-frame widget rebuilds:**
   - Check `MediaQuery.disableAnimationsOf(context)` and provide a gentle fade/instant fallback for 3D or large motion transitions.
   - Build animated child subtrees once per transition (wrapped in `RepaintBoundary` where appropriate) outside `AnimatedBuilder.builder` so frames only update transforms/opacities.

## Async, Audio & Network Concurrency

1. **Recheck cancellation tokens after every `await` and in every `catch`:**
   - After any `await` (including inside `on PlatformException` / `catch` fallback branches), recheck the request/generation token before starting fallback work or mutating shared state (`isPlaying`, active IDs, loading flags).
2. **Share one in-flight request per key:**
   - Register cloud/network requests (e.g., TTS prefetch and playback, URL refreshes) in a single shared in-flight map keyed by logical request identity so concurrent callers or rapid retries join the existing `Future` instead of issuing duplicate backend calls.
3. **Align side effects with lifecycle phases:**
   - Stop old page effects immediately when a turn starts (`onPageChanged`), and start new page effects only once the page settles (`onPageSettled`).
   - When toggling a mode ON mid-transition (e.g., enabling Read Aloud mid-turn), arm the mode and let the settled callback trigger playback once instead of firing immediately and again on settle.

## Database & Migrations

- Author all SQL/DDL changes as versioned files under `supabase/migrations/` (`<timestamp>_<description>.sql`).
- Exception for BookFort: `supabase db push` may be run to apply versioned migrations under `supabase/migrations/` (avoid ad-hoc DDL via `execute_sql`).

## Pre-Handoff Adversarial Checklist

Before considering stateful UI or async work done, audit the **state × event** matrix and cover it with tests:

- **Boundaries:** `0%` and `100%` (full-width) drags, empty/blank pages, `itemCount` shrinking while resting or mid-swipe, long text on short viewports (`390×600` and `800×600`), and iPad landscape (`1024×768`).
- **Interleavings:** toggling controls mid-turn, rapid double-taps mid-animation, `stop()` or page change while an async native/network call is pending and later throws, concurrent prefetch + playback/replay.
- **Consistency across surfaces:** when updating reader behavior in `BookReaderScreen`, check whether `SampleBookPreviewSheet` needs the matching fix.
