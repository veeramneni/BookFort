import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/features/family/family_providers.dart';

/// Well-known keys stored in `public.app_config`.
/// New app-level settings or tier-scoped limits can be added to `public.app_config`
/// on the backend and read via [AppConfig.intValue], [AppConfig.boolValue],
/// [AppConfig.stringValue], or [AppConfig.rawValue] without a schema change.
abstract final class AppConfigKeys {
  static const maxMainPagesPerBook = 'max_main_pages_per_book';
  static const monthlyImageLimit = 'monthly_image_limit';
}

/// Snapshot of public app-level configuration resolved for the signed-in parent's
/// active subscription tier (`'free'` vs `'pro'` / BookFort Plus).
class AppConfig {
  const AppConfig({
    this.planTier = 'free',
    this.isPro = false,
    this.values = const {},
    this.tiers = const {},
    this.isLoadedFromServer = false,
  });

  /// Safe offline / pre-migration fallbacks only used when the backend config
  /// has not been fetched yet or in on-device demo mode.
  static const int fallbackFreeMaxMainPages = 16;
  static const int fallbackProMaxMainPages = 32;
  static const int fallbackFreeMonthlyImageLimit = 15;
  static const int fallbackProMonthlyImageLimit = 100;

  static const AppConfig defaults = AppConfig(
    planTier: 'free',
    isPro: false,
    values: {
      AppConfigKeys.maxMainPagesPerBook: fallbackFreeMaxMainPages,
      AppConfigKeys.monthlyImageLimit: fallbackFreeMonthlyImageLimit,
    },
    tiers: {
      'default': {
        AppConfigKeys.maxMainPagesPerBook: fallbackFreeMaxMainPages,
        AppConfigKeys.monthlyImageLimit: fallbackFreeMonthlyImageLimit,
      },
      'free': {
        AppConfigKeys.maxMainPagesPerBook: fallbackFreeMaxMainPages,
        AppConfigKeys.monthlyImageLimit: fallbackFreeMonthlyImageLimit,
      },
      'pro': {
        AppConfigKeys.maxMainPagesPerBook: fallbackProMaxMainPages,
        AppConfigKeys.monthlyImageLimit: fallbackProMonthlyImageLimit,
      },
    },
    isLoadedFromServer: false,
  );

  final String planTier;
  final bool isPro;

  /// Resolved public config values for [planTier] (falling back to `'default'`).
  final Map<String, dynamic> values;

  /// Per-tier public config maps (`'default'`, `'free'`, `'pro'`).
  final Map<String, Map<String, dynamic>> tiers;

  final bool isLoadedFromServer;

  bool hasKey(String key) => values.containsKey(key);

  dynamic rawValue(String key) => values[key];

  /// Reads an integer setting for the active tier.
  /// Preserves explicit JSON `null` as Dart `null` (e.g., unlimited), and falls
  /// back to [fallback] only when the key is missing or not a whole number.
  int? intValue(String key, {int? fallback}) =>
      _parseIntFromMap(values, key, fallback: fallback);

  /// Reads an integer setting for a specific tier (`'free'`, `'pro'`, `'default'`),
  /// falling back to `'default'` and then [fallback].
  int? intValueForTier(String key, String tier, {int? fallback}) {
    final tierMap = tiers[tier];
    if (tierMap != null && tierMap.containsKey(key)) {
      return _parseIntFromMap(tierMap, key, fallback: fallback);
    }
    final defaultMap = tiers['default'];
    if (defaultMap != null && defaultMap.containsKey(key)) {
      return _parseIntFromMap(defaultMap, key, fallback: fallback);
    }
    return fallback;
  }

  bool boolValue(String key, {bool fallback = false}) =>
      _parseBoolFromMap(values, key, fallback: fallback);

  bool boolValueForTier(String key, String tier, {bool fallback = false}) {
    final tierMap = tiers[tier];
    if (tierMap != null && tierMap.containsKey(key)) {
      return _parseBoolFromMap(tierMap, key, fallback: fallback);
    }
    final defaultMap = tiers['default'];
    if (defaultMap != null && defaultMap.containsKey(key)) {
      return _parseBoolFromMap(defaultMap, key, fallback: fallback);
    }
    return fallback;
  }

  String? stringValue(String key, {String? fallback}) =>
      _parseStringFromMap(values, key, fallback: fallback);

  String? stringValueForTier(String key, String tier, {String? fallback}) {
    final tierMap = tiers[tier];
    if (tierMap != null && tierMap.containsKey(key)) {
      return _parseStringFromMap(tierMap, key, fallback: fallback);
    }
    final defaultMap = tiers['default'];
    if (defaultMap != null && defaultMap.containsKey(key)) {
      return _parseStringFromMap(defaultMap, key, fallback: fallback);
    }
    return fallback;
  }

  /// Maximum main story pages per book for the active plan tier.
  /// Returns `null` when configured as unlimited (`JSON null` in `app_config`).
  int? get maxMainPagesPerBook {
    final fallback = isPro ? fallbackProMaxMainPages : fallbackFreeMaxMainPages;
    final configured = intValue(
      AppConfigKeys.maxMainPagesPerBook,
      fallback: fallback,
    );
    if (configured == null) return null;
    return configured < 1 ? 1 : configured;
  }

  int? get freeMaxMainPagesPerBook {
    final configured = intValueForTier(
      AppConfigKeys.maxMainPagesPerBook,
      'free',
      fallback: fallbackFreeMaxMainPages,
    );
    if (configured == null) return null;
    return configured < 1 ? 1 : configured;
  }

  int? get proMaxMainPagesPerBook {
    final configured = intValueForTier(
      AppConfigKeys.maxMainPagesPerBook,
      'pro',
      fallback: fallbackProMaxMainPages,
    );
    if (configured == null) return null;
    return configured < 1 ? 1 : configured;
  }

  int get monthlyImageLimit {
    final fallback = isPro
        ? fallbackProMonthlyImageLimit
        : fallbackFreeMonthlyImageLimit;
    final configured = intValue(
      AppConfigKeys.monthlyImageLimit,
      fallback: fallback,
    );
    return (configured != null && configured > 0) ? configured : fallback;
  }

  int get freeMonthlyImageLimit {
    final configured = intValueForTier(
      AppConfigKeys.monthlyImageLimit,
      'free',
      fallback: fallbackFreeMonthlyImageLimit,
    );
    return (configured != null && configured > 0)
        ? configured
        : fallbackFreeMonthlyImageLimit;
  }

  int get proMonthlyImageLimit {
    final configured = intValueForTier(
      AppConfigKeys.monthlyImageLimit,
      'pro',
      fallback: fallbackProMonthlyImageLimit,
    );
    return (configured != null && configured > 0)
        ? configured
        : fallbackProMonthlyImageLimit;
  }

  static int? _parseIntFromMap(
    Map<String, dynamic> map,
    String key, {
    int? fallback,
  }) {
    if (!map.containsKey(key)) return fallback;
    final raw = map[key];
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num && raw == raw.truncateToDouble()) return raw.toInt();
    return fallback;
  }

  static bool _parseBoolFromMap(
    Map<String, dynamic> map,
    String key, {
    required bool fallback,
  }) {
    if (!map.containsKey(key)) return fallback;
    final raw = map[key];
    if (raw is bool) return raw;
    return fallback;
  }

  static String? _parseStringFromMap(
    Map<String, dynamic> map,
    String key, {
    String? fallback,
  }) {
    if (!map.containsKey(key)) return fallback;
    final raw = map[key];
    if (raw == null) return null;
    if (raw is String) return raw;
    return fallback;
  }

  static Map<String, dynamic> _asStringMap(Object? raw) {
    if (raw is Map<String, dynamic>) return Map<String, dynamic>.from(raw);
    if (raw is Map) {
      return {
        for (final entry in raw.entries) entry.key.toString(): entry.value,
      };
    }
    return const {};
  }

  factory AppConfig.fromJson(
    Map<String, dynamic> json, {
    bool isLoadedFromServer = true,
  }) {
    final isPro = json['is_pro'] == true || json['plan_tier'] == 'pro';
    final planTier = (json['plan_tier'] as String?) ?? (isPro ? 'pro' : 'free');
    final values = _asStringMap(json['values']);
    final tiersRaw = _asStringMap(json['tiers']);
    final tiers = <String, Map<String, dynamic>>{
      for (final entry in tiersRaw.entries)
        entry.key: _asStringMap(entry.value),
    };
    return AppConfig(
      planTier: planTier,
      isPro: isPro,
      values: values,
      tiers: tiers,
      isLoadedFromServer: isLoadedFromServer,
    );
  }

  Map<String, dynamic> toJson() => {
    'plan_tier': planTier,
    'is_pro': isPro,
    'values': values,
    'tiers': tiers,
  };
}

/// Fetches centralized, tier-aware configuration from Supabase `public.app_config`
/// via the `get_my_app_config` RPC.
class AppConfigService {
  AppConfigService({this.client});

  final SupabaseClient Function()? client;

  Future<AppConfig?> fetchRemoteConfig() async {
    if (!AppEnv.remote || client == null) return null;
    try {
      final raw = await client!().rpc<dynamic>('get_my_app_config');
      if (raw is Map<String, dynamic>) {
        return AppConfig.fromJson(raw, isLoadedFromServer: true);
      }
      if (raw is Map) {
        return AppConfig.fromJson(
          Map<String, dynamic>.from(raw),
          isLoadedFromServer: true,
        );
      }
    } catch (e) {
      debugPrint('BookFort app_config lookup skipped: $e');
    }
    return null;
  }
}

final appConfigServiceProvider = Provider<AppConfigService>(
  (ref) => AppConfigService(client: () => ref.read(supabaseClientProvider)),
);

class AppConfigNotifier extends AsyncNotifier<AppConfig> {
  static const _cachePrefix = 'sp.app_config.v1.';

  SharedPreferences? _tryPrefs() {
    try {
      return ref.read(sharedPrefsProvider);
    } catch (_) {
      return null;
    }
  }

  AppConfig? _readCached(String? parentId) {
    if (parentId == null || parentId.isEmpty) return null;
    final raw = _tryPrefs()?.getString('$_cachePrefix$parentId');
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return AppConfig.fromJson(decoded, isLoadedFromServer: false);
      }
    } catch (_) {}
    return null;
  }

  Future<void> _writeCached(String? parentId, AppConfig config) async {
    if (parentId == null || parentId.isEmpty) return;
    try {
      await _tryPrefs()?.setString(
        '$_cachePrefix$parentId',
        jsonEncode(config.toJson()),
      );
    } catch (_) {}
  }

  @override
  Future<AppConfig> build() async {
    final parent = ref.watch(parentProfileProvider).asData?.value;
    if (!AppEnv.remote || parent == null) {
      return AppConfig.defaults;
    }
    final remote = await ref
        .read(appConfigServiceProvider)
        .fetchRemoteConfig();
    if (remote != null) {
      await _writeCached(parent.id, remote);
      return remote;
    }
    return _readCached(parent.id) ?? AppConfig.defaults;
  }

  Future<void> refresh() async {
    final parent = ref.read(parentProfileProvider).asData?.value;
    if (!AppEnv.remote || parent == null) {
      state = const AsyncData(AppConfig.defaults);
      return;
    }
    final remote = await ref
        .read(appConfigServiceProvider)
        .fetchRemoteConfig();
    if (!ref.mounted) return;
    if (remote != null) {
      await _writeCached(parent.id, remote);
      state = AsyncData(remote);
    } else if (state.asData?.value == null) {
      state = AsyncData(_readCached(parent.id) ?? AppConfig.defaults);
    }
  }
}

final appConfigProvider = AsyncNotifierProvider<AppConfigNotifier, AppConfig>(
  AppConfigNotifier.new,
);

/// Synchronous accessor for the current [AppConfig] snapshot (falls back to
/// [AppConfig.defaults] while loading or in offline demo mode).
final currentAppConfigProvider = Provider<AppConfig>(
  (ref) => ref.watch(appConfigProvider).asData?.value ?? AppConfig.defaults,
);
