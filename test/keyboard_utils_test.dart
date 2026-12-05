import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/core/keyboard_utils.dart';
import 'package:bookfort/core/parental_gate_dialog.dart';
import 'package:bookfort/core/pin_dialog.dart';
import 'package:bookfort/core/pin_hasher.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/features/auth/sign_in_screen.dart';
import 'package:bookfort/services/auth_service.dart';

class _FakeAuthService extends AuthService {
  _FakeAuthService() : super(() => throw UnimplementedError());

  @override
  bool get isAppleSignInSupported => false;

  @override
  Future<void> sendEmailOtp(String email) async {}

  @override
  Future<void> verifyEmailOtp({
    required String email,
    required String token,
  }) async {}
}

void main() {
  group('iPad digit keyboard helpers', () {
    Future<({bool isIPad, TextInputType keyboardType, bool autofocus})> probe(
      WidgetTester tester, {
      required TargetPlatform platform,
      required Size size,
    }) async {
      late bool isIPad;
      late TextInputType keyboardType;
      late bool autofocus;

      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(size: size),
          child: MaterialApp(
            theme: ThemeData(platform: platform),
            home: Builder(
              builder: (context) {
                isIPad = isIPadLayout(context);
                keyboardType = digitKeyboardType(context);
                autofocus = shouldAutofocusDigitField(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      return (
        isIPad: isIPad,
        keyboardType: keyboardType,
        autofocus: autofocus,
      );
    }

    testWidgets('uses docked numbers keyboard without autofocus on iPad', (
      tester,
    ) async {
      final result = await probe(
        tester,
        platform: TargetPlatform.iOS,
        size: const Size(820, 1180),
      );
      expect(result.isIPad, isTrue);
      expect(
        result.keyboardType,
        const TextInputType.numberWithOptions(signed: true),
      );
      expect(result.autofocus, isFalse);
    });

    testWidgets('keeps number pad and autofocus on iPhone', (tester) async {
      final result = await probe(
        tester,
        platform: TargetPlatform.iOS,
        size: const Size(390, 844),
      );
      expect(result.isIPad, isFalse);
      expect(result.keyboardType, TextInputType.number);
      expect(result.autofocus, isTrue);
    });

    testWidgets('keeps number pad and autofocus on Android tablet', (
      tester,
    ) async {
      final result = await probe(
        tester,
        platform: TargetPlatform.android,
        size: const Size(820, 1180),
      );
      expect(result.isIPad, isFalse);
      expect(result.keyboardType, TextInputType.number);
      expect(result.autofocus, isTrue);
    });
  });

  group('Digit input fields on iPad', () {
    testWidgets(
      'ParentalGateDialog uses iPad-safe keyboard, done action, and digits-only filter',
      (tester) async {
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(820, 1180)),
            child: MaterialApp(
              theme: ThemeData(platform: TargetPlatform.iOS),
              home: Builder(
                builder: (context) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () => showParentalGateDialog(context),
                    child: const Text('Open Gate'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open Gate'));
        await tester.pumpAndSettle();

        final fieldFinder = find.widgetWithText(TextField, 'Answer');
        final field = tester.widget<TextField>(fieldFinder);
        expect(
          field.keyboardType,
          const TextInputType.numberWithOptions(signed: true),
        );
        expect(field.autofocus, isFalse);
        expect(field.textInputAction, TextInputAction.done);

        await tester.enterText(fieldFinder, '-4a2!');
        await tester.pump();
        expect(field.controller?.text, '42');
      },
    );

    testWidgets(
      'PinDialog uses iPad-safe keyboard, done action, and digits-only filter',
      (tester) async {
        final child = ChildProfile(
          id: 'child-1',
          parentId: 'parent-1',
          nickname: 'Maya',
          avatarKey: 'fox',
          ageBand: AgeBand.ages8to10,
          pinHash: PinHasher.hash('parent-1', '1234'),
        );

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(size: Size(820, 1180)),
            child: MaterialApp(
              theme: ThemeData(platform: TargetPlatform.iOS),
              home: Builder(
                builder: (context) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () => showPinDialog(context, child),
                    child: const Text('Open PIN'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open PIN'));
        await tester.pumpAndSettle();

        final fieldFinder = find.widgetWithText(TextField, '4-digit PIN');
        final field = tester.widget<TextField>(fieldFinder);
        expect(
          field.keyboardType,
          const TextInputType.numberWithOptions(signed: true),
        );
        expect(field.autofocus, isFalse);
        expect(field.textInputAction, TextInputAction.done);

        await tester.enterText(fieldFinder, '1a2-3b4');
        await tester.pump();
        expect(field.controller?.text, '1234');
      },
    );

    testWidgets(
      'SignInScreen email code field uses iPad-safe keyboard and digits-only filter',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authServiceProvider.overrideWithValue(_FakeAuthService()),
            ],
            child: MediaQuery(
              data: const MediaQueryData(size: Size(820, 1180)),
              child: MaterialApp(
                theme: ThemeData(platform: TargetPlatform.iOS),
                home: const SignInScreen(initialStep: OnboardingStep.signIn),
              ),
            ),
          ),
        );

        await tester.enterText(
          find.widgetWithText(TextField, 'Email address'),
          'parent@example.com',
        );
        await tester.tap(find.text('Send my sign-in code'));
        await tester.pumpAndSettle();

        final codeFinder = find.widgetWithText(
          TextField,
          'Code from your email',
        );
        final field = tester.widget<TextField>(codeFinder);
        expect(
          field.keyboardType,
          const TextInputType.numberWithOptions(signed: true),
        );
        expect(field.autofocus, isFalse);
        expect(field.textInputAction, TextInputAction.done);

        await tester.enterText(codeFinder, ' 123-456 ');
        await tester.pump();
        expect(field.controller?.text, '123456');
      },
    );
  });
}
