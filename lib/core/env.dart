import 'package:storypals/core/feature_flags.dart';

/// Compile-time environment configuration loaded via:
/// `flutter run --dart-define-from-file=.env`
class AppEnv {
  static const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const supabasePublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
  );

  static bool get isConfigured =>
      supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty;

  /// True when accounts, children and books live in Supabase.
  /// False = on-device demo mode (BYPASS_AUTH) or not configured.
  static bool get remote => isConfigured && !kBypassAuthAndConsent;
}
