import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/features/auth/onboarding_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/services/account_deletion_service.dart';
import 'package:bookfort/services/subscription_service.dart';
import 'package:bookfort/ui/components.dart';

final _appleAccountManageUri = Uri.parse('https://account.apple.com');

/// Runs the full in-app account deletion flow (confirmation dialog, Sign in
/// with Apple revocation or TN3194 manual fallback, local cleanup, and sign-out).
Future<bool> runDeleteAccountFlow({
  required BuildContext context,
  required WidgetRef ref,
  required bool hasActiveSubscription,
  VoidCallback? onManageSubscription,
  Future<bool> Function(Uri)? openUrl,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (_) => DeleteAccountDialog(
      hasActiveSubscription: hasActiveSubscription,
      onManageSubscription: onManageSubscription,
    ),
  );
  if (confirmed != true || !context.mounted) return false;

  final parentId = ref.read(parentProfileProvider).asData?.value?.id;
  final service = ref.read(accountDeletionServiceProvider);

  var result = await service.deleteAccount();
  if (!context.mounted) return false;

  if (result.status == AccountDeletionStatus.appleManualFallbackAvailable) {
    final proceedManually = await showDialog<bool>(
      context: context,
      builder: (_) => _AppleManualRevokeFallbackDialog(reason: result.message),
    );
    if (proceedManually != true || !context.mounted) return false;
    result = await service.deleteAccount(allowManualAppleRevoke: true);
    if (!context.mounted) return false;
  }

  switch (result.status) {
    case AccountDeletionStatus.canceled:
      return false;
    case AccountDeletionStatus.failed:
    case AccountDeletionStatus.appleManualFallbackAvailable:
      showSpToast(
        context,
        result.message ??
            'Could not delete your account right now. Please try again shortly.',
        icon: Icons.info_outline_rounded,
      );
      return false;
    case AccountDeletionStatus.deleted:
      ref.read(pendingChildDraftProvider.notifier).clear();
      ref.read(activeKidProvider.notifier).exit();
      if (parentId != null && parentId.isNotEmpty) {
        try {
          await ref
              .read(localStoreProvider)
              .writePendingPageDrafts(parentId, const []);
        } catch (_) {}
      }
      await ref.read(subscriptionServiceProvider).logOut();

      // If Apple authorization could not be revoked automatically (TN3194),
      // display manual revocation instructions BEFORE clearing the local
      // session so the router does not immediately dismiss the dialog.
      if (result.appleManualRevokeRequired && context.mounted) {
        await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _AppleManualRevokeDoneDialog(openUrl: openUrl),
        );
      }

      if (AppEnv.remote) {
        try {
          await ref
              .read(supabaseClientProvider)
              .auth
              .signOut(scope: SignOutScope.local);
        } catch (_) {}
      }

      if (!result.appleManualRevokeRequired && context.mounted) {
        showSpToast(
          context,
          'Your account and family data have been deleted.',
          icon: Icons.check_circle_outline_rounded,
        );
      }
      return true;
  }
}

class DeleteAccountDialog extends StatefulWidget {
  const DeleteAccountDialog({
    super.key,
    required this.hasActiveSubscription,
    this.onManageSubscription,
  });

  final bool hasActiveSubscription;
  final VoidCallback? onManageSubscription;

  @override
  State<DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<DeleteAccountDialog> {
  final _confirmController = TextEditingController();
  bool _matches = false;

  @override
  void dispose() {
    _confirmController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AlertDialog(
      title: const Text('Delete Account?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'This permanently deletes your BookFort account, all child '
              'profiles, all books, characters, and illustrations. This action '
              'cannot be undone.',
            ),
            if (widget.hasActiveSubscription) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: SpColors.coral.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(SpRadii.sm),
                  border: Border.all(
                    color: SpColors.coral.withValues(alpha: 0.35),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Active subscription reminder',
                      style: t.titleSmall?.copyWith(color: SpColors.coral),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Deleting your BookFort account does not automatically '
                      'cancel your store subscription. Cancel it in your '
                      'device’s store settings to stop future renewals.',
                      style: t.bodySmall,
                    ),
                    if (widget.onManageSubscription != null) ...[
                      const SizedBox(height: 8),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: widget.onManageSubscription,
                        icon: const Icon(Icons.open_in_new_rounded, size: 16),
                        label: const Text('Manage Subscription'),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            Text('Type DELETE to confirm', style: t.titleSmall),
            const SizedBox(height: 6),
            TextField(
              controller: _confirmController,
              autocorrect: false,
              enableSuggestions: false,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(hintText: 'DELETE'),
              onChanged: (value) {
                final ok = value.trim().toUpperCase() == 'DELETE';
                if (ok != _matches) setState(() => _matches = ok);
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: SpColors.coral,
            foregroundColor: Colors.white,
          ),
          onPressed: _matches ? () => Navigator.of(context).pop(true) : null,
          child: const Text('Delete Account'),
        ),
      ],
    );
  }
}

class _AppleManualRevokeFallbackDialog extends StatelessWidget {
  const _AppleManualRevokeFallbackDialog({this.reason});

  final String? reason;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AlertDialog(
      title: const Text('Disconnect Sign in with Apple Manually?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (reason != null && reason!.isNotEmpty) ...[
              Text(reason!, style: t.bodyMedium),
              const SizedBox(height: 10),
            ],
            Text(
              'You can still permanently delete your BookFort account now. '
              'After deletion, remove BookFort from Sign in with Apple in:\n\n'
              'iOS Settings → Apple Account → Sign-In & Security → '
              'Sign in with Apple → BookFort → Stop Using Apple ID '
              '(or at account.apple.com).',
              style: t.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: SpColors.coral,
            foregroundColor: Colors.white,
          ),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Delete Account Anyway'),
        ),
      ],
    );
  }
}

class _AppleManualRevokeDoneDialog extends StatelessWidget {
  const _AppleManualRevokeDoneDialog({this.openUrl});

  final Future<bool> Function(Uri)? openUrl;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AlertDialog(
      title: const Text('Account Deleted'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Your BookFort account and all family data have been permanently deleted.',
              style: t.bodyMedium,
            ),
            const SizedBox(height: 12),
            Text(
              'One last step for Sign in with Apple:',
              style: t.titleSmall,
            ),
            const SizedBox(height: 4),
            Text(
              'Open iOS Settings → Apple Account → Sign-In & Security → '
              'Sign in with Apple → BookFort and choose Stop Using Apple ID, '
              'or manage it at account.apple.com.',
              style: t.bodySmall,
            ),
            if (openUrl != null) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => openUrl!(_appleAccountManageUri),
                icon: const Icon(Icons.open_in_new_rounded, size: 16),
                label: const Text('Open account.apple.com'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}
