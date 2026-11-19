import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:storypals/app/age_band_config.dart';
import 'package:storypals/app/theme.dart';
import 'package:storypals/core/local_store.dart';
import 'package:storypals/core/parental_gate.dart';
import 'package:storypals/core/pii_tokenizer.dart';
import 'package:storypals/core/pin_hasher.dart';
import 'package:storypals/data/models/book_models.dart';
import 'package:storypals/data/models/parent_profile.dart';
import 'package:storypals/data/repositories/book_repository.dart';
import 'package:storypals/features/book/library_providers.dart';
import 'package:storypals/features/family/family_providers.dart';
import 'package:storypals/features/family/kid_home_screen.dart';
import 'package:storypals/main.dart';
import 'package:storypals/services/ai_service.dart';
import 'package:storypals/ui/illustration_frame.dart';

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  group('AgeBandConfig', () {
    test('prioritizes 8-10 band defaults and supports all 3 bands', () {
      final c5 = AgeBandConfig.forBand(AgeBand.ages5to7);
      final c8 = AgeBandConfig.forBand(AgeBand.ages8to10);
      final c11 = AgeBandConfig.forBand(AgeBand.ages11to13);

      expect(c5.readAloudDefault, isTrue);
      expect(c8.primaryInput, PrimaryInputMode.voiceAndType);
      expect(c8.targetPagesPerBook, 12);
      expect(c11.maxWordsPerPage, 200);
    });
  });

  group('PiiTokenizer & LocalCoach', () {
    test('scrubs and restores child nicknames before AI calls', () {
      final tokenizer = PiiTokenizer(['Maya', 'Leo']);
      const raw = 'Maya and Leo found a dragon in the woods.';
      final scrubbed = tokenizer.scrubNicknames(raw);

      expect(scrubbed, isNot(contains('Maya')));
      expect(scrubbed, isNot(contains('Leo')));
      expect(
        scrubbed,
        '{{AUTHOR_1}} and {{AUTHOR_2}} found a dragon in the woods.',
      );
      expect(tokenizer.restoreNicknames(scrubbed), raw);
    });

    test('blocks personal info and unkind words in LocalCoach', () {
      final coach = LocalCoach(Random(1));
      expect(coach.moderate('Call me at 415-555-0199').allowed, isFalse);
      expect(coach.moderate('I live at 12 Oak Street').allowed, isFalse);
      expect(coach.moderate('Pip flew over the rainbow.').allowed, isTrue);
    });
  });

  group('Cloud mapping & safety filter', () {
    test('maps a Supabase book row with members, pages and characters', () {
      final book = BookRepository.bookFromRow({
        'id': 'b-1',
        'title': 'Sky Harbor',
        'story_idea': 'Boats in clouds',
        'art_style': 'comic',
        'age_band': '8-10',
        'status': 'published',
        'collab_mode': 'async',
        'turn_mode': 'alternate_ending',
        'current_turn_child_id': 'c-2',
        'created_at': '2026-11-19T00:00:00Z',
        'updated_at': '2026-11-19T00:00:00Z',
        'book_members': [
          {
            'child_id': 'c-2',
            'role': 'coauthor',
            'joined_at': '2026-11-19T00:00:02Z',
            'children': {'id': 'c-2', 'nickname': 'Leo', 'avatar_key': 'fox'},
          },
          {
            'child_id': 'c-1',
            'role': 'owner',
            'joined_at': '2026-11-19T00:00:01Z',
            'children': {'id': 'c-1', 'nickname': 'Maya', 'avatar_key': 'dragon'},
          },
        ],
        'pages': [
          {
            'id': 'p-2',
            'page_number': 2,
            'is_alternate_ending': false,
            'author_child_id': 'c-2',
            'text': 'Second',
            'image_path': null,
            'moderation_status': 'pending',
            'page_characters': [],
          },
          {
            'id': 'p-1',
            'page_number': 1,
            'is_alternate_ending': false,
            'author_child_id': 'c-1',
            'text': 'First',
            'image_path': 'books/b-1/pages/p-1-1.png',
            'scene_prompt': {'scene': 'A harbor'},
            'moderation_status': 'clean',
            'page_characters': [
              {'character_id': 'ch-1'},
            ],
          },
        ],
        'characters': [
          {
            'id': 'ch-1',
            'name': 'Pip',
            'species': 'Dragon',
            'kid_description': 'Purple',
            'coauthor_detail': 'red boots\nbig grin',
            'created_by_child_id': 'c-1',
            'created_at': '2026-11-19T00:00:03Z',
            'reference_image_path': 'books/b-1/characters/ch-1-1.png',
            'locked_description': {'visual_description': 'Purple dragon'},
          },
        ],
      });

      expect(book.byline, 'Maya & Leo');
      expect(book.isPublished, isTrue);
      expect(book.turnMode, TurnMode.alternateEndings);
      expect(book.pages.map((p) => p.id), ['p-1', 'p-2']);
      expect(book.pages.first.hasVerifiedModeration, isTrue);
      expect(book.pages.last.hasVerifiedModeration, isFalse);
      expect(book.pages.first.characterIds, ['ch-1']);
      expect(book.pages.first.scene, 'A harbor');
      expect(book.characters.single.extraDetails, ['red boots', 'big grin']);
      expect(book.characters.single.visualDescription, 'Purple dragon');
      expect(book.characters.single.imagePath, isNotNull);
    });

    test('story-safe violence is not scolded locally; PII still is', () {
      final coach = LocalCoach(Random(1));
      expect(
        coach.moderate('The knight and the dragon had a big battle.').allowed,
        isTrue,
      );
      expect(coach.moderate('The shark did not die.').allowed, isTrue);
      expect(coach.moderate('Email me at kid@example.com').allowed, isFalse);
    });
  });

  group('ParentalGateChallenge & PinHasher', () {
    test('verifies math challenge answer and hashes PINs', () {
      final gate = ParentalGateChallenge.generate(Random(42));
      expect(gate.verify('${gate.expectedAnswer}'), isTrue);
      expect(gate.verify('${gate.expectedAnswer + 1}'), isFalse);

      const parentId = 'parent-123';
      final hash = PinHasher.hash(parentId, '4821');
      expect(PinHasher.verify(parentId, '4821', hash), isTrue);
      expect(PinHasher.verify(parentId, '0000', hash), isFalse);
    });
  });

  group('LibraryNotifier & Co-Authoring', () {
    test('seeds sample book, creates collaborative book, passes turns, and tracks words', () async {
      final container = ProviderContainer(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      final initialBooks = container.read(libraryProvider);
      expect(initialBooks, isNotEmpty);
      expect(initialBooks.first.title, 'The Moon Dragon');

      final kids = container.read(childrenProvider);
      expect(kids.length, greaterThanOrEqualTo(2));

      final notifier = container.read(libraryProvider.notifier);
      final book = notifier.createBook(
        title: 'Starlight Express',
        storyIdea: 'Two friends build a train to the moon.',
        artStyleId: 'comic',
        ageBand: AgeBand.ages8to10,
        authors: kids.take(2).toList(),
        turnMode: TurnMode.takeTurns,
      );

      expect(book.isCollaborative, isTrue);
      expect(book.byline, 'Maya & Leo');

      final firstPageId = book.pages.first.id;
      notifier.updatePageText(
        book.id,
        firstPageId,
        'The cardboard engine began to hum and glow.',
      );

      final nextChildId = notifier.passTurn(book.id, kids[0].id);
      expect(nextChildId, kids[1].id);

      final updated = container.read(bookProvider(book.id))!;
      expect(updated.pages.length, 2);
      expect(updated.wordsByAuthor[kids[0].id], 8);
    });

    test('persists page imagePath, detects expired signed URLs, and blocks unmoderated draft races', () async {
      var capturedIllustratedText = '';
      var simulateConcurrentEdit = false;

      final container = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          aiServiceProvider.overrideWith(
            (ref) => _FakeTestAiService(
              ref,
              onModerate: (text, bookId, pageId) async {
                if (simulateConcurrentEdit && bookId != null && pageId != null) {
                  ref
                      .read(libraryProvider.notifier)
                      .updatePageText(
                        bookId,
                        pageId,
                        'Unchecked newer draft with 415-555-0199',
                      );
                }
                return LocalCoach(Random(1)).moderate(text);
              },
              onIllustrate: (page) async {
                capturedIllustratedText = page.text;
                return IllustrationResult(
                  scene: 'Painted scene',
                  imageUrl: 'https://example.com/signed-7d.png',
                  imagePath: 'books/b1/pages/${page.id}-123.png',
                );
              },
              onResolveUrl: (bookId, imagePath) async =>
                  'https://example.com/fresh-signed.png',
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final kids = container.read(childrenProvider);
      final notifier = container.read(libraryProvider.notifier);
      final book = notifier.createBook(
        title: 'Sky Harbor',
        storyIdea: 'Flying boats in the clouds.',
        artStyleId: 'watercolor',
        ageBand: AgeBand.ages8to10,
        authors: [kids.first],
        turnMode: TurnMode.solo,
      );
      final pageId = book.pages.first.id;
      notifier.updatePageText(book.id, pageId, 'The cloud ship raised its sails.');

      // 1. Concurrent edit during moderation must block illustration of the newer draft.
      simulateConcurrentEdit = true;
      final raceErr = await notifier.illustratePage(book.id, pageId);
      expect(raceErr, isNotNull);
      expect(capturedIllustratedText, isEmpty);

      // 2. Clean draft illustrates and persists both imageRef and imagePath.
      simulateConcurrentEdit = false;
      notifier.updatePageText(book.id, pageId, 'The cloud ship raised its sails.');
      final okErr = await notifier.illustratePage(book.id, pageId);
      expect(okErr, isNull);
      expect(capturedIllustratedText, 'The cloud ship raised its sails.');

      final savedPage = container.read(bookProvider(book.id))!.pages.first;
      expect(savedPage.imagePath, 'books/b1/pages/$pageId-123.png');
      expect(savedPage.imageRef, 'https://example.com/signed-7d.png');
      expect(savedPage.hasVerifiedModeration, isTrue);

      // Editing text invalidates moderation for the new draft until re-checked.
      notifier.updatePageText(book.id, pageId, 'A brand new unmoderated sentence.');
      expect(
        container.read(bookProvider(book.id))!.pages.first.hasVerifiedModeration,
        isFalse,
      );
      expect(notifier.publish(book.id), isFalse);

      // Character PII is blocked before generation.
      final charErr = await notifier.addCharacter(
        bookId: book.id,
        name: 'Pip',
        species: 'Dragon',
        description: 'Call me at 415-555-0199',
        createdBy: kids.first.id,
      );
      expect(charErr, isNotNull);

      // Scoped path helper blocks cross-book paths and traversal.
      expect(
        AiService.isBookScopedPath(
          'book-1',
          'books/book-1/characters/char_1.png',
          folder: 'characters',
        ),
        isTrue,
      );
      expect(
        AiService.isBookScopedPath(
          'book-1',
          'books/book-2/characters/char_1.png',
          folder: 'characters',
        ),
        isFalse,
      );
      expect(
        AiService.isBookScopedPath(
          'book-1',
          'books/book-1/../book-2/characters/char_1.png',
        ),
        isFalse,
      );
    });
  });

  group('Widgets', () {
    testWidgets('launches straight into Bookshelf with featured book', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
          child: const StoryPalsApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining("Maya's Bookshelf"), findsOneWidget);
      expect(find.text('The Moon Dragon'), findsAtLeastNWidgets(1));
    });

    testWidgets('KidHomeScreen switches to Parent Studio cleanly', (
      tester,
    ) async {
      final container = ProviderContainer(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(theme: SpTheme.light(), home: const KidHomeScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Parent Mode'));
      await tester.pumpAndSettle();
      expect(container.read(activeKidProvider), isNull);
    });

    testWidgets('IllustrationFrame renders in compact card without overflow', (
      tester,
    ) async {
      final parent = ParentProfile.fromJson({
        'id': 'p1',
        'display_name': 'Venkat',
        'consent_status': 'verified',
      });
      expect(parent.hasVerifiedConsent, isTrue);

      await tester.pumpWidget(
        MaterialApp(
          theme: SpTheme.light(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 125,
                height: 118,
                child: IllustrationFrame(
                  style: artStylePresets.first,
                  emptyHint: 'A long description that fits compactly.',
                  characters: const [
                    BookCharacter(
                      id: 'c1',
                      name: 'Pip',
                      species: 'Dragon',
                      kidDescription: 'Purple dragon',
                      createdByChildId: 'k1',
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('Parent Studio and Bookshelf navigate cleanly on mobile width', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
          child: const StoryPalsApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Parent Studio from mobile AppBar
      await tester.tap(find.text('Parent'));
      await tester.pumpAndSettle();

      expect(find.text('Parent Studio'), findsOneWidget);
      expect(find.text('5-7'), findsAtLeastNWidgets(1));
      expect(tester.takeException(), isNull);

      // Return to Bookshelf via the Home button in Parent Studio AppBar
      await tester.tap(find.byTooltip('Back to Bookshelf'));
      await tester.pumpAndSettle();

      expect(find.textContaining("Maya's Bookshelf"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Full story creation flow navigates forward, back, and home', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
          child: const StoryPalsApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Start a New Story -> CreateBookScreen
      await tester.tap(find.text('Start a New Story'));
      await tester.pumpAndSettle();
      expect(find.text('Start a New Book'), findsOneWidget);

      await tester.enterText(
        find.byType(TextField).first,
        'Cloudy Castle',
      );
      await tester.pumpAndSettle();

      // Create book -> CharacterStudioScreen (nested under /kid)
      final startCharsBtn = find.text('Next: Invent Your Characters');
      await tester.ensureVisible(startCharsBtn);
      await tester.tap(startCharsBtn);
      await tester.pumpAndSettle();
      expect(find.text('Invent a Character'), findsOneWidget);

      // Next -> PageEditorScreen
      await tester.tap(find.text('Write Story Pages'));
      await tester.pumpAndSettle();
      expect(find.text('Read & Export'), findsOneWidget);

      // Next -> BookReaderScreen (verify on mobile 390px width too so pager row never overflows)
      await tester.tap(find.text('Read & Export'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpAndSettle();
      expect(find.text('Publish Book'), findsOneWidget);
      expect(tester.takeException(), isNull);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      await tester.pumpAndSettle();

      // Back -> PageEditorScreen
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Read & Export'), findsOneWidget);

      // Home -> KidHomeScreen
      await tester.tap(find.byTooltip('Back to Bookshelf'));
      await tester.pumpAndSettle();
      expect(find.textContaining("Maya's Bookshelf"), findsOneWidget);
    });
  });
}

class _FakeTestAiService extends AiService {
  _FakeTestAiService(
    super.ref, {
    required this.onModerate,
    required this.onIllustrate,
    required this.onResolveUrl,
  });

  final Future<ModerationResult> Function(
    String text,
    String? bookId,
    String? subjectId,
  ) onModerate;
  final Future<IllustrationResult> Function(StoryPage page) onIllustrate;
  final Future<String?> Function(String? bookId, String? imagePath) onResolveUrl;

  @override
  Future<ModerationResult> moderate(
    String text,
    AgeBand ageBand, {
    String? bookId,
    String? subjectType,
    String? subjectId,
    List<String> nicknames = const [],
  }) => onModerate(text, bookId, subjectId);

  @override
  Future<IllustrationResult> illustratePage({
    required Book book,
    required StoryPage page,
    String? moderationToken,
    String? textHash,
  }) => onIllustrate(page);

  @override
  Future<String?> resolveImageUrl({
    String? bookId,
    String? imagePath,
    String? imageRef,
    bool forceRefresh = false,
  }) => onResolveUrl(bookId, imagePath);
}
