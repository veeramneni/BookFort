import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/data/models/parent_profile.dart';
import 'package:bookfort/features/auth/onboarding_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/services/app_config_service.dart';
import 'package:bookfort/services/app_info_service.dart';
import 'package:bookfort/services/feedback_service.dart';
import 'package:bookfort/services/review_service.dart';
import 'package:bookfort/services/subscription_service.dart';
import 'package:bookfort/ui/components.dart';
import 'package:bookfort/ui/privacy_policy_screen.dart';
import 'package:bookfort/ui/delete_account_flow.dart';

/// Injectable URL opener so widget tests can assert exact legal/store URLs
/// without invoking a platform browser.
final urlOpenerProvider = Provider<Future<bool> Function(Uri)>(
  (_) => (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
);

/// Controls whether remote account actions (Delete Account, Sign Out) are
/// rendered in Settings. Defaults to `AppEnv.remote`; overridable in tests.
final accountManagementEnabledProvider = Provider<bool>((_) => AppEnv.remote);

/// Grown-up Settings screen (accessed from Parent Studio, behind the parental gate).
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.subscriptionOnly = false});

  final bool subscriptionOnly;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  String? _purchasingPackageId;
  bool _restoring = false;
  bool _refreshing = false;
  bool _revokingConsent = false;
  bool _deletingAccount = false;
  bool _openingRating = false;

  @override
  void initState() {
    super.initState();
    // The quota dialog just refreshed the plan comparison before opening.
    if (AppEnv.remote && !widget.subscriptionOnly) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !ref.read(appConfigProvider).isLoading) {
          ref.invalidate(appConfigProvider);
        }
      });
    }
  }

  Future<void> _rateBookFort() async {
    if (_openingRating) return;
    setState(() => _openingRating = true);
    try {
      final outcome = await ref.read(reviewServiceProvider).openManualRating();
      if (!mounted) return;
      if (outcome == ManualRatingOutcome.unavailable ||
          outcome == ManualRatingOutcome.failed) {
        showSpToast(
          context,
          'Store ratings aren’t available on this device right now.',
          icon: Icons.info_outline_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _openingRating = false);
    }
  }

  Future<void> _openUrl(Uri uri, {required String label}) async {
    try {
      final ok = await ref.read(urlOpenerProvider)(uri);
      if (!ok && mounted) {
        showSpToast(
          context,
          'Could not open $label ($uri).',
          icon: Icons.info_outline_rounded,
        );
      }
    } catch (_) {
      if (mounted) {
        showSpToast(
          context,
          'Could not open $label right now.',
          icon: Icons.info_outline_rounded,
        );
      }
    }
  }

  Future<void> _purchase(SubscriptionPlanOption option) async {
    if (_purchasingPackageId != null || _restoring) return;
    setState(() => _purchasingPackageId = option.id);
    try {
      final result = await ref
          .read(subscriptionProvider.notifier)
          .purchase(option);
      if (!mounted || result.canceled) return;
      if (result.message != null) {
        showSpToast(
          context,
          result.message!,
          icon: result.isError || result.snapshot.errorMessage != null
              ? Icons.info_outline_rounded
              : Icons.celebration_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _purchasingPackageId = null);
    }
  }

  Future<void> _restorePurchases() async {
    if (_purchasingPackageId != null || _restoring) return;
    setState(() => _restoring = true);
    try {
      final result = await ref.read(subscriptionProvider.notifier).restore();
      if (!mounted) return;
      if (result.message != null) {
        showSpToast(
          context,
          result.message!,
          icon: result.isError || result.snapshot.errorMessage != null
              ? Icons.info_outline_rounded
              : Icons.verified_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _refreshSubscription() async {
    if (_purchasingPackageId != null || _restoring || _refreshing) return;
    setState(() => _refreshing = true);
    try {
      await ref.read(subscriptionProvider.notifier).refresh();
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _manageSubscription(SubscriptionSnapshot snapshot) async {
    final customUrl = snapshot.managementUrl;
    final uri = (customUrl != null && customUrl.isNotEmpty)
        ? Uri.tryParse(customUrl)
        : (!kIsWeb && defaultTargetPlatform == TargetPlatform.android
              ? AppLinks.googleManageSubscriptions
              : AppLinks.appleManageSubscriptions);
    if (uri != null) {
      await _openUrl(uri, label: 'subscription settings');
    }
  }

  Future<void> _openFeedbackSheet(AppVersionInfo versionInfo) async {
    final submitted = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _LeaveFeedbackSheet(versionInfo: versionInfo),
    );
    if (submitted == true && mounted) {
      showSpToast(
        context,
        'Thank you! Your feedback helps make BookFort even better.',
        icon: Icons.favorite_rounded,
      );
    }
  }

  Future<void> _confirmAndRevokeConsent() async {
    if (_revokingConsent) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Revoke Parental Consent?'),
        content: const Text(
          'Revoking consent immediately turns off AI illustrations, Hoot writing '
          'help, and co-authoring. Your saved stories stay on your account, and '
          'you can grant consent again anytime.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: SpColors.coral,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Revoke Consent'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _revokingConsent = true);
    try {
      await ref.read(parentProfileProvider.notifier).revokeParentConsent();
      ref.read(activeKidProvider.notifier).exit();
      if (mounted) {
        showSpToast(
          context,
          'Parental consent has been revoked.',
          icon: Icons.verified_user_outlined,
        );
      }
    } catch (_) {
      if (mounted) {
        showSpToast(
          context,
          'Could not revoke parental consent right now. Check your connection and try again.',
          icon: Icons.info_outline_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _revokingConsent = false);
    }
  }

  Future<void> _confirmAndDeleteAccount(SubscriptionSnapshot snapshot) async {
    if (_deletingAccount) return;
    setState(() => _deletingAccount = true);
    try {
      await runDeleteAccountFlow(
        context: context,
        ref: ref,
        hasActiveSubscription: snapshot.isPro,
        onManageSubscription: () => _manageSubscription(snapshot),
        openUrl: ref.read(urlOpenerProvider),
      );
    } finally {
      if (mounted) setState(() => _deletingAccount = false);
    }
  }

  Future<void> _signOut() async {
    ref.read(pendingChildDraftProvider.notifier).clear();
    ref.read(activeKidProvider.notifier).exit();
    await ref.read(subscriptionServiceProvider).logOut();
    if (AppEnv.remote) {
      await ref.read(supabaseClientProvider).auth.signOut();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final subAsync = ref.watch(subscriptionProvider);
    if (widget.subscriptionOnly) {
      return Scaffold(
        appBar: AppBar(title: const Text('BookFort Plus')),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _buildSubscriptionCard(context, t, subAsync),
                Wrap(
                  alignment: WrapAlignment.center,
                  children: [
                    TextButton(
                      onPressed: () => _openUrl(
                        AppLinks.termsOfService,
                        label: 'Terms of Service',
                      ),
                      child: const Text('Terms of Service'),
                    ),
                    TextButton(
                      onPressed: () => openPrivacyPolicy(context),
                      child: const Text('Privacy Policy'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }
    final versionAsync = ref.watch(appVersionProvider);
    final parent = ref.watch(parentProfileProvider).asData?.value;
    final accountManagementEnabled = ref.watch(
      accountManagementEnabledProvider,
    );
    final email = AppEnv.remote
        ? ref.watch(supabaseClientProvider).auth.currentUser?.email
        : null;
    final currentSub =
        subAsync.asData?.value ?? SubscriptionSnapshot.unconfiguredFree;
    final versionInfo =
        versionAsync.asData?.value ??
        AppVersionInfo(
          appName: 'BookFort',
          version: '1.0.0',
          buildNumber: '1',
          platform: currentPlatformLabel(),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
            children: [
              const SectionTitle(
                'Subscription',
                subtitle: 'Manage your family plan and store purchases.',
              ),
              const SizedBox(height: 12),
              AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: _buildSubscriptionCard(context, t, subAsync),
              ),
              const SizedBox(height: 24),
              const SectionTitle(
                'Feedback',
                subtitle: 'Tell us what your young authors love or wish for.',
              ),
              const SizedBox(height: 12),
              SpCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    _SettingsTile(
                      icon: Icons.rate_review_outlined,
                      iconColor: SpColors.coral,
                      title: 'Leave Feedback',
                      subtitle: 'Share an idea, report a bug, or say hello',
                      onTap: () => _openFeedbackSheet(versionInfo),
                    ),
                    const Divider(height: 1, indent: 64),
                    _SettingsTile(
                      icon: Icons.star_rounded,
                      iconColor: SpColors.sunshine,
                      title: 'Rate BookFort',
                      subtitle:
                          'Enjoying BookFort? Leave a quick store rating',
                      trailingIcon: Icons.open_in_new_rounded,
                      onTap: _openingRating ? null : _rateBookFort,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              const SectionTitle(
                'Legal',
                subtitle: 'Our rules and how we protect your family’s privacy.',
              ),
              const SizedBox(height: 12),
              SpCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    _SettingsTile(
                      icon: Icons.description_outlined,
                      iconColor: SpColors.grape,
                      title: 'Terms of Service',
                      subtitle: 'bookfort.app/terms',
                      trailingIcon: Icons.open_in_new_rounded,
                      onTap: () => _openUrl(
                        AppLinks.termsOfService,
                        label: 'Terms of Service',
                      ),
                    ),
                    const Divider(height: 1, indent: 64),
                    _SettingsTile(
                      icon: Icons.privacy_tip_outlined,
                      iconColor: SpColors.mint,
                      title: 'Privacy Policy',
                      subtitle: 'How BookFort uses your information',
                      trailingIcon: Icons.chevron_right_rounded,
                      onTap: () => openPrivacyPolicy(context),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              const SectionTitle('Grown-Up Account'),
              const SizedBox(height: 12),
              SpCard(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    _SettingsTile(
                      icon: Icons.verified_user_outlined,
                      iconColor: parent?.consentStatus == ConsentStatus.revoked
                          ? SpColors.coral
                          : SpColors.mint,
                      title: email?.isNotEmpty == true
                          ? email!
                          : (parent?.displayName ?? 'Grown-up'),
                      subtitle: AppEnv.remote
                          ? switch (parent?.consentStatus) {
                              ConsentStatus.verified =>
                                'Parental consent verified',
                              ConsentStatus.revoked =>
                                'Parental consent revoked',
                              _ => 'Consent pending',
                            }
                          : (parent?.consentStatus == ConsentStatus.revoked
                                ? 'Parental consent revoked'
                                : 'Offline demo mode'),
                    ),
                    if (parent?.hasVerifiedConsent == true) ...[
                      const Divider(height: 1, indent: 64),
                      _SettingsTile(
                        icon: Icons.gpp_bad_outlined,
                        iconColor: SpColors.coral,
                        title: 'Revoke Parental Consent',
                        subtitle: _revokingConsent
                            ? 'Revoking consent…'
                            : 'Turn off AI illustrations, Hoot help, and co-authoring',
                        onTap: _revokingConsent
                            ? null
                            : _confirmAndRevokeConsent,
                      ),
                    ],
                    if (accountManagementEnabled) ...[
                      const Divider(height: 1, indent: 64),
                      _SettingsTile(
                        icon: Icons.delete_forever_outlined,
                        iconColor: SpColors.coral,
                        title: 'Delete Account',
                        subtitle: _deletingAccount
                            ? 'Deleting account and family data…'
                            : 'Permanently delete your account, child profiles, and books',
                        onTap: _deletingAccount
                            ? null
                            : () => _confirmAndDeleteAccount(currentSub),
                      ),
                      const Divider(height: 1, indent: 64),
                      _SettingsTile(
                        icon: Icons.logout_rounded,
                        iconColor: SpColors.coral,
                        title: 'Sign Out',
                        subtitle: 'Sign out of this device',
                        onTap: _deletingAccount ? null : _signOut,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 32),
              Column(
                children: [
                  const BookFortLogo(size: 44),
                  const SizedBox(height: 8),
                  Text('BookFort', style: t.titleSmall),
                  const SizedBox(height: 2),
                  Text(versionInfo.displayVersion, style: t.bodySmall),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSubscriptionCard(
    BuildContext context,
    TextTheme t,
    AsyncValue<SubscriptionSnapshot> subAsync,
  ) {
    if (subAsync.isLoading && !subAsync.hasValue) {
      return const SpCard(
        child: Row(
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2.2),
            ),
            SizedBox(width: 12),
            Expanded(child: Text('Loading subscription details…')),
          ],
        ),
      );
    }

    final snapshot =
        subAsync.asData?.value ?? SubscriptionSnapshot.unconfiguredFree;
    final appConfig = ref.watch(currentAppConfigProvider);
    final plus = appConfig.proMonthlyImageLimit;
    final limit = appConfig.isLoadedFromServer || snapshot.imagesUsed == null
        ? (snapshot.isPro ? plus : appConfig.freeMonthlyImageLimit)
        : snapshot.imagesLimit;
    final summary = snapshot.isPro
        ? snapshot.statusSummary
        : limit == plus
            ? 'Free and BookFort Plus both include $limit illustrations per month.'
            : 'Free includes $limit illustrations per month. '
                'BookFort Plus includes $plus illustrations per month.';
    final busy = _purchasingPackageId != null || _restoring;

    return SpCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Flexible(
                child: Pill(
                  label: snapshot.planTitle,
                  icon: snapshot.isPro
                      ? Icons.workspace_premium_rounded
                      : Icons.auto_stories_rounded,
                  color: snapshot.isPro ? SpColors.mint : SpColors.grape,
                ),
              ),
              if (snapshot.isConfigured || AppEnv.remote) ...[
                const Spacer(),
                IconButton(
                  tooltip: 'Refresh subscription',
                  visualDensity: VisualDensity.compact,
                  onPressed: (busy || _refreshing || subAsync.isLoading)
                      ? null
                      : _refreshSubscription,
                  icon: (_refreshing || subAsync.isLoading)
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 20),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Text(summary, style: t.bodyMedium),
          const SizedBox(height: 12),
          _MonthlyQuotaMeter(
            imagesUsed: snapshot.imagesUsed,
            imagesLimit: limit,
            maxPagesPerBook: snapshot.isPro
                ? appConfig.proMaxMainPagesPerBook
                : appConfig.freeMaxMainPagesPerBook,
            proMaxPagesPerBook: appConfig.proMaxMainPagesPerBook,
            isPro: snapshot.isPro,
          ),
          if (snapshot.errorMessage != null) ...[
            const SizedBox(height: 8),
            Text(
              snapshot.errorMessage!,
              style: t.bodySmall?.copyWith(color: SpColors.coral),
            ),
          ],
          if (!snapshot.isPro && snapshot.packages.isNotEmpty) ...[
            const SizedBox(height: 16),
            for (final option in snapshot.packages)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _PlanOptionTile(
                  option: option,
                  monthlyLimit: plus,
                  loading: _purchasingPackageId == option.id,
                  disabled: busy,
                  onSelect: () => _purchase(option),
                ),
              ),
          ],
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              if (snapshot.isPro || snapshot.managementUrl != null)
                FilledButton.tonalIcon(
                  onPressed: busy ? null : () => _manageSubscription(snapshot),
                  icon: const Icon(Icons.credit_card_rounded, size: 18),
                  label: const Text('Manage Subscription'),
                ),
              if (snapshot.isConfigured)
                OutlinedButton.icon(
                  onPressed: busy ? null : _restorePurchases,
                  icon: _restoring
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.restore_rounded, size: 18),
                  label: Text(_restoring ? 'Restoring…' : 'Restore Purchases'),
                ),
            ],
          ),
          if (snapshot.isConfigured && !snapshot.isPro) ...[
            const SizedBox(height: 12),
            Text(
              'Subscriptions renew automatically unless canceled at least 24 hours before the end of the current period. Manage or cancel anytime in your device’s store settings.',
              style: t.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}

class _MonthlyQuotaMeter extends StatelessWidget {
  const _MonthlyQuotaMeter({
    required this.imagesUsed,
    required this.imagesLimit,
    required this.maxPagesPerBook,
    required this.proMaxPagesPerBook,
    required this.isPro,
  });

  final int? imagesUsed;
  final int imagesLimit;
  final int? maxPagesPerBook;
  final int? proMaxPagesPerBook;
  final bool isPro;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final used = imagesUsed;
    final ratio = used == null || imagesLimit <= 0
        ? 0.0
        : (used / imagesLimit).clamp(0.0, 1.0);
    final nearCap = used != null && ratio >= 0.85;
    final barColor = nearCap
        ? SpColors.coral
        : (isPro ? SpColors.mint : SpColors.grape);
    final pagesAccent = isPro ? SpColors.mint : SpColors.grape;
    final hasHigherPlusCap =
        !isPro &&
        maxPagesPerBook != null &&
        (proMaxPagesPerBook == null || proMaxPagesPerBook! > maxPagesPerBook!);
    final pagesLabel = maxPagesPerBook == null
        ? 'Unlimited'
        : hasHigherPlusCap
        ? 'Up to $maxPagesPerBook (Plus: ${proMaxPagesPerBook ?? 'unlimited'})'
        : 'Up to $maxPagesPerBook';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SpColors.paper,
        borderRadius: BorderRadius.circular(SpRadii.sm),
        border: Border.all(color: SpColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Monthly illustrations', style: t.titleSmall),
              ),
              Text(
                used != null
                    ? '$used / $imagesLimit used'
                    : '$imagesLimit / month',
                style: t.labelMedium?.copyWith(color: barColor),
              ),
            ],
          ),
          if (used != null) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 8,
                color: barColor,
                backgroundColor: barColor.withValues(alpha: 0.16),
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 2,
            children: [
              Text('Pages per book', style: t.titleSmall),
              Text(
                pagesLabel,
                style: t.labelMedium?.copyWith(color: pagesAccent),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PlanOptionTile extends StatelessWidget {
  const _PlanOptionTile({
    required this.option,
    required this.monthlyLimit,
    required this.loading,
    required this.disabled,
    required this.onSelect,
  });

  final SubscriptionPlanOption option;
  final int monthlyLimit;
  final bool loading;
  final bool disabled;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: option.isAnnual ? SpColors.grapeSoft.withValues(alpha: 0.45) : SpColors.paper,
        borderRadius: BorderRadius.circular(SpRadii.md),
        border: Border.all(
          color: option.isAnnual ? SpColors.grape : SpColors.line,
          width: option.isAnnual ? 2 : 1.5,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(option.title, style: t.titleMedium),
                    if (option.isAnnual)
                      const Pill(
                        label: 'Best Value',
                        color: SpColors.grape,
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  option.periodLabel.isEmpty
                      ? option.priceString
                      : '${option.priceString} ${option.periodLabel}',
                  style: t.titleSmall?.copyWith(color: SpColors.grape),
                ),
                const SizedBox(height: 2),
                Text('$monthlyLimit illustrations per month', style: t.bodySmall),
                // Keep unrelated store copy, but never repeat a stale quota.
                if (option.description.isNotEmpty &&
                    !RegExp(r'illustration|image', caseSensitive: false)
                        .hasMatch(option.description))
                  Text(option.description, style: t.bodySmall),
              ],
            ),
          ),
          const SizedBox(width: 12),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: SpColors.grape,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            ),
            onPressed: disabled ? null : onSelect,
            child: loading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Text('Upgrade'),
          ),
        ],
      ),
    );
  }
}

class _SettingsTile extends StatelessWidget {
  const _SettingsTile({
    required this.icon,
    required this.iconColor,
    required this.title,
    this.subtitle,
    this.trailingIcon = Icons.chevron_right_rounded,
    this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String? subtitle;
  final IconData trailingIcon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return InkWell(
      borderRadius: BorderRadius.circular(SpRadii.lg),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: iconColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 20, color: iconColor),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: t.titleMedium),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!, style: t.bodySmall),
                  ],
                ],
              ),
            ),
            if (onTap != null) ...[
              const SizedBox(width: 8),
              Icon(trailingIcon, size: 20, color: SpColors.inkSoft),
            ],
          ],
        ),
      ),
    );
  }
}

class _LeaveFeedbackSheet extends ConsumerStatefulWidget {
  const _LeaveFeedbackSheet({required this.versionInfo});

  final AppVersionInfo versionInfo;

  @override
  ConsumerState<_LeaveFeedbackSheet> createState() =>
      _LeaveFeedbackSheetState();
}

class _LeaveFeedbackSheetState extends ConsumerState<_LeaveFeedbackSheet> {
  final _messageController = TextEditingController();
  FeedbackCategory _category = FeedbackCategory.idea;
  int? _rating;
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final text = _messageController.text.trim();
    if (text.length < 3) {
      setState(
        () => _error = 'Please write a short message (at least 3 characters).',
      );
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final err = await ref
        .read(feedbackServiceProvider)
        .submit(
          category: _category,
          message: text,
          rating: _rating,
          appVersion: widget.versionInfo.compactVersion,
          platform: widget.versionInfo.platform,
        );
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _submitting = false;
        _error = err;
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 4, 20, 20 + bottomInset),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Leave Feedback', style: t.headlineSmall),
                          const SizedBox(height: 2),
                          Text(
                            'Every note goes straight to the BookFort team.',
                            style: t.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: _submitting
                          ? null
                          : () => Navigator.of(context).pop(false),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text('Topic', style: t.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in FeedbackCategory.values)
                      ChoiceChip(
                        label: Text('${c.emoji} ${c.label}'),
                        selected: _category == c,
                        onSelected: _submitting
                            ? null
                            : (_) => setState(() => _category = c),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Text('How’s BookFort feeling? (optional)', style: t.titleSmall),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (var star = 1; star <= 5; star++)
                      IconButton(
                        tooltip: '$star star${star == 1 ? '' : 's'}',
                        onPressed: _submitting
                            ? null
                            : () => setState(
                                () => _rating = _rating == star ? null : star,
                              ),
                        icon: Icon(
                          (_rating ?? 0) >= star
                              ? Icons.star_rounded
                              : Icons.star_outline_rounded,
                          color: (_rating ?? 0) >= star
                              ? SpColors.sunshine
                              : SpColors.inkSoft,
                          size: 30,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _messageController,
                  enabled: !_submitting,
                  maxLines: 4,
                  maxLength: 2000,
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                  decoration: InputDecoration(
                    labelText: 'Your feedback',
                    hintText:
                        'Tell us what’s working well, what felt tricky, or an idea you’d love to see…',
                    alignLabelWithHint: true,
                    errorText: _error,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: SpColors.grape,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _submitting ? null : _submit,
                  icon: _submitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.send_rounded),
                  label: Text(_submitting ? 'Sending…' : 'Send Feedback'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
