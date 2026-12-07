import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/features/auth/onboarding_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/features/settings/settings_screen.dart';
import 'package:bookfort/services/subscription_service.dart';
import 'package:bookfort/ui/components.dart';
import 'package:bookfort/ui/privacy_policy_screen.dart';
import 'package:bookfort/ui/delete_account_flow.dart';

class ConsentScreen extends ConsumerStatefulWidget {
  const ConsentScreen({super.key});

  @override
  ConsumerState<ConsentScreen> createState() => _ConsentScreenState();
}

class _ConsentScreenState extends ConsumerState<ConsentScreen> {
  bool _agreeAi = false;
  bool _agreeCollab = false;
  bool _busy = false;
  bool _deletingAccount = false;
  String? _error;

  Future<void> _confirmAndDeleteAccount() async {
    if (_busy || _deletingAccount) return;
    final sub =
        ref.read(subscriptionProvider).asData?.value ??
        SubscriptionSnapshot.unconfiguredFree;
    setState(() {
      _deletingAccount = true;
      _error = null;
    });
    try {
      await runDeleteAccountFlow(
        context: context,
        ref: ref,
        hasActiveSubscription: sub.isPro,
        openUrl: ref.read(urlOpenerProvider),
      );
    } finally {
      if (mounted) setState(() => _deletingAccount = false);
    }
  }

  Future<void> _grant() async {
    if (_busy || !_agreeAi) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(parentProfileProvider.notifier)
          .grantParentConsent(friendCollab: _agreeCollab);
    } on PostgrestException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message.contains('allowlist')
            ? 'Consent setup is still updating on the server. Please try again in a moment.'
            : e.message;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Something went wrong: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = theme.textTheme;
    final canProceed = _agreeAi && !_busy && !_deletingAccount;
    final draft = ref.watch(pendingChildDraftProvider);
    final accountManagementEnabled = ref.watch(
      accountManagementEnabledProvider,
    );

    final compact = MediaQuery.sizeOf(context).width < 430;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'A quick grown-up check',
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (compact)
            IconButton(
              tooltip: 'Sign Out',
              onPressed: () {
                ref.read(pendingChildDraftProvider.notifier).clear();
                ref.read(supabaseClientProvider).auth.signOut();
              },
              icon: const Icon(Icons.logout_rounded),
            )
          else
            TextButton.icon(
              onPressed: () {
                ref.read(pendingChildDraftProvider.notifier).clear();
                ref.read(supabaseClientProvider).auth.signOut();
              },
              icon: const Icon(Icons.logout_rounded, size: 18),
              label: const Text('Sign Out'),
            ),
          if (compact) const SizedBox(width: 4),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HootPromptBanner(
                  title: 'Their imagination. Your permission.',
                  subtitle: draft != null
                      ? 'One quick check before we open ${draft.nickname}’s bookshelf.'
                      : 'One quick check before we meet your storyteller.',
                ),
                const SizedBox(height: 18),
                SpCard(
                  child: Material(
                    type: MaterialType.transparency,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Here’s how it works', style: t.headlineSmall),
                        const SizedBox(height: 12),
                        const _PromiseRow(
                          icon: Icons.edit_note_rounded,
                          color: SpColors.grape,
                          text: 'Your child writes the story. Hoot offers questions and helps illustrate it.',
                        ),
                        const SizedBox(height: 10),
                        const _PromiseRow(
                          icon: Icons.shield_outlined,
                          color: SpColors.mint,
                          text: 'Pick a nickname and an avatar. No child email or birthday needed.',
                        ),
                        const SizedBox(height: 10),
                        const _PromiseRow(
                          icon: Icons.mic_none_rounded,
                          color: SpColors.coral,
                          text: 'Optional dictation uses the microphone on supported devices. BookFort saves story text, not microphone recordings.',
                        ),
                        TextButton(
                          onPressed: () => openPrivacyPolicy(context),
                          child: const Text('Privacy Policy'),
                        ),
                        const Divider(height: 28),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: _agreeAi,
                          onChanged: _busy
                              ? null
                              : (v) => setState(() => _agreeAi = v ?? false),
                          title: Text(
                            'Allow AI illustrations & writing help',
                            style: t.titleSmall,
                          ),
                          subtitle: const Text(
                            'As a parent or guardian, I allow BookFort to store profiles and books with Supabase and send story text, prompts and reference images to Google Cloud Vertex AI for safety checks, coaching, illustrations and narration. Keep personal details out of stories.',
                          ),
                        ),
                        const SizedBox(height: 8),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: _agreeCollab,
                          onChanged: _busy
                              ? null
                              : (v) =>
                                    setState(() => _agreeCollab = v ?? false),
                          title: Text(
                            'Allow co-authoring (optional)',
                            style: t.titleSmall,
                          ),
                          subtitle: const Text(
                            'I allow another family I approve to see our child’s nickname, avatar and shared book content. Siblings on this account can write together separately.',
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Your permission is saved securely on your grown-up account, and you can manage or revoke it anytime in Settings.',
                          style: t.bodySmall,
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 12),
                          Text(
                            _error!,
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                        ],
                        const SizedBox(height: 20),
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: SpColors.grape,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: canProceed ? _grant : null,
                          icon: _busy
                              ? const SizedBox(
                                  height: 18,
                                  width: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Icon(Icons.verified_user_rounded),
                          label: const Text('Agree & continue'),
                        ),
                      ],
                    ),
                  ),
                ),
                if (accountManagementEnabled) ...[
                  const SizedBox(height: 16),
                  Center(
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: SpColors.coral,
                      ),
                      onPressed: _deletingAccount
                          ? null
                          : _confirmAndDeleteAccount,
                      icon: const Icon(Icons.delete_forever_outlined, size: 18),
                      label: Text(
                        _deletingAccount
                            ? 'Deleting account…'
                            : 'Delete Account',
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PromiseRow extends StatelessWidget {
  const _PromiseRow({
    required this.icon,
    required this.color,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, size: 18, color: color),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(text, style: Theme.of(context).textTheme.bodyMedium),
        ),
      ],
    );
  }
}
