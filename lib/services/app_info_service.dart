import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:bookfort/services/os_version_stub.dart'
    if (dart.library.io) 'package:bookfort/services/os_version_io.dart';

class AppVersionInfo {
  const AppVersionInfo({
    required this.appName,
    required this.version,
    required this.buildNumber,
    required this.platform,
    this.osMajor = '',
  });

  final String appName;
  final String version;
  final String buildNumber;
  final String platform;

  /// Coarse OS family + major version only (e.g. `iOS 18`, `Android 15`).
  /// Never includes build numbers, kernel strings, or device identifiers.
  final String osMajor;

  String get displayVersion =>
      buildNumber.isEmpty ? 'Version $version' : 'Version $version ($buildNumber)';

  String get compactVersion =>
      buildNumber.isEmpty ? version : '$version+$buildNumber';
}

String currentPlatformLabel() {
  if (kIsWeb) return 'web';
  return switch (defaultTargetPlatform) {
    TargetPlatform.iOS => 'ios',
    TargetPlatform.android => 'android',
    TargetPlatform.macOS => 'macos',
    TargetPlatform.windows => 'windows',
    TargetPlatform.linux => 'linux',
    TargetPlatform.fuchsia => 'fuchsia',
  };
}

/// Extracts ONLY a coarse OS family + major version (e.g. `iOS 18`,
/// `Android 15`, `macOS 15`, `Web`) and strips build strings/fingerprints.
String formatCoarseOsMajor({
  required TargetPlatform platform,
  required String rawVersion,
  bool isWeb = false,
}) {
  if (isWeb) return 'Web';
  final trimmed = rawVersion.trim();
  switch (platform) {
    case TargetPlatform.iOS:
      final match =
          RegExp(r'Version\s+(\d+)', caseSensitive: false).firstMatch(trimmed) ??
          RegExp(r'^(\d+)').firstMatch(trimmed);
      return match != null ? 'iOS ${match.group(1)}' : 'iOS';
    case TargetPlatform.macOS:
      final match =
          RegExp(r'Version\s+(\d+)', caseSensitive: false).firstMatch(trimmed) ??
          RegExp(r'^(\d+)').firstMatch(trimmed);
      return match != null ? 'macOS ${match.group(1)}' : 'macOS';
    case TargetPlatform.android:
      final match =
          RegExp(r'android\s*([0-9]{1,2})\b', caseSensitive: false)
              .firstMatch(trimmed) ??
          RegExp(r'REL\s+([0-9]{1,2})\b', caseSensitive: false)
              .firstMatch(trimmed) ??
          RegExp(r'^([0-9]{1,2})(?:\.|$)').firstMatch(trimmed);
      return match != null ? 'Android ${match.group(1)}' : 'Android';
    case TargetPlatform.windows:
      return 'Windows';
    case TargetPlatform.linux:
      return 'Linux';
    case TargetPlatform.fuchsia:
      return 'Fuchsia';
  }
}

String currentCoarseOsMajor() => formatCoarseOsMajor(
  platform: defaultTargetPlatform,
  rawVersion: rawOperatingSystemVersion(),
  isWeb: kIsWeb,
);

final appVersionProvider = FutureProvider<AppVersionInfo>((ref) async {
  final platform = currentPlatformLabel();
  final osMajor = currentCoarseOsMajor();
  try {
    final info = await PackageInfo.fromPlatform();
    return AppVersionInfo(
      appName: info.appName.isEmpty ? 'BookFort' : info.appName,
      version: info.version.isEmpty ? '1.0.0' : info.version,
      buildNumber: info.buildNumber,
      platform: platform,
      osMajor: osMajor,
    );
  } catch (_) {
    return AppVersionInfo(
      appName: 'BookFort',
      version: '1.0.0',
      buildNumber: '1',
      platform: platform,
      osMajor: osMajor,
    );
  }
});
