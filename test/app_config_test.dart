import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/parent_profile.dart';
import 'package:bookfort/data/repositories/book_repository.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/book/page_editor_screen.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/services/app_config_service.dart';

class _CapRejectingCloudBookRepository extends BookRepository {
  _CapRejectingCloudBookRepository(this.serverBooks)
    : super(
        SupabaseClient(
          'https://example.supabase.co',
          'anon-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        ),
      );

  List<Book> serverBooks;
  String? insertPageError;
  String? savePageError;
  bool failSetPageCharacter = false;
  int? nextInsertPosition;
  int insertPageCalls = 0;
  int setTurnCalls = 0;
  int deletePageCalls = 0;

  @override
  Future<List<Book>> fetchBooks() async => [
    for (final b in serverBooks)
      b.copyWith(pages: [...b.pages], characters: [...b.characters]),
  ];

  @override
  Future<Map<String, List<BookActivityEvent>>> fetchRecentActivity({
    int limit = 60,
  }) async => const {};

  @override
  Future<void> savePage({
    required String bookId,
    required StoryPage page,
    required int pageNumber,
  }) async {
    if (savePageError != null) {
      throw Exception(savePageError);
    }
  }

  @override
  Future<int> insertPageAt({
    required String bookId,
    required String pageId,
    required String authorChildId,
    int? position,
  }) async {
    insertPageCalls++;
    if (insertPageError != null) {
      throw Exception(insertPageError);
    }
    var assigned = nextInsertPosition ?? position ?? 1;
    serverBooks = [
      for (final b in serverBooks)
        if (b.id == bookId)
          () {
            final mains = [...b.mainPages];
            assigned =
                nextInsertPosition ?? position ?? (mains.length + 1);
            final newPage = StoryPage(
              id: pageId,
              authorChildId: authorChildId,
              pageNumber: assigned,
            );
            final insertIdx = (assigned - 1).clamp(0, mains.length);
            mains.insert(insertIdx, newPage);
            final normalized = [
              for (var i = 0; i < mains.length; i++)
                mains[i].copyWith(pageNumber: i + 1),
            ];
            return b.copyWith(pages: [...normalized, ...b.endings]);
          }()
        else
          b,
    ];
    return assigned;
  }

  @override
  Future<void> setPageCharacter(
    String pageId,
    String characterId, {
    required bool present,
  }) async {
    if (failSetPageCharacter) {
      throw Exception('Simulated character tag failure');
    }
  }

  @override
  Future<void> deletePage(String pageId) async {
    deletePageCalls++;
  }

  @override
  Future<void> setTurn(String bookId, String childId) async {
    setTurnCalls++;
    serverBooks = [
      for (final b in serverBooks)
        if (b.id == bookId) b.copyWith(currentTurnChildId: childId) else b,
    ];
  }

  @override
  Future<void> insertActivity(BookActivityEvent event) async {}
}

class _StaticParentNotifier extends ParentNotifier {
  @override
  Future<ParentProfile?> build() async => const ParentProfile(
    id: devParentId,
    displayName: 'Grown-up',
    consentStatus: ConsentStatus.verified,
  );
}

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  group('AppConfig model', () {
    test('parses tier-resolved values and arbitrary future config keys', () {
      final config = AppConfig.fromJson({
        'plan_tier': 'pro',
        'is_pro': true,
        'values': {
          'max_main_pages_per_book': 40,
          'monthly_image_limit': 120,
          'enable_magic_stickers': true,
          'min_supported_version': '1.2.0',
        },
        'tiers': {
          'default': {
            'max_main_pages_per_book': 16,
            'monthly_image_limit': 15,
            'enable_magic_stickers': false,
          },
          'free': {
            'max_main_pages_per_book': 12,
            'monthly_image_limit': 15,
          },
          'pro': {
            'max_main_pages_per_book': 40,
            'monthly_image_limit': 120,
            'enable_magic_stickers': true,
          },
        },
      });

      expect(config.isPro, isTrue);
      expect(config.planTier, 'pro');
      expect(config.maxMainPagesPerBook, 40);
      expect(config.freeMaxMainPagesPerBook, 12);
      expect(config.proMaxMainPagesPerBook, 40);
      expect(config.monthlyImageLimit, 120);
      expect(config.freeMonthlyImageLimit, 15);
      expect(config.proMonthlyImageLimit, 120);
      expect(config.boolValue('enable_magic_stickers'), isTrue);
      expect(
        config.boolValueForTier('enable_magic_stickers', 'free'),
        isFalse,
      );
      expect(config.stringValue('min_supported_version'), '1.2.0');
      expect(config.intValue('missing_key', fallback: 7), 7);
    });

    test('preserves explicit JSON null as unlimited', () {
      final config = AppConfig.fromJson({
        'plan_tier': 'pro',
        'is_pro': true,
        'values': {
          'max_main_pages_per_book': null,
        },
        'tiers': {
          'default': {'max_main_pages_per_book': 16},
          'free': {'max_main_pages_per_book': 16},
          'pro': {'max_main_pages_per_book': null},
        },
      });

      expect(config.maxMainPagesPerBook, isNull);
      expect(config.proMaxMainPagesPerBook, isNull);
      expect(config.freeMaxMainPagesPerBook, 16);
    });
  });

  group('Dynamic page limit enforcement via app_config', () {
    test('insertPageAt respects tier-configured max_main_pages_per_book', () async {
      final freeConfig = AppConfig.fromJson({
        'plan_tier': 'free',
        'is_pro': false,
        'values': {'max_main_pages_per_book': 2},
      });
      final container = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          currentAppConfigProvider.overrideWithValue(freeConfig),
        ],
      );
      addTearDown(container.dispose);

      final kids = container.read(childrenProvider);
      final notifier = container.read(libraryProvider.notifier);
      final book = notifier.createBook(
        title: 'Config Limit Test',
        storyIdea: 'Testing dynamic page cap',
        artStyleId: 'watercolor',
        ageBand: AgeBand.ages8to10,
        authors: [kids.first],
        turnMode: TurnMode.solo,
      );

      // Book starts with 1 page; inserting 2nd page succeeds.
      final (p2, err2) = await notifier.insertPageAt(
        book.id,
        kids.first.id,
        position: 2,
      );
      expect(err2, isNull);
      expect(p2, isNotNull);

      // Inserting 3rd page hits the configured Free cap of 2.
      final (p3, err3) = await notifier.insertPageAt(
        book.id,
        kids.first.id,
        position: 3,
      );
      expect(p3, isNull);
      expect(err3, contains('2 pages'));
    });

    test('insertPageAt allows unlimited pages when configured as null', () async {
      final unlimitedConfig = AppConfig.fromJson({
        'plan_tier': 'pro',
        'is_pro': true,
        'values': {'max_main_pages_per_book': null},
      });
      final container = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          currentAppConfigProvider.overrideWithValue(unlimitedConfig),
        ],
      );
      addTearDown(container.dispose);

      final kids = container.read(childrenProvider);
      final notifier = container.read(libraryProvider.notifier);
      final book = notifier.createBook(
        title: 'Unlimited Plus Book',
        storyIdea: 'A very long adventure',
        artStyleId: 'watercolor',
        ageBand: AgeBand.ages8to10,
        authors: [kids.first],
        turnMode: TurnMode.solo,
      );

      for (var i = 2; i <= 22; i++) {
        final (page, err) = await notifier.insertPageAt(
          book.id,
          kids.first.id,
          position: i,
        );
        expect(err, isNull);
        expect(page, isNotNull);
      }
      expect(container.read(bookProvider(book.id))!.mainPages.length, 22);
    });

    testWidgets('PageEditorScreen shows Page limit badge from AppConfig', (
      tester,
    ) async {
      final cappedConfig = AppConfig.fromJson({
        'plan_tier': 'free',
        'is_pro': false,
        'values': {'max_main_pages_per_book': 2},
      });
      final container = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          currentAppConfigProvider.overrideWithValue(cappedConfig),
        ],
      );
      addTearDown(container.dispose);

      final kids = container.read(childrenProvider);
      container.read(activeKidProvider.notifier).enter(kids.first);
      final notifier = container.read(libraryProvider.notifier);
      final book = notifier.createBook(
        title: 'Two Page Story',
        storyIdea: 'Short story',
        artStyleId: 'watercolor',
        ageBand: AgeBand.ages8to10,
        authors: [kids.first],
        turnMode: TurnMode.solo,
      );
      notifier.addPage(book.id, kids.first.id);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: SpTheme.light(),
            home: PageEditorScreen(bookId: book.id),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Add Page'), findsNothing);
      expect(find.text('Page limit (2)'), findsOneWidget);
    });

    testWidgets(
      'Add Page confirms cloud insert before opening new page and drops cap rejections cleanly',
      (tester) async {
        const bookId = '22222222-2222-2222-2222-222222222222';
        final serverBook = Book(
          id: bookId,
          title: 'Cloud Cap Book',
          storyIdea: 'Co-author has RLS-hidden drafts on server',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: const [
            BookAuthor(childId: 'kid-maya', nickname: 'Maya', avatarKey: 'dragon'),
          ],
          turnMode: TurnMode.solo,
          currentTurnChildId: 'kid-maya',
          createdAt: DateTime(2026, 12, 7),
          updatedAt: DateTime(2026, 12, 7),
          pages: const [
            StoryPage(
              id: '33333333-3333-3333-3333-333333333333',
              authorChildId: 'kid-maya',
              pageNumber: 1,
              text: 'Page one text.',
            ),
          ],
        );
        final repo = _CapRejectingCloudBookRepository([serverBook])
          ..insertPageError =
              'PostgrestException: Maximum page limit (16 pages) reached for this book';

        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(true),
            bookRepositoryProvider.overrideWithValue(repo),
            parentProfileProvider.overrideWith(() => _StaticParentNotifier()),
            currentAppConfigProvider.overrideWithValue(AppConfig.defaults),
          ],
        );
        addTearDown(container.dispose);

        await container.read(parentProfileProvider.future);
        final kids = container.read(childrenProvider);
        container.read(activeKidProvider.notifier).enter(kids.first);
        await container.read(libraryProvider.notifier).refresh();

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: const PageEditorScreen(bookId: bookId),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Add Page'), findsOneWidget);
        await tester.tap(find.text('Add Page'));
        await tester.pumpAndSettle();

        expect(repo.insertPageCalls, 1);
        expect(container.read(bookProvider(bookId))!.pages.length, 1);
        expect(container.read(syncErrorProvider), isNull);
        expect(
          LocalStore(prefs).readPendingPageDrafts(devParentId),
          isEmpty,
        );
        expect(
          find.text('Maximum page limit (16 pages) reached for this book.'),
          findsOneWidget,
        );
        expect(find.text('Page 1 of 1'), findsOneWidget);
      },
    );

    test(
      'passTurn handles cloud page-cap rejection explicitly without queuing an unsavable page',
      () async {
        const bookId = '44444444-4444-4444-4444-444444444444';
        final serverBook = Book(
          id: bookId,
          title: 'Sibling Cap Book',
          storyIdea: 'Turn handoff at server page cap',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: const [
            BookAuthor(childId: 'kid-maya', nickname: 'Maya', avatarKey: 'dragon'),
            BookAuthor(childId: 'kid-leo', nickname: 'Leo', avatarKey: 'fox'),
          ],
          turnMode: TurnMode.takeTurns,
          currentTurnChildId: 'kid-maya',
          createdAt: DateTime(2026, 12, 7),
          updatedAt: DateTime(2026, 12, 7),
          pages: const [
            StoryPage(
              id: '55555555-5555-5555-5555-555555555555',
              authorChildId: 'kid-maya',
              pageNumber: 1,
              text: 'Maya wrote page one.',
            ),
          ],
        );
        final repo = _CapRejectingCloudBookRepository([serverBook])
          ..insertPageError =
              'PostgrestException: Maximum page limit (16 pages) reached for this book';

        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(true),
            bookRepositoryProvider.overrideWithValue(repo),
            parentProfileProvider.overrideWith(() => _StaticParentNotifier()),
            currentAppConfigProvider.overrideWithValue(AppConfig.defaults),
          ],
        );
        addTearDown(container.dispose);

        await container.read(parentProfileProvider.future);
        container.read(childrenProvider);
        await container.read(libraryProvider.notifier).refresh();

        final (nextId, notice) = await container
            .read(libraryProvider.notifier)
            .passTurn(bookId, 'kid-maya');

        expect(repo.setTurnCalls, 1);
        expect(repo.insertPageCalls, 1);
        expect(nextId, 'kid-leo');
        expect(
          notice,
          'Maximum page limit (16 pages) reached for this book.',
        );
        final updated = container.read(bookProvider(bookId))!;
        expect(updated.currentTurnChildId, 'kid-leo');
        expect(updated.pages.length, 1);
        expect(container.read(syncErrorProvider), isNull);
        expect(
          LocalStore(prefs).readPendingPageDrafts(devParentId),
          isEmpty,
        );
      },
    );

    testWidgets(
      'Free co-author on a Plus book uses server-resolved book cap for editor badge, insert, and turn handoff',
      (tester) async {
        const bookId = '66666666-6666-6666-6666-666666666666';
        final plusBook = Book(
          id: bookId,
          title: 'Shared Plus Adventure',
          storyIdea: 'Free co-author on a Plus family book',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: const [
            BookAuthor(
              childId: 'kid-maya',
              nickname: 'Maya',
              avatarKey: 'dragon',
              isOwner: true,
            ),
            BookAuthor(
              childId: 'kid-leo',
              nickname: 'Leo',
              avatarKey: 'fox',
            ),
          ],
          turnMode: TurnMode.takeTurns,
          currentTurnChildId: 'kid-maya',
          createdAt: DateTime(2026, 12, 7),
          updatedAt: DateTime(2026, 12, 7),
          hasServerMaxMainPages: true,
          serverMaxMainPages: 4,
          pages: const [
            StoryPage(
              id: '77777777-7777-7777-7777-777777777771',
              authorChildId: 'kid-maya',
              pageNumber: 1,
              text: 'Page 1',
            ),
            StoryPage(
              id: '77777777-7777-7777-7777-777777777772',
              authorChildId: 'kid-maya',
              pageNumber: 2,
              text: 'Page 2',
            ),
          ],
        );
        final repo = _CapRejectingCloudBookRepository([plusBook]);
        final freeParentConfig = AppConfig.fromJson({
          'plan_tier': 'free',
          'is_pro': false,
          'values': {'max_main_pages_per_book': 2},
        });

        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(true),
            bookRepositoryProvider.overrideWithValue(repo),
            parentProfileProvider.overrideWith(() => _StaticParentNotifier()),
            currentAppConfigProvider.overrideWithValue(freeParentConfig),
          ],
        );
        addTearDown(container.dispose);

        await container.read(parentProfileProvider.future);
        final kids = container.read(childrenProvider);
        container.read(activeKidProvider.notifier).enter(kids.first);
        await container.read(libraryProvider.notifier).refresh();

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: const PageEditorScreen(bookId: bookId),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Already at Free cap (2), but book's server-resolved Plus cap is 4:
        // Add Page stays visible and inserting page 3 succeeds.
        expect(find.text('Add Page'), findsOneWidget);
        expect(find.text('Page limit (2)'), findsNothing);

        final (p3, err3) = await container
            .read(libraryProvider.notifier)
            .insertPageAt(bookId, 'kid-maya');
        expect(err3, isNull);
        expect(p3, isNotNull);
        expect(container.read(bookProvider(bookId))!.mainPages.length, 3);

        // Passing turn at 3 pages creates page 4 under the book's 4-page cap.
        final (nextId, notice) = await container
            .read(libraryProvider.notifier)
            .passTurn(bookId, 'kid-maya');
        expect(nextId, 'kid-leo');
        expect(notice, isNull);
        expect(container.read(bookProvider(bookId))!.mainPages.length, 4);

        // Switch active kid to Leo (now their turn at 4/4 pages): badge shows 4
        // and inserting page 5 is blocked by the book's 4-page cap.
        container.read(activeKidProvider.notifier).enter(kids[1]);
        await tester.pumpAndSettle();
        expect(find.text('Add Page'), findsNothing);
        expect(find.text('Page limit (4)'), findsOneWidget);

        final (p5, err5) = await container
            .read(libraryProvider.notifier)
            .insertPageAt(bookId, 'kid-leo');
        expect(p5, isNull);
        expect(err5, contains('4 pages'));
      },
    );

    test('BookRepository.bookFromRow maps numeric, unlimited, and absent book limits', () {
      Map<String, dynamic> rawRow(String id) => {
        'id': id,
        'title': 'Test',
        'story_idea': '',
        'art_style': 'watercolor',
        'age_band': '8-10',
        'collab_mode': 'solo',
        'turn_mode': 'page',
        'status': 'draft',
        'created_at': '2026-12-07T00:00:00Z',
        'updated_at': '2026-12-07T00:00:00Z',
        'book_members': const [],
        'pages': const [],
        'characters': const [],
      };

      final capped = BookRepository.bookFromRow(
        rawRow('b1'),
        bookPageLimits: const {'b1': 32},
      );
      expect(capped.hasServerMaxMainPages, isTrue);
      expect(capped.effectiveMaxMainPages(16), 32);

      final unlimited = BookRepository.bookFromRow(
        rawRow('b2'),
        bookPageLimits: const {'b2': null},
      );
      expect(unlimited.hasServerMaxMainPages, isTrue);
      expect(unlimited.effectiveMaxMainPages(16), isNull);

      final fallback = BookRepository.bookFromRow(rawRow('b3'));
      expect(fallback.hasServerMaxMainPages, isFalse);
      expect(fallback.effectiveMaxMainPages(16), 16);
    });

    test(
      'cap rejection on queued draft preserves written text across refreshes instead of silently deleting it',
      () async {
        const bookId = '88888888-8888-8888-8888-888888888888';
        const draftPageId = '99999999-9999-9999-9999-999999999992';
        final serverBook = Book(
          id: bookId,
          title: 'Queued Draft Book',
          storyIdea: 'Preserves text on permanent cap rejection',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: const [
            BookAuthor(
              childId: 'kid-maya',
              nickname: 'Maya',
              avatarKey: 'dragon',
            ),
          ],
          turnMode: TurnMode.solo,
          currentTurnChildId: 'kid-maya',
          createdAt: DateTime(2026, 12, 7),
          updatedAt: DateTime(2026, 12, 7),
          pages: const [
            StoryPage(
              id: '99999999-9999-9999-9999-999999999991',
              authorChildId: 'kid-maya',
              pageNumber: 1,
              text: 'Saved page one.',
            ),
          ],
        );
        // Simulate a previously queued draft with written text persisted in outbox.
        await LocalStore(prefs).writePendingPageDrafts(devParentId, [
          {
            'book_id': bookId,
            'page_id': draftPageId,
            'author_child_id': 'kid-maya',
            'text': 'Do not lose my dragon story!',
            'page_number': 2,
            'is_alternate_ending': false,
            'character_ids': const <String>[],
          },
        ]);

        final repo = _CapRejectingCloudBookRepository([serverBook])
          ..savePageError =
              'PostgrestException: Maximum page limit (16 pages) reached for this book';

        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(true),
            bookRepositoryProvider.overrideWithValue(repo),
            parentProfileProvider.overrideWith(() => _StaticParentNotifier()),
            currentAppConfigProvider.overrideWithValue(AppConfig.defaults),
          ],
        );
        addTearDown(container.dispose);

        await container.read(parentProfileProvider.future);
        final kids = container.read(childrenProvider);
        container.read(activeKidProvider.notifier).enter(kids.first);
        await container.read(libraryProvider.notifier).refresh();

        // Retry triggers permanent server cap rejection for the queued draft.
        await container.read(libraryProvider.notifier).retryPendingSync();

        // Outbox is cleared so it won't retry forever, but the draft text is preserved!
        expect(LocalStore(prefs).readPendingPageDrafts(devParentId), isEmpty);
        expect(
          container.read(syncErrorProvider),
          'Maximum page limit (16 pages) reached for this book.',
        );
        var book = container.read(bookProvider(bookId))!;
        var preserved = book.pages.where((p) => p.id == draftPageId).firstOrNull;
        expect(preserved, isNotNull);
        expect(preserved!.text, 'Do not lose my dragon story!');
        expect(preserved.note, contains('Your words are still here'));

        // A subsequent refresh must still preserve the local-only draft's words.
        await container.read(libraryProvider.notifier).refresh();
        book = container.read(bookProvider(bookId))!;
        preserved = book.pages.where((p) => p.id == draftPageId).firstOrNull;
        expect(preserved?.text, 'Do not lose my dragon story!');

        // Explicit deletion removes it locally without calling server deletePage.
        final delErr = await container
            .read(libraryProvider.notifier)
            .deletePage(bookId, draftPageId);
        expect(delErr, isNull);
        expect(repo.deletePageCalls, 0);
        expect(
          container
              .read(bookProvider(bookId))!
              .pages
              .any((p) => p.id == draftPageId),
          isFalse,
        );
      },
    );

    test(
      'appending normalizes gapped local page numbers and succeeds even if character pre-tagging fails',
      () async {
        const bookId = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
        final serverBook = Book(
          id: bookId,
          title: 'Gapped Numbering Book',
          storyIdea: 'Testing contiguous normalization and character tag resilience',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: const [
            BookAuthor(
              childId: 'kid-maya',
              nickname: 'Maya',
              avatarKey: 'dragon',
            ),
          ],
          turnMode: TurnMode.solo,
          currentTurnChildId: 'kid-maya',
          createdAt: DateTime(2026, 12, 7),
          updatedAt: DateTime(2026, 12, 7),
          pages: const [
            StoryPage(
              id: 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbb1',
              authorChildId: 'kid-maya',
              pageNumber: 1,
              text: 'Page one',
              characterIds: ['char-1'],
            ),
            StoryPage(
              id: 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbb3',
              authorChildId: 'kid-maya',
              pageNumber: 3, // gap before normalization
              text: 'Page three',
              characterIds: ['char-1'],
            ),
          ],
        );
        final repo = _CapRejectingCloudBookRepository([serverBook])
          ..nextInsertPosition = 3
          ..failSetPageCharacter = true;

        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(true),
            bookRepositoryProvider.overrideWithValue(repo),
            parentProfileProvider.overrideWith(() => _StaticParentNotifier()),
            currentAppConfigProvider.overrideWithValue(AppConfig.defaults),
          ],
        );
        addTearDown(container.dispose);

        await container.read(parentProfileProvider.future);
        await container.read(libraryProvider.notifier).refresh();

        final (newPage, err) = await container
            .read(libraryProvider.notifier)
            .insertPageAt(bookId, 'kid-maya');

        // Page creation succeeded on server so it must NOT report failure even
        // though secondary character pre-tagging threw.
        expect(err, isNull);
        expect(newPage, isNotNull);
        expect(newPage!.characterIds, isEmpty);

        // Local main page numbers match server's contiguous 1, 2, 3 normalization.
        final mains = container.read(bookProvider(bookId))!.mainPages;
        expect([for (final p in mains) p.pageNumber], [1, 2, 3]);
      },
    );
  });
}
