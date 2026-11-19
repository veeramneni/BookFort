import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:storypals/app/theme.dart';
import 'package:storypals/features/family/family_providers.dart';
import 'package:storypals/ui/components.dart';

/// Passwordless parent sign-in: email -> one-time code.
class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key});

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _emailController = TextEditingController();
  final _codeController = TextEditingController();
  bool _codeSent = false;
  bool _busy = false;
  String? _message;
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _sendCode() async {
    final email = _emailController.text.trim();
    if (!email.contains('@')) {
      setState(() => _error = 'Enter your email first.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      await ref.read(supabaseClientProvider).auth.signInWithOtp(email: email);
      if (mounted) {
        setState(() {
          _codeSent = true;
          _message = 'We sent a code to $email. Enter it below.';
        });
      }
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not send the code: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify() async {
    final code = _codeController.text.trim();
    if (code.length < 6) {
      setState(() => _error = 'Enter the code from your email.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(supabaseClientProvider).auth.verifyOTP(
        email: _emailController.text.trim(),
        token: code,
        type: OtpType.email,
      );
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not verify the code: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final t = theme.textTheme;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: SpColors.sunshine,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 3),
                    boxShadow: SpShadows.soft,
                  ),
                  child: const Text('🦉', style: TextStyle(fontSize: 38)),
                ),
                const SizedBox(height: 14),
                Text('StoryPals', style: t.displaySmall),
                const SizedBox(height: 4),
                Text(
                  'Where kids co-author & illustrate real picture books',
                  textAlign: TextAlign.center,
                  style: t.bodyMedium?.copyWith(color: SpColors.inkSoft),
                ),
                const SizedBox(height: 22),
                SpCard(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('Parent Studio Sign In', style: t.headlineSmall),
                      const SizedBox(height: 4),
                      Text(
                        'Sign in with a one-time email code — no password to remember, and kids never need an email.',
                        style: t.bodySmall,
                      ),
                      const SizedBox(height: 18),
                      TextField(
                        controller: _emailController,
                        enabled: !_codeSent && !_busy,
                        keyboardType: TextInputType.emailAddress,
                        autofillHints: const [AutofillHints.email],
                        decoration: const InputDecoration(
                          labelText: 'Parent Email',
                          prefixIcon: Icon(
                            Icons.mail_outline_rounded,
                            color: SpColors.grape,
                          ),
                        ),
                        onSubmitted: (_) => _codeSent ? null : _sendCode(),
                      ),
                      if (_codeSent) ...[
                        const SizedBox(height: 12),
                        TextField(
                          controller: _codeController,
                          autofocus: true,
                          keyboardType: TextInputType.number,
                          maxLength: 8,
                          autofillHints: const [AutofillHints.oneTimeCode],
                          decoration: const InputDecoration(
                            labelText: 'Code from your email',
                            prefixIcon: Icon(
                              Icons.key_rounded,
                              color: SpColors.grape,
                            ),
                          ),
                          onSubmitted: (_) => _verify(),
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _error!,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ],
                      if (_message != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _message!,
                          style: TextStyle(color: theme.colorScheme.primary),
                        ),
                      ],
                      const SizedBox(height: 18),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: SpColors.grape,
                          foregroundColor: Colors.white,
                        ),
                        onPressed:
                            _busy ? null : (_codeSent ? _verify : _sendCode),
                        icon: _busy
                            ? const SizedBox(
                                height: 18,
                                width: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : Icon(
                                _codeSent
                                    ? Icons.login_rounded
                                    : Icons.send_rounded,
                              ),
                        label: Text(
                          _codeSent ? 'Verify & Sign In' : 'Email Me a Code',
                        ),
                      ),
                      if (_codeSent) ...[
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            TextButton(
                              onPressed: _busy ? null : _sendCode,
                              child: const Text('Resend code'),
                            ),
                            TextButton(
                              onPressed: _busy
                                  ? null
                                  : () => setState(() {
                                      _codeSent = false;
                                      _codeController.clear();
                                      _error = null;
                                      _message = null;
                                    }),
                              child: const Text('Different email'),
                            ),
                          ],
                        ),
                      ],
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
