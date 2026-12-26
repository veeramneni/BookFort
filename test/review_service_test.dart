import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/data/sample_library.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_hub_screen.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/features/settings/settings_screen.dart';
import 'package:bookfort/services/app_info_service.dart';
import 'package:bookfort/services/review_service.dart';
import 'package:bookfort/services/subscription_service.dart';

class _FakeReviewStoreAdapter implements ReviewStoreAdapter {
  _FakeReviewStoreAdapter({
    this.available = true,
    this.requestCompleter,
  });

  bool available;
  bool throwOnRequest = false;
  Completer<void>? requestCompleter;

  int isAvailableCalls = 0;
  int requestReviewCalls = 0;
  int openStoreListingCalls = 0;
  String? lastAppStoreId;

  @override
  Future<bool> isAvailable() async {
    isAvailableCalls++;
    return available;
  }

  @override
  Future<void> requestReview() async {
    requestReviewCalls++;
    if (throwOnRequest) {
      throw Exception('Store channel unavailable');
    }
    if (requestCompleter != null) {
      await requestCompleter!.future;
    }
  }

  @override
  Future<void> openStoreListing({String? appStoreId}) async {
    openStoreListingCalls++;
    lastAppStoreId = appStoreId;
  }
}

class _StaticChildrenNotifier extends ChildrenNotifier {
  _StaticChildrenNotifier(this._initial);
  final List<ChildProfile> _initial;

  @override
  List<ChildProfile> build() => _initial;
}

class _StaticLibraryNotifier extends LibraryNotifier {
  _StaticLibraryNotifier(this._initial);
  final List<Book> _initial;

  @override
  List<Book> build() => _initial;
}

class _NoopSubscriptionService extends SubscriptionService {
  @override
  Future<SubscriptionSnapshot> loadSnapshot({String? appUserId}) async =>
      const SubscriptionSnapshot(
        isConfigured: false,
        isPro: false,
        planTitle: 'Free Plan',
        statusSummary: 'Free',
      );
}

Book _makeBook({
  required String id,
  bool isSample = false,
  BookStatus status = BookStatus.draft,
  int illustratedPages = 0,
}) {
  final now = DateTime.utc(2026, 12, 19);
  return Book(
    id: id,
    title: 'Story $id',
    storyIdea: 'An adventure',
    artStyleId: 'watercolor',
    ageBand: AgeBand.ages8to10,
    isSample: isSample,
    status: status,
    createdAt: now,
    updatedAt: now,
    authors: const [
      BookAuthor(childId: 'c1', nickname: 'Maya', avatarKey: 'dragon'),
    ],
    pages: [
      for (var i = 0; i < illustratedPages; i++)
        StoryPage(
          id: '$id-p$i',
          pageNumber: i + 1,
          authorChildId: 'c1',
          text: 'Page ${i + 1} text',
          imageRef: 'https://example.com/$id-$i.jpg',
          status: GenStatus.ready,
        ),
    ],
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ReviewService.hasEnoughEngagement', () {
    test('ignores bundled sample books', () {
      final sample = buildSampleBook(authorId: 'c1', authorName: 'Maya');
      expect(sample.isSample, isTrue);
      expect(sample.isPublished, isTrue);
      expect(sample.illustratedCount, greaterThanOrEqualTo(2));
      expect(ReviewService.hasEnoughEngagement([sample]), isFalse);
    });

    test('requires a published non-sample book or at least 2 illustrated pages', () {
      expect(
        ReviewService.hasEnoughEngagement([
          _makeBook(id: 'b1', illustratedPages: 1),
        ]),
        isFalse,
      );
      expect(
        ReviewService.hasEnoughEngagement([
          _makeBook(id: 'b1', illustratedPages: 2),
        ]),
        isTrue,
      );
      expect(
        ReviewService.hasEnoughEngagement([
          _makeBook(id: 'b1', illustratedPages: 1),
          _makeBook(id: 'b2', illustratedPages: 1),
        ]),
        isTrue,
      );
      expect(
        ReviewService.hasEnoughEngagement([
          _makeBook(id: 'b1', status: BookStatus.published),
        ]),
        isTrue,
      );
    });
  });

  group('ReviewService automatic triggers & throttling', () {
    test('skips without children or without engagement', () async {
      final adapter = _FakeReviewStoreAdapter();
      final service = ReviewService(
        adapter: adapter,
        targetPlatform: () => TargetPlatform.iOS,
        isWeb: () => false,
      );

      final published = _makeBook(id: 'b1', status: BookStatus.published);
      expect(
        await service.maybeRequestReviewForParentStudio(
          books: [published],
          hasChildren: false,
        ),
        isFalse,
      );
      expect(
        await service.maybeRequestReviewForParentStudio(
          books: [buildSampleBook(authorId: 'c1', authorName: 'Maya')],
          hasChildren: true,
        ),
        isFalse,
      );
      expect(adapter.requestReviewCalls, 0);
    });

    test('prompts once, enforces 90-day cooldown, and re-enables after cooldown', () async {
      var clock = DateTime.utc(2026, 12, 19);
      final adapter = _FakeReviewStoreAdapter();
      final service = ReviewService(
        adapter: adapter,
        now: () => clock,
        targetPlatform: () => TargetPlatform.iOS,
        isWeb: () => false,
      );
      final book = _makeBook(id: 'b1', illustratedPages: 2);

      // First eligible visit triggers prompt.
      expect(
        await service.maybeRequestReviewForParentStudio(
          books: [book],
          hasChildren: true,
        ),
        isTrue,
      );
      expect(adapter.requestReviewCalls, 1);

      // Follow-up PDF export during cooldown is skipped.
      clock = clock.add(const Duration(days: 30));
      expect(await service.maybeRequestReviewAfterPdfExport(book: book), isFalse);
      expect(adapter.requestReviewCalls, 1);

      // 89 days later: still inside cooldown.
      clock = DateTime.utc(2026, 12, 19).add(const Duration(days: 89));
      expect(await service.maybeRequestReviewAfterPdfExport(book: book), isFalse);
      expect(adapter.requestReviewCalls, 1);

      // 90 days later: allowed again.
      clock = DateTime.utc(2026, 12, 19).add(const Duration(days: 90));
      expect(await service.maybeRequestReviewAfterPdfExport(book: book), isTrue);
      expect(adapter.requestReviewCalls, 2);
    });

    test('does not burn cooldown when unavailable or when requestReview throws', () async {
      final adapter = _FakeReviewStoreAdapter(available: false);
      final service = ReviewService(
        adapter: adapter,
        targetPlatform: () => TargetPlatform.android,
        isWeb: () => false,
      );
      final book = _makeBook(id: 'b1', illustratedPages: 2);

      expect(await service.maybeRequestReviewAfterPdfExport(book: book), isFalse);
      expect(adapter.requestReviewCalls, 0);

      adapter.available = true;
      adapter.throwOnRequest = true;
      expect(await service.maybeRequestReviewAfterPdfExport(book: book), isFalse);
      expect(adapter.requestReviewCalls, 1);

      adapter.throwOnRequest = false;
      expect(await service.maybeRequestReviewAfterPdfExport(book: book), isTrue);
      expect(adapter.requestReviewCalls, 2);
    });

    test('skips PDF export prompt for sample book and guards concurrent calls', () async {
      final completer = Completer<void>();
      final adapter = _FakeReviewStoreAdapter(requestCompleter: completer);
      final service = ReviewService(
        adapter: adapter,
        targetPlatform: () => TargetPlatform.iOS,
        isWeb: () => false,
      );

      final sample = buildSampleBook(authorId: 'c1', authorName: 'Maya');
      expect(await service.maybeRequestReviewAfterPdfExport(book: sample), isFalse);

      final realBook = _makeBook(id: 'b1', illustratedPages: 1);
      final first = service.maybeRequestReviewAfterPdfExport(book: realBook);
      final second = service.maybeRequestReviewAfterPdfExport(book: realBook);
      completer.complete();

      expect(await first, isTrue);
      expect(await second, isFalse);
      expect(adapter.requestReviewCalls, 1);
    });
  });

  group('ReviewService.openManualRating', () {
    test('opens Play Store listing on Android and stamps cooldown', () async {
      final adapter = _FakeReviewStoreAdapter();
      final service = ReviewService(
        adapter: adapter,
        targetPlatform: () => TargetPlatform.android,
        isWeb: () => false,
      );

      expect(
        await service.openManualRating(),
        ManualRatingOutcome.openedStoreListing,
      );
      expect(adapter.openStoreListingCalls, 1);
      expect(adapter.lastAppStoreId, isNull);

      // Subsequent automatic prompt is throttled by the manual rating cooldown.
      expect(
        await service.maybeRequestReviewAfterPdfExport(
          book: _makeBook(id: 'b1', illustratedPages: 3),
        ),
        isFalse,
      );
      expect(adapter.requestReviewCalls, 0);
    });

    test('opens App Store listing on iOS when appleAppStoreId is configured', () async {
      final adapter = _FakeReviewStoreAdapter();
      final service = ReviewService(
        adapter: adapter,
        targetPlatform: () => TargetPlatform.iOS,
        isWeb: () => false,
        appStoreId: '6741234567',
      );

      expect(
        await service.openManualRating(),
        ManualRatingOutcome.openedStoreListing,
      );
      expect(adapter.openStoreListingCalls, 1);
      expect(adapter.lastAppStoreId, '6741234567');
    });

    test('falls back to native requestReview on iOS when appleAppStoreId is empty', () async {
      final adapter = _FakeReviewStoreAdapter();
      final service = ReviewService(
        adapter: adapter,
        targetPlatform: () => TargetPlatform.iOS,
        isWeb: () => false,
        appStoreId: '',
      );

      expect(
        await service.openManualRating(),
        ManualRatingOutcome.requestedInAppReview,
      );
      expect(adapter.openStoreListingCalls, 0);
      expect(adapter.requestReviewCalls, 1);
    });

    test('returns unavailable on web without calling adapter', () async {
      final adapter = _FakeReviewStoreAdapter();
      final service = ReviewService(
        adapter: adapter,
        isWeb: () => true,
      );

      expect(
        await service.openManualRating(),
        ManualRatingOutcome.unavailable,
      );
      expect(adapter.openStoreListingCalls, 0);
      expect(adapter.requestReviewCalls, 0);
    });
  });

  group('Widget integration', () {
    testWidgets('Parent Studio triggers review once when family has engagement', (
      tester,
    ) async {
      final adapter = _FakeReviewStoreAdapter();
      final reviewService = ReviewService(
        adapter: adapter,
        targetPlatform: () => TargetPlatform.iOS,
        isWeb: () => false,
      );
      final child = ChildProfile(
        id: 'c1',
        parentId: 'p1',
        nickname: 'Maya',
        avatarKey: 'dragon',
        ageBand: AgeBand.ages8to10,
        pinHash: 'hash',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            childrenProvider.overrideWith(() => _StaticChildrenNotifier([child])),
            libraryProvider.overrideWith(
              () => _StaticLibraryNotifier([
                _makeBook(id: 'b1', illustratedPages: 2),
              ]),
            ),
            reviewServiceProvider.overrideWithValue(reviewService),
            subscriptionServiceProvider.overrideWithValue(
              _NoopSubscriptionService(),
            ),
          ],
          child: MaterialApp(
            theme: SpTheme.light(),
            home: const FamilyHubScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(adapter.requestReviewCalls, 1);
    });

    testWidgets('Parent Studio does not trigger review for sample book only', (
      tester,
    ) async {
      final adapter = _FakeReviewStoreAdapter();
      final reviewService = ReviewService(
        adapter: adapter,
        targetPlatform: () => TargetPlatform.iOS,
        isWeb: () => false,
      );
      final child = ChildProfile(
        id: 'c1',
        parentId: 'p1',
        nickname: 'Maya',
        avatarKey: 'dragon',
        ageBand: AgeBand.ages8to10,
        pinHash: 'hash',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            childrenProvider.overrideWith(() => _StaticChildrenNotifier([child])),
            libraryProvider.overrideWith(
              () => _StaticLibraryNotifier([
                buildSampleBook(authorId: 'c1', authorName: 'Maya'),
              ]),
            ),
            reviewServiceProvider.overrideWithValue(reviewService),
            subscriptionServiceProvider.overrideWithValue(
              _NoopSubscriptionService(),
            ),
          ],
          child: MaterialApp(
            theme: SpTheme.light(),
            home: const FamilyHubScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(adapter.requestReviewCalls, 0);
    });

    testWidgets('Settings Screen Rate BookFort tile opens store rating', (
      tester,
    ) async {
      final adapter = _FakeReviewStoreAdapter();
      final reviewService = ReviewService(
        adapter: adapter,
        targetPlatform: () => TargetPlatform.android,
        isWeb: () => false,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            reviewServiceProvider.overrideWithValue(reviewService),
            subscriptionServiceProvider.overrideWithValue(
              _NoopSubscriptionService(),
            ),
            appVersionProvider.overrideWith(
              (_) async => const AppVersionInfo(
                appName: 'BookFort',
                version: '1.0.1',
                buildNumber: '4',
                platform: 'android',
                osMajor: '15',
              ),
            ),
          ],
          child: MaterialApp(
            theme: SpTheme.light(),
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final tile = find.text('Rate BookFort');
      await tester.scrollUntilVisible(tile, 200);
      expect(tile, findsOneWidget);

      await tester.tap(tile);
      await tester.pumpAndSettle();

      expect(adapter.openStoreListingCalls, 1);
    });
  });
}
