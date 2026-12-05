import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/core/parental_gate.dart';
import 'package:bookfort/core/pii_tokenizer.dart';
import 'package:bookfort/core/pin_hasher.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/parent_profile.dart';
import 'package:bookfort/data/repositories/book_repository.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/features/family/kid_home_screen.dart';
import 'package:bookfort/main.dart';
import 'package:bookfort/services/ai_service.dart';
import 'package:bookfort/services/narration_service.dart';
import 'package:bookfort/services/pdf_service.dart';
import 'package:bookfort/ui/illustration_frame.dart';
import 'package:bookfort/ui/voice_button.dart';

void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  group('AgeBand compatibility', () {
    test('parses legacy database codes and defaults unknown values cleanly', () {
      expect(AgeBand.fromCode('5-7'), AgeBand.ages5to7);
      expect(AgeBand.fromCode('8-10'), AgeBand.ages8to10);
      expect(AgeBand.fromCode('11-13'), AgeBand.ages11to13);
      expect(AgeBand.fromCode('unknown'), AgeBand.defaultBand);
      expect(kMaxMainPagesPerBook, greaterThanOrEqualTo(12));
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

    test('VoiceButton.combineDictation formats live in-field dictation cleanly', () {
      expect(
        VoiceButton.combineDictation('', 'the dragon flew away'),
        'The dragon flew away',
      );
      expect(
        VoiceButton.combineDictation('Once upon a time', 'a turtle appeared'),
        'Once upon a time a turtle appeared',
      );
      expect(
        VoiceButton.combineDictation('Pip cheered! ', 'then he jumped'),
        'Pip cheered! Then he jumped',
      );
      expect(
        VoiceButton.combineDictation('Existing text.', '   '),
        'Existing text.',
      );
    });

    test('blocks personal info and unkind words in LocalCoach', () {
      final coach = LocalCoach(Random(1));
      expect(coach.moderate('Call me at 415-555-0199').allowed, isFalse);
      expect(coach.moderate('I live at 12 Oak Street').allowed, isFalse);
      expect(coach.moderate('Pip flew over the rainbow.').allowed, isTrue);
    });

    test('LocalCoach polish finds gentle spelling & grammar fixes without rewriting', () {
      final coach = LocalCoach(Random(1));
      final fixes = coach.polish('pip runned into teh forest becuase he was scared');
      expect(fixes.any((f) => f.original == 'runned' && f.replacement == 'ran'), isTrue);
      expect(fixes.any((f) => f.original == 'teh' && f.replacement == 'the'), isTrue);
      expect(fixes.any((f) => f.original == 'becuase' && f.replacement == 'because'), isTrue);
      expect(coach.polish('Pip flew into the bright night sky.'), isEmpty);
      // Conservative checker: never flag valid words like "seed".
      expect(coach.polish('Pip planted a seed.'), isEmpty);

      // Exact span replacement: "cant" inside "cantaloupe" must never be touched!
      const sentence = 'The cantaloupe cant swim.';
      final cantFixes = coach.polish(sentence);
      final cantFix = cantFixes.singleWhere((f) => f.original == 'cant');
      final applied = cantFix.applyTo(sentence);
      expect(applied, isNotNull);
      expect(applied!.$1, "The cantaloupe can't swim.");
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

    test(
      'BookRepository.bookFromRow hydrates RLS-hidden cross-family co-authors from RPC profiles',
      () {
        final book = BookRepository.bookFromRow(
          {
            'id': 'book-shared-1',
            'title': 'Cloud Castle',
            'story_idea': 'Two friends float to a castle.',
            'art_style': 'watercolor',
            'age_band': '8-10',
            'turn_mode': 'page',
            'current_turn_child_id': 'child-friend',
            'book_members': [
              {
                'child_id': 'child-friend',
                'role': 'coauthor',
                'joined_at': '2026-12-04T02:00:00Z',
                'children': null,
              },
              {
                'child_id': 'child-own',
                'role': 'owner',
                'joined_at': '2026-12-04T01:00:00Z',
                'children': {
                  'id': 'child-own',
                  'nickname': 'Maya',
                  'avatar_key': 'fox',
                },
              },
            ],
            'pages': const <Map<String, dynamic>>[],
            'characters': const <Map<String, dynamic>>[],
          },
          coauthorProfiles: const {
            'child-friend': {
              'id': 'child-friend',
              'nickname': 'Leo',
              'avatar_key': 'owl',
            },
          },
        );

        expect(book.authors.map((a) => a.childId), [
          'child-own',
          'child-friend',
        ]);
        expect(book.authors.map((a) => a.nickname), ['Maya', 'Leo']);
        expect(book.authors.map((a) => a.avatarKey), ['fox', 'owl']);
        expect(book.byline, 'Maya & Leo');
      },
    );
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

      final (nextChildId, turnErr) = await notifier.passTurn(
        book.id,
        kids[0].id,
      );
      expect(turnErr, isNull);
      expect(nextChildId, kids[1].id);

      final updated = container.read(bookProvider(book.id))!;
      expect(updated.pages.length, 2);
      expect(updated.wordsByAuthor[kids[0].id], 8);
      expect(
        updated.activity.map((e) => e.eventType),
        containsAll([BookEventType.bookCreated, BookEventType.turnPassed]),
      );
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

      // Restoring from the painted-page snapshot restores the previous text and logs an event.
      final paintedEvent = container
          .read(bookProvider(book.id))!
          .activity
          .firstWhere((e) => e.eventType == BookEventType.pagePainted);
      expect(paintedEvent.canRestorePage, isTrue);
      expect(
        await notifier.restorePageFromEvent(book.id, paintedEvent),
        isNull,
      );
      expect(
        container.read(bookProvider(book.id))!.pages.first.text,
        'The cloud ship raised its sails.',
      );
      expect(
        container.read(bookProvider(book.id))!.activity.first.eventType,
        BookEventType.pageRestored,
      );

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

    test(
      'delete-middle page renumbers cleanly so adding a new page never collides',
      () async {
        final container = ProviderContainer(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final kids = container.read(childrenProvider);
        final notifier = container.read(libraryProvider.notifier);
        final book = notifier.createBook(
          title: 'Three Pages',
          storyIdea: 'Testing page numbering.',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: [kids.first],
          turnMode: TurnMode.solo,
        );
        final p2 = notifier.addPage(book.id, kids.first.id);
        final p3 = notifier.addPage(book.id, kids.first.id);
        expect(p2.pageNumber, 2);
        expect(p3.pageNumber, 3);

        // Delete middle page (page 2) -> surviving pages renumber 1, 2
        expect(await notifier.deletePage(book.id, p2.id), isNull);
        final afterDelete = container.read(bookProvider(book.id))!;
        expect(afterDelete.pages.map((p) => p.pageNumber), [1, 2]);

        // Add another page -> gets unique pageNumber 3 (no collision with surviving p3)
        final p4 = notifier.addPage(book.id, kids.first.id);
        expect(p4.pageNumber, 3);
        final finalNums = container
            .read(bookProvider(book.id))!
            .pages
            .map((p) => p.pageNumber)
            .toList();
        expect(finalNums.toSet().length, finalNums.length);
      },
    );

    test(
      'enforces authorship on page delete and history restore across siblings',
      () async {
        final container = ProviderContainer(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final kids = container.read(childrenProvider);
        final maya = kids[0];
        final leo = kids[1];
        container.read(activeKidProvider.notifier).enter(maya);

        final notifier = container.read(libraryProvider.notifier);
        final book = notifier.createBook(
          title: 'Sibling Book',
          storyIdea: 'Two siblings writing.',
          artStyleId: 'comic',
          ageBand: AgeBand.ages8to10,
          authors: [maya, leo],
          turnMode: TurnMode.takeTurns,
        );
        final mayaPageId = book.pages.first.id;
        notifier.updatePageText(book.id, mayaPageId, 'Maya wrote page one.');
        await notifier.passTurn(book.id, maya.id);

        // Switch active child to Leo: Leo must NOT be able to delete Maya's page.
        container.read(activeKidProvider.notifier).enter(leo);
        expect(await notifier.deletePage(book.id, mayaPageId), isNotNull);
        expect(
          container.read(bookProvider(book.id))!.pages.any(
            (p) => p.id == mayaPageId,
          ),
          isTrue,
        );
      },
    );

    test(
      'rejects publishing an empty book, surfaces PDF artwork failures, and reports unavailable narration',
      () async {
        final container = ProviderContainer(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final kids = container.read(childrenProvider);
        final notifier = container.read(libraryProvider.notifier);

        // 1. Empty book must NOT publish.
        final emptyBook = notifier.createBook(
          title: 'Blank Book',
          storyIdea: 'No words yet.',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: [kids.first],
          turnMode: TurnMode.solo,
        );
        expect(notifier.publish(emptyBook.id), isFalse);
        final pubErr = await notifier.verifyAndPublish(emptyBook.id);
        expect(pubErr, isNotNull);
        expect(container.read(bookProvider(emptyBook.id))!.isPublished, isFalse);

        // 2. PDF export must fail loudly when a page has artwork that fails to load.
        final brokenArtBook = Book(
          id: 'b-broken-art',
          title: 'Broken Art',
          storyIdea: 'Missing image asset.',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: [
            BookAuthor(
              childId: kids.first.id,
              nickname: kids.first.nickname,
              avatarKey: kids.first.avatarKey,
            ),
          ],
          pages: [
            StoryPage(
              id: 'p1',
              authorChildId: kids.first.id,
              pageNumber: 1,
              text: 'Once upon a time.',
              moderatedText: 'Once upon a time.',
              imageRef: 'asset:assets/sample/does_not_exist.jpg',
            ),
          ],
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        );
        await expectLater(
          () => PdfService.buildBookPdf(brokenArtBook),
          throwsA(isA<PdfArtworkLoadException>()),
        );
        final pdfErr = await PdfService.shareOrPrint(brokenArtBook);
        expect(pdfErr, contains('Page 1'));

        // 3. Narration must surface an error when playback is unavailable (no silent null).
        final narrErr = await container
            .read(narrationServiceProvider)
            .speakPage(
              bookId: brokenArtBook.id,
              pageId: 'p1',
              text: 'Once upon a time.',
              ageBand: AgeBand.ages8to10,
            );
        expect(narrErr, isNotNull);

        // 4. Slow refresh merge preserves edits made after fetchStartEpoch even
        //    when the newer save already finished and cleared its dirty flag.
        final draftBook = notifier.createBook(
          title: 'Live Typing Book',
          storyIdea: 'Testing refresh merge.',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: [kids.first],
          turnMode: TurnMode.solo,
        );
        final pId = draftBook.pages.first.id;
        notifier.updatePageText(draftBook.id, pId, 'Older server text');
        final fetchStartEpoch = notifier.currentMutationEpochForTest;
        final staleServerSnapshot = container.read(bookProvider(draftBook.id))!;

        // Child edits & save completes (NOT dirty anymore) while slow fetch is still in flight:
        notifier.updatePageText(
          draftBook.id,
          pId,
          'Newer already-saved sentence',
        );

        final merged = notifier.mergeFetchedWithLocalRevisions(
          [staleServerSnapshot],
          fetchStartEpoch: fetchStartEpoch,
        );
        expect(
          merged.single.pages.first.text,
          'Newer already-saved sentence',
        );
      },
    );
  });

  group('Widgets', () {
    testWidgets('launches straight into Bookshelf with featured book', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
          child: const BookFortApp(),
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
          child: const BookFortApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Parent Studio from mobile AppBar
      await tester.tap(find.text('Parent'));
      await tester.pumpAndSettle();

      expect(find.text('Parent Studio'), findsOneWidget);
      expect(find.text('Young Author'), findsAtLeastNWidgets(1));
      expect(find.text('5-7'), findsNothing);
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
          child: const BookFortApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Start a New Book -> CreateBookScreen
      await tester.tap(find.text('Start a New Book'));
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
      expect(find.text('Finish My Book'), findsOneWidget);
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

    testWidgets('Kid bookshelf filters to active child authorship only', (
      tester,
    ) async {
      final container = ProviderContainer(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);

      final kids = container.read(childrenProvider);
      final maya = kids[0];
      final leo = kids[1];
      container.read(libraryProvider.notifier).createBook(
        title: 'Maya Solo Secret',
        storyIdea: 'Only Maya.',
        artStyleId: 'watercolor',
        ageBand: AgeBand.ages8to10,
        authors: [maya],
        turnMode: TurnMode.solo,
      );

      // Switch to Leo: Maya's solo book should NOT appear on Leo's bookshelf.
      container.read(activeKidProvider.notifier).enter(leo);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(theme: SpTheme.light(), home: const KidHomeScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining("Leo's Bookshelf"), findsOneWidget);
      expect(find.text('Maya Solo Secret'), findsNothing);
      expect(find.text('The Moon Dragon'), findsAtLeastNWidgets(1));
    });

    testWidgets('CreateBookScreen renders cleanly on narrow 320px phone width', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
          child: const BookFortApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Start a New Book'));
      await tester.pumpAndSettle();

      expect(find.text('Start a New Book'), findsOneWidget);
      expect(find.text('Try a story idea:'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Spelling polish works cleanly at 320px width and preserves per-page picture direction',
      (tester) async {
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final container = ProviderContainer(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final kids = container.read(childrenProvider);
        final notifier = container.read(libraryProvider.notifier);
        final book = notifier.createBook(
          title: 'Turtle Pond',
          storyIdea: 'A dragon and a turtle.',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: [kids.first],
          turnMode: TurnMode.solo,
        );
        notifier.updatePageText(
          book.id,
          book.pages.first.id,
          'The cantaloupe cant swim.',
        );
        notifier.addPage(book.id, kids.first.id);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const BookFortApp(),
          ),
        );
        await tester.pumpAndSettle();

        // Open Page Editor for our new book
        expect(find.textContaining('Ages '), findsNothing);
        final writeBtn = find.text('Write & Illustrate');
        await tester.ensureVisible(writeBtn);
        await tester.pumpAndSettle();
        await tester.tap(writeBtn);
        await tester.pumpAndSettle();

        // Simple word-count pill replaces any rigid word goal
        expect(find.text('4 words'), findsOneWidget);
        expect(find.textContaining('Goal:'), findsNothing);

        // 1. Open Spelling & Grammar Check at 320px width and accept "cant -> can't"
        final checkBtn = find.text('Check Spelling & Grammar');
        await tester.ensureVisible(checkBtn);
        await tester.pumpAndSettle();
        await tester.tap(checkBtn);
        await tester.pumpAndSettle();

        final useThisBtn = find.text('Use this');
        expect(useThisBtn, findsOneWidget);
        await tester.ensureVisible(useThisBtn);
        await tester.pumpAndSettle();
        await tester.tap(useThisBtn);
        await tester.pumpAndSettle();

        expect(
          container.read(bookProvider(book.id))!.pages.first.text,
          "The cantaloupe can't swim.",
        );
        expect(tester.takeException(), isNull);

        // 2. Enter Picture Direction on Page 1, switch to Page 2, and come back to Page 1
        final painterToggle = find.text('Tell the Painter (optional)');
        await tester.ensureVisible(painterToggle);
        await tester.pumpAndSettle();
        await tester.tap(painterToggle);
        await tester.pumpAndSettle();

        final artField = find.byType(TextField).last;
        await tester.ensureVisible(artField);
        await tester.pumpAndSettle();
        await tester.enterText(artField, 'Include the green turtle');
        await tester.pumpAndSettle();

        final page2Tab = find.text('Page 2');
        await tester.ensureVisible(page2Tab);
        await tester.pumpAndSettle();
        await tester.tap(page2Tab);
        await tester.pumpAndSettle();

        final page1Tab = find.text('Page 1');
        await tester.ensureVisible(page1Tab);
        await tester.pumpAndSettle();
        await tester.tap(page1Tab);
        await tester.pumpAndSettle();

        expect(find.text('Include the green turtle'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 3. Verify long moderation notes wrap cleanly without 1-line ellipsis truncation
        notifier.updatePageText(
          book.id,
          book.pages.first.id,
          'Call me at 555-123-4567 right now.',
        );
        await notifier.illustratePage(book.id, book.pages.first.id);
        await tester.pumpAndSettle();

        final noteFinder = find.textContaining('real-life info');
        expect(noteFinder, findsOneWidget);
        final noteWidget = tester.widget<Text>(noteFinder);
        expect(noteWidget.maxLines, isNull);
        expect(noteWidget.overflow, isNull);
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'Repaint failure or unchanged artwork preserves existing picture and skips painted log',
      () async {
        var mode = 'initial';
        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            aiServiceProvider.overrideWith((ref) {
              return _FakeTestAiService(
                ref,
                onModerate: (_, _, _) async => const ModerationResult(
                  allowed: true,
                  moderationToken: 'tok-1',
                  textHash: 'hash-1',
                ),
                onIllustrate: (page) async {
                  if (mode == 'initial') {
                    return const IllustrationResult(
                      scene: 'first painting',
                      imageUrl: 'https://signed.example/v1.png',
                      imagePath: 'books/b1/pages/p1-v1.png',
                    );
                  }
                  if (mode == 'throw') {
                    throw StateError('Painting timed out.');
                  }
                  return IllustrationResult(
                    scene: 'unchanged',
                    imageUrl: page.imageRef,
                    imagePath: page.imagePath,
                  );
                },
                onResolveUrl: (_, _) async => 'https://signed.example/v1.png',
              );
            }),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(libraryProvider.notifier);
        final book = container.read(libraryProvider).first;
        final page = book.pages.first;

        // First paint succeeds and stores the initial artwork
        final initialErr = await notifier.illustratePage(book.id, page.id);
        expect(initialErr, isNull);
        final paintedBook = container.read(bookProvider(book.id))!;
        final paintedPage = paintedBook.pages.firstWhere((p) => p.id == page.id);
        expect(paintedPage.status, GenStatus.ready);
        expect(paintedPage.imagePath, 'books/b1/pages/p1-v1.png');
        expect(paintedPage.imageRef, 'https://signed.example/v1.png');
        final paintedCountBefore = paintedBook.activity
            .where((e) => e.eventType == BookEventType.pagePainted)
            .length;

        // Case 1: Live illustration times out / throws
        mode = 'throw';
        final err1 = await notifier.illustratePage(book.id, page.id);
        expect(err1, isNotNull);

        final after1 = container.read(bookProvider(book.id))!;
        final pageAfter1 = after1.pages.firstWhere((p) => p.id == page.id);
        expect(pageAfter1.status, GenStatus.failed);
        expect(pageAfter1.imageRef, 'https://signed.example/v1.png');
        expect(pageAfter1.imagePath, 'books/b1/pages/p1-v1.png');
        expect(
          after1.activity
              .where((e) => e.eventType == BookEventType.pagePainted)
              .length,
          paintedCountBefore,
        );

        // Case 2: Repaint returns the exact same imagePath without new artwork
        mode = 'unchanged';
        final err2 = await notifier.illustratePage(book.id, page.id);
        expect(err2, isNotNull);

        final after2 = container.read(bookProvider(book.id))!;
        final pageAfter2 = after2.pages.firstWhere((p) => p.id == page.id);
        expect(pageAfter2.status, GenStatus.failed);
        expect(pageAfter2.imageRef, 'https://signed.example/v1.png');
        expect(pageAfter2.imagePath, 'books/b1/pages/p1-v1.png');
        expect(
          after2.activity
              .where((e) => e.eventType == BookEventType.pagePainted)
              .length,
          paintedCountBefore,
        );
      },
    );

    testWidgets(
      'Can insert a page in between and rearrange pages via Arrange sheet at 320px width',
      (tester) async {
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final container = ProviderContainer(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final kids = container.read(childrenProvider);
        final notifier = container.read(libraryProvider.notifier);
        final book = notifier.createBook(
          title: 'Mixed-Up Pages',
          storyIdea: 'Testing insert and reorder.',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: [kids.first],
          turnMode: TurnMode.solo,
        );
        final p1 = book.pages.first;
        notifier.updatePageText(book.id, p1.id, 'First chapter.');
        final p2 = notifier.addPage(book.id, kids.first.id);
        notifier.updatePageText(book.id, p2.id, 'Ending chapter.');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const BookFortApp(),
          ),
        );
        await tester.pumpAndSettle();

        final writeBtn = find.text('Write & Illustrate');
        await tester.ensureVisible(writeBtn);
        await tester.pumpAndSettle();
        await tester.tap(writeBtn);
        await tester.pumpAndSettle();

        // 1. Open Arrange sheet and insert a blank page right after Page 1
        final arrangeChip = find.text('Arrange');
        await tester.ensureVisible(arrangeChip);
        await tester.pumpAndSettle();
        await tester.tap(arrangeChip);
        await tester.pumpAndSettle();

        final insertBtn = find.byTooltip('Insert new page after Page 1');
        expect(insertBtn, findsOneWidget);
        await tester.tap(insertBtn);
        await tester.pumpAndSettle();

        final afterInsert = container.read(bookProvider(book.id))!;
        expect(afterInsert.mainPages.length, 3);
        expect(afterInsert.mainPages[0].text, 'First chapter.');
        expect(afterInsert.mainPages[1].text, '');
        expect(afterInsert.mainPages[2].text, 'Ending chapter.');
        expect(
          afterInsert.mainPages.map((p) => p.pageNumber).toList(),
          [1, 2, 3],
        );

        // Write text on the newly inserted middle page (Page 2)
        notifier.updatePageText(
          book.id,
          afterInsert.mainPages[1].id,
          'Middle chapter.',
        );
        await tester.pumpAndSettle();

        // 2. Re-open Arrange sheet and move Page 3 ("Ending chapter.") up above Page 2
        await tester.ensureVisible(arrangeChip);
        await tester.pumpAndSettle();
        await tester.tap(arrangeChip);
        await tester.pumpAndSettle();

        expect(find.text('Arrange Pages'), findsOneWidget);
        final moveUpButtons = find.byTooltip('Move up');
        expect(moveUpButtons, findsNWidgets(3));
        await tester.tap(moveUpButtons.at(2));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Save Order'));
        await tester.pumpAndSettle();

        final afterReorder = container.read(bookProvider(book.id))!;
        expect(
          afterReorder.mainPages.map((p) => p.text).toList(),
          ['First chapter.', 'Ending chapter.', 'Middle chapter.'],
        );
        expect(
          afterReorder.mainPages.map((p) => p.pageNumber).toList(),
          [1, 2, 3],
        );
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'concurrent and repeated verifyAndPublish calls only log one published event',
      () async {
        final container = ProviderContainer(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final notifier = container.read(libraryProvider.notifier);
        final maya = container.read(childrenProvider).first;
        final book = notifier.createBook(
          title: 'Super Dog',
          storyIdea: 'A dog saves the park.',
          artStyleId: 'comic',
          ageBand: AgeBand.defaultBand,
          authors: [maya],
          turnMode: TurnMode.solo,
        );
        notifier.updatePageText(
          book.id,
          book.pages.first.id,
          'Super Dog zoomed across the sunny park!',
        );

        // Simulate rapid repeated taps on "Finish My Book".
        final results = await Future.wait([
          notifier.verifyAndPublish(book.id),
          notifier.verifyAndPublish(book.id),
          notifier.verifyAndPublish(book.id),
        ]);
        expect(results, everyElement(isNull));

        // Another call after publication is also a no-op.
        expect(await notifier.verifyAndPublish(book.id), isNull);

        final publishedBook = container.read(bookProvider(book.id))!;
        expect(publishedBook.isPublished, isTrue);
        final publishEvents = publishedBook.activity
            .where((e) => e.eventType == BookEventType.bookPublished)
            .toList();
        expect(publishEvents, hasLength(1));
      },
    );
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
    String? artNote,
    String? referencePageImagePath,
  }) => onIllustrate(page);

  @override
  Future<String?> resolveImageUrl({
    String? bookId,
    String? imagePath,
    String? imageRef,
    bool forceRefresh = false,
  }) => onResolveUrl(bookId, imagePath);
}
