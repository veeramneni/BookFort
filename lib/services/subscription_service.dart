import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/services/app_config_service.dart';

/// Fallback monthly AI illustration allowances used only when backend
/// `public.app_config` / `get_my_quota_status` has not been fetched yet.
const int kFreeMonthlyImageLimit = AppConfig.fallbackFreeMonthlyImageLimit;
const int kProMonthlyImageLimit = AppConfig.fallbackProMonthlyImageLimit;

class ServerQuotaStatus {
  const ServerQuotaStatus({
    required this.isPro,
    required this.status,
    required this.imagesUsed,
    required this.imagesLimit,
    required this.willRenew,
    this.expirationDate,
  });

  final bool isPro;
  final String status;
  final int imagesUsed;
  final int imagesLimit;
  final bool willRenew;
  final DateTime? expirationDate;

  factory ServerQuotaStatus.fromJson(Map<String, dynamic> json) {
    final isPro = json['is_pro'] == true || json['plan_tier'] == 'pro';
    final endsRaw = json['current_period_ends_at'] as String?;
    return ServerQuotaStatus(
      isPro: isPro,
      status: (json['status'] as String? ?? 'inactive'),
      imagesUsed: (json['images_used'] as num?)?.toInt() ?? 0,
      imagesLimit:
          (json['images_limit'] as num?)?.toInt() ??
          (isPro ? kProMonthlyImageLimit : kFreeMonthlyImageLimit),
      willRenew: json['will_renew'] == true,
      expirationDate: endsRaw != null ? DateTime.tryParse(endsRaw) : null,
    );
  }
}

class SubscriptionPlanOption {
  const SubscriptionPlanOption({
    required this.id,
    required this.title,
    required this.description,
    required this.priceString,
    required this.periodLabel,
    this.isAnnual = false,
    this.package,
  });

  final String id;
  final String title;
  final String description;
  final String priceString;
  final String periodLabel;
  final bool isAnnual;
  final Package? package;
}

class SubscriptionSnapshot {
  const SubscriptionSnapshot({
    required this.isConfigured,
    required this.isPro,
    required this.planTitle,
    required this.statusSummary,
    this.imagesUsed,
    this.imagesLimit = kFreeMonthlyImageLimit,
    this.expirationDate,
    this.willRenew = false,
    this.managementUrl,
    this.packages = const [],
    this.errorMessage,
  });

  final bool isConfigured;
  final bool isPro;
  final String planTitle;
  final String statusSummary;
  final int? imagesUsed;
  final int imagesLimit;
  final DateTime? expirationDate;
  final bool willRenew;
  final String? managementUrl;
  final List<SubscriptionPlanOption> packages;
  final String? errorMessage;

  static const unconfiguredFree = SubscriptionSnapshot(
    isConfigured: false,
    isPro: false,
    planTitle: 'Free Plan',
    statusSummary:
        'Includes $kFreeMonthlyImageLimit AI illustrations per month. Upgrade to BookFort Plus for $kProMonthlyImageLimit illustrations/month.',
    imagesLimit: kFreeMonthlyImageLimit,
  );

  SubscriptionSnapshot copyWith({
    bool? isConfigured,
    bool? isPro,
    String? planTitle,
    String? statusSummary,
    int? imagesUsed,
    int? imagesLimit,
    DateTime? expirationDate,
    bool? willRenew,
    String? managementUrl,
    List<SubscriptionPlanOption>? packages,
    String? errorMessage,
    bool clearError = false,
  }) => SubscriptionSnapshot(
    isConfigured: isConfigured ?? this.isConfigured,
    isPro: isPro ?? this.isPro,
    planTitle: planTitle ?? this.planTitle,
    statusSummary: statusSummary ?? this.statusSummary,
    imagesUsed: imagesUsed ?? this.imagesUsed,
    imagesLimit: imagesLimit ?? this.imagesLimit,
    expirationDate: expirationDate ?? this.expirationDate,
    willRenew: willRenew ?? this.willRenew,
    managementUrl: managementUrl ?? this.managementUrl,
    packages: packages ?? this.packages,
    errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
  );
}

class SubscriptionActionResult {
  const SubscriptionActionResult({
    required this.snapshot,
    this.message,
    this.isError = false,
    this.canceled = false,
  });

  final SubscriptionSnapshot snapshot;
  final String? message;
  final bool isError;
  final bool canceled;
}

/// Manages RevenueCat initialization, Supabase user binding (`appUserID`),
/// server-side subscription & quota sync, purchases, and purchase restoration.
class SubscriptionService {
  SubscriptionService({this.client, this.appConfig});

  final SupabaseClient Function()? client;
  final AppConfig Function()? appConfig;
  bool _sdkConfigured = false;
  String? _activeUserId;

  AppConfig get _currentConfig => appConfig?.call() ?? AppConfig.defaults;

  bool get isPlatformSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.macOS);

  String get apiKeyForCurrentPlatform {
    if (kIsWeb) return '';
    return switch (defaultTargetPlatform) {
      TargetPlatform.iOS || TargetPlatform.macOS =>
        AppEnv.revenueCatAppleApiKey,
      TargetPlatform.android => AppEnv.revenueCatGoogleApiKey,
      _ => '',
    };
  }

  bool get isConfigured =>
      isPlatformSupported && apiKeyForCurrentPlatform.isNotEmpty;

  Future<ServerQuotaStatus?> _fetchServerQuota() async {
    if (!AppEnv.remote || client == null) return null;
    try {
      final raw = await client!().rpc<dynamic>('get_my_quota_status');
      if (raw is Map<String, dynamic>) {
        return ServerQuotaStatus.fromJson(raw);
      }
      if (raw is Map) {
        return ServerQuotaStatus.fromJson(Map<String, dynamic>.from(raw));
      }
    } catch (e) {
      debugPrint('BookFort quota lookup skipped: $e');
    }
    return null;
  }

  /// Triggers the server-side `sync-subscription` Edge Function so Postgres
  /// `public.subscriptions` and `usage_quotas.images_limit` update immediately
  /// after a purchase or restore without waiting for webhooks.
  Future<void> _syncServerSubscription() async {
    if (!AppEnv.remote || client == null) return;
    try {
      await client!().functions.invoke('sync-subscription');
    } catch (e) {
      debugPrint('BookFort sync-subscription skipped: $e');
    }
  }

  Future<void> _ensureConfigured({String? appUserId}) async {
    if (!isConfigured) return;

    if (!_sdkConfigured) {
      if (kDebugMode) {
        await Purchases.setLogLevel(LogLevel.warn);
      }
      final config = PurchasesConfiguration(apiKeyForCurrentPlatform)
        ..deviceIdentifierCollectionMode = DeviceIdentifierCollectionMode.manualOnly
        ..diagnosticsEnabled = false
        ..appUserID = appUserId;
      await Purchases.configure(config);
      _sdkConfigured = true;
      _activeUserId = appUserId;
      return;
    }

    if (appUserId != null &&
        appUserId.isNotEmpty &&
        appUserId != _activeUserId) {
      await Purchases.logIn(appUserId);
      _activeUserId = appUserId;
    } else if (appUserId == null && _activeUserId != null) {
      try {
        final isAnon = await Purchases.isAnonymous;
        if (!isAnon) {
          await Purchases.logOut();
        }
      } catch (_) {}
      _activeUserId = null;
    }
  }

  Future<SubscriptionSnapshot> loadSnapshot({String? appUserId}) async {
    final config = _currentConfig;
    final quotaFuture = _fetchServerQuota();
    if (!isConfigured) {
      return _snapshotFromServerOnly(await quotaFuture, appConfig: config);
    }
    try {
      await _ensureConfigured(appUserId: appUserId);
      final (serverQuota, info, offerings) = await (
        quotaFuture,
        Purchases.getCustomerInfo(),
        Purchases.getOfferings(),
      ).wait;
      return _buildSnapshot(
        info,
        offerings,
        serverQuota: serverQuota,
        appConfig: config,
      );
    } catch (e) {
      debugPrint('BookFort RevenueCat load error: $e');
      final serverQuota = await quotaFuture;
      final fallback = _snapshotFromServerOnly(
        serverQuota,
        appConfig: config,
      );
      return fallback.copyWith(
        isConfigured: true,
        errorMessage: 'Check your connection and tap Refresh to try again.',
      );
    }
  }

  Future<SubscriptionActionResult> purchase(
    SubscriptionPlanOption option, {
    String? appUserId,
  }) async {
    final config = _currentConfig;
    if (!isConfigured || option.package == null) {
      return const SubscriptionActionResult(
        snapshot: SubscriptionSnapshot.unconfiguredFree,
        message: 'Subscriptions are not configured for this build yet.',
        isError: true,
      );
    }
    try {
      await _ensureConfigured(appUserId: appUserId);
      final result = await Purchases.purchase(
        PurchaseParams.package(option.package!),
      );
      await _syncServerSubscription();
      final (serverQuota, offerings) = await (
        _fetchServerQuota(),
        Purchases.getOfferings(),
      ).wait;
      final snapshot = _buildSnapshot(
        result.customerInfo,
        offerings,
        serverQuota: serverQuota,
        appConfig: config,
      );
      return SubscriptionActionResult(
        snapshot: snapshot,
        message: snapshot.isPro
            ? 'Welcome to ${snapshot.planTitle}!'
            : 'Purchase completed.',
      );
    } on PlatformException catch (e) {
      final code = PurchasesErrorHelper.getErrorCode(e);
      if (code == PurchasesErrorCode.purchaseCancelledError) {
        final current = await loadSnapshot(appUserId: appUserId);
        return SubscriptionActionResult(snapshot: current, canceled: true);
      }
      debugPrint('BookFort RevenueCat purchase error ($code): ${e.message}');
      final current = await loadSnapshot(appUserId: appUserId);
      return SubscriptionActionResult(
        snapshot: current,
        message: friendlyPurchaseError(code),
        isError: true,
      );
    } catch (e) {
      debugPrint('BookFort RevenueCat purchase error: $e');
      final current = await loadSnapshot(appUserId: appUserId);
      return SubscriptionActionResult(
        snapshot: current,
        message: 'Could not complete the purchase right now. Please try again.',
        isError: true,
      );
    }
  }

  Future<SubscriptionActionResult> restore({String? appUserId}) async {
    final config = _currentConfig;
    if (!isConfigured) {
      return const SubscriptionActionResult(
        snapshot: SubscriptionSnapshot.unconfiguredFree,
        message: 'Subscriptions are not configured for this build yet.',
        isError: true,
      );
    }
    try {
      await _ensureConfigured(appUserId: appUserId);
      final info = await Purchases.restorePurchases();
      await _syncServerSubscription();
      final (serverQuota, offerings) = await (
        _fetchServerQuota(),
        Purchases.getOfferings(),
      ).wait;
      final snapshot = _buildSnapshot(
        info,
        offerings,
        serverQuota: serverQuota,
        appConfig: config,
      );
      return SubscriptionActionResult(
        snapshot: snapshot,
        message: snapshot.isPro
            ? 'Your ${snapshot.planTitle} subscription has been restored!'
            : 'No active subscriptions were found for this store account.',
      );
    } on PlatformException catch (e) {
      final code = PurchasesErrorHelper.getErrorCode(e);
      debugPrint('BookFort RevenueCat restore error ($code): ${e.message}');
      final current = await loadSnapshot(appUserId: appUserId);
      return SubscriptionActionResult(
        snapshot: current,
        message: friendlyPurchaseError(code),
        isError: true,
      );
    } catch (e) {
      debugPrint('BookFort RevenueCat restore error: $e');
      final current = await loadSnapshot(appUserId: appUserId);
      return SubscriptionActionResult(
        snapshot: current,
        message: 'Could not restore purchases right now. Please try again.',
        isError: true,
      );
    }
  }

  Future<void> logOut() async {
    if (!_sdkConfigured) return;
    try {
      final isAnon = await Purchases.isAnonymous;
      if (!isAnon) {
        await Purchases.logOut();
      }
      _activeUserId = null;
    } catch (_) {}
  }

  SubscriptionSnapshot _snapshotFromServerOnly(
    ServerQuotaStatus? quota, {
    AppConfig appConfig = AppConfig.defaults,
  }) {
    final freeImgLimit = appConfig.freeMonthlyImageLimit;
    final proImgLimit = appConfig.proMonthlyImageLimit;
    if (quota == null) {
      return SubscriptionSnapshot(
        isConfigured: false,
        isPro: false,
        planTitle: 'Free Plan',
        statusSummary:
            'Includes $freeImgLimit AI illustrations per month. Upgrade to BookFort Plus for $proImgLimit illustrations/month.',
        imagesLimit: freeImgLimit,
      );
    }
    if (quota.isPro) {
      return SubscriptionSnapshot(
        isConfigured: false,
        isPro: true,
        planTitle: 'BookFort Plus',
        statusSummary: _formatActiveStatus(
          expirationDate: quota.expirationDate,
          willRenew: quota.willRenew,
        ),
        imagesUsed: quota.imagesUsed,
        imagesLimit: quota.imagesLimit,
        expirationDate: quota.expirationDate,
        willRenew: quota.willRenew,
      );
    }
    return SubscriptionSnapshot(
      isConfigured: false,
      isPro: false,
      planTitle: 'Free Plan',
      statusSummary:
          'Includes ${quota.imagesLimit} AI illustrations per month. Upgrade to BookFort Plus for $proImgLimit illustrations/month.',
      imagesUsed: quota.imagesUsed,
      imagesLimit: quota.imagesLimit,
    );
  }

  SubscriptionSnapshot _buildSnapshot(
    CustomerInfo info,
    Offerings offerings, {
    ServerQuotaStatus? serverQuota,
    AppConfig appConfig = AppConfig.defaults,
  }) {
    final activeEntitlements = info.entitlements.active;
    final entitlement =
        activeEntitlements[AppEnv.revenueCatEntitlementId] ??
        (activeEntitlements.isNotEmpty ? activeEntitlements.values.first : null);
    final isPro =
        (entitlement != null && entitlement.isActive) ||
        (serverQuota?.isPro == true);

    DateTime? expirationDate;
    if (entitlement?.expirationDate != null) {
      expirationDate = DateTime.tryParse(entitlement!.expirationDate!);
    } else {
      expirationDate = serverQuota?.expirationDate;
    }

    final willRenew = entitlement?.willRenew ?? serverQuota?.willRenew ?? false;
    final packages = <SubscriptionPlanOption>[
      for (final pkg
          in offerings.current?.availablePackages ?? const <Package>[])
        SubscriptionPlanOption(
          id: pkg.identifier,
          title: pkg.storeProduct.title.isNotEmpty
              ? pkg.storeProduct.title
              : _labelForPackageType(pkg.packageType),
          description: pkg.storeProduct.description,
          priceString: pkg.storeProduct.priceString,
          periodLabel: _periodForPackageType(pkg.packageType),
          isAnnual: pkg.packageType == PackageType.annual,
          package: pkg,
        ),
    ];

    final freeImgLimit = appConfig.freeMonthlyImageLimit;
    final proImgLimit = appConfig.proMonthlyImageLimit;
    final imagesLimit =
        serverQuota?.imagesLimit ?? (isPro ? proImgLimit : freeImgLimit);
    final planTitle = isPro ? 'BookFort Plus' : 'Free Plan';
    final statusSummary = isPro
        ? _formatActiveStatus(
            expirationDate: expirationDate,
            willRenew: willRenew,
          )
        : 'Includes $freeImgLimit AI illustrations/month. Upgrade to BookFort Plus for $proImgLimit illustrations/month.';

    return SubscriptionSnapshot(
      isConfigured: true,
      isPro: isPro,
      planTitle: planTitle,
      statusSummary: statusSummary,
      imagesUsed: serverQuota?.imagesUsed,
      imagesLimit: imagesLimit,
      expirationDate: expirationDate,
      willRenew: willRenew,
      managementUrl: info.managementURL,
      packages: packages,
    );
  }

  static String _formatActiveStatus({
    required DateTime? expirationDate,
    required bool willRenew,
  }) {
    if (expirationDate == null) return 'Active subscription';
    final local = expirationDate.toLocal();
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final dateStr = '${months[local.month - 1]} ${local.day}, ${local.year}';
    return willRenew ? 'Active · Renews $dateStr' : 'Active · Ends $dateStr';
  }

  static String _labelForPackageType(PackageType type) => switch (type) {
    PackageType.annual => 'Annual Plan',
    PackageType.monthly => 'Monthly Plan',
    PackageType.weekly => 'Weekly Plan',
    PackageType.lifetime => 'Lifetime Access',
    _ => 'BookFort Plus',
  };

  static String _periodForPackageType(PackageType type) => switch (type) {
    PackageType.annual => 'per year',
    PackageType.monthly => 'per month',
    PackageType.weekly => 'per week',
    PackageType.lifetime => 'one-time',
    _ => '',
  };

  static String friendlyPurchaseError(PurchasesErrorCode code) => switch (code) {
    PurchasesErrorCode.networkError ||
    PurchasesErrorCode.offlineConnectionError =>
      'No internet connection. Please check your Wi-Fi and try again.',
    PurchasesErrorCode.purchaseNotAllowedError =>
      'Purchases are restricted on this device (check Screen Time or App Store settings).',
    PurchasesErrorCode.paymentPendingError =>
      'Your purchase is pending approval (for example, Ask to Buy). It will unlock automatically once approved.',
    PurchasesErrorCode.productAlreadyPurchasedError =>
      'You already own this plan. Tap Restore Purchases to refresh your access.',
    PurchasesErrorCode.storeProblemError =>
      'The App Store or Google Play had a brief hiccup. Please try again in a moment.',
    _ => 'Could not complete the purchase right now. Please try again.',
  };
}

final subscriptionServiceProvider = Provider<SubscriptionService>(
  (ref) => SubscriptionService(
    client: () => ref.read(supabaseClientProvider),
    appConfig: () => ref.read(currentAppConfigProvider),
  ),
);

class SubscriptionNotifier extends AsyncNotifier<SubscriptionSnapshot> {
  @override
  Future<SubscriptionSnapshot> build() async {
    final parent = ref.watch(parentProfileProvider).asData?.value;
    ref.watch(currentAppConfigProvider);
    final appUserId = AppEnv.remote ? parent?.id : null;
    return ref
        .read(subscriptionServiceProvider)
        .loadSnapshot(appUserId: appUserId);
  }

  Future<void> refresh() async {
    final parent = ref.read(parentProfileProvider).asData?.value;
    final appUserId = AppEnv.remote ? parent?.id : null;
    await ref.read(appConfigProvider.notifier).refresh();
    if (!ref.mounted) return;
    if (AppEnv.remote) {
      unawaited(ref.read(libraryProvider.notifier).refresh());
    }
    state = await AsyncValue.guard(
      () => ref
          .read(subscriptionServiceProvider)
          .loadSnapshot(appUserId: appUserId),
    );
  }

  Future<SubscriptionActionResult> purchase(
    SubscriptionPlanOption option,
  ) async {
    final parent = ref.read(parentProfileProvider).asData?.value;
    final appUserId = AppEnv.remote ? parent?.id : null;
    final result = await ref
        .read(subscriptionServiceProvider)
        .purchase(option, appUserId: appUserId);
    if (ref.mounted) {
      state = AsyncData(result.snapshot);
      unawaited(ref.read(appConfigProvider.notifier).refresh());
      if (AppEnv.remote) {
        unawaited(ref.read(libraryProvider.notifier).refresh());
      }
    }
    return result;
  }

  Future<SubscriptionActionResult> restore() async {
    final parent = ref.read(parentProfileProvider).asData?.value;
    final appUserId = AppEnv.remote ? parent?.id : null;
    final result = await ref
        .read(subscriptionServiceProvider)
        .restore(appUserId: appUserId);
    if (ref.mounted) {
      state = AsyncData(result.snapshot);
      unawaited(ref.read(appConfigProvider.notifier).refresh());
      if (AppEnv.remote) {
        unawaited(ref.read(libraryProvider.notifier).refresh());
      }
    }
    return result;
  }
}

final subscriptionProvider =
    AsyncNotifierProvider<SubscriptionNotifier, SubscriptionSnapshot>(
      SubscriptionNotifier.new,
    );
