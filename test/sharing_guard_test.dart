import 'dart:async';

import 'package:bookfort/core/sharing_guard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final size in [
    const Size(390, 600),
    const Size(800, 600),
    const Size(1024, 768),
  ]) {
    testWidgets('Shared writing requires a reminder per child at $size', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Widget screen(int id) => MaterialApp(
        home: SharedWritingGuard(
          key: ValueKey(id),
          child: const Text('Editor'),
        ),
      );
      await tester.pumpWidget(screen(1));
      expect(find.text('Editor'), findsNothing);
      expect(find.text(onlineSafetyMessage), findsOneWidget);
      await tester.tap(find.text('I understand'));
      await tester.pumpAndSettle();
      expect(find.text('Editor'), findsOneWidget);
      await tester.pumpWidget(screen(2));
      expect(find.text('Editor'), findsNothing);
    });
  }
  testWidgets(
    'Repeated taps join one request and late success cannot approve a cancelled share',
    (tester) async {
      final pending = Completer<bool>();
      var sends = 0;
      var checks = 0;
      bool? approved;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  approved = await showDialog<bool>(
                    context: context,
                    builder: (_) => ParentSharingDialog(
                      action: 'share',
                      send: () async {
                        sends++;
                      },
                      verify: (_) {
                        checks++;
                        return pending.future;
                      },
                    ),
                  );
                },
                child: const Text('Share'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Email me a code'));
      await tester.pumpAndSettle();
      expect(sends, 1);
      await tester.enterText(find.byType(TextField), '123456');
      await tester.tap(find.text('Confirm'));
      await tester.tap(find.text('Confirm'));
      await tester.pump();
      expect(checks, 1);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      pending.complete(true);
      await tester.pumpAndSettle();
      expect(approved, false);
      expect(find.text('Share'), findsOneWidget);
    },
  );
}
