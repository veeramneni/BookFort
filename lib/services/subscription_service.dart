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

const subscriptionSyncWarning =
    'BookFort Plus is still syncing. No need to buy again. '
    'Refresh your subscription in Settings in a moment.';

/// Scoped to one signed-in family. A sync supersedes a read that started
/// before the store transaction, even if that read completes last.
class SubscriptionQuota {
  SubscriptionQuota({required this.read, required this.sync});

  final Future<ServerQuotaStatus?> Function() read;
  final Future<void> Function() sync;
  Future<ServerQuotaStatus?>? _request;
  bool _syncing = false;
  bool _pending = false;
  bool get pending => _pending;

  Future<ServerQuotaStatus?> fetch() => _request ?? _start();

  int _generation = 0;

  // Capture after starting this refresh's own quota retry. A newer refresh
  // or store transaction invalidates the associated RevenueCat result.
  int beginRefresh() => ++_generation;

  Future<ServerQuotaStatus?> applyStoreStatus({
    required int generation,
    required bool active,
    required bool wasPending,
    required ServerQuotaStatus? quota,
  }) async {
    if (generation != _generation) return fetch();
    if (active && quota?.isPro != true && !wasPending) {
      return reconcile(expectsPlus: true);
    }
    if (!active && quota?.isPro == false) _pending = false;
    return quota;
  }

  Future<ServerQuotaStatus?> reconcile({required bool expectsPlus}) {
    // Even a purchase joining an existing sync supersedes earlier snapshots.
    _generation++;
    if (_syncing) {
      _pending = _pending || expectsPlus;
      return _request!;
    }
    _pending = expectsPlus;
    return _start(afterSync: true);
  }

  Future<ServerQuotaStatus?> _start({bool afterSync = false}) {
    _syncing = afterSync;
    late final Future<ServerQuotaStatus?> request;
    request =
        Future<ServerQuotaStatus?>.microtask(() async {
          if (afterSync) {
            try {
              await sync();
            } catch (e) {
              // A webhook may still have applied the change. Verify below.
              debugPrint('BookFort subscription sync failed: $e');
            }
          }
          if (!identical(_request, request)) return fetch();
          final quota = await read();
          if (!identical(_request, request)) return fetch();
          if (quota?.isPro == true) _pending = false;
          return quota;
        }).whenComplete(() {
          if (identical(_request, request)) {
            _request = null;
            _syncing = false;
          }
        });
    return _request = request;
  }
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
      TargetPlatform.iOS ||
      TargetPlatform.macOS => AppEnv.revenueCatAppleApiKey,
      TargetPlatform.android => AppEnv.revenueCatGoogleApiKey,
      _ => '',
    };
  }

  bool get isConfigured =>
      isPlatformSupported && apiKeyForCurrentPlatform.isNotEmpty;

  SubscriptionQuota? _quota;
  String? _quotaUserId;

  SubscriptionQuota? get _familyQuota {
    if (!AppEnv.remote || client == null) return null;
    final id = client!().auth.currentUser?.id;
    if (id != _quotaUserId) {
      _quotaUserId = id;
      _quota = id == null
          ? null
          : SubscriptionQuota(
              read: () async => client!().auth.currentUser?.id == id
                  ? await _readQuota()
                  : null,
              sync: () async {
                if (client!().auth.currentUser?.id == id) {
                  await client!()
                      .functions
                      .invoke('sync-subscription')
                      .timeout(const Duration(seconds: 8));
                }
              },
            );
    }
    return _quota;
  }

  bool get subscriptionSyncPending => _familyQuota?.pending ?? false;

  Future<ServerQuotaStatus?> fetchServerQuota() {
    final family = _familyQuota;
    if (family == null) return Future.value();
    return family.pending
        ? family.reconcile(expectsPlus: true)
        : family.fetch();
  }

  Future<ServerQuotaStatus?> _readQuota() async {
    if (!AppEnv.remote || client == null) return null;
    try {
      final raw = await client!()
          .rpc<dynamic>('get_my_quota_status')
          .timeout(const Duration(seconds: 5));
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

  EntitlementInfo? _entitlement(CustomerInfo info) {
    final active = info.entitlements.active;
    return active[AppEnv.revenueCatEntitlementId] ?? active.values.firstOrNull;
  }

  Future<Offerings?> _availablePlans() async {
    try {
      return await Purchases.getOfferings();
    } catch (e) {
      debugPrint('BookFort store plans unavailable: $e');
      return null;
    }
  }

  Future<void> _ensureConfigured({String? appUserId}) async {
    if (!isConfigured) return;

    if (!_sdkConfigured) {
      if (kDebugMode) {
        await Purchases.setLogLevel(LogLevel.warn);
      }
      final config = PurchasesConfiguration(apiKeyForCurrentPlatform)
        ..deviceIdentifierCollectionMode =
            DeviceIdentifierCollectionMode.manualOnly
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
    final family = _familyQuota;
    final wasPending = family?.pending == true;
    final quotaFuture = fetchServerQuota();
    final generation = family?.beginRefresh();
    if (!isConfigured) {
      return _snapshotFromServerOnly(await quotaFuture, appConfig: config);
    }
    try {
      await _ensureConfigured(appUserId: appUserId);
      final (initialQuota, info, offerings) = await (
        quotaFuture,
        Purchases.getCustomerInfo(),
        _availablePlans(),
      ).wait;
      var serverQuota = initialQuota;
      final active = _entitlement(info)?.isActive == true;
      if (family != null &&
          identical(family, _familyQuota) &&
          appUserId == _quotaUserId) {
        serverQuota = await family.applyStoreStatus(
          generation: generation!,
          active: active,
          wasPending: wasPending,
          quota: initialQuota,
        );
      }
      return _buildSnapshot(
        info,
        offerings,
        serverQuota: serverQuota,
        appConfig: config,
      );
    } catch (e) {
      debugPrint('BookFort RevenueCat load error: $e');
      final serverQuota = await quotaFuture;
      if (family != null && identical(family, _familyQuota) && family.pending) {
        return SubscriptionSnapshot(
          isConfigured: true,
          isPro: true,
          planTitle: 'BookFort Plus',
          statusSummary: subscriptionSyncWarning,
          imagesLimit: config.proMonthlyImageLimit,
        );
      }
      final fallback = _snapshotFromServerOnly(serverQuota, appConfig: config);
      return fallback.copyWith(
        isConfigured: true,
        errorMessage: 'Check your connection and tap Refresh to try again.',
      );
    }
  }

  Future<SubscriptionSnapshot> _afterStoreChange(
    CustomerInfo info,
    String? appUserId,
    AppConfig config,
  ) async {
    final family = _familyQuota;
    final quota = family != null && appUserId == _quotaUserId
        ? await family.reconcile(
            expectsPlus: _entitlement(info)?.isActive == true,
          )
        : null;
    return _buildSnapshot(
      info,
      await _availablePlans(),
      serverQuota: quota,
      appConfig: config,
    );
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
      final snapshot = await _afterStoreChange(
        result.customerInfo,
        appUserId,
        config,
      );
      return SubscriptionActionResult(
        snapshot: snapshot,
        message:
            snapshot.errorMessage ??
            (snapshot.isPro
                ? 'Welcome to ${snapshot.planTitle}!'
                : 'Purchase completed.'),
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
      final snapshot = await _afterStoreChange(info, appUserId, config);
      return SubscriptionActionResult(
        snapshot: snapshot,
        message:
            snapshot.errorMessage ??
            (snapshot.isPro
                ? 'Your ${snapshot.planTitle} subscription has been restored!'
                : 'No active subscriptions were found for this store account.'),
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
    _quotaUserId = null;
    _quota = null;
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
    Offerings? offerings, {
    ServerQuotaStatus? serverQuota,
    AppConfig appConfig = AppConfig.defaults,
  }) {
    final entitlement = _entitlement(info);
    final pending = subscriptionSyncPending;
    if (pending) serverQuota = null;
    final isPro =
        pending ||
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
          in offerings?.current?.availablePackages ?? const <Package>[])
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
      errorMessage: pending
          ? subscriptionSyncWarning
          : packages.isEmpty && !isPro
          ? 'Plans are unavailable. Tap Refresh to try again.'
          : null,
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

  static String friendlyPurchaseError(PurchasesErrorCode code) =>
      switch (code) {
        PurchasesErrorCode.networkError ||
        PurchasesErrorCode.offlineConnectionError =>
          'No internet connection. Please check your Wi-Fi and try again.',
        PurchasesErrorCode.purchaseNotAllowedError => 'Purchases are restricted on this device (check Screen Time or App Store settings).',
        PurchasesErrorCode.paymentPendingError => 'Your purchase is pending approval (for example, Ask to Buy). It will unlock automatically once approved.',
        PurchasesErrorCode.productAlreadyPurchasedError => 'You already own this plan. Tap Restore Purchases to refresh your access.',
        PurchasesErrorCode.storeProblemError => 'The App Store or Google Play had a brief hiccup. Please try again in a moment.',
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
  int _revision = 0;

  @override
  Future<SubscriptionSnapshot> build() async {
    _revision++;
    final parent = ref.watch(parentProfileProvider).asData?.value;
    // Settings watches limits separately. Config changes need no store reload.
    final appUserId = AppEnv.remote ? parent?.id : null;
    return ref
        .read(subscriptionServiceProvider)
        .loadSnapshot(appUserId: appUserId);
  }

  Future<void> refresh() async {
    final revision = ++_revision;
    final parent = ref.read(parentProfileProvider).asData?.value;
    final appUserId = AppEnv.remote ? parent?.id : null;
    await ref.read(appConfigProvider.notifier).refresh();
    if (!ref.mounted || revision != _revision) return;
    if (AppEnv.remote) {
      unawaited(ref.read(libraryProvider.notifier).refresh());
    }
    final snapshot = await AsyncValue.guard(
      () => ref
          .read(subscriptionServiceProvider)
          .loadSnapshot(appUserId: appUserId),
    );
    if (ref.mounted && revision == _revision) state = snapshot;
  }

  Future<SubscriptionActionResult> purchase(
    SubscriptionPlanOption option,
  ) async {
    final revision = ++_revision;
    final parent = ref.read(parentProfileProvider).asData?.value;
    final appUserId = AppEnv.remote ? parent?.id : null;
    final result = await ref
        .read(subscriptionServiceProvider)
        .purchase(option, appUserId: appUserId);
    if (ref.mounted && revision == _revision) {
      state = AsyncData(result.snapshot);
      unawaited(ref.read(appConfigProvider.notifier).refresh());
      if (AppEnv.remote) {
        unawaited(ref.read(libraryProvider.notifier).refresh());
      }
    }
    return result;
  }

  Future<SubscriptionActionResult> restore() async {
    final revision = ++_revision;
    final parent = ref.read(parentProfileProvider).asData?.value;
    final appUserId = AppEnv.remote ? parent?.id : null;
    final result = await ref
        .read(subscriptionServiceProvider)
        .restore(appUserId: appUserId);
    if (ref.mounted && revision == _revision) {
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
