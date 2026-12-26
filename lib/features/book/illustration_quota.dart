import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:bookfort/core/feature_flags.dart';
import 'package:bookfort/core/parental_gate_dialog.dart';
import 'package:bookfort/features/settings/settings_screen.dart';
import 'package:bookfort/services/app_config_service.dart';
import 'package:bookfort/services/subscription_service.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/ui/components.dart';

/// Defaults to [kEnableParentalGates]; overridable in widget tests.
final parentalGatesEnabledProvider = Provider<bool>(
  (_) => kEnableParentalGates,
);

const illustrationProgress = SizedBox.square(
  dimension: 18,
  child: CircularProgressIndicator(
    strokeWidth: 2,
    semanticsLabel: 'Preparing illustration',
  ),
);

/// One monthly allowance covers both character art and page illustrations.
Future<void> runIllustration({
  required BuildContext context,
  required WidgetRef ref,
  required bool Function() isCurrent,
  required Future<String?> Function() action,
  VoidCallback? onLimit,
}) async {
  final kidId = ref.read(activeKidProvider)?.id;
  bool current() =>
      context.mounted &&
      (ModalRoute.of(context)?.isCurrent ?? true) &&
      ref.read(activeKidProvider)?.id == kidId &&
      isCurrent();

  final service = ref.read(subscriptionServiceProvider);
  Future<void> showLimit(bool isPro, {int? serverLimit}) async {
    if (!isPro && service.subscriptionSyncPending) {
      showSpToast(
        context,
        subscriptionSyncWarning,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    // Keep the last known limits if the optional comparison is slow or fails.
    var config = ref.read(currentAppConfigProvider);
    try {
      if (!ref.read(appConfigProvider).isLoading) {
        ref.invalidate(appConfigProvider);
      }
      await ref
          .read(appConfigProvider.future)
          .timeout(const Duration(seconds: 3));
      if (!current()) return;
      config = ref.read(currentAppConfigProvider);
    } catch (error) {
      debugPrint('Using cached illustration limits: $error');
    }
    if (!context.mounted || !current()) return;
    if (!isPro && service.subscriptionSyncPending) {
      showSpToast(
        context,
        subscriptionSyncWarning,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    final plus = config.proMonthlyImageLimit;
    final limit = serverLimit ?? (isPro ? plus : config.freeMonthlyImageLimit);
    final plan = isPro ? 'BookFort Plus' : 'Free';
    final comparison = isPro
        ? ''
        : plus == limit
        ? ' BookFort Plus currently has the same illustration limit.'
        : ' BookFort Plus includes $plus illustrations per month.';
    onLimit?.call();
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('No illustrations left this month'),
        content: Text(
          'Your family has used all $limit illustrations on the $plan plan. '
          'You get more on the first of next month.$comparison',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Back to story'),
          ),
          if (!isPro)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Ask a grown-up'),
            ),
        ],
      ),
    );
    if (!context.mounted || open != true || !current()) return;
    if (ref.read(parentalGatesEnabledProvider)) {
      final ok = await showParentalGateDialog(
        context,
        reason: 'Ask a parent to solve this to view BookFort Plus:',
      );
      if (!context.mounted || !ok || !current()) return;
    }
    ref.invalidate(subscriptionProvider);
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => const SettingsScreen(subscriptionOnly: true),
      ),
    );
  }

  ServerQuotaStatus? quota;
  try {
    quota = await service.fetchServerQuota().timeout(
      const Duration(seconds: 5),
    );
  } catch (error) {
    // The authenticated generation endpoint also checks the monthly limit.
    debugPrint('Illustration quota preflight unavailable: $error');
  }
  if (!current()) return;
  // The editor can time out before the post-purchase sync finishes. Never
  // start an unverified generation while the family is waiting for Plus.
  if (quota == null && service.subscriptionSyncPending) {
    if (!context.mounted) return;
    showSpToast(
      context,
      subscriptionSyncWarning,
      icon: Icons.info_outline_rounded,
    );
    return;
  }
  if (quota != null && quota.imagesUsed >= quota.imagesLimit) {
    await showLimit(quota.isPro, serverLimit: quota.imagesLimit);
    return;
  }
  // The server still enforces the limit if the lookup failed or another
  // device consumed the last illustration in the meantime.
  final err = await action();
  if (!context.mounted || !current() || err == null) return;
  if (err == freeIllustrationLimit || err == plusIllustrationLimit) {
    await showLimit(err == plusIllustrationLimit);
  } else {
    showSpToast(context, err, icon: Icons.info_outline_rounded);
  }
}
