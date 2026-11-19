import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:storypals/app/theme.dart';
import 'package:storypals/features/family/family_providers.dart';
import 'package:storypals/ui/components.dart';

class ConsentScreen extends ConsumerStatefulWidget {
  const ConsentScreen({super.key});

  @override
  ConsumerState<ConsentScreen> createState() => _ConsentScreenState();
}

class _ConsentScreenState extends ConsumerState<ConsentScreen> {
  bool _agreeAi = false;
  bool _agreeCollab = false;
  bool _busy = false;
  String? _error;

  Future<void> _grant() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref
          .read(parentProfileProvider.notifier)
          .grantBetaConsent(friendCollab: _agreeCollab);
    } on PostgrestException catch (e) {
      if (!mounted) return;
      final email =
          ref.read(supabaseClientProvider).auth.currentUser?.email ??
          'this account';
      setState(() {
        _error = e.message.contains('allowlist')
            ? '$email is not on the family beta list yet. '
                  'Ask the StoryPals team to add it, then try again.'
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
    final canProceed = _agreeAi && !_busy;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Parent Consent'),
        actions: [
          TextButton.icon(
            onPressed: () => ref.read(supabaseClientProvider).auth.signOut(),
            icon: const Icon(Icons.logout_rounded, size: 18),
            label: const Text('Sign Out'),
          ),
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
                const HootPromptBanner(
                  title: 'Welcome to the StoryPals Family Beta!',
                  subtitle:
                      'Before adding a child profile, please review how we protect your young author\'s privacy and creativity.',
                ),
                const SizedBox(height: 18),
                SpCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Our Promise to Parents', style: t.headlineSmall),
                      const SizedBox(height: 12),
                      const _PromiseRow(
                        icon: Icons.edit_note_rounded,
                        color: SpColors.grape,
                        text:
                            'Kids remain the authors: Hoot only asks Socratic questions and paints scenes.',
                      ),
                      const SizedBox(height: 10),
                      const _PromiseRow(
                        icon: Icons.shield_outlined,
                        color: SpColors.mint,
                        text:
                            'Nicknames & age bands only — never child emails, birthdates, or photos.',
                      ),
                      const SizedBox(height: 10),
                      const _PromiseRow(
                        icon: Icons.mic_none_rounded,
                        color: SpColors.coral,
                        text:
                            'Voice dictation is transcribed on-device and audio is never stored.',
                      ),
                      const Divider(height: 28),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _agreeAi,
                        onChanged: (v) =>
                            setState(() => _agreeAi = v ?? false),
                        title: Text(
                          'AI Illustration & Writing Helper (required)',
                          style: t.titleSmall,
                        ),
                        subtitle: const Text(
                          'I consent to sending scrubbed story prompts (no child names) '
                          'to Google Vertex AI to generate illustrations and coaching questions.',
                        ),
                      ),
                      const SizedBox(height: 8),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _agreeCollab,
                        onChanged: (v) =>
                            setState(() => _agreeCollab = v ?? false),
                        title: Text(
                          'Parent-Approved Co-Authoring',
                          style: t.titleSmall,
                        ),
                        subtitle: const Text(
                          'I consent to sharing approved story pages with a sibling or '
                          'friend whose parent I explicitly approve.',
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Family beta: your consent is recorded on the server as a '
                        'click-through attestation for invited accounts only.',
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
                        label: const Text('I Consent · Open Parent Studio'),
                      ),
                    ],
                  ),
                ),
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
          child: Text(
            text,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
      ],
    );
  }
}
