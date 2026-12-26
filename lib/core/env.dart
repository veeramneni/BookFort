import 'package:bookfort/core/feature_flags.dart';

/// Compile-time environment configuration loaded via:
/// `flutter run --dart-define-from-file=.env`
class AppEnv {
  static const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const supabasePublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
  );

  /// Optional RevenueCat public SDK keys (per store).
  static const revenueCatAppleApiKey = String.fromEnvironment(
    'REVENUECAT_APPLE_API_KEY',
  );
  static const revenueCatGoogleApiKey = String.fromEnvironment(
    'REVENUECAT_GOOGLE_API_KEY',
  );
  static const revenueCatEntitlementId = String.fromEnvironment(
    'REVENUECAT_ENTITLEMENT_ID',
    defaultValue: 'pro',
  );

  /// Optional numeric Apple App Store ID (e.g. `6741234567`) used by Settings'
  /// "Rate BookFort" button to open the App Store review page directly.
  /// Native in-app review prompts (`requestReview`) do not require this.
  static const appleAppStoreId = String.fromEnvironment('APPLE_APP_STORE_ID');

  static bool get isConfigured =>
      supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty;

  /// True when accounts, children and books live in Supabase.
  /// False = on-device demo mode (BYPASS_AUTH) or not configured.
  static bool get remote => isConfigured && !kBypassAuthAndConsent;
}

/// Canonical external URLs used across Settings and subscription disclosures.
abstract final class AppLinks {
  static final termsOfService = Uri.parse('https://bookfort.app/terms');
  static final privacyPolicy = Uri.parse('https://bookfort.app/privacy');
  static final accountDeletion = privacyPolicy.replace(
    fragment: 'your-choices',
  );
  static final appleManageSubscriptions = Uri.parse(
    'https://apps.apple.com/account/subscriptions',
  );
  static final googleManageSubscriptions = Uri.parse(
    'https://play.google.com/store/account/subscriptions',
  );
}
