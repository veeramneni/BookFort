import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/features/auth/consent_screen.dart';
import 'package:bookfort/features/auth/onboarding_providers.dart';
import 'package:bookfort/features/auth/sign_in_screen.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/main.dart';
import 'package:bookfort/services/auth_service.dart';

class _FakeAuthService extends AuthService {
  _FakeAuthService({required this.appleSupported})
    : super(() => throw UnimplementedError());

  final bool appleSupported;
  int appleSignInCalls = 0;
  String? lastOtpEmail;
  String? lastReviewPassword;

  @override
  bool get isAppleSignInSupported => appleSupported;

  @override
  Future<AppleSignInOutcome> signInWithApple() async {
    appleSignInCalls++;
    return AppleSignInOutcome.signedIn;
  }

  @override
  Future<void> sendEmailOtp(String email) async {
    lastOtpEmail = email;
  }

  @override
  Future<void> signInWithReviewPassword({
    required String email,
    required String password,
  }) async {
    expect(AuthService.isReviewEmail(email), isTrue);
    lastReviewPassword = password;
  }

  @override
  Future<void> verifyEmailOtp({
    required String email,
    required String token,
  }) async {}
}

void main() {
  test(
    'password sign-in rejects other addresses before contacting Supabase',
    () async {
      final auth = AuthService(
        () => throw StateError('Unexpected auth request'),
      );
      await expectLater(
        auth.signInWithReviewPassword(
          email: 'demo+other@bookfort.app',
          password: 'placeholder',
        ),
        throwsA(isA<AuthException>()),
      );
    },
  );

  testWidgets('only the review email prompts for a password', (tester) async {
    final auth = _FakeAuthService(appleSupported: false);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authServiceProvider.overrideWithValue(auth)],
        child: const MaterialApp(
          home: SignInScreen(initialStep: OnboardingStep.signIn),
        ),
      ),
    );

    final emailField = find.widgetWithText(TextField, 'Email address');
    expect(
      tester.widget<TextField>(emailField).decoration?.floatingLabelBehavior,
      FloatingLabelBehavior.always,
    );
    final passwordField = find.widgetWithText(TextField, 'Password');
    expect(passwordField, findsNothing);

    await tester.enterText(emailField, ' Demo@BookFort.app ');
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(passwordField).obscureText, isTrue);
    expect(find.text('Send my sign-in code'), findsNothing);

    await tester.enterText(passwordField, ' placeholder ');
    await tester.ensureVisible(find.text('Sign in'));
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(auth.lastReviewPassword, ' placeholder ');
    expect(auth.lastOtpEmail, isNull);

    await tester.enterText(emailField, 'parent@example.com');
    await tester.pumpAndSettle();
    expect(passwordField, findsNothing);
    await tester.ensureVisible(find.text('Send my sign-in code'));
    await tester.tap(find.text('Send my sign-in code'));
    await tester.pumpAndSettle();
    expect(auth.lastOtpEmail, 'parent@example.com');
    expect(find.text('Code from your email'), findsOneWidget);
  });

  test('native Apple sign-in is limited to the iOS app', () async {
    final auth = AuthService(() => throw StateError('Unexpected auth request'));
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    for (final platform in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = platform;
      final supported = !kIsWeb && platform == TargetPlatform.iOS;
      expect(auth.isAppleSignInSupported, supported, reason: platform.name);
      if (!supported) {
        await expectLater(
          auth.signInWithApple(),
          throwsA(isA<AuthException>()),
        );
      }
    }
  });

  testWidgets(
    'first family creates one author without needing a PIN and goes straight to a story',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({'sp.children.v2': '[]'});
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const BookFortApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Recent Activity'), findsNothing);
      await tester.ensureVisible(find.text('Let’s get ready'));
      await tester.tap(find.text('Let’s get ready'));
      await tester.pumpAndSettle();

      // First author dialog only shows nickname (no PIN required).
      expect(find.byType(TextField), findsOneWidget);
      await tester.tap(find.text('Ready for adventure'));
      await tester.pumpAndSettle();
      expect(container.read(childrenProvider), isEmpty);

      await tester.enterText(find.byType(TextField).first, 'Pip');
      await tester.tap(find.text('Ready for adventure'));
      await tester.pumpAndSettle();
      expect(find.text('Your turn, Pip!'), findsOneWidget);
      expect(container.read(childrenProvider), hasLength(1));
      expect(container.read(childrenProvider).first.hasPin, isFalse);
      expect(container.read(activeKidProvider), isNull);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Start my story'));
      await tester.pumpAndSettle();
      expect(container.read(activeKidProvider)?.nickname, 'Pip');
      expect(find.text('Next: Invent Your Characters'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'consent requires explicit AI permission, keeps collaboration optional, and personalizes subtitle for drafted child',
    (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(pendingChildDraftProvider.notifier)
          .save(const PendingChildDraft(nickname: 'Maya', avatarKey: 'dragon'));

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SpTheme.light(),
            home: const ConsentScreen(),
          ),
        ),
      );
      expect(
        find.text('One quick check before we open Maya’s bookshelf.'),
        findsOneWidget,
      );
      FilledButton button() => tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Agree & continue'),
      );
      expect(button().onPressed, isNull);
      await tester.ensureVisible(find.text('Allow co-authoring (optional)'));
      await tester.tap(find.text('Allow co-authoring (optional)'));
      await tester.pump();
      expect(button().onPressed, isNull);
      await tester.ensureVisible(
        find.text('Allow AI illustrations & writing help'),
      );
      await tester.tap(find.text('Allow AI illustrations & writing help'));
      await tester.pump();
      expect(button().onPressed, isNotNull);
    },
  );

  testWidgets(
    'streamlined onboarding lets parents peek at sample book, customize storyteller first, and sign in with Apple or email',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeAuth = _FakeAuthService(appleSupported: true);
      final container = ProviderContainer(
        overrides: [authServiceProvider.overrideWithValue(fakeAuth)],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SpTheme.light(),
            home: const SignInScreen(),
          ),
        ),
      );

      // Step 1: Welcome + sample book peek.
      expect(find.text('The Moon Dragon'), findsOneWidget);
      await tester.ensureVisible(find.text('Peek inside a sample book'));
      await tester.tap(find.text('Peek inside a sample book'));
      await tester.pumpAndSettle();
      expect(find.text('Sample book by BookFort'), findsOneWidget);
      expect(find.text('Page 1 of 6'), findsOneWidget);
      await tester.tap(find.byTooltip('Close preview'));
      await tester.pumpAndSettle();

      // Advance to Step 2: Storyteller setup.
      await tester.ensureVisible(find.text('Get Started'));
      await tester.tap(find.text('Get Started'));
      await tester.pumpAndSettle();
      expect(find.text('Meet your storyteller'), findsOneWidget);

      // Empty nickname validation.
      await tester.ensureVisible(find.text('Continue'));
      await tester.tap(find.text('Continue'));
      await tester.pump();
      expect(
        find.text('Pick a fun nickname (1–24 characters).'),
        findsOneWidget,
      );

      // Enter nickname & choose Fox sidekick.
      await tester.enterText(find.byType(TextField).first, 'Maya');
      await tester.pump();
      await tester.ensureVisible(find.text('🦊 Fox'));
      await tester.tap(find.text('🦊 Fox'));
      await tester.pump();
      await tester.ensureVisible(find.text('Next: Save Maya’s bookshelf'));
      await tester.tap(find.text('Next: Save Maya’s bookshelf'));
      await tester.pumpAndSettle();

      // Draft saved locally before sign-in.
      final draft = container.read(pendingChildDraftProvider);
      expect(draft?.nickname, 'Maya');
      expect(draft?.avatarKey, 'fox');

      // Step 3: Personalized grown-up sign-in with Apple + email OTP.
      expect(find.text('Save Maya’s bookshelf'), findsOneWidget);
      final appleButton = find.byType(SignInWithAppleButton);
      expect(
        tester.widget<SignInWithAppleButton>(appleButton).text,
        'Continue with Apple',
      );
      expect(
        tester.getCenter(find.text('or with email')).dx,
        closeTo(tester.getCenter(appleButton).dx, 0.5),
      );

      // Tapping Continue with Apple invokes AuthService.signInWithApple.
      await tester.ensureVisible(find.byType(SignInWithAppleButton));
      await tester.tap(find.byType(SignInWithAppleButton));
      await tester.pumpAndSettle();
      expect(fakeAuth.appleSignInCalls, 1);

      // Email validation without network request.
      await tester.ensureVisible(find.text('Send my sign-in code'));
      await tester.tap(find.text('Send my sign-in code'));
      await tester.pump();
      expect(find.text('Enter your email first.'), findsOneWidget);

      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      final emailField = find.widgetWithText(TextField, 'Email address');
      await tester.ensureVisible(emailField);
      await tester.enterText(emailField, 'parent@example.com');
      await tester.pumpAndSettle();
      expect(emailField.hitTestable(), findsOneWidget);

      final sendCode = find.text('Send my sign-in code');
      await tester.ensureVisible(sendCode);
      await tester.tap(sendCode);
      await tester.pumpAndSettle();
      expect(fakeAuth.lastOtpEmail, 'parent@example.com');

      final codeField = find.widgetWithText(TextField, 'Code from your email');
      await tester.ensureVisible(codeField);
      expect(codeField.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'returning parent shortcut skips kid setup and hides Apple button on non-Apple platforms',
    (tester) async {
      final fakeAuth = _FakeAuthService(appleSupported: false);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [authServiceProvider.overrideWithValue(fakeAuth)],
          child: MaterialApp(
            theme: SpTheme.light(),
            home: const SignInScreen(),
          ),
        ),
      );

      await tester.ensureVisible(find.text('I already have a family account'));
      await tester.tap(find.text('I already have a family account'));
      await tester.pumpAndSettle();

      expect(find.text('Grown-up sign-in'), findsOneWidget);
      expect(find.text('Sign in to your family’s bookshelf.'), findsOneWidget);
      expect(find.byType(SignInWithAppleButton), findsNothing);
      expect(find.text('Send my sign-in code'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'profile avatar defaults to initial letter and supports any custom emoji',
    (tester) async {
      final fakeAuth = _FakeAuthService(appleSupported: false);
      final container = ProviderContainer(
        overrides: [authServiceProvider.overrideWithValue(fakeAuth)],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SpTheme.light(),
            home: const SignInScreen(initialStep: OnboardingStep.kidSetup),
          ),
        ),
      );

      expect(find.text('Pick a profile avatar (optional)'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'Chikki');
      await tester.pump();
      expect(find.text('C Initial'), findsOneWidget);

      // Open custom emoji picker and pick a custom emoji.
      await tester.ensureVisible(find.text('+ Custom'));
      await tester.tap(find.text('+ Custom'));
      await tester.pumpAndSettle();
      expect(find.text('Pick any avatar emoji'), findsOneWidget);

      await tester.tap(find.text('🦋'));
      await tester.pump();
      await tester.tap(find.text('Use avatar'));
      await tester.pumpAndSettle();

      expect(find.text('🦋 Custom'), findsOneWidget);

      await tester.ensureVisible(find.text('Next: Save Chikki’s bookshelf'));
      await tester.tap(find.text('Next: Save Chikki’s bookshelf'));
      await tester.pumpAndSettle();

      final draft = container.read(pendingChildDraftProvider);
      expect(draft?.nickname, 'Chikki');
      expect(draft?.avatarKey, customEmojiAvatarKey('🦋'));
      expect(avatarEmojiForKey(draft!.avatarKey), '🦋');
      expect(tester.takeException(), isNull);
    },
  );

  test('AuthService.friendlyError hides raw Apple and network errors', () {
    final apple1000 = AuthService.friendlyError(
      const SignInWithAppleAuthorizationException(
        code: AuthorizationErrorCode.unknown,
        message: 'The operation couldn’t be completed. (com.apple.AuthenticationServices.AuthorizationError error 1000.)',
      ),
      isApple: true,
    );
    expect(apple1000, isNot(contains('1000')));
    expect(apple1000, isNot(contains('AuthenticationServices')));
    expect(apple1000, contains('email'));

    final appleFailed = AuthService.friendlyError(
      const SignInWithAppleAuthorizationException(
        code: AuthorizationErrorCode.failed,
        message: 'failed',
      ),
      isApple: true,
    );
    expect(appleFailed, contains('email'));

    final networkErr = AuthService.friendlyError(
      Exception('SocketException: Failed host lookup'),
    );
    expect(networkErr, contains('internet'));
  });
}
