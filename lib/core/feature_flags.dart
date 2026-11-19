/// Build-time switches. Defaults are the SAFE production values.
///
/// Offline demo / widget tests:
///   flutter run --dart-define=BYPASS_AUTH=true --dart-define=PARENTAL_GATES=false
const bool kBypassAuthAndConsent = bool.fromEnvironment('BYPASS_AUTH');
const bool kEnableParentalGates = bool.fromEnvironment(
  'PARENTAL_GATES',
  defaultValue: true,
);

/// Call the Vertex AI Edge Functions (story-helper, moderate-text,
/// character-generate, page-illustrate). Falls back to the on-device coach
/// and sketch previews when the app is not configured for Supabase.
const bool kUseLiveAi = true;
