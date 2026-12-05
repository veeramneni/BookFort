import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

class AppVersionInfo {
  const AppVersionInfo({
    required this.appName,
    required this.version,
    required this.buildNumber,
    required this.platform,
  });

  final String appName;
  final String version;
  final String buildNumber;
  final String platform;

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

final appVersionProvider = FutureProvider<AppVersionInfo>((ref) async {
  final platform = currentPlatformLabel();
  try {
    final info = await PackageInfo.fromPlatform();
    return AppVersionInfo(
      appName: info.appName.isEmpty ? 'BookFort' : info.appName,
      version: info.version.isEmpty ? '1.0.0' : info.version,
      buildNumber: info.buildNumber,
      platform: platform,
    );
  } catch (_) {
    return AppVersionInfo(
      appName: 'BookFort',
      version: '1.0.0',
      buildNumber: '1',
      platform: platform,
    );
  }
});
