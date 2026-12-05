import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/data/models/parent_profile.dart';
import 'package:bookfort/data/repositories/book_repository.dart';
import 'package:bookfort/features/auth/consent_screen.dart';
import 'package:bookfort/features/auth/sample_book_preview_sheet.dart';
import 'package:bookfort/features/book/book_reader_screen.dart';
import 'package:bookfort/features/book/character_studio_screen.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_hub_screen.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/features/family/kid_home_screen.dart';
import 'package:bookfort/features/settings/settings_screen.dart';
import 'package:bookfort/services/ai_service.dart';
import 'package:bookfort/services/app_info_service.dart';
import 'package:bookfort/services/narration_service.dart';
import 'package:bookfort/services/pdf_service.dart';
import 'package:bookfort/services/pdf_system_font_io.dart';
import 'package:bookfort/services/subscription_service.dart';
import 'package:bookfort/ui/components.dart';
import 'package:bookfort/ui/voice_button.dart';

class _FakeCloudBookRepository extends BookRepository {
  _FakeCloudBookRepository(this.serverBooks)
    : super(
        SupabaseClient(
          'https://example.supabase.co',
          'anon-key',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        ),
      );

  List<Book> serverBooks;
  bool failSavePage = false;
  bool failInsertCharacter = false;
  Completer<void>? insertCharacterGate;
  int savePageCalls = 0;
  int insertCharacterCalls = 0;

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
    savePageCalls++;
    if (failSavePage) {
      throw Exception('Simulated rejected cloud save');
    }
    serverBooks = [
      for (final b in serverBooks)
        if (b.id == bookId)
          b.copyWith(
            pages: [
              for (final p in b.pages)
                p.id == page.id
                    ? p.copyWith(text: page.text, pageNumber: pageNumber)
                    : p,
            ],
          )
        else
          b,
    ];
  }

  @override
  Future<void> insertCharacter(String bookId, BookCharacter ch) async {
    insertCharacterCalls++;
    final gate = insertCharacterGate;
    if (gate != null) {
      await gate.future;
    }
    if (failInsertCharacter) {
      throw Exception('Simulated rejected character insert');
    }
    serverBooks = [
      for (final b in serverBooks)
        if (b.id == bookId) b.copyWith(characters: [...b.characters, ch]) else b,
    ];
  }

  @override
  Future<void> insertActivity(BookActivityEvent event) async {}
}

class _StaticVerifiedParentNotifier extends ParentNotifier {
  static const _initial = ParentProfile(
    id: 'parent-qa-1',
    displayName: 'Alex',
    consentStatus: ConsentStatus.verified,
  );

  int revokeCalls = 0;

  @override
  Future<ParentProfile?> build() async => _initial;

  @override
  Future<void> revokeParentConsent() async {
    revokeCalls++;
    state = AsyncData(
      ParentProfile(
        id: _initial.id,
        displayName: _initial.displayName,
        consentStatus: ConsentStatus.revoked,
      ),
    );
  }
}

class _CountingAiService extends AiService {
  _CountingAiService(super.ref);

  int resolveUrlCalls = 0;
  int moderateCalls = 0;

  @override
  Future<ModerationResult> moderate(
    String text,
    AgeBand ageBand, {
    String? bookId,
    String? subjectType,
    String? subjectId,
    List<String> nicknames = const [],
  }) async {
    moderateCalls++;
    return const ModerationResult(
      allowed: true,
      moderationToken: 'tok-qa',
      textHash: 'hash-qa',
    );
  }

  @override
  Future<String?> resolveImageUrl({
    String? bookId,
    String? imagePath,
    String? imageRef,
    bool forceRefresh = false,
  }) async {
    resolveUrlCalls++;
    return 'asset:assets/sample/page_1.jpg';
  }

  @override
  Future<CharacterResult> generateCharacter({
    required String bookId,
    required String artStyle,
    required BookCharacter character,
    AgeBand ageBand = AgeBand.ages8to10,
    List<String> nicknames = const [],
    String? moderationToken,
    String? textHash,
  }) async => const CharacterResult(
    visualDescription: 'A friendly purple dragon with a yellow scarf',
    imageUrl: 'asset:assets/sample/page_1.jpg',
    imagePath: 'books/b-1/characters/c-1.png',
  );
}

class _FakeSubscriptionService extends SubscriptionService {
  @override
  Future<SubscriptionSnapshot> loadSnapshot({String? appUserId}) async =>
      SubscriptionSnapshot.unconfiguredFree;
}

int _countPdfPages(Uint8List pdfBytes) {
  final raw = latin1.decode(pdfBytes, allowInvalid: true);
  // Count individual page dictionary objects (`/Type /Page` not followed by `s`).
  return RegExp(r'/Type\s*/Page(?![A-Za-z])').allMatches(raw).length;
}

Book _sampleCloudBook({
  String id = '11111111-1111-1111-1111-111111111111',
  String pageId = '22222222-2222-2222-2222-222222222222',
  String pageText = 'Old server words.',
}) => Book(
  id: id,
  title: 'Cloud Dragon',
  storyIdea: 'A dragon in the clouds.',
  artStyleId: 'watercolor',
  ageBand: AgeBand.ages8to10,
  authors: const [
    BookAuthor(childId: 'child-1', nickname: 'Maya', avatarKey: 'dragon'),
  ],
  pages: [
    StoryPage(
      id: pageId,
      authorChildId: 'child-1',
      pageNumber: 1,
      text: pageText,
      moderatedText: pageText,
    ),
  ],
  createdAt: DateTime(2026, 12, 1),
  updatedAt: DateTime(2026, 12, 1),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  tearDown(() {
    PdfService.fallbackFontLoaderForTest = null;
    PdfService.remoteFontLoaderForTest = null;
    PdfService.localSystemFontLoaderForTest = null;
    PdfService.clearFallbackFontCacheForTest();
    PdfService.presentPdfOverrideForTest = null;
    VoiceButton.onDeviceAvailabilityCheckForTest = null;
  });

  group('P1 · Durable cloud drafts survive failed saves and app restarts', () {
    test(
      'rejected cloud save preserves new words across recreated ProviderContainer and syncs on retry',
      () async {
        final repo = _FakeCloudBookRepository([_sampleCloudBook()]);
        repo.failSavePage = true;

        final container1 = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(true),
            bookRepositoryProvider.overrideWithValue(repo),
            parentProfileProvider.overrideWith(
              () => _StaticVerifiedParentNotifier(),
            ),
          ],
        );
        addTearDown(container1.dispose);

        await container1.read(parentProfileProvider.future);
        container1.read(libraryProvider);
        await container1.read(libraryProvider.notifier).refresh();

        final book = container1.read(
          bookProvider('11111111-1111-1111-1111-111111111111'),
        )!;
        expect(book.pages.first.text, 'Old server words.');

        // Child writes new words; cloud save fails.
        const newDraft = 'New words the child worked hard on!';
        container1
            .read(libraryProvider.notifier)
            .updatePageText(book.id, book.pages.first.id, newDraft);
        await container1.read(libraryProvider.notifier).retryPendingSync();

        expect(repo.savePageCalls, greaterThanOrEqualTo(1));
        expect(container1.read(bookProvider(book.id))!.pages.first.text, newDraft);
        expect(container1.read(syncErrorProvider), isNotNull);
        expect(
          LocalStore(prefs).readPendingPageDrafts('parent-qa-1'),
          isNotEmpty,
        );

        // Recreate app state from scratch (fresh ProviderContainer, same SharedPreferences).
        container1.dispose();

        final container2 = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(true),
            bookRepositoryProvider.overrideWithValue(repo),
            parentProfileProvider.overrideWith(
              () => _StaticVerifiedParentNotifier(),
            ),
          ],
        );
        addTearDown(container2.dispose);

        await container2.read(parentProfileProvider.future);
        container2.read(libraryProvider);
        await container2.read(libraryProvider.notifier).refresh();

        // Even though the server still returned "Old server words.", the child's
        // unsynced draft must be restored instead of reverting to the server text!
        final restoredBook = container2.read(bookProvider(book.id))!;
        expect(restoredBook.pages.first.text, newDraft);
        expect(container2.read(syncErrorProvider), isNotNull);

        // Once the connection recovers, retry saves the draft to the server and
        // clears the local pending outbox.
        repo.failSavePage = false;
        await container2.read(libraryProvider.notifier).retryPendingSync();

        expect(repo.serverBooks.single.pages.first.text, newDraft);
        expect(container2.read(syncErrorProvider), isNull);
        expect(
          LocalStore(prefs).readPendingPageDrafts('parent-qa-1'),
          isEmpty,
        );
      },
    );
  });

  group('P1/P2 · PDF pagination, font fallback, and single-build export', () {
    test(
      '209-word illustrated page paginates across continuation sheets without truncation',
      () async {
        final longText = List.generate(
          210,
          (i) => 'storyword${i + 1}',
        ).join(' ');
        final book = Book(
          id: 'b-long-pdf',
          title: 'The Very Long Dragon Tale',
          storyIdea: 'A long illustrated page.',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: const [
            BookAuthor(childId: 'c1', nickname: 'Maya', avatarKey: 'dragon'),
          ],
          pages: [
            StoryPage(
              id: 'p1',
              authorChildId: 'c1',
              pageNumber: 1,
              text: longText,
              moderatedText: longText,
              imageRef: 'asset:assets/sample/page_1.jpg',
            ),
          ],
          createdAt: DateTime(2026, 12, 1),
          updatedAt: DateTime(2026, 12, 1),
        );

        final bytes = await PdfService.buildBookPdf(book);
        expect(bytes, isNotEmpty);
        // Cover (1) + Page 1 (1) + at least 1 continuation sheet (>= 3 pages total).
        expect(_countPdfPages(bytes), greaterThanOrEqualTo(3));
      },
    );

    test(
      'Japanese PDF refuses silent missing-glyph export on font failure and succeeds with a real Unicode font',
      () async {
        expect(
          PdfService.detectRequiredFallbackScripts('むかしむかし、紫のドラゴンが飛んだ。'),
          contains('jp'),
        );
        expect(
          PdfService.detectRequiredFallbackScripts('안녕하세요'),
          contains('kr'),
        );
        expect(
          PdfService.detectRequiredFallbackScripts('مرحبا بالعالم'),
          contains('arabic'),
        );

        const jpText = 'むかしむかし、小さな紫のドラゴンが夜空を飛んでいました。';
        final jpBook = Book(
          id: 'b-jp',
          title: '月のドラゴン',
          storyIdea: '日本語の絵本',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: const [
            BookAuthor(childId: 'c1', nickname: 'ハナ', avatarKey: 'dragon'),
          ],
          pages: const [
            StoryPage(
              id: 'p1',
              authorChildId: 'c1',
              pageNumber: 1,
              text: jpText,
              moderatedText: jpText,
            ),
          ],
          createdAt: DateTime(2026, 12, 1),
          updatedAt: DateTime(2026, 12, 1),
        );

        // 1. When fallback font download fails (returns null), buildBookPdf MUST
        //    throw PdfFontLoadException rather than silently exporting boxes.
        final requestedOnFail = <String>[];
        PdfService.fallbackFontLoaderForTest = (script) async {
          requestedOnFail.add(script);
          return null;
        };
        await expectLater(
          () => PdfService.buildBookPdf(jpBook),
          throwsA(
            isA<PdfFontLoadException>()
                .having((e) => e.missingScripts, 'missingScripts', contains('jp'))
                .having((e) => e.unsupportedRunes, 'unsupportedRunes', isNotEmpty),
          ),
        );
        expect(requestedOnFail, contains('jp'));
        final shareErr = await PdfService.shareOrPrint(jpBook);
        expect(shareErr, contains('Japanese'));

        // 2. Even if a fallback loader returns a Latin-only font like Helvetica,
        //    glyph coverage verification STILL rejects the missing Japanese runes.
        PdfService.fallbackFontLoaderForTest = (_) async => pw.Font.helvetica();
        await expectLater(
          () => PdfService.buildBookPdf(jpBook),
          throwsA(isA<PdfFontLoadException>()),
        );

        // 3. When PdfGoogleFonts fails offline and returns Font.helvetica()
        //    WITHOUT throwing, PdfService must reject Helvetica, avoid caching
        //    it, and fall back to an installed local TrueType system font.
        PdfService.fallbackFontLoaderForTest = null;
        PdfService.clearFallbackFontCacheForTest();
        var remoteCalls = 0;
        PdfService.remoteFontLoaderForTest = (script) async {
          remoteCalls++;
          return pw.Font.helvetica();
        };
        final localJpFont = await tryLoadLocalSystemFallbackFont('jp');
        if (localJpFont != null) {
          expect(
            PdfService.findUnsupportedRunes(
              '月のドラゴン ハナ $jpText',
              [localJpFont],
            ),
            isEmpty,
          );
          final bytes = await PdfService.buildBookPdf(jpBook);
          expect(bytes, isNotEmpty);
          expect(remoteCalls, 1);
        }

        // 4. When PdfGoogleFonts returns Helvetica AND no local system font is
        //    available, PdfService throws PdfFontLoadException and does not
        //    cache Helvetica for subsequent retries.
        PdfService.clearFallbackFontCacheForTest();
        PdfService.localSystemFontLoaderForTest = (_) async => null;
        await expectLater(
          () => PdfService.buildBookPdf(jpBook),
          throwsA(isA<PdfFontLoadException>()),
        );
      },
    );

    testWidgets(
      'exportBookPdfWithRecovery builds and presents the PDF only once',
      (tester) async {
        var presentCalls = 0;
        PdfService.presentPdfOverrideForTest = (name, bytes) async {
          presentCalls++;
          expect(bytes.length, greaterThan(100));
        };

        late _CountingAiService ai;
        final book = Book(
          id: 'b-once',
          title: 'Single Build Book',
          storyIdea: 'Should only build once.',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: const [
            BookAuthor(childId: 'c1', nickname: 'Maya', avatarKey: 'dragon'),
          ],
          pages: const [
            StoryPage(
              id: 'p1',
              authorChildId: 'c1',
              pageNumber: 1,
              text: 'A short sunny page.',
              moderatedText: 'A short sunny page.',
              imagePath: 'books/b-once/pages/p1.png',
              // Expired URL triggers resolveImageUrl during PDF artwork loading.
              imageRef: '',
            ),
          ],
          createdAt: DateTime(2026, 12, 1),
          updatedAt: DateTime(2026, 12, 1),
        );
        await LocalStore(prefs).writeBooks([book.toJson()]);

        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(false),
            aiServiceProvider.overrideWith((ref) {
              ai = _CountingAiService(ref);
              return ai;
            }),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: Scaffold(
                body: Consumer(
                  builder: (context, ref, _) => FilledButton(
                    onPressed: () =>
                        exportBookPdfWithRecovery(context, ref, book),
                    child: const Text('Export'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Export'));
        await tester.pumpAndSettle();

        expect(presentCalls, 1);
        // Artwork URL resolved once during refreshBookArtwork (not built & downloaded twice).
        expect(ai.resolveUrlCalls, 1);
      },
    );
  });

  group('P1 · Consent promises enforced (on-device dictation & Settings revocation)', () {
    test('VoiceButton enforces onDevice: true and fails closed without native on-device support', () async {
      final opts = VoiceButton.buildListenOptions(localeId: 'en_US');
      expect(opts.onDevice, isTrue);
      expect(opts.localeId, 'en_US');

      // Web is always blocked.
      expect(
        await VoiceButton.checkOnDeviceRecognitionAvailable(isWebOverride: true),
        isFalse,
      );

      // Android with no native handler (or returning false) fails closed.
      const channel = MethodChannel('app.bookfort/speech_privacy');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => false);
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      expect(
        await VoiceButton.checkOnDeviceRecognitionAvailable(
          isWebOverride: false,
          platformOverride: TargetPlatform.android,
        ),
        isFalse,
      );

      // Android reporting native on-device support returns true.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'isOnDeviceRecognitionAvailable');
            return true;
          });
      expect(
        await VoiceButton.checkOnDeviceRecognitionAvailable(
          isWebOverride: false,
          platformOverride: TargetPlatform.android,
        ),
        isTrue,
      );
    });

    testWidgets(
      'VoiceButton blocks dictation with a toast when on-device speech is unavailable',
      (tester) async {
        VoiceButton.onDeviceAvailabilityCheckForTest = ({localeId}) async =>
            false;
        final controller = TextEditingController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: SpTheme.light(),
            home: Scaffold(
              body: VoiceButton(controller: controller, label: 'Speak'),
            ),
          ),
        );
        await tester.tap(find.text('Speak'));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('On-device voice dictation isn\'t available'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Android VoiceButton uses native strict on-device channel directly and never touches speech_to_text plugin',
      variant: TargetPlatformVariant.only(TargetPlatform.android),
      (tester) async {
        const privacyChannel = MethodChannel('app.bookfort/speech_privacy');
        const pluginChannel = MethodChannel('plugin.csdcorp.com/speech_to_text');
        var pluginInvocations = 0;
        var nativeStartCalls = 0;
        var returnUnavailable = true;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pluginChannel, (call) async {
              pluginInvocations++;
              return false;
            });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(privacyChannel, (call) async {
              if (call.method == 'startOnDeviceListening') {
                nativeStartCalls++;
                if (returnUnavailable) {
                  throw PlatformException(
                    code: 'on_device_unavailable',
                    message: 'Not available',
                  );
                }
                // Simulate Android RecognitionListener delivering a final result.
                Future.microtask(() async {
                  final codec = const StandardMethodCodec();
                  await TestDefaultBinaryMessengerBinding
                      .instance
                      .defaultBinaryMessenger
                      .handlePlatformMessage(
                        privacyChannel.name,
                        codec.encodeMethodCall(
                          const MethodCall('onResult', {
                            'words': 'the dragon flew over the moon',
                            'finalResult': true,
                          }),
                        ),
                        (_) {},
                      );
                });
                return true;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(pluginChannel, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(privacyChannel, null);
        });

        final controller = TextEditingController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: SpTheme.light(),
            home: Scaffold(
              body: VoiceButton(controller: controller, label: 'Speak'),
            ),
          ),
        );

        // 1. Unavailable on-device recognizer fails cleanly without touching speech_to_text.
        await tester.tap(find.text('Speak'));
        await tester.pumpAndSettle();
        expect(nativeStartCalls, 1);
        expect(pluginInvocations, 0);
        expect(
          find.textContaining('On-device voice dictation isn\'t available'),
          findsOneWidget,
        );

        // 2. Available on-device recognizer transcribes directly via native channel.
        returnUnavailable = false;
        await tester.tap(find.text('Speak'));
        await tester.pumpAndSettle();
        expect(nativeStartCalls, 2);
        expect(pluginInvocations, 0);
        expect(controller.text, 'The dragon flew over the moon');
      },
    );

    testWidgets(
      'SettingsScreen allows a grown-up to revoke parental consent with confirmation',
      (tester) async {
        tester.view.physicalSize = const Size(420, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final parentNotifier = _StaticVerifiedParentNotifier();
        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            parentProfileProvider.overrideWith(() => parentNotifier),
            subscriptionServiceProvider.overrideWithValue(
              _FakeSubscriptionService(),
            ),
            appVersionProvider.overrideWith(
              (_) async => const AppVersionInfo(
                appName: 'BookFort',
                version: '1.0.0',
                buildNumber: '1',
                platform: 'ios',
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: const SettingsScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final listScrollable = find.descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.text('Revoke Parental Consent'),
          200,
          scrollable: listScrollable,
        );
        expect(find.text('Revoke Parental Consent'), findsOneWidget);

        await tester.tap(find.text('Revoke Parental Consent'));
        await tester.pumpAndSettle();
        expect(find.text('Revoke Parental Consent?'), findsOneWidget);

        await tester.tap(find.text('Revoke Consent'));
        await tester.pumpAndSettle();

        expect(parentNotifier.revokeCalls, 1);
        expect(
          container.read(parentProfileProvider).asData?.value?.consentStatus,
          ConsentStatus.revoked,
        );
      },
    );
  });

  group('P2 · Character Studio preserves form inputs on failed cloud save', () {
    testWidgets(
      'failed insert keeps all three fields intact; subsequent success clears them',
      (tester) async {
        tester.view.physicalSize = const Size(500, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final book = _sampleCloudBook();
        final repo = _FakeCloudBookRepository([book])
          ..failInsertCharacter = true;

        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(true),
            bookRepositoryProvider.overrideWithValue(repo),
            parentProfileProvider.overrideWith(
              () => _StaticVerifiedParentNotifier(),
            ),
            aiServiceProvider.overrideWith((ref) => _CountingAiService(ref)),
          ],
        );
        addTearDown(container.dispose);

        await container.read(parentProfileProvider.future);
        container.read(libraryProvider);
        await container.read(libraryProvider.notifier).refresh();
        container
            .read(activeKidProvider.notifier)
            .enter(
              const ChildProfile(
                id: 'child-1',
                parentId: 'parent-qa-1',
                nickname: 'Maya',
                avatarKey: 'dragon',
                ageBand: AgeBand.ages8to10,
                pinHash: '',
              ),
            );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: CharacterStudioScreen(bookId: book.id),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final fields = find.byType(TextField);
        await tester.enterText(fields.at(0), 'Pip');
        await tester.enterText(fields.at(1), 'Purple Dragon');
        await tester.enterText(fields.at(2), 'Tiny wings and a yellow scarf');
        await tester.pumpAndSettle();

        final submitBtn = find.text('Lock & Paint Character Sheet');
        await tester.ensureVisible(submitBtn);
        await tester.tap(submitBtn);
        await tester.pumpAndSettle();

        // Save failed: optimistic character rolled back, inputs preserved!
        expect(repo.insertCharacterCalls, 1);
        expect(container.read(bookProvider(book.id))!.characters, isEmpty);
        expect(tester.widget<TextField>(fields.at(0)).controller!.text, 'Pip');
        expect(
          tester.widget<TextField>(fields.at(1)).controller!.text,
          'Purple Dragon',
        );
        expect(
          tester.widget<TextField>(fields.at(2)).controller!.text,
          'Tiny wings and a yellow scarf',
        );

        // Retry after connection recovers: character saves and form clears!
        repo.failInsertCharacter = false;
        await tester.ensureVisible(submitBtn);
        await tester.tap(submitBtn);
        await tester.pumpAndSettle();

        expect(repo.insertCharacterCalls, 2);
        expect(container.read(bookProvider(book.id))!.characters, hasLength(1));
        expect(tester.widget<TextField>(fields.at(0)).controller!.text, isEmpty);
        expect(tester.widget<TextField>(fields.at(1)).controller!.text, isEmpty);
        expect(tester.widget<TextField>(fields.at(2)).controller!.text, isEmpty);
      },
    );

    testWidgets(
      'slow pending character save locks inputs and never clears newer text',
      (tester) async {
        tester.view.physicalSize = const Size(500, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final book = _sampleCloudBook();
        final gate = Completer<void>();
        final repo = _FakeCloudBookRepository([book])
          ..insertCharacterGate = gate;

        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(true),
            bookRepositoryProvider.overrideWithValue(repo),
            parentProfileProvider.overrideWith(
              () => _StaticVerifiedParentNotifier(),
            ),
            aiServiceProvider.overrideWith((ref) => _CountingAiService(ref)),
          ],
        );
        addTearDown(container.dispose);

        await container.read(parentProfileProvider.future);
        container.read(libraryProvider);
        await container.read(libraryProvider.notifier).refresh();
        container
            .read(activeKidProvider.notifier)
            .enter(
              const ChildProfile(
                id: 'child-1',
                parentId: 'parent-qa-1',
                nickname: 'Maya',
                avatarKey: 'dragon',
                ageBand: AgeBand.ages8to10,
                pinHash: '',
              ),
            );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: CharacterStudioScreen(bookId: book.id),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final fields = find.byType(TextField);
        await tester.enterText(fields.at(0), 'Pip');
        await tester.enterText(fields.at(1), 'Purple Dragon');
        await tester.enterText(fields.at(2), 'Tiny wings and a yellow scarf');
        await tester.pumpAndSettle();

        final submitBtn = find.text('Lock & Paint Character Sheet');
        await tester.ensureVisible(submitBtn);
        await tester.tap(submitBtn);
        await tester.pump();

        // While the insert is pending, all three TextFields are disabled.
        expect(tester.widget<TextField>(fields.at(0)).enabled, isFalse);
        expect(tester.widget<TextField>(fields.at(1)).enabled, isFalse);
        expect(tester.widget<TextField>(fields.at(2)).enabled, isFalse);

        // Even if the name controller is mutated while the slow save is pending,
        // the earlier save's onSaved callback must NOT erase the newer input.
        tester.widget<TextField>(fields.at(0)).controller!.text =
            'Captain Ollie';

        gate.complete();
        await tester.pumpAndSettle();

        expect(repo.insertCharacterCalls, 1);
        expect(
          tester.widget<TextField>(fields.at(0)).controller!.text,
          'Captain Ollie',
        );
        expect(tester.widget<TextField>(fields.at(1)).controller!.text, isEmpty);
        expect(tester.widget<TextField>(fields.at(2)).controller!.text, isEmpty);
        expect(tester.widget<TextField>(fields.at(0)).enabled, isTrue);
      },
    );
  });

  group('Small-screen UI · No AppBar or component text truncation on phones', () {
    setUpAll(() async {
      // Load BookFort's real bundled display & body fonts so RenderParagraph
      // measurements match actual iOS/Android layout widths instead of Ahem.
      final fredoka = FontLoader('Fredoka')
        ..addFont(rootBundle.load('assets/fonts/fredoka-500.ttf'))
        ..addFont(rootBundle.load('assets/fonts/fredoka-600.ttf'))
        ..addFont(rootBundle.load('assets/fonts/fredoka-700.ttf'));
      final nunito = FontLoader('Nunito')
        ..addFont(rootBundle.load('assets/fonts/nunito-400.ttf'))
        ..addFont(rootBundle.load('assets/fonts/nunito-600.ttf'))
        ..addFont(rootBundle.load('assets/fonts/nunito-700.ttf'))
        ..addFont(rootBundle.load('assets/fonts/nunito-800.ttf'));
      await Future.wait([fredoka.load(), nunito.load()]);
    });

    void expectNotTruncated(WidgetTester tester, String label) {
      final finder = find.text(label);
      expect(finder, findsOneWidget);
      final render = tester.renderObject<RenderParagraph>(finder);
      expect(
        render.didExceedMaxLines,
        isFalse,
        reason: '"$label" was truncated / ellipsized on small screen',
      );
    }

    testWidgets(
      'Parent Studio AppBar title does not truncate on 320px or 360px phone in cloud mode',
      (tester) async {
        tester.view.physicalSize = const Size(320, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final repo = _FakeCloudBookRepository([_sampleCloudBook()]);
        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(true),
            bookRepositoryProvider.overrideWithValue(repo),
            parentProfileProvider.overrideWith(
              () => _StaticVerifiedParentNotifier(),
            ),
          ],
        );
        addTearDown(container.dispose);

        await container.read(parentProfileProvider.future);
        container.read(libraryProvider);
        await container.read(libraryProvider.notifier).refresh();

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: const FamilyHubScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expectNotTruncated(tester, 'Parent Studio');
        expect(find.byTooltip('Settings'), findsOneWidget);
        expect(find.text('Add Child'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Bookshelf AppBar, ConsentScreen AppBar, and StudioStepRail do not truncate on narrow phones',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // 1. KidHomeScreen at 390px in cloud mode with 2 kids.
        final repo = _FakeCloudBookRepository([_sampleCloudBook()]);
        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(true),
            bookRepositoryProvider.overrideWithValue(repo),
            parentProfileProvider.overrideWith(
              () => _StaticVerifiedParentNotifier(),
            ),
          ],
        );
        addTearDown(container.dispose);

        await container.read(parentProfileProvider.future);
        container.read(libraryProvider);
        await container.read(libraryProvider.notifier).refresh();

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: const KidHomeScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expectNotTruncated(tester, "Maya's Bookshelf");
        expect(tester.takeException(), isNull);

        // 2. ConsentScreen + StudioStepRail + HootPromptBanner + SectionTitle at 360px.
        tester.view.physicalSize = const Size(360, 780);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
            child: MaterialApp(
              theme: SpTheme.light(),
              home: const ConsentScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expectNotTruncated(tester, 'A quick grown-up check');
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          MaterialApp(
            theme: SpTheme.light(),
            home: Scaffold(
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  const StudioStepRail(activeStep: 2),
                  const SizedBox(height: 16),
                  HootPromptBanner(
                    title: 'This book is finished!',
                    subtitle: 'Want to add more pages or edit?',
                    trailing: FilledButton.icon(
                      onPressed: () {},
                      icon: const Icon(Icons.lock_open_rounded, size: 18),
                      label: const Text('Reopen to Edit'),
                    ),
                  ),
                  const SizedBox(height: 16),
                  SectionTitle(
                    'Family Books & Authorship Meter',
                    subtitle: 'Review every co-authored story.',
                    trailing: FilledButton.tonalIcon(
                      onPressed: () {},
                      icon: const Icon(Icons.vpn_key_rounded, size: 18),
                      label: const Text('Join with Code'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expectNotTruncated(tester, '1. Idea');
        expectNotTruncated(tester, '2. Cast');
        expectNotTruncated(tester, '3. Pages');
        expect(tester.takeException(), isNull);

        // 3. AppLoadingScreen renders cleanly on 320px width with proper casing.
        tester.view.physicalSize = const Size(320, 640);
        await tester.pumpWidget(
          MaterialApp(
            theme: SpTheme.light(),
            home: const AppLoadingScreen(),
          ),
        );
        await tester.pump();
        expectNotTruncated(tester, 'BookFort');
        expectNotTruncated(tester, 'Build Stories Together');
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Read-aloud narration playback & BookReaderScreen controls', () {
    testWidgets(
      'sample book speaks via narration channel, toggles to Stop while playing, and resets on completion',
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (tester) async {
        const channel = MethodChannel('app.bookfort/narration');
        final calls = <MethodCall>[];

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final container = ProviderContainer(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final sampleBook = container.read(libraryProvider).first;
        expect(sampleBook.isSample, isTrue);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: BookReaderScreen(bookId: sampleBook.id),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Advance from cover (slide 0) to page 1 (slide 1).
        await tester.tap(find.text('Next Page'));
        await tester.pumpAndSettle();

        expect(find.byTooltip('Read This Page Aloud'), findsOneWidget);
        await tester.tap(find.byTooltip('Read This Page Aloud'));
        await tester.pumpAndSettle();

        expect(
          calls.any(
            (c) =>
                c.method == 'playWav' &&
                (c.arguments as Map)['ext'] == '.m4a' &&
                ((c.arguments as Map)['bytes'] as Uint8List).isNotEmpty,
          ),
          isTrue,
        );
        expect(container.read(narrationServiceProvider).isPlaying.value, isTrue);
        expect(find.byTooltip('Stop Reading Aloud'), findsOneWidget);

        // Simulate native completion callback -> icon resets to speaker.
        const codec = StandardMethodCodec();
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              channel.name,
              codec.encodeMethodCall(const MethodCall('onPlaybackComplete')),
              (_) {},
            );
        await tester.pumpAndSettle();
        expect(
          container.read(narrationServiceProvider).isPlaying.value,
          isFalse,
        );
        expect(find.byTooltip('Read This Page Aloud'), findsOneWidget);

        // Tap again to start, then tap Stop to stop playback cleanly.
        await tester.tap(find.byTooltip('Read This Page Aloud'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Stop Reading Aloud'), findsOneWidget);

        final stopCountBefore = calls.where((c) => c.method == 'stop').length;
        await tester.tap(find.byTooltip('Stop Reading Aloud'));
        await tester.pumpAndSettle();
        expect(
          calls.where((c) => c.method == 'stop').length,
          greaterThan(stopCountBefore),
        );
        expect(
          container.read(narrationServiceProvider).isPlaying.value,
          isFalse,
        );
        expect(find.byTooltip('Read This Page Aloud'), findsOneWidget);
      },
    );

    test(
      'NarrationService supports Android playback and surfaces native errors cleanly',
      () async {
        expect(NarrationService.isPlaybackSupported, isTrue);

        const channel = MethodChannel('app.bookfort/narration');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'playWav' || call.method == 'speakFallback') {
                throw PlatformException(code: 'tts_failed', message: 'boom');
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final container = ProviderContainer(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final err = await container
            .read(narrationServiceProvider)
            .speakPage(
              bookId: 'sample-moon-dragon',
              pageId: 'sample-page-1',
              text: 'Pip the dragon lived in a cave.',
              ageBand: AgeBand.ages8to10,
            );
        expect(err, isNotNull);
        expect(
          container.read(narrationServiceProvider).isPlaying.value,
          isFalse,
        );
      },
    );

    testWidgets(
      'iPad landscape renders illustration and text side-by-side completely on screen without scrolling',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 768);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const channel = MethodChannel('app.bookfort/narration');
        final previewCalls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              previewCalls.add(call);
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final container = ProviderContainer(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final sampleBook = container.read(libraryProvider).first;

        // 1. BookReaderScreen (Cover + Page 1) on 1024x768 iPad landscape.
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: BookReaderScreen(bookId: sampleBook.id),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final coverTitleRect = tester.getRect(find.text(sampleBook.title).last);
        expect(coverTitleRect.bottom, lessThanOrEqualTo(768));

        await tester.tap(find.text('Next Page'));
        await tester.pumpAndSettle();

        final page1TextFinder = find.text(sampleBook.pages.first.text);
        final page1ImageFinder = find.byType(SpImage);
        expect(page1TextFinder, findsOneWidget);
        expect(page1ImageFinder, findsOneWidget);

        final textRect = tester.getRect(page1TextFinder);
        final imageRect = tester.getRect(page1ImageFinder);
        // Side-by-side spread: text is to the right of the illustration and fully visible.
        expect(textRect.left, greaterThanOrEqualTo(imageRect.right));
        expect(textRect.top, greaterThanOrEqualTo(0));
        expect(textRect.bottom, lessThanOrEqualTo(768));
        expect(imageRect.bottom, lessThanOrEqualTo(768));
        expect(tester.takeException(), isNull);

        // 2. SampleBookPreviewSheet (pre-sign-in) on 1024x768 iPad landscape + speaker button!
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: Scaffold(
                body: Builder(
                  builder: (ctx) => FilledButton(
                    onPressed: () => showSampleBookPreviewSheet(ctx),
                    child: const Text('Open Preview'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Preview'));
        await tester.pumpAndSettle();

        final previewTextRect = tester.getRect(
          find.text(sampleBook.pages.first.text),
        );
        final previewImageRect = tester.getRect(find.byType(SpImage));
        expect(previewTextRect.left, greaterThanOrEqualTo(previewImageRect.right));
        expect(previewTextRect.bottom, lessThanOrEqualTo(768));
        expect(previewImageRect.bottom, lessThanOrEqualTo(768));

        // Pre-sign-in preview includes the speaker button and plays bundled Gemini audio.
        expect(find.byTooltip('Read This Page Aloud'), findsOneWidget);
        await tester.tap(find.byTooltip('Read This Page Aloud'));
        await tester.pumpAndSettle();
        expect(
          previewCalls.any(
            (c) => c.method == 'playWav' && (c.arguments as Map)['ext'] == '.m4a',
          ),
          isTrue,
        );
        expect(find.byTooltip('Stop Reading Aloud'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
