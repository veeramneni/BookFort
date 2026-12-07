import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/services/app_info_service.dart';
import 'package:bookfort/services/content_report_service.dart';
import 'package:bookfort/ui/coach_bubble.dart';
import 'package:bookfort/ui/illustration_frame.dart';
import 'package:bookfort/ui/report_content_sheet.dart';

class _RecordingContentReportService extends ContentReportService {
  _RecordingContentReportService({this.errorToReturn})
    : super(() => throw UnimplementedError());

  final String? errorToReturn;
  int calls = 0;
  ReportedContentType? lastContentType;
  ContentReportReason? lastReason;
  String? lastBookId;
  String? lastTargetId;
  String? lastExcerpt;
  String? lastDetails;
  String? lastVersion;
  String? lastPlatform;

  @override
  Future<String?> submit({
    required ReportedContentType contentType,
    required ContentReportReason reason,
    String? bookId,
    String? targetId,
    String? outputExcerpt,
    String details = '',
    required String appVersion,
    required String platform,
  }) async {
    calls++;
    lastContentType = contentType;
    lastReason = reason;
    lastBookId = bookId;
    lastTargetId = targetId;
    lastExcerpt = outputExcerpt;
    lastDetails = details;
    lastVersion = appVersion;
    lastPlatform = platform;
    return errorToReturn;
  }
}

void main() {
  testWidgets(
    'IllustrationFrame hides Report content on empty sketch and submits report when artwork is present',
    (tester) async {
      final recorder = _RecordingContentReportService();

      // 1. Empty sketch (no artwork) should NOT show Report content button.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            contentReportServiceProvider.overrideWithValue(recorder),
            appVersionProvider.overrideWith(
              (_) async => const AppVersionInfo(
                appName: 'BookFort',
                version: '1.2.3',
                buildNumber: '42',
                platform: 'android',
              ),
            ),
          ],
          child: MaterialApp(
            theme: SpTheme.light(),
            home: Scaffold(
              body: SizedBox.square(
                dimension: 300,
                child: IllustrationFrame(
                  style: artStylePresets.first,
                  onReport: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('Report content'), findsNothing);

      // 2. Painted artwork shows Report content button and submits report in-app.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            contentReportServiceProvider.overrideWithValue(recorder),
            appVersionProvider.overrideWith(
              (_) async => const AppVersionInfo(
                appName: 'BookFort',
                version: '1.2.3',
                buildNumber: '42',
                platform: 'android',
              ),
            ),
          ],
          child: MaterialApp(
            theme: SpTheme.light(),
            home: Scaffold(
              body: Builder(
                builder: (context) => SizedBox.square(
                  dimension: 300,
                  child: IllustrationFrame(
                    style: artStylePresets.first,
                    imageRef: 'asset:assets/styles/watercolor.jpg',
                    bookId: 'book-123',
                    onReport: () => showReportContentSheet(
                      context,
                      contentType: ReportedContentType.pageIllustration,
                      bookId: 'book-123',
                      targetId: 'page-456',
                      outputExcerpt: 'books/book-123/pages/page-456.png',
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('Report content'), findsOneWidget);
      await tester.tap(find.byTooltip('Report content'));
      await tester.pumpAndSettle();

      expect(find.text('Report content'), findsOneWidget);
      await tester.tap(find.text('😨 Scary or upsetting'));
      await tester.enterText(
        find.byType(TextField),
        'The dragon looked too frightening for a 6-year-old.',
      );
      await tester.ensureVisible(find.text('Send Report'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send Report'));
      await tester.pumpAndSettle();

      expect(recorder.calls, 1);
      expect(recorder.lastContentType, ReportedContentType.pageIllustration);
      expect(recorder.lastReason, ContentReportReason.scary);
      expect(recorder.lastBookId, 'book-123');
      expect(recorder.lastTargetId, 'page-456');
      expect(recorder.lastExcerpt, 'books/book-123/pages/page-456.png');
      expect(
        recorder.lastDetails,
        'The dragon looked too frightening for a 6-year-old.',
      );
      expect(recorder.lastVersion, '1.2.3+42');
      expect(recorder.lastPlatform, 'android');
      expect(
        find.text('Thanks for reporting. Our team will review this content.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'CoachBubble and PolishBubble expose Report content action for Hoot AI responses',
    (tester) async {
      final recorder = _RecordingContentReportService();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            contentReportServiceProvider.overrideWithValue(recorder),
            appVersionProvider.overrideWith(
              (_) async => const AppVersionInfo(
                appName: 'BookFort',
                version: '1.2.3',
                buildNumber: '42',
                platform: 'android',
              ),
            ),
          ],
          child: MaterialApp(
            theme: SpTheme.light(),
            home: Scaffold(
              body: Builder(
                builder: (context) => SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      CoachBubble(
                        suggestion: const HelperSuggestion(
                          questions: ['What sound does the forest make?'],
                          wordIdeas: ['rustling', 'whisper'],
                        ),
                        onWord: (_) {},
                        onClose: () {},
                        onReport: () => showReportContentSheet(
                          context,
                          contentType: ReportedContentType.hootResponse,
                          bookId: 'book-1',
                          targetId: 'page-1',
                          outputExcerpt: 'What sound does the forest make?',
                        ),
                      ),
                      const SizedBox(height: 16),
                      PolishBubble(
                        fixes: const [
                          TextFixSuggestion(
                            original: 'teh',
                            replacement: 'the',
                            reason: 'Spelling',
                          ),
                        ],
                        loading: false,
                        onAccept: (_) {},
                        onDismiss: (_) {},
                        onClose: () {},
                        onReport: () => showReportContentSheet(
                          context,
                          contentType: ReportedContentType.hootPolish,
                          bookId: 'book-1',
                          targetId: 'page-1',
                          outputExcerpt: 'teh -> the (Spelling)',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Both CoachBubble and PolishBubble render a Report content action.
      final reportButtons = find.byTooltip('Report content');
      expect(reportButtons, findsNWidgets(2));

      // Report Hoot's story-helper response.
      await tester.tap(reportButtons.first);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Send Report'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send Report'));
      await tester.pumpAndSettle();

      expect(recorder.calls, 1);
      expect(recorder.lastContentType, ReportedContentType.hootResponse);
      expect(recorder.lastReason, ContentReportReason.inappropriate);
      expect(recorder.lastExcerpt, 'What sound does the forest make?');

      // Report Hoot's spelling & grammar tip.
      await tester.tap(reportButtons.last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Send Report'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send Report'));
      await tester.pumpAndSettle();

      expect(recorder.calls, 2);
      expect(recorder.lastContentType, ReportedContentType.hootPolish);
      expect(recorder.lastExcerpt, 'teh -> the (Spelling)');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Report content sheet shows inline error when submission fails', (
    tester,
  ) async {
    final recorder = _RecordingContentReportService(
      errorToReturn: 'Could not send your report right now.',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          contentReportServiceProvider.overrideWithValue(recorder),
          appVersionProvider.overrideWith(
            (_) async => const AppVersionInfo(
              appName: 'BookFort',
              version: '1.2.3',
              buildNumber: '42',
              platform: 'android',
            ),
          ),
        ],
        child: MaterialApp(
          theme: SpTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showReportContentSheet(
                  context,
                  contentType: ReportedContentType.characterPortrait,
                  bookId: 'book-1',
                  targetId: 'char-1',
                ),
                child: const Text('Open Report'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Open Report'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Send Report'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send Report'));
    await tester.pumpAndSettle();

    expect(recorder.calls, 1);
    expect(find.text('Could not send your report right now.'), findsOneWidget);
    expect(find.text('Report content'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test(
    'ContentReportService does not fake success in offline/demo mode',
    () async {
      final service = ContentReportService(() => throw UnimplementedError());
      final err = await service.submit(
        contentType: ReportedContentType.pageNarration,
        reason: ContentReportReason.inappropriate,
        bookId: 'sample-1',
        targetId: 'page-1',
        outputExcerpt: 'Narration text',
        appVersion: '1.2.3+42',
        platform: 'android',
      );
      expect(err, isNotNull);
      expect(err, contains('signed in'));
      expect(ReportedContentType.pageNarration.code, 'page_narration');
    },
  );
}
