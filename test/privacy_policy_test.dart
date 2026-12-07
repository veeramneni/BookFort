import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/main.dart';
import 'package:bookfort/ui/privacy_policy_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final size in [
    const Size(390, 600),
    const Size(800, 600),
    const Size(1024, 768),
  ]) {
    testWidgets(
      'Bookshelf opens the full policy and returns at $size',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
            child: const BookFortApp(),
          ),
        );
        await tester.pumpAndSettle();
        final link = find.text('Privacy Policy');
        await tester.scrollUntilVisible(
          link,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(link);
        await tester.pumpAndSettle();
        expect(find.byType(PrivacyPolicyScreen), findsOneWidget);
        expect(find.text('Who receives information'), findsOneWidget);
        expect(find.text('Delete your BookFort account'), findsOneWidget);
        final contact = find.textContaining('Attn: BookFort Privacy');
        await tester.ensureVisible(contact);
        await tester.pumpAndSettle();
        expect(contact.hitTestable(), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.textContaining("Maya's Bookshelf"), findsOneWidget);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }
}
