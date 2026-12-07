import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:bookfort/core/feature_flags.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/services/auth_service.dart';

const onlineSafetyMessage =
    'Write with people you know. Keep your real name, school, address and phone number private. People online may pretend to be someone else. Never meet them in person. Tell a grown-up if anything feels wrong.';

Future<bool> confirmParentSharing(
  BuildContext context,
  WidgetRef ref,
  String action,
) async {
  if (!kEnableParentalGates) return true;
  final auth = ref.read(supabaseClientProvider).auth;
  final user = auth.currentUser;
  final email = user?.email;
  if (user == null || email == null || email.isEmpty) return false;
  final review = AuthService.isReviewEmail(email);
  final service = ref.read(authServiceProvider);
  final approved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ParentSharingDialog(
      action: action,
      send: review
          ? null
          : () => auth.signInWithOtp(email: email, shouldCreateUser: false),
      verify: (value) async {
        if (auth.currentUser?.id != user.id) return false;
        if (review) {
          await service.signInWithReviewPassword(email: email, password: value);
        } else {
          await service.verifyEmailOtp(email: email, token: value);
        }
        return auth.currentUser?.id == user.id;
      },
    ),
  );
  return approved == true && context.mounted && auth.currentUser?.id == user.id;
}

class ParentSharingDialog extends StatefulWidget {
  const ParentSharingDialog({
    super.key,
    required this.action,
    required this.send,
    required this.verify,
  });
  final String action;
  final Future<void> Function()? send;
  final Future<bool> Function(String) verify;
  @override
  State<ParentSharingDialog> createState() => _ParentSharingDialogState();
}

class _ParentSharingDialogState extends State<ParentSharingDialog> {
  final input = TextEditingController();
  bool busy = false;
  bool sent = false;
  String? error;
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (widget.send != null && !sent) {
        await widget.send!();
        if (!mounted) return;
        setState(() => sent = true);
      } else {
        final value = input.text;
        final ok = value.trim().isNotEmpty && await widget.verify(value);
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        if (ok) {
          Navigator.pop(context, true);
          return;
        }
        setState(() => error = 'Check your entry and try again.');
      }
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Could not verify. Please try again shortly.');
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final password = widget.send == null;
    final ready = sent || password;
    return AlertDialog(
      scrollable: true,
      title: const Text('For grown-ups'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'To ${widget.action}, confirm your account. Check for private details first. Others can keep copies of shared work.',
          ),
          if (ready)
            TextField(
              controller: input,
              enabled: !busy,
              obscureText: true,
              keyboardType: password
                  ? TextInputType.visiblePassword
                  : TextInputType.number,
              decoration: InputDecoration(
                labelText: password ? 'Password' : 'Code sent to parent email',
              ),
            ),
          if (error != null) Text(error!),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: busy ? null : submit,
          child: Text(ready ? 'Confirm' : 'Email me a code'),
        ),
      ],
    );
  }
}

class SharedWritingGuard extends StatefulWidget {
  const SharedWritingGuard({super.key, required this.child});
  final Widget child;
  @override
  State<SharedWritingGuard> createState() => _SharedWritingGuardState();
}

class _SharedWritingGuardState extends State<SharedWritingGuard> {
  bool accepted = false;
  @override
  Widget build(BuildContext context) => accepted
      ? widget.child
      : Scaffold(
          appBar: AppBar(title: const Text('Stay safe online')),
          body: const SingleChildScrollView(
            padding: EdgeInsets.all(24),
            child: Text(onlineSafetyMessage),
          ),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton(
                onPressed: () => setState(() => accepted = true),
                child: const Text('I understand'),
              ),
            ),
          ),
        );
}
