import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/keyboard_utils.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/features/auth/onboarding_providers.dart';
import 'package:bookfort/features/auth/sample_book_preview_sheet.dart';
import 'package:bookfort/services/auth_service.dart';
import 'package:bookfort/ui/avatar_picker.dart';
import 'package:bookfort/ui/components.dart';
import 'package:bookfort/ui/privacy_policy_screen.dart';

enum OnboardingStep { welcome, kidSetup, signIn }

/// Streamlined parent onboarding:
/// 1. Welcome + interactive peek at a sample illustrated book (zero backend)
/// 2. Quick storyteller setup (nickname + sidekick held locally; no PIN needed)
/// 3. Grown-up sign-in (Continue with Apple on iOS or email sign-in)
///
/// Returning parents can jump directly from Welcome to Sign-In in one tap.
class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key, this.initialStep = OnboardingStep.welcome});

  final OnboardingStep initialStep;

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends ConsumerState<SignInScreen> {
  late OnboardingStep _step = widget.initialStep;

  // Step 2: local storyteller draft (saved before sign-in)
  final _nicknameController = TextEditingController();
  String _avatarKey = kInitialAvatarKey;
  String? _kidError;

  // Step 3: grown-up sign-in
  final _emailController = TextEditingController();
  final _codeController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _codeSent = false;
  bool _busy = false;
  bool _appleBusy = false;
  String? _message;
  String? _error;

  bool get _usesReviewPassword =>
      !_codeSent && AuthService.isReviewEmail(_emailController.text);

  @override
  void initState() {
    super.initState();
    final existing = ref.read(pendingChildDraftProvider);
    if (existing != null) {
      _nicknameController.text = existing.nickname;
      _avatarKey = existing.avatarKey;
    }
  }

  @override
  void dispose() {
    _nicknameController.dispose();
    _emailController.dispose();
    _codeController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _openSamplePeek() async {
    final startCreating = await showSampleBookPreviewSheet(context);
    if (startCreating && mounted) {
      setState(() => _step = OnboardingStep.kidSetup);
    }
  }

  void _goToReturningSignIn() {
    ref.read(pendingChildDraftProvider.notifier).clear();
    setState(() {
      _step = OnboardingStep.signIn;
      _error = null;
      _message = null;
    });
  }

  void _saveKidDraftAndContinue() {
    final name = _nicknameController.text.trim();
    if (name.isEmpty || name.length > 24) {
      setState(() => _kidError = 'Pick a fun nickname (1–24 characters).');
      return;
    }
    ref
        .read(pendingChildDraftProvider.notifier)
        .save(PendingChildDraft(nickname: name, avatarKey: _avatarKey));
    setState(() {
      _kidError = null;
      _error = null;
      _message = null;
      _step = OnboardingStep.signIn;
    });
  }

  Future<void> _signInWithApple() async {
    if (_busy || _appleBusy) return;
    setState(() {
      _appleBusy = true;
      _error = null;
      _message = null;
    });
    try {
      await ref.read(authServiceProvider).signInWithApple();
    } catch (e) {
      debugPrint('BookFort Apple Sign-In failed: $e');
      if (mounted) {
        setState(() => _error = AuthService.friendlyError(e, isApple: true));
      }
    } finally {
      if (mounted) setState(() => _appleBusy = false);
    }
  }

  Future<void> _sendCode() async {
    if (_busy || _appleBusy || _usesReviewPassword) return;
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
      await ref.read(authServiceProvider).sendEmailOtp(email);
      if (mounted) {
        setState(() {
          _codeSent = true;
          _message = 'We sent a code to $email. Enter it below.';
        });
      }
    } catch (e) {
      debugPrint('BookFort email OTP send failed: $e');
      if (mounted) {
        setState(() => _error = AuthService.friendlyError(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify() async {
    if (_busy || _appleBusy) return;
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
      await ref
          .read(authServiceProvider)
          .verifyEmailOtp(email: _emailController.text.trim(), token: code);
    } catch (e) {
      debugPrint('BookFort email OTP verify failed: $e');
      if (mounted) {
        setState(() => _error = AuthService.friendlyError(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signInWithReviewPassword() async {
    if (_busy || _appleBusy || !_usesReviewPassword) return;
    final password = _passwordController.text;
    if (password.isEmpty) {
      setState(() => _error = 'Enter the password for this account.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      await ref
          .read(authServiceProvider)
          .signInWithReviewPassword(
            email: _emailController.text,
            password: password,
          );
      if (mounted) _passwordController.clear();
    } catch (e) {
      if (mounted) setState(() => _error = AuthService.friendlyError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final draft = ref.watch(pendingChildDraftProvider);

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _BrandHeader(compact: _step != OnboardingStep.welcome),
                  const SizedBox(height: 18),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: switch (_step) {
                      OnboardingStep.welcome => _buildWelcomeStep(context, t),
                      OnboardingStep.kidSetup => _buildKidSetupStep(context, t),
                      OnboardingStep.signIn => _buildSignInStep(
                        context,
                        t,
                        draft: draft,
                      ),
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWelcomeStep(BuildContext context, TextTheme t) {
    return Column(
      key: const ValueKey('welcome'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            Chip(label: Text('✏️ Kids write')),
            Chip(label: Text('🎨 Hoot illustrates')),
            Chip(label: Text('🔒 No ads')),
          ],
        ),
        const SizedBox(height: 18),
        SpCard(
          padding: const EdgeInsets.all(16),
          onTap: _openSamplePeek,
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(SpRadii.sm),
                child: SizedBox(
                  width: 82,
                  height: 82,
                  child: const SpImage('asset:assets/sample/page_1.jpg'),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Pill(
                      label: 'Sample by BookFort',
                      icon: Icons.auto_stories_rounded,
                      color: SpColors.grape,
                    ),
                    const SizedBox(height: 6),
                    Text('The Moon Dragon', style: t.titleMedium),
                    const SizedBox(height: 2),
                    Text(
                      'See how a child’s words bloom into an illustrated book.',
                      style: t.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              const Icon(Icons.chevron_right_rounded, color: SpColors.grape),
            ],
          ),
        ),
        const SizedBox(height: 18),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: SpColors.grape,
            foregroundColor: Colors.white,
          ),
          onPressed: () => setState(() => _step = OnboardingStep.kidSetup),
          icon: const Icon(Icons.auto_awesome_rounded),
          label: const Text('Get Started'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _openSamplePeek,
          icon: const Icon(Icons.menu_book_rounded, size: 18),
          label: const Text('Peek inside a sample book'),
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: _goToReturningSignIn,
          child: const Text('I already have a family account'),
        ),
        TextButton(
          onPressed: () => openPrivacyPolicy(context),
          child: const Text('Privacy Policy'),
        ),
      ],
    );
  }

  Widget _buildKidSetupStep(BuildContext context, TextTheme t) {
    final trimmedName = _nicknameController.text.trim();
    final ctaLabel = trimmedName.isEmpty
        ? 'Continue'
        : 'Next: Save $trimmedName’s bookshelf';

    return SpCard(
      key: const ValueKey('kid-setup'),
      padding: const EdgeInsets.all(22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'Back',
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => _step = OnboardingStep.welcome),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              const SizedBox(width: 4),
              const Pill(
                label: 'Step 1 of 2',
                icon: Icons.auto_awesome_rounded,
                color: SpColors.grape,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text('Meet your storyteller', style: t.headlineSmall),
          const SizedBox(height: 4),
          Text(
            'Pick a fun nickname to set up their personal bookshelf.',
            style: t.bodySmall,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _nicknameController,
            maxLength: 24,
            textCapitalization: TextCapitalization.words,
            onChanged: (_) {
              setState(() {
                if (_kidError != null) _kidError = null;
              });
            },
            onSubmitted: (_) => _saveKidDraftAndContinue(),
            decoration: InputDecoration(
              labelText: 'Storyteller’s nickname',
              helperText: 'Just a nickname — no real name or birthday needed.',
              prefixIcon: Padding(
                padding: const EdgeInsets.all(10),
                child: KidAvatar(
                  avatarKey: _avatarKey,
                  label: _nicknameController.text,
                  size: 28,
                ),
              ),
              errorText: _kidError,
            ),
          ),
          const SizedBox(height: 10),
          ProfileAvatarPicker(
            selectedKey: _avatarKey,
            nickname: _nicknameController.text,
            onChanged: (key) => setState(() => _avatarKey = key),
          ),
          const SizedBox(height: 20),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: SpColors.grape,
              foregroundColor: Colors.white,
            ),
            onPressed: _saveKidDraftAndContinue,
            icon: const Icon(Icons.arrow_forward_rounded),
            label: Text(ctaLabel),
          ),
          const SizedBox(height: 6),
          TextButton(
            onPressed: _goToReturningSignIn,
            child: const Text('Already have an account? Sign in'),
          ),
        ],
      ),
    );
  }

  Widget _buildSignInStep(
    BuildContext context,
    TextTheme t, {
    required PendingChildDraft? draft,
  }) {
    final theme = Theme.of(context);
    final authService = ref.watch(authServiceProvider);
    final usesReviewPassword = _usesReviewPassword;
    final showApple = authService.isAppleSignInSupported && !_codeSent;
    final anyBusy = _busy || _appleBusy;
    final submit = _codeSent
        ? _verify
        : usesReviewPassword
        ? _signInWithReviewPassword
        : _sendCode;

    final heading = _codeSent
        ? 'Check your inbox'
        : draft != null
        ? 'Save ${draft.nickname}’s bookshelf'
        : 'Grown-up sign-in';

    final subtitle = usesReviewPassword
        ? 'Enter the password for this account.'
        : draft != null
        ? 'A quick grown-up account backs up ${draft.nickname}’s books across devices and unlocks Hoot’s illustrations. No ads, no child emails, ever.'
        : 'Sign in to your family’s bookshelf.';

    return SpCard(
      key: const ValueKey('sign-in'),
      padding: const EdgeInsets.all(22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              IconButton(
                tooltip: 'Back',
                visualDensity: VisualDensity.compact,
                onPressed: anyBusy
                    ? null
                    : () => setState(() {
                        _codeSent = false;
                        _codeController.clear();
                        _passwordController.clear();
                        _error = null;
                        _message = null;
                        _step = draft != null
                            ? OnboardingStep.kidSetup
                            : OnboardingStep.welcome;
                      }),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              if (draft != null) ...[
                const SizedBox(width: 4),
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: SpColors.mintSoft,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        KidAvatar(
                          avatarKey: draft.avatarKey,
                          label: draft.nickname,
                          size: 22,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            '${draft.nickname}’s bookshelf is ready',
                            overflow: TextOverflow.ellipsis,
                            style: t.labelMedium?.copyWith(color: SpColors.ink),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Text(heading, style: t.headlineSmall),
          const SizedBox(height: 4),
          Text(subtitle, style: t.bodySmall),
          const SizedBox(height: 18),
          if (showApple) ...[
            if (_appleBusy)
              Container(
                height: 52,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(SpRadii.md),
                ),
                child: const SizedBox(
                  height: 20,
                  width: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: Colors.white,
                  ),
                ),
              )
            else
              SignInWithAppleButton(
                onPressed: anyBusy ? null : _signInWithApple,
                text: 'Continue with Apple',
                height: 52,
                style: SignInWithAppleButtonStyle.black,
                borderRadius: BorderRadius.circular(SpRadii.md),
              ),
            const SizedBox(height: 16),
            Stack(
              alignment: Alignment.center,
              children: [
                const SizedBox(width: double.infinity, child: Divider()),
                ColoredBox(
                  color: SpColors.card,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Text(
                      'or with email',
                      textAlign: TextAlign.center,
                      style: t.bodySmall,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
          ],
          TextField(
            controller: _emailController,
            enabled: !_codeSent && !anyBusy,
            keyboardType: TextInputType.emailAddress,
            textInputAction: usesReviewPassword
                ? TextInputAction.next
                : TextInputAction.done,
            autofillHints: const [AutofillHints.email],
            decoration: const InputDecoration(
              labelText: 'Email address',
              floatingLabelBehavior: FloatingLabelBehavior.always,
              prefixIcon: Icon(
                Icons.mail_outline_rounded,
                color: SpColors.grape,
              ),
            ),
            onChanged: (_) {
              if (!_usesReviewPassword) _passwordController.clear();
              setState(() => _error = null);
            },
            onSubmitted: (_) {
              if (!_codeSent && !_usesReviewPassword) _sendCode();
            },
          ),
          if (usesReviewPassword) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _passwordController,
              enabled: !anyBusy,
              obscureText: true,
              autofillHints: const [AutofillHints.password],
              decoration: const InputDecoration(
                labelText: 'Password',
                prefixIcon: Icon(
                  Icons.lock_outline_rounded,
                  color: SpColors.grape,
                ),
              ),
              onSubmitted: (_) => _signInWithReviewPassword(),
            ),
          ] else if (_codeSent) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _codeController,
              autofocus: shouldAutofocusDigitField(context),
              enabled: !anyBusy,
              keyboardType: digitKeyboardType(context),
              textInputAction: TextInputAction.done,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              maxLength: 8,
              autofillHints: const [AutofillHints.oneTimeCode],
              decoration: const InputDecoration(
                labelText: 'Code from your email',
                prefixIcon: Icon(Icons.key_rounded, color: SpColors.grape),
              ),
              onSubmitted: (_) => _verify(),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: SpColors.coralSoft,
                borderRadius: BorderRadius.circular(SpRadii.sm),
                border: Border.all(
                  color: SpColors.coral.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: SpColors.coral,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _error!,
                      style: t.bodySmall?.copyWith(color: SpColors.ink),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_message != null) ...[
            const SizedBox(height: 12),
            Text(_message!, style: TextStyle(color: theme.colorScheme.primary)),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: SpColors.grape,
              foregroundColor: Colors.white,
            ),
            onPressed: anyBusy ? null : submit,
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
                    _codeSent || usesReviewPassword
                        ? Icons.login_rounded
                        : Icons.send_rounded,
                  ),
            label: Text(
              _codeSent
                  ? 'Let’s go'
                  : usesReviewPassword
                  ? 'Sign in'
                  : 'Send my sign-in code',
            ),
          ),
          if (_codeSent) ...[
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                TextButton(
                  onPressed: anyBusy ? null : _sendCode,
                  child: const Text('Resend code'),
                ),
                TextButton(
                  onPressed: anyBusy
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
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.lock_outline_rounded,
                size: 14,
                color: SpColors.inkSoft,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  'Kids never need an email or password.',
                  textAlign: TextAlign.center,
                  style: t.bodySmall,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BrandHeader extends StatelessWidget {
  const _BrandHeader({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    if (compact) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const BookFortLogo(size: 44),
          const SizedBox(width: 10),
          Text('BookFort', style: t.headlineMedium),
        ],
      );
    }
    return Column(
      children: [
        const BookFortLogo(size: 76),
        const SizedBox(height: 12),
        Text('BookFort', style: t.displaySmall),
        const SizedBox(height: 4),
        Text(
          'Big imagination. Your very own book.',
          textAlign: TextAlign.center,
          style: t.bodyMedium?.copyWith(color: SpColors.inkSoft),
        ),
      ],
    );
  }
}
