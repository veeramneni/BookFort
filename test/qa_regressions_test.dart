import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
import 'package:bookfort/features/book/illustration_quota.dart';
import 'package:bookfort/features/book/page_editor_screen.dart';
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
import 'package:bookfort/services/app_config_service.dart';
import 'package:bookfort/services/subscription_service.dart';
import 'package:bookfort/ui/book_page_flip_view.dart';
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
  List<String> savedDetails = [];

  @override
  Future<void> updateCharacterDetails(String characterId, List<String> details) async {
    savedDetails = List.of(details);
  }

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
  Completer<void>? moderateGate;
  Completer<void>? resolveUrlGate;
  Completer<void>? resolveUrlStarted;
  String? resolvedUrlOverride;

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
    if (moderateGate != null) {
      await moderateGate!.future;
    }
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
    if (resolveUrlStarted != null && !resolveUrlStarted!.isCompleted) {
      resolveUrlStarted!.complete();
    }
    if (resolveUrlGate != null) {
      await resolveUrlGate!.future;
    }
    return resolvedUrlOverride ?? 'asset:assets/sample/page_1.jpg';
  }

  String? pageError;

  @override
  Future<IllustrationResult> illustratePage({
    required Book book,
    required StoryPage page,
    String? moderationToken,
    String? textHash,
    String? artNote,
    String? referencePageImagePath,
  }) {
    if (pageError != null) throw StateError(pageError!);
    return super.illustratePage(
      book: book,
      page: page,
      moderationToken: moderationToken,
      textHash: textHash,
      artNote: artNote,
      referencePageImagePath: referencePageImagePath,
    );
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

class _DelayedConfig extends AppConfigNotifier {
  _DelayedConfig(this.result);
  final Future<AppConfig> result;

  @override
  Future<AppConfig> build() => result;
}

class _FakeSubscriptionService extends SubscriptionService {
  int loads = 0;
  ServerQuotaStatus? quota;
  Completer<void>? quotaGate;
  int quotaChecks = 0;
  @override
  bool subscriptionSyncPending = false;

  @override
  Future<ServerQuotaStatus?> fetchServerQuota() async {
    quotaChecks++;
    await quotaGate?.future;
    return quota;
  }

  @override
  Future<SubscriptionSnapshot> loadSnapshot({String? appUserId}) async {
    loads++;
    return SubscriptionSnapshot.unconfiguredFree;
  }
}

int _countPdfPages(Uint8List pdfBytes) {
  final raw = latin1.decode(pdfBytes, allowInvalid: true);
  // Count individual page dictionary objects (`/Type /Page` not followed by `s`).
  return RegExp(r'/Type\s*/Page(?![A-Za-z])').allMatches(raw).length;
}

List<int> _extractPdfRgbImageWidths(Uint8List pdfBytes) {
  final raw = latin1.decode(pdfBytes, allowInvalid: true);
  final widths = <int>[];
  for (final match in RegExp(r'<<[^<>]*?/Subtype\s*/Image[^<>]*?>>').allMatches(
    raw,
  )) {
    final dict = match.group(0)!;
    if (!dict.contains('/ColorSpace /DeviceRGB') &&
        !dict.contains('/ColorSpace/DeviceRGB')) {
      continue;
    }
    final widthMatch = RegExp(r'/Width\s+(\d+)').firstMatch(dict);
    if (widthMatch != null) {
      widths.add(int.parse(widthMatch.group(1)!));
    }
  }
  return widths;
}

/// Builds a minimal valid solid-color 8-bit RGB PNG of [width]×[height] pixels
/// in pure Dart for resolution-downsampling tests.
Uint8List _buildSolidRgbPng(int width, int height) {
  int crc32(List<int> data) {
    var crc = 0xFFFFFFFF;
    for (final byte in data) {
      crc ^= byte;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
      }
    }
    return crc ^ 0xFFFFFFFF;
  }

  List<int> chunk(String type, List<int> payload) {
    final typeBytes = ascii.encode(type);
    final headerAndData = <int>[...typeBytes, ...payload];
    final out = ByteData(8 + payload.length + 4);
    out.setUint32(0, payload.length, Endian.big);
    final bytes = out.buffer.asUint8List();
    bytes.setRange(4, 8, typeBytes);
    bytes.setRange(8, 8 + payload.length, payload);
    out.setUint32(8 + payload.length, crc32(headerAndData), Endian.big);
    return bytes;
  }

  final ihdr = ByteData(13)
    ..setUint32(0, width, Endian.big)
    ..setUint32(4, height, Endian.big)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 2) // color type: truecolor RGB
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);

  // Filter byte 0 (None) + 3 RGB bytes per pixel per scanline.
  final rowLen = 1 + width * 3;
  final rawScanlines = Uint8List(rowLen * height);
  for (var y = 0; y < height; y++) {
    final base = y * rowLen;
    rawScanlines[base] = 0;
    for (var x = 0; x < width; x++) {
      final px = base + 1 + x * 3;
      rawScanlines[px] = 0x6C;
      rawScanlines[px + 1] = 0x4C;
      rawScanlines[px + 2] = 0xE0;
    }
  }
  final compressed = zlib.encode(rawScanlines);

  return Uint8List.fromList(<int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    ...chunk('IHDR', ihdr.buffer.asUint8List()),
    ...chunk('IDAT', compressed),
    ...chunk('IEND', const <int>[]),
  ]);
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
    PdfService.presentPdfWithModeOverrideForTest = null;
    PdfService.httpClientFactoryForTest = null;
    PdfService.artworkDownloadTimeoutForTest = null;
    VoiceButton.onDeviceAvailabilityCheckForTest = null;
    NarrationService.cloudNarrateInvokerForTest = null;
  });

  test('empty cloud library stays empty before and after refresh', () async {
    final container = ProviderContainer(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        isRemoteModeProvider.overrideWithValue(true),
        bookRepositoryProvider.overrideWithValue(_FakeCloudBookRepository([])),
        parentProfileProvider.overrideWith(
          () => _StaticVerifiedParentNotifier(),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(parentProfileProvider.future);
    expect(container.read(libraryProvider), isEmpty);
    await container.read(libraryProvider.notifier).refresh();
    expect(container.read(libraryProvider), isEmpty);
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
        // Cover (1) + Page 1 (1) + at least 1 continuation sheet + Authorship
        // back page (1) => at least 4 sheets total.
        expect(_countPdfPages(bytes), greaterThanOrEqualTo(4));
        // Embedded illustrations must preserve RGB color space.
        expect(latin1.decode(bytes, allowInvalid: true), contains('/DeviceRGB'));
      },
    );

    test(
      'storybook PDF includes cover, pages, authorship back page, and safe filenames',
      () async {
        expect(
          PdfService.safeFileName('Pip / The Dragon: Part 1?'),
          'Pip The Dragon Part 1.pdf',
        );
        expect(PdfService.safeFileName('   '), 'BookFort Story.pdf');

        final book = Book(
          id: 'b-storybook',
          title: 'Pip Finds a Rainbow Cave',
          storyIdea: 'Two friends explore a glowing cave.',
          artStyleId: 'crayon',
          ageBand: AgeBand.ages8to10,
          authors: const [
            BookAuthor(childId: 'c1', nickname: 'Maya', avatarKey: 'dragon'),
            BookAuthor(childId: 'c2', nickname: 'Leo', avatarKey: 'fox'),
          ],
          pages: const [
            StoryPage(
              id: 'p1',
              authorChildId: 'c1',
              pageNumber: 1,
              text: 'Pip packed a warm lantern and stepped inside.',
              moderatedText: 'Pip packed a warm lantern and stepped inside.',
              imageRef: 'asset:assets/sample/page_1.jpg',
            ),
            StoryPage(
              id: 'p2',
              authorChildId: 'c2',
              pageNumber: 2,
              text: 'They danced under glowing crystals until sunset.',
              moderatedText: 'They danced under glowing crystals until sunset.',
              imageRef: 'asset:assets/sample/page_2.jpg',
              isAlternateEnding: true,
            ),
          ],
          createdAt: DateTime(2026, 12, 1),
          updatedAt: DateTime(2026, 12, 1),
        );

        final bytes = await PdfService.buildBookPdf(book);
        expect(bytes, isNotEmpty);
        // Cover (1) + 2 story pages + Authorship back page (1) = 4 pages.
        expect(_countPdfPages(bytes), 4);
        final raw = latin1.decode(bytes, allowInvalid: true);
        expect(raw, contains('/DeviceRGB'));
        // Cover reuses Page 1's 900x900 asset, so only 2 distinct RGB image
        // XObjects are embedded (not 3), and neither is upscaled above 900px.
        expect(_extractPdfRgbImageWidths(bytes), [900, 900]);
      },
    );

    test(
      'PDF artwork loader deduplicates downloads & XObjects, bounds concurrency, and downsamples only oversized images',
      () async {
        final sampleJpg = (await rootBundle.load(
          'assets/sample/page_1.jpg',
        )).buffer.asUint8List();
        final oversizedPng = _buildSolidRgbPng(1600, 1600);

        // 1. Deduplication + bounded concurrency across 10 distinct URLs + 2 duplicates.
        var totalRequests = 0;
        var inFlight = 0;
        var maxInFlight = 0;
        PdfService.httpClientFactoryForTest = () => MockClient((req) async {
          totalRequests++;
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          inFlight--;
          return http.Response.bytes(sampleJpg, 200);
        });

        final pages = <StoryPage>[
          for (var i = 0; i < 10; i++)
            StoryPage(
              id: 'p-${i + 1}',
              authorChildId: 'c1',
              pageNumber: i + 1,
              text: 'Page ${i + 1} adventure.',
              moderatedText: 'Page ${i + 1} adventure.',
              imagePath: 'books/b-eff/pages/art_${i + 1}.jpg',
              imageRef: 'https://cdn.example.test/art_${i + 1}.jpg?sig=a',
            ),
          // Duplicate of page 1 via identical storage path (even with different signed URL).
          const StoryPage(
            id: 'p-11',
            authorChildId: 'c1',
            pageNumber: 11,
            text: 'Reusing art 1.',
            moderatedText: 'Reusing art 1.',
            imagePath: 'books/b-eff/pages/art_1.jpg',
            imageRef: 'https://cdn.example.test/art_1.jpg?sig=b',
          ),
        ];
        final cloudBook = Book(
          id: 'b-eff',
          title: 'Concurrent Cloud Book',
          storyIdea: 'Tests dedupe and bounded concurrency.',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: const [
            BookAuthor(childId: 'c1', nickname: 'Maya', avatarKey: 'dragon'),
          ],
          pages: pages,
          createdAt: DateTime(2026, 12, 1),
          updatedAt: DateTime(2026, 12, 1),
        );

        final cloudBytes = await PdfService.buildBookPdf(cloudBook);
        expect(totalRequests, 10);
        expect(maxInFlight, greaterThan(1));
        expect(maxInFlight, lessThanOrEqualTo(PdfService.maxArtworkConcurrency));
        // Only 10 distinct RGB image XObjects embedded (Cover + Page 1 + Page 11 share one).
        final cloudWidths = _extractPdfRgbImageWidths(cloudBytes);
        expect(cloudWidths.length, 10);
        expect(cloudWidths.every((w) => w == 900), isTrue);

        // 2. Oversized image (1600x1600 > ~1358px @ 300 DPI for 326pt box) is
        //    downsampled once and shared between Cover and Page 1.
        var oversizedRequests = 0;
        PdfService.httpClientFactoryForTest = () => MockClient((req) async {
          oversizedRequests++;
          return http.Response.bytes(oversizedPng, 200);
        });

        final hiResBook = Book(
          id: 'b-hires',
          title: 'High Res Book',
          storyIdea: 'Tests 300 DPI downsampling.',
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
              text: 'A giant sparkling painting.',
              moderatedText: 'A giant sparkling painting.',
              imagePath: 'books/b-hires/pages/huge.png',
              imageRef: 'https://cdn.example.test/huge.png',
            ),
          ],
          createdAt: DateTime(2026, 12, 1),
          updatedAt: DateTime(2026, 12, 1),
        );

        final hiResBytes = await PdfService.buildBookPdf(hiResBook);
        expect(oversizedRequests, 1);
        final expectedWidth =
            (PdfService.standardIllustrationSize /
                    72.0 *
                    PdfService.printDpi)
                .toInt();
        // Embedded once (shared by Cover + Page 1) and downsampled to ~1358px.
        expect(_extractPdfRgbImageWidths(hiResBytes), [expectedWidth]);
      },
    );

    test('PDF cover keeps a page storage path paired with its own URL', () async {
      final sampleJpg = (await rootBundle.load(
        'assets/sample/page_2.jpg',
      )).buffer.asUint8List();
      var requests = 0;
      PdfService.httpClientFactoryForTest = () => MockClient((_) async {
        requests++;
        return http.Response.bytes(sampleJpg, 200);
      });
      final book = Book(
        id: 'b-cover-source',
        title: 'Two Separate Illustrations',
        storyIdea: 'Two pages with different artwork.',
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
            text: 'The sun rose over the hill.',
            imagePath: 'books/b-cover-source/pages/p1.jpg',
          ),
          StoryPage(
            id: 'p2',
            authorChildId: 'c1',
            pageNumber: 2,
            text: 'The moon rose over the sea.',
            imagePath: 'books/b-cover-source/pages/p2.jpg',
            imageRef: 'https://cdn.example.test/p2.jpg',
          ),
        ],
        createdAt: DateTime(2026, 12, 1),
        updatedAt: DateTime(2026, 12, 1),
      );
      // Book cover getters also stay paired to Page 1 instead of mixing Page 1's
      // storage path with Page 2's URL.
      expect(book.coverImagePath, 'books/b-cover-source/pages/p1.jpg');
      expect(book.coverImageRef, isNull);

      await expectLater(
        PdfService.buildBookPdf(book),
        throwsA(
          isA<PdfArtworkLoadException>().having(
            (error) => error.missingLabels,
            'missing artwork',
            ['Cover', 'Page 1'],
          ),
        ),
      );
      expect(requests, 1);

      final bestEffort = await PdfService.buildBookPdf(
        book,
        allowMissingArtwork: true,
      );
      expect(requests, 2);
      expect(_extractPdfRgbImageWidths(bestEffort), hasLength(1));

      final cacheOnly = await PdfService.buildBookPdf(
        book,
        allowMissingArtwork: true,
        skipUncachedArtwork: true,
      );
      expect(requests, 2);
      expect(_extractPdfRgbImageWidths(cacheOnly), isEmpty);
    });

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

        expect(find.text('8×8" Book PDF Ready'), findsOneWidget);
        await tester.tap(find.text('Save or Share Full-Color PDF'));
        await tester.pumpAndSettle();

        expect(presentCalls, 1);
        // Artwork URL resolved once during refreshBookArtwork (not built & downloaded twice).
        expect(ai.resolveUrlCalls, 1);
      },
    );

    testWidgets(
      'exportBookPdfWithRecovery lets user choose Save/Share full-color PDF or Color Print',
      (tester) async {
        final recordedModes = <PdfExportMode>[];
        PdfService.presentPdfWithModeOverrideForTest = (name, bytes, mode) async {
          recordedModes.add(mode);
          expect(name, 'Rainbow Book.pdf');
          expect(bytes.length, greaterThan(100));
        };

        final book = Book(
          id: 'b-mode-choice',
          title: 'Rainbow Book',
          storyIdea: 'A colorful rainbow adventure.',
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
              text: 'Colors filled the whole sky.',
              moderatedText: 'Colors filled the whole sky.',
              imageRef: 'asset:assets/sample/page_1.jpg',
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
            aiServiceProvider.overrideWith((ref) => _CountingAiService(ref)),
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

        // 1. Choose Save or Share Full-Color PDF
        await tester.tap(find.text('Export'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save or Share Full-Color PDF'));
        await tester.pumpAndSettle();

        // 2. Choose Print Book (Color)
        await tester.tap(find.text('Export'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Print Book (Color)'));
        await tester.pumpAndSettle();

        expect(recordedModes, [PdfExportMode.share, PdfExportMode.print]);
      },
    );

    testWidgets(
      'exportBookPdfWithRecovery shows progress and deduplicates concurrent safety checks',
      (tester) async {
        var presentCalls = 0;
        PdfService.presentPdfOverrideForTest = (name, bytes) async {
          presentCalls++;
        };

        late _CountingAiService ai;
        final gate = Completer<void>();
        final book = Book(
          id: 'b-dedupe',
          title: 'Concurrent Check Book',
          storyIdea: 'Rapid taps should not multiply moderate-text calls.',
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
              text: 'A brave turtle sailed across the pond.',
              imagePath: 'books/b-dedupe/pages/p1.png',
              imageRef: 'asset:assets/sample/page_1.jpg',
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
              ai = _CountingAiService(ref)..moderateGate = gate;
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

        // Trigger export and immediately trigger concurrent calls while blocked.
        await tester.tap(find.text('Export'));
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        final extraVerify1 = container
            .read(libraryProvider.notifier)
            .verifyBookForSharing(book.id);
        final extraVerify2 = container
            .read(libraryProvider.notifier)
            .verifyBookForSharing(book.id);

        gate.complete();
        await Future.wait([extraVerify1, extraVerify2]);
        await tester.pumpAndSettle();

        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('8×8" Book PDF Ready'), findsOneWidget);
        await tester.tap(find.text('Save or Share Full-Color PDF'));
        await tester.pumpAndSettle();

        expect(presentCalls, 1);
        // Only 2 moderation calls total: 1 for book title/idea + 1 for page 1.
        expect(ai.moderateCalls, 2);
      },
    );

    testWidgets(
      'exportBookPdfWithRecovery builds from the verified snapshot and never overwrites concurrent live edits',
      (tester) async {
        String? exportedName;
        PdfService.presentPdfOverrideForTest = (name, bytes) async {
          exportedName = name;
          expect(bytes.length, greaterThan(100));
        };

        late _CountingAiService ai;
        final resolveStarted = Completer<void>();
        final resolveGate = Completer<void>();
        final book = Book(
          id: 'b-snapshot-race',
          title: 'Verified Title',
          storyIdea: 'Verified story idea.',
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
              text: 'Verified page words.',
              moderatedText: 'Verified page words.',
              imagePath: 'books/b-snapshot-race/pages/p1.png',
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
              ai = _CountingAiService(ref)
                ..resolveUrlStarted = resolveStarted
                ..resolveUrlGate = resolveGate;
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
        await tester.pump();
        await resolveStarted.future;

        // Simulate a concurrent live editor change while artwork is refreshing.
        final notifier = container.read(libraryProvider.notifier);
        notifier.updateBookMeta(
          book.id,
          title: 'Unverified Live Edit Title',
          storyIdea: 'Unverified live idea.',
        );
        notifier.updatePageText(book.id, 'p1', 'Concurrent live editor words.');

        resolveGate.complete();
        await tester.pumpAndSettle();

        // 1. Ready dialog & exported PDF must come strictly from the verified snapshot.
        expect(find.text('Verified Title'), findsOneWidget);
        expect(find.text('Unverified Live Edit Title'), findsNothing);
        await tester.tap(find.text('Save or Share Full-Color PDF'));
        await tester.pumpAndSettle();
        expect(exportedName, 'Verified Title.pdf');

        // 2. Live editor state must remain completely untouched by snapshot export.
        final live = notifier.byId(book.id)!;
        expect(live.title, 'Unverified Live Edit Title');
        expect(live.pages.single.text, 'Concurrent live editor words.');
        expect(live.pages.single.imageRef, '');
      },
    );

    test(
      'refreshBookArtwork merges fresh signed URLs without clobbering concurrent page edits',
      () async {
        final resolveStarted = Completer<void>();
        final resolveGate = Completer<void>();
        final book = Book(
          id: 'b-refresh-merge',
          title: 'Reader Book',
          storyIdea: 'Merge-safe artwork refresh.',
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
              text: 'Old page words.',
              imagePath: 'books/b-refresh-merge/pages/p1.png',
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
            aiServiceProvider.overrideWith(
              (ref) => _CountingAiService(ref)
                ..resolveUrlStarted = resolveStarted
                ..resolveUrlGate = resolveGate
                ..resolvedUrlOverride = 'https://cdn.example.test/fresh-p1.png',
            ),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(libraryProvider.notifier);
        final refreshFuture = notifier.refreshBookArtwork(book.id);
        await resolveStarted.future;

        // Concurrent edit while artwork refresh is in flight.
        notifier.updatePageText(book.id, 'p1', 'Brand new kid sentence!');
        resolveGate.complete();
        final updated = await refreshFuture;

        expect(updated, isNotNull);
        expect(updated!.pages.single.text, 'Brand new kid sentence!');
        expect(
          updated.pages.single.imageRef,
          'https://cdn.example.test/fresh-p1.png',
        );
      },
    );

    testWidgets(
      'stalled artwork times out and recovery reuses successful downloads',
      (tester) async {
        var presentCalls = 0;
        Uint8List? exportedBytes;
        PdfService.presentPdfOverrideForTest = (name, bytes) async {
          presentCalls++;
          exportedBytes = bytes;
        };
        PdfService.artworkDownloadTimeoutForTest = const Duration(
          milliseconds: 40,
        );
        final sampleJpg = (await rootBundle.load(
          'assets/sample/page_2.jpg',
        )).buffer.asUint8List();
        var stalledRequests = 0;
        var successfulRequests = 0;
        PdfService.httpClientFactoryForTest = () => MockClient((request) {
          if (request.url.path == '/stalled.png') {
            stalledRequests++;
            return Completer<http.Response>().future;
          }
          successfulRequests++;
          return Future.value(http.Response.bytes(sampleJpg, 200));
        });

        final book = Book(
          id: 'b-stalled-art',
          title: 'Stalled Art Book',
          storyIdea: 'Artwork download hangs.',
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
              text: 'A patient penguin waited for the sun.',
              moderatedText: 'A patient penguin waited for the sun.',
              imagePath: 'books/b-stalled-art/pages/p1.png',
              imageRef: 'https://cdn.example.test/stalled.png',
            ),
            StoryPage(
              id: 'p2',
              authorChildId: 'c1',
              pageNumber: 2,
              text: 'The sun warmed the shore.',
              moderatedText: 'The sun warmed the shore.',
              imagePath: 'books/b-stalled-art/pages/p2.jpg',
              imageRef: 'https://cdn.example.test/p2.jpg',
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
            aiServiceProvider.overrideWith((ref) => _CountingAiService(ref)),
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
        // Allow the 40ms artwork download timeout to fire and dismiss progress.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pumpAndSettle();

        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text("Some Artwork Couldn't Load"), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
        expect(find.text('Export Text-Only'), findsOneWidget);
        expect(stalledRequests, 1);
        expect(successfulRequests, 1);

        await tester.tap(find.text('Retry'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pumpAndSettle();
        expect(find.text("Some Artwork Couldn't Load"), findsOneWidget);
        expect(stalledRequests, 2);
        expect(successfulRequests, 1);

        // User can immediately recover via Export Text-Only without waiting on
        // the stalled illustration again while still keeping cached artwork.
        await tester.tap(find.text('Export Text-Only'));
        await tester.pumpAndSettle();

        expect(find.text('8×8" Book PDF Ready'), findsOneWidget);
        await tester.tap(find.text('Save or Share Full-Color PDF'));
        await tester.pumpAndSettle();
        expect(presentCalls, 1);
        expect(stalledRequests, 2);
        expect(successfulRequests, 1);
        expect(_extractPdfRgbImageWidths(exportedBytes!), [900]);
      },
    );

    test(
      'stalled fallback GET after refreshing an expired signed URL also times out into PdfArtworkLoadException',
      () async {
        PdfService.artworkDownloadTimeoutForTest = const Duration(
          milliseconds: 40,
        );
        var getCalls = 0;
        PdfService.httpClientFactoryForTest = () => MockClient((req) {
          getCalls++;
          if (req.url.toString().contains('stale')) {
            return Future.value(http.Response('Expired', 403));
          }
          // Fresh URL GET hangs forever.
          return Completer<http.Response>().future;
        });

        final container = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            isRemoteModeProvider.overrideWithValue(false),
            aiServiceProvider.overrideWith(
              (ref) => _CountingAiService(ref)
                ..resolvedUrlOverride = 'https://cdn.example.test/fresh-hang.png',
            ),
          ],
        );
        addTearDown(container.dispose);

        final book = Book(
          id: 'b-stalled-retry',
          title: 'Stalled Retry Book',
          storyIdea: 'Second GET stalls.',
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
              text: 'The kite floated high.',
              moderatedText: 'The kite floated high.',
              imagePath: 'books/b-stalled-retry/pages/p1.png',
              imageRef: 'https://cdn.example.test/stale.png',
            ),
          ],
          createdAt: DateTime(2026, 12, 1),
          updatedAt: DateTime(2026, 12, 1),
        );

        await expectLater(
          () => PdfService.buildBookPdf(
            book,
            aiService: container.read(aiServiceProvider),
          ),
          throwsA(
            isA<PdfArtworkLoadException>().having(
              (e) => e.missingLabels,
              'missingLabels',
              containsAll(['Cover', 'Page 1']),
            ),
          ),
        );
        expect(getCalls, 2);
      },
    );

    test(
      'verifyBookForSharing scopes dedupe to book content and rejects stale approval after mid-check edit',
      () async {
        late _CountingAiService ai;
        final gate = Completer<void>();
        final book = Book(
          id: 'b-edit-race',
          title: 'Original Safe Title',
          storyIdea: 'A sunny walk in the park.',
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
              text: 'The duck splashed in the puddle.',
              moderatedText: 'The duck splashed in the puddle.',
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
              ai = _CountingAiService(ref)..moderateGate = gate;
              return ai;
            }),
          ],
        );
        addTearDown(container.dispose);

        final notifier = container.read(libraryProvider.notifier);

        // Start verification on original title.
        final staleCheck = notifier.verifyBookForSharing(book.id);
        await Future<void>.delayed(Duration.zero);
        expect(ai.moderateCalls, 1);

        // Edit the title mid-check, then start a second verification.
        notifier.rename(book.id, 'Updated Title Mid-Check');
        final freshCheck = notifier.verifyBookForSharing(book.id);
        await Future<void>.delayed(Duration.zero);
        // Must NOT reuse the stale in-flight verification for the old title.
        expect(ai.moderateCalls, 2);

        gate.complete();
        final results = await Future.wait([staleCheck, freshCheck]);
        // Stale check detects the content changed mid-check; fresh check passes.
        expect(results[0], isNotNull);
        expect(results[1], isNull);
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
        await tester.ensureVisible(find.text('Revoke Parental Consent'));
        await tester.pumpAndSettle();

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

  Future<ProviderContainer> openIllustrationEditor(
    WidgetTester tester,
    _FakeCloudBookRepository repo,
    _FakeSubscriptionService service,
    Widget editor, {
    Future<AppConfig>? delayedConfig,
    bool enableParentalGates = false,
  }) async {
    final container = ProviderContainer(
      overrides: [
        if (delayedConfig != null)
          appConfigProvider.overrideWith(() => _DelayedConfig(delayedConfig)),
        if (enableParentalGates)
          parentalGatesEnabledProvider.overrideWithValue(true),
        currentAppConfigProvider.overrideWithValue(
          const AppConfig(isLoadedFromServer: true, tiers: {
            'free': {'monthly_image_limit': 37},
            'pro': {'monthly_image_limit': 142},
          }),
        ),
        subscriptionServiceProvider.overrideWithValue(service),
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
          home: editor,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  test('config-only changes do not reload the store or quota', () async {
    final service = _FakeSubscriptionService();
    final container = ProviderContainer(overrides: [
      sharedPrefsProvider.overrideWithValue(prefs),
      subscriptionServiceProvider.overrideWithValue(service),
      parentProfileProvider.overrideWith(() => _StaticVerifiedParentNotifier()),
    ]);
    addTearDown(container.dispose);
    await container.read(parentProfileProvider.future);
    await container.read(subscriptionProvider.future);
    final initial = service.loads;
    container.invalidate(currentAppConfigProvider);
    await container.read(subscriptionProvider.future);
    expect(service.loads, initial);
    await container.read(subscriptionProvider.notifier).refresh();
    await container.read(subscriptionProvider.future);
    expect(service.loads, initial + 1);
  });

  const exhausted = ServerQuotaStatus(
    isPro: false, status: 'free', imagesUsed: 37, imagesLimit: 37,
    willRenew: false,
  );

  testWidgets('page round trip retains pending paint and falls back to cached limits',
      (tester) async {
    final first = _sampleCloudBook();
    final book = first.copyWith(pages: [
      first.pages.first,
      const StoryPage(id: 'second', authorChildId: 'child-1', pageNumber: 2, text: 'Next'),
    ]);
    final gate = Completer<AppConfig>();
    final service = _FakeSubscriptionService()
      ..quota = exhausted
      ..quotaGate = Completer<void>();
    await openIllustrationEditor(
      tester, _FakeCloudBookRepository([book]), service,
      PageEditorScreen(bookId: book.id), delayedConfig: gate.future,
    );
    final paint = find.text('Paint This Page');
    await tester.ensureVisible(paint);
    await tester.tap(paint);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    Future<void> selectPage(String label, String expectedText) async {
      final tab = find.text(label).first;
      await tester.ensureVisible(tab);
      await tester.tap(tab);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(expectedText), findsOneWidget);
    }

    await selectPage('Page 2', 'Next');
    await selectPage('Page 1', first.pages.first.text);
    service.quotaGate!.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.textContaining('all 37 illustrations'), findsOneWidget);
    expect(find.textContaining('142 illustrations per month'), findsOneWidget);
    gate.complete(AppConfig.defaults);
    await tester.tap(find.text('Back to story'));
    await tester.pumpAndSettle();

    service.quotaGate = Completer<void>();
    await tester.ensureVisible(paint);
    await tester.tap(paint);
    await tester.pump();
    await selectPage('Page 2', 'Next');
    service.quotaGate!.complete();
    await tester.pumpAndSettle();
    expect(service.quotaChecks, 2);
    expect(find.text('No illustrations left this month'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('adding a character detail saves it once even when repaint is blocked',
      (tester) async {
    final book = _sampleCloudBook().copyWith(characters: const [
      BookCharacter(id: 'char', name: 'Pip', species: 'Dragon',
        kidDescription: 'Purple', createdByChildId: 'child-1'),
    ]);
    final repo = _FakeCloudBookRepository([book]);
    final service = _FakeSubscriptionService()
      ..quota = exhausted
      ..quotaGate = Completer<void>();
    final container = await openIllustrationEditor(
      tester, repo, service, CharacterStudioScreen(bookId: book.id),
    );
    final detail = find.text('+ Detail');
    await tester.ensureVisible(detail);
    await tester.tap(detail);
    await tester.pumpAndSettle();
    await tester.enterText(find.descendant(
      of: find.byType(AlertDialog), matching: find.byType(TextField),
    ), 'Red boots');
    await tester.tap(find.text('Add & Repaint'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(repo.savedDetails, ['Red boots']);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    service.quotaGate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Ask a grown-up'), findsOneWidget);
    await tester.tap(find.text('Back to story'));
    await tester.pumpAndSettle();
    final character = container.read(bookProvider(book.id))!.characters.single;
    expect(character.extraDetails, ['Red boots']);
    expect((container.read(aiServiceProvider) as _CountingAiService).moderateCalls, 0);
  });

  testWidgets('operational quota failures and delayed Plus sync never upsell',
      (tester) async {
    final book = _sampleCloudBook();
    final service = _FakeSubscriptionService();
    final container = await openIllustrationEditor(
      tester, _FakeCloudBookRepository([book]), service,
      PageEditorScreen(bookId: book.id),
    );
    final ai = container.read(aiServiceProvider) as _CountingAiService;
    final paint = find.text('Paint This Page');
    for (final error in [
      'Failed to verify usage quota',
      'Failed to update usage quota',
      'Vertex image error 429: Quota exceeded',
    ]) {
      ai.pageError = error;
      await tester.ensureVisible(paint);
      await tester.tap(paint);
      await tester.pumpAndSettle();
      expect(find.textContaining('paintbrush slipped'), findsOneWidget);
      expect(find.text('Ask a grown-up'), findsNothing);
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
    }
    service.subscriptionSyncPending = true;
    service.quota = const ServerQuotaStatus(
      isPro: false, status: 'free', imagesUsed: 37, imagesLimit: 37,
      willRenew: false,
    );
    await tester.ensureVisible(paint);
    await tester.tap(paint);
    await tester.pumpAndSettle();
    expect(find.text(subscriptionSyncWarning), findsOneWidget);
    expect(find.text('Ask a grown-up'), findsNothing);
    expect(ai.moderateCalls, 3);
  });

  testWidgets('a timed-out Plus sync stops before moderation and ignores late completion',
      (tester) async {
    final book = _sampleCloudBook();
    final service = _FakeSubscriptionService()
      ..subscriptionSyncPending = true
      ..quotaGate = Completer<void>();
    final container = await openIllustrationEditor(
      tester, _FakeCloudBookRepository([book]), service,
      PageEditorScreen(bookId: book.id),
    );
    final ai = container.read(aiServiceProvider) as _CountingAiService;
    final paint = find.text('Paint This Page');
    await tester.ensureVisible(paint);
    await tester.tap(paint);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text(subscriptionSyncWarning), findsOneWidget);
    expect(find.text('Ask a grown-up'), findsNothing);
    expect(ai.moderateCalls, 0);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    service.subscriptionSyncPending = false;
    service.quotaGate!.complete();
    await tester.pump(const Duration(seconds: 8));
    await tester.pumpAndSettle();
    expect(ai.moderateCalls, 0);
    // Only an explicit retry may start generation after sync completes.
    ai.pageError = 'Simulated failure';
    await tester.tap(paint);
    await tester.pumpAndSettle();
    expect(ai.moderateCalls, 1);
  });

  testWidgets(
    'pending Plus sync shows warning immediately without waiting on appConfig',
    (tester) async {
      final book = _sampleCloudBook();
      final stalledConfig = Completer<AppConfig>();
      final service = _FakeSubscriptionService()
        ..subscriptionSyncPending = true
        ..quota = exhausted;
      await openIllustrationEditor(
        tester,
        _FakeCloudBookRepository([book]),
        service,
        PageEditorScreen(bookId: book.id),
        delayedConfig: stalledConfig.future,
      );
      final paint = find.text('Paint This Page');
      await tester.ensureVisible(paint);
      await tester.tap(paint);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text(subscriptionSyncWarning), findsOneWidget);
      expect(find.text('Ask a grown-up'), findsNothing);
      stalledConfig.complete(AppConfig.defaults);
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'paywall enforces parental gate cancel and pass on short viewport and shows legal links',
    (tester) async {
      tester.view.physicalSize = const Size(390, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final book = _sampleCloudBook();
      final service = _FakeSubscriptionService()..quota = exhausted;
      await openIllustrationEditor(
        tester,
        _FakeCloudBookRepository([book]),
        service,
        PageEditorScreen(bookId: book.id),
        enableParentalGates: true,
      );

      final paint = find.text('Paint This Page');
      await tester.ensureVisible(paint);
      await tester.tap(paint);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ask a grown-up'));
      await tester.pumpAndSettle();
      expect(find.text('Grown-up Check'), findsOneWidget);

      // Cancelling the parental gate stays in the editor.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Terms of Service'), findsNothing);

      // Re-open, submit a wrong answer (verifying scrollable dialog doesn't
      // overflow), then solve the new prompt to reach BookFort Plus.
      await tester.ensureVisible(paint);
      await tester.tap(paint);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ask a grown-up'));
      await tester.pumpAndSettle();

      final answerField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(answerField, '0');
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Not quite'), findsOneWidget);

      final promptFinder = find.textContaining('What is (');
      final promptText = tester.widget<Text>(promptFinder).data!;
      final match = RegExp(r'What is \((\d+) × (\d+)\) \+ (\d+)\?').firstMatch(
        promptText,
      )!;
      final expected =
          int.parse(match.group(1)!) * int.parse(match.group(2)!) +
          int.parse(match.group(3)!);

      await tester.enterText(answerField, '$expected');
      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();

      expect(find.text('BookFort Plus'), findsWidgets);
      expect(find.text('Terms of Service'), findsOneWidget);
      expect(find.text('Privacy Policy'), findsOneWidget);
    },
  );

  for (final repaint in [false, true]) {
    final label = repaint ? 'Repaint Scene' : 'Paint This Page';
    testWidgets('$label checks quota before moderation and handles server limits',
        (tester) async {
      tester.view.physicalSize = repaint ? const Size(390, 600) : const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final draft = _sampleCloudBook();
      final book = repaint
          ? draft.copyWith(pages: [
              draft.pages.single.copyWith(imageRef: 'asset:assets/sample/page_1.jpg'),
            ])
          : draft;
      final repo = _FakeCloudBookRepository([book]);
      final service = _FakeSubscriptionService()
        ..quotaGate = Completer<void>()
        ..quota = const ServerQuotaStatus(
          isPro: false, status: 'free', imagesUsed: 37, imagesLimit: 37,
          willRenew: false,
        );
      final container = await openIllustrationEditor(
        tester, repo, service, PageEditorScreen(bookId: book.id),
      );
      final ai = container.read(aiServiceProvider) as _CountingAiService;
      final button = find.text(label);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.tap(button);
      expect(service.quotaChecks, 1);
      service.quotaGate!.complete();
      await tester.pumpAndSettle();
      expect(ai.moderateCalls, 0);
      expect(find.textContaining('all 37 illustrations'), findsOneWidget);
      await tester.tap(find.text('Ask a grown-up'));
      await tester.pumpAndSettle();
      expect(find.textContaining('142 illustrations per month'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // A second device can consume the final credit after the client check.
      service.quota = null;
      ai.pageError = repaint
          ? 'Monthly BookFort Plus illustration quota (142) reached'
          : 'Monthly Free plan illustration quota (37) reached';
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(ai.moderateCalls, 1);
      expect(find.text('No illustrations left this month'), findsOneWidget);
      expect(find.text('Ask a grown-up'), repaint ? findsNothing : findsOneWidget);
      final page = container.read(bookProvider(book.id))!.pages.single;
      expect(page.text, draft.pages.single.text);
      expect(page.imageRef, book.pages.single.imageRef);
    });
  }

  group('P2 · Character Studio preserves form inputs on failed cloud save', () {
    testWidgets(
      'quota blocks duplicate submissions, preserves input and opens only the family plan',
      (tester) async {
        tester.view.physicalSize = const Size(500, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final book = _sampleCloudBook();
        final repo = _FakeCloudBookRepository([book]);
        final service = _FakeSubscriptionService()
          ..quota = const ServerQuotaStatus(
            isPro: false,
            status: 'free',
            imagesUsed: 37,
            imagesLimit: 37,
            willRenew: false,
          );

        final container = await openIllustrationEditor(
          tester, repo, service, CharacterStudioScreen(bookId: book.id),
        );

        final fields = find.byType(TextField);
        await tester.enterText(fields.at(0), 'Pip');
        await tester.enterText(fields.at(1), 'Purple Dragon');
        await tester.enterText(fields.at(2), 'Tiny wings and a yellow scarf');
        await tester.pumpAndSettle();

        final submitBtn = find.text('Lock & Paint Character Sheet');
        await tester.ensureVisible(submitBtn);
        service.quotaGate = Completer<void>();
        await tester.tap(submitBtn);
        await tester.tap(submitBtn);
        expect(service.quotaChecks, 1);
        service.quotaGate!.complete();
        await tester.pumpAndSettle();

        expect(repo.insertCharacterCalls, 0);
        expect(find.text('No illustrations left this month'), findsOneWidget);
        expect(find.textContaining('all 37 illustrations'), findsOneWidget);
        expect(find.textContaining('142 illustrations per month'), findsOneWidget);
        await tester.tap(find.text('Ask a grown-up'));
        await tester.pumpAndSettle();
        expect(find.text('BookFort Plus'), findsWidgets);
        expect(find.text('Feedback'), findsNothing);
        expect(find.textContaining('Free includes 37 illustrations'), findsOneWidget);
        expect(find.textContaining('142 illustrations per month'), findsOneWidget);
        expect(find.text('37 / month'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(fields.first).controller!.text, 'Pip');
        service.quota = const ServerQuotaStatus(
          isPro: true,
          status: 'active',
          imagesUsed: 142,
          imagesLimit: 142,
          willRenew: true,
        );
        await tester.ensureVisible(submitBtn);
        await tester.tap(submitBtn);
        await tester.pumpAndSettle();
        expect(find.textContaining('all 142 illustrations'), findsOneWidget);
        expect(find.text('Ask a grown-up'), findsNothing);
        expect(repo.insertCharacterCalls, 0);
        await tester.tap(find.text('Back to story'));
        await tester.pumpAndSettle();

        final exhausted = service.quota;
        service.quota = null;
        await tester.ensureVisible(submitBtn);
        await tester.tap(submitBtn);
        await tester.pumpAndSettle();
        expect(repo.insertCharacterCalls, 1);
        final ai = container.read(aiServiceProvider) as _CountingAiService;
        expect(ai.moderateCalls, 1);
        service.quota = exhausted;
        final repaint = find.byTooltip('Repaint');
        await tester.ensureVisible(repaint);
        await tester.tap(repaint);
        await tester.pumpAndSettle();
        expect(find.textContaining('all 142 illustrations'), findsOneWidget);
        expect(ai.moderateCalls, 1);
      },
    );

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
      'read-aloud toggle stays ON across pages, auto-reads on page settle, keeps Read again visible without scrolling, and silences when turned OFF',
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

        // Audio toggle starts OFF and is visible even on the Front Cover.
        expect(find.byTooltip('Turn On Read Aloud'), findsOneWidget);

        // Advance from cover (slide 0) to page 1 (slide 1) while OFF -> silent.
        await tester.tap(find.text('Next Page'));
        await tester.pumpAndSettle();
        expect(calls.where((c) => c.method == 'playWav'), isEmpty);

        // Turn Read Aloud ON on Page 1 -> plays Page 1 immediately.
        await tester.tap(find.byTooltip('Turn On Read Aloud'));
        await tester.pumpAndSettle();

        expect(
          calls.where(
            (c) =>
                c.method == 'playWav' &&
                (c.arguments as Map)['ext'] == '.m4a' &&
                ((c.arguments as Map)['bytes'] as Uint8List).isNotEmpty,
          ),
          hasLength(1),
        );
        expect(container.read(narrationServiceProvider).isPlaying.value, isTrue);
        expect(find.byTooltip('Turn Off Read Aloud'), findsOneWidget);

        // Native completion callback -> toggle STAYS ON and offers fixed "Read again".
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
        expect(find.byTooltip('Turn Off Read Aloud'), findsOneWidget);
        final replayFinder = find.text('Read again');
        expect(replayFinder, findsOneWidget);
        // Must be visible and tappable at default viewport without scrolling!
        final replayRect = tester.getRect(replayFinder);
        expect(replayRect.bottom, lessThanOrEqualTo(600));

        // Tapping "Read again" replays Page 1 while keeping toggle ON.
        await tester.tap(replayFinder);
        await tester.pumpAndSettle();
        expect(calls.where((c) => c.method == 'playWav'), hasLength(2));
        expect(container.read(narrationServiceProvider).isPlaying.value, isTrue);

        // Turning to Page 2 stops Page 1 immediately and waits for settle before speaking.
        final stopCountBeforeTurn = calls.where((c) => c.method == 'stop').length;
        await tester.tap(find.text('Next Page'));
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          calls.where((c) => c.method == 'stop').length,
          greaterThan(stopCountBeforeTurn),
        );
        // Not yet spoken while the page flip is still mid-animation:
        expect(calls.where((c) => c.method == 'playWav'), hasLength(2));

        // Rapidly advance to Page 3 mid-flip -> Page 2 never settles and is skipped;
        // only settled Page 3 is narrated once!
        await tester.tap(find.text('Next Page'));
        await tester.pumpAndSettle();
        expect(find.text('Page 3 of ${sampleBook.pages.length}'), findsOneWidget);
        expect(calls.where((c) => c.method == 'playWav'), hasLength(3));
        expect(container.read(narrationServiceProvider).isPlaying.value, isTrue);

        // Full-width 100% swipe advances visibly AND updates page counter + narrates Page 4!
        await tester.drag(
          find.byType(BookPageFlipView),
          const Offset(-780, 0),
        );
        await tester.pumpAndSettle();
        expect(find.text('Page 4 of ${sampleBook.pages.length}'), findsOneWidget);
        expect(calls.where((c) => c.method == 'playWav'), hasLength(4));
        expect(container.read(narrationServiceProvider).isPlaying.value, isTrue);

        // Turn Read Aloud OFF -> stops playback and next page stays silent.
        final stopCountBeforeOff = calls.where((c) => c.method == 'stop').length;
        await tester.tap(find.byTooltip('Turn Off Read Aloud'));
        await tester.pumpAndSettle();
        expect(
          calls.where((c) => c.method == 'stop').length,
          greaterThan(stopCountBeforeOff),
        );
        expect(
          container.read(narrationServiceProvider).isPlaying.value,
          isFalse,
        );
        expect(find.byTooltip('Turn On Read Aloud'), findsOneWidget);

        await tester.tap(find.text('Next Page'));
        await tester.pumpAndSettle();
        expect(calls.where((c) => c.method == 'playWav'), hasLength(4));
      },
    );

    testWidgets(
      'replay control stays visible without scrolling on short phones with long story text',
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      (tester) async {
        tester.view.physicalSize = const Size(390, 600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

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

        final kids = container.read(childrenProvider);
        final notifier = container.read(libraryProvider.notifier);
        final book = notifier.createBook(
          title: 'Very Long Tale',
          storyIdea: 'Long page text.',
          artStyleId: 'watercolor',
          ageBand: AgeBand.ages8to10,
          authors: [kids.first],
          turnMode: TurnMode.solo,
        );
        final longText = List.generate(
          60,
          (i) => 'Pip flew over sparkling mountain number ${i + 1}.',
        ).join(' ');
        notifier.updatePageText(book.id, book.pages.first.id, longText);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: BookReaderScreen(bookId: book.id),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Next'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Turn On Read Aloud'));
        await tester.pumpAndSettle();

        const codec = StandardMethodCodec();
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              channel.name,
              codec.encodeMethodCall(const MethodCall('onPlaybackComplete')),
              (_) {},
            );
        await tester.pumpAndSettle();

        final replayFinder = find.text('Read again');
        expect(replayFinder, findsOneWidget);
        expect(tester.getRect(replayFinder).bottom, lessThanOrEqualTo(600));
        await tester.tap(replayFinder);
        await tester.pumpAndSettle();
        expect(calls.where((c) => c.method == 'speakFallback'), hasLength(2));
      },
    );

    testWidgets(
      'auto-read stays silent on blank pages without showing an error toast',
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

        final kids = container.read(childrenProvider);
        final book = container
            .read(libraryProvider.notifier)
            .createBook(
              title: 'Quiet Draft',
              storyIdea: 'Testing blank pages.',
              artStyleId: 'watercolor',
              ageBand: AgeBand.ages8to10,
              authors: [kids.first],
              turnMode: TurnMode.solo,
            );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: SpTheme.light(),
              home: BookReaderScreen(bookId: book.id),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Turn Read Aloud ON from the cover, then flip to blank Page 1.
        await tester.tap(find.byTooltip('Turn On Read Aloud'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Next Page'));
        await tester.pumpAndSettle();

        expect(calls.where((c) => c.method == 'playWav'), isEmpty);
        expect(calls.where((c) => c.method == 'speakFallback'), isEmpty);
        expect(find.byType(SnackBar), findsNothing);
        expect(find.text('Read again'), findsNothing);
      },
    );

    testWidgets(
      'BookPageFlipView handles full-width 100% swipes, settled events, widget reuse across frames, and Reduce Motion',
      (tester) async {
        tester.view.physicalSize = const Size(1024, 768);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final controller = BookPageFlipController();
        addTearDown(controller.dispose);
        final changed = <int>[];
        final settled = <int>[];
        var itemBuilds = 0;

        Widget buildHarness({
          bool twoPageSpread = true,
          bool disableAnimations = false,
        }) {
          return MaterialApp(
            theme: SpTheme.light(),
            home: MediaQuery(
              data: MediaQueryData(
                size: const Size(1024, 768),
                disableAnimations: disableAnimations,
              ),
              child: Scaffold(
                body: BookPageFlipView(
                  controller: controller,
                  itemCount: 3,
                  twoPageSpread: twoPageSpread,
                  onPageChanged: changed.add,
                  onPageSettled: settled.add,
                  itemBuilder: (context, index) {
                    itemBuilds++;
                    return Center(
                      child: BookPageSurface(
                        kind: twoPageSpread
                            ? BookSurfaceKind.twoPageSpread
                            : BookSurfaceKind.singlePage,
                        leftStackDepth: index,
                        rightStackDepth: 2 - index,
                        child: Text('Spread $index'),
                      ),
                    );
                  },
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(buildHarness(twoPageSpread: true));
        await tester.pumpAndSettle();
        expect(find.text('Spread 0'), findsOneWidget);

        // 1. Small partial drag cancels back to Spread 0 without firing events.
        await tester.drag(find.byType(BookPageFlipView), const Offset(-60, 0));
        await tester.pumpAndSettle();
        expect(changed, isEmpty);
        expect(settled, isEmpty);
        expect(controller.page, 0);
        expect(find.text('Spread 0'), findsOneWidget);

        // 2. Full-width 100% swipe (exceeding dragSpan = 72% of 1024 = 737px)
        //    must still commit controller.page and fire onPageChanged + onPageSettled ONCE!
        final fullSwipe = await tester.startGesture(const Offset(960, 380));
        await fullSwipe.moveBy(const Offset(-400, 0));
        await tester.pump();
        expect(find.byType(Transform), findsAtLeastNWidgets(1));
        await fullSwipe.moveBy(const Offset(-500, 0));
        await tester.pump();
        // Still dragging: should not have prematurely cleared or emitted yet.
        expect(changed, isEmpty);
        await fullSwipe.up();
        await tester.pumpAndSettle();
        expect(controller.page, 1);
        expect(changed, [1]);
        expect(settled, [1]);
        expect(find.text('Spread 1'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 3. Landscape button turn reuses outgoing & incoming slides across all
        //    animation frames instead of rebuilding 3× per frame.
        itemBuilds = 0;
        final landscapeTurn = controller.nextPage();
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 30));
        }
        // Only 2 slide builds (from + to) across all 12 mid-flip frames!
        expect(itemBuilds, 2);
        await tester.pumpAndSettle();
        await landscapeTurn;
        expect(controller.page, 2);
        expect(changed, [1, 2]);
        expect(settled, [1, 2]);
        expect(find.text('Spread 2'), findsOneWidget);

        // 4. Portrait single-page flip mid-animation renders cleanly.
        await tester.pumpWidget(buildHarness(twoPageSpread: false));
        await tester.pumpAndSettle();
        final portraitTurn = controller.previousPage();
        await tester.pump(const Duration(milliseconds: 180));
        expect(find.byType(Transform), findsAtLeastNWidgets(1));
        await tester.pumpAndSettle();
        await portraitTurn;
        expect(controller.page, 1);
        expect(changed, [1, 2, 1]);
        expect(settled, [1, 2, 1]);
        expect(find.text('Spread 1'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 5. Reduce Motion falls back to cross-fade and emits settled when done.
        await tester.pumpWidget(
          buildHarness(twoPageSpread: true, disableAnimations: true),
        );
        await tester.pumpAndSettle();
        final reduceMotionTurn = controller.previousPage();
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.byType(Opacity), findsAtLeastNWidgets(2));
        await tester.pumpAndSettle();
        await reduceMotionTurn;
        expect(controller.page, 0);
        expect(changed, [1, 2, 1, 0]);
        expect(settled, [1, 2, 1, 0]);
        expect(find.text('Spread 0'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'canceled playWav throwing PlatformException never starts speakFallback or clobbers newer playback',
      () async {
        const channel = MethodChannel('app.bookfort/narration');
        final firstPlayStarted = Completer<void>();
        final firstPlayGate = Completer<void>();
        var playCalls = 0;
        var fallbackCalls = 0;

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'playWav') {
                playCalls++;
                if (playCalls == 1) {
                  if (!firstPlayStarted.isCompleted) {
                    firstPlayStarted.complete();
                  }
                  await firstPlayGate.future;
                  throw PlatformException(
                    code: 'decode_failed',
                    message: 'late failure after stop',
                  );
                }
                return null;
              }
              if (call.method == 'speakFallback') {
                fallbackCalls++;
                return null;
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

        final sampleBook = container.read(libraryProvider).first;
        final page1 = sampleBook.pages[0];
        final page2 = sampleBook.pages[1];
        final narration = container.read(narrationServiceProvider);

        // Start Page 1 playback (blocks inside playWav).
        final firstFuture = narration.speakPage(
          bookId: sampleBook.id,
          pageId: page1.id,
          text: page1.text,
          ageBand: sampleBook.ageBand,
        );

        await firstPlayStarted.future;
        expect(playCalls, 1);
        await narration.stop();

        // Now complete the canceled first playWav with PlatformException.
        firstPlayGate.complete();
        final firstErr = await firstFuture;
        expect(firstErr, isNull);
        expect(fallbackCalls, 0);
        expect(narration.isPlaying.value, isFalse);

        // Also verify a newer playback starting before the old one fails keeps isPlaying == true.
        final secondPlayStarted = Completer<void>();
        final secondPlayGate = Completer<void>();
        playCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'playWav') {
                playCalls++;
                if (playCalls == 1) {
                  if (!secondPlayStarted.isCompleted) {
                    secondPlayStarted.complete();
                  }
                  await secondPlayGate.future;
                  throw PlatformException(
                    code: 'decode_failed',
                    message: 'old request failed',
                  );
                }
                return null;
              }
              if (call.method == 'speakFallback') {
                fallbackCalls++;
                return null;
              }
              return null;
            });

        final oldReq = narration.speakPage(
          bookId: sampleBook.id,
          pageId: page1.id,
          text: page1.text,
          ageBand: sampleBook.ageBand,
        );
        await secondPlayStarted.future;

        // Newer request starts and succeeds while oldReq is still pending.
        final newErr = await narration.speakPage(
          bookId: sampleBook.id,
          pageId: page2.id,
          text: page2.text,
          ageBand: sampleBook.ageBand,
        );
        expect(newErr, isNull);
        expect(narration.isPlaying.value, isTrue);

        // Late failure from oldReq must not start fallback OR clear isPlaying!
        secondPlayGate.complete();
        expect(await oldReq, isNull);
        expect(fallbackCalls, 0);
        expect(narration.isPlaying.value, isTrue);
      },
    );

    test(
      'NarrationService shares a single in-flight cloud request across speakPage, prefetchPage, and quick replay',
      () async {
        const channel = MethodChannel('app.bookfort/narration');
        final playCalls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'playWav') playCalls.add(call);
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final cloudGate = Completer<Map<String, dynamic>>();
        var cloudCalls = 0;
        NarrationService.cloudNarrateInvokerForTest = (body) {
          cloudCalls++;
          return cloudGate.future;
        };

        final container = ProviderContainer(
          overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
        );
        addTearDown(container.dispose);

        final narration = container.read(narrationServiceProvider);
        const bookId = '11111111-1111-1111-1111-111111111111';
        const pageId = '22222222-2222-2222-2222-222222222222';
        const text = 'The purple dragon sailed across the starry sea.';

        // 1. Start speakPage (in-flight cloud request).
        final firstSpeak = narration.speakPage(
          bookId: bookId,
          pageId: pageId,
          text: text,
          ageBand: AgeBand.ages8to10,
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(cloudCalls, 1);

        // 2. Concurrent prefetchPage AND quick replay speakPage must join the
        //    same in-flight request rather than firing extra cloud requests!
        final prefetchFuture = narration.prefetchPage(
          bookId: bookId,
          pageId: pageId,
          text: text,
          ageBand: AgeBand.ages8to10,
        );
        final replaySpeak = narration.speakPage(
          bookId: bookId,
          pageId: pageId,
          text: text,
          ageBand: AgeBand.ages8to10,
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(cloudCalls, 1);

        // Complete the single cloud response -> only the latest request plays!
        cloudGate.complete({
          'audio_base64': base64Encode(Uint8List.fromList([1, 2, 3, 4])),
        });
        expect(await firstSpeak, isNull);
        await prefetchFuture;
        expect(await replaySpeak, isNull);
        expect(cloudCalls, 1);
        expect(playCalls, hasLength(1));
        expect(narration.isPlaying.value, isTrue);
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

        // 2. SampleBookPreviewSheet (pre-sign-in) on 1024x768 iPad landscape + Read Aloud toggle!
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

        // Pre-sign-in preview includes the Read Aloud toggle and auto-reads next page.
        expect(find.byTooltip('Turn On Read Aloud'), findsOneWidget);
        await tester.tap(find.byTooltip('Turn On Read Aloud'));
        await tester.pumpAndSettle();
        expect(
          previewCalls.where(
            (c) => c.method == 'playWav' && (c.arguments as Map)['ext'] == '.m4a',
          ),
          hasLength(1),
        );
        expect(find.byTooltip('Turn Off Read Aloud'), findsOneWidget);

        // Turning to Page 2 in preview auto-reads Page 2 on settle.
        await tester.tap(find.text('Next'));
        await tester.pumpAndSettle();
        expect(
          previewCalls.where(
            (c) => c.method == 'playWav' && (c.arguments as Map)['ext'] == '.m4a',
          ),
          hasLength(2),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'enabling Read Aloud mid-turn defers playback until settle in both BookReaderScreen and SampleBookPreviewSheet',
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

        // 1. BookReaderScreen: tap Next Page, then enable Read Aloud mid-turn.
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

        await tester.tap(find.text('Next Page'));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byTooltip('Turn On Read Aloud'));
        await tester.pump(const Duration(milliseconds: 50));

        // Still mid-turn: no playback before the page settles!
        expect(calls.where((c) => c.method == 'playWav'), isEmpty);

        // Once the turn settles, Page 1 plays exactly ONCE.
        await tester.pumpAndSettle();
        expect(calls.where((c) => c.method == 'playWav'), hasLength(1));

        // 2. SampleBookPreviewSheet: tap Next, then enable Read Aloud mid-turn.
        calls.clear();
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

        await tester.tap(find.text('Next'));
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(find.byTooltip('Turn On Read Aloud'));
        await tester.pump(const Duration(milliseconds: 50));

        // Still mid-turn: no playback before Page 2 settles!
        expect(calls.where((c) => c.method == 'playWav'), isEmpty);

        await tester.pumpAndSettle();
        expect(calls.where((c) => c.method == 'playWav'), hasLength(1));
      },
    );

    testWidgets(
      'BookPageFlipView notifies reader after the frame when itemCount shrinks past current page',
      (tester) async {
        final controller = BookPageFlipController();
        addTearDown(controller.dispose);
        var count = 4;
        var activeIndex = 0;
        late StateSetter rebuildParent;

        await tester.pumpWidget(
          MaterialApp(
            theme: SpTheme.light(),
            home: StatefulBuilder(
              builder: (context, setState) {
                rebuildParent = setState;
                return Scaffold(
                  body: Column(
                    children: [
                      Text('Active: $activeIndex'),
                      Expanded(
                        child: BookPageFlipView(
                          controller: controller,
                          itemCount: count,
                          onPageChanged: (i) => setState(() => activeIndex = i),
                          itemBuilder: (_, index) =>
                              Center(child: Text('Slide $index')),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Jump to the last slide (index 3 of 4).
        controller.jumpToPage(3);
        await tester.pumpAndSettle();
        expect(activeIndex, 3);
        expect(find.text('Slide 3'), findsOneWidget);

        // Shrink itemCount from 4 -> 2 while on slide 3: must not call setState during build!
        rebuildParent(() => count = 2);
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(controller.page, 1);
        expect(activeIndex, 1);
        expect(find.text('Active: 1'), findsOneWidget);
        expect(find.text('Slide 1'), findsOneWidget);
      },
    );

    testWidgets(
      'BookPageFlipView cancels an uncommitted swipe cleanly when its target page disappears',
      (tester) async {
        final controller = BookPageFlipController();
        addTearDown(controller.dispose);
        var pages = ['Page 0', 'Page 1', 'Page 2'];
        final changed = <int>[];
        final settled = <int>[];
        late StateSetter rebuildParent;

        await tester.pumpWidget(
          MaterialApp(
            theme: SpTheme.light(),
            home: StatefulBuilder(
              builder: (context, setState) {
                rebuildParent = setState;
                return Scaffold(
                  body: BookPageFlipView(
                    controller: controller,
                    itemCount: pages.length,
                    onPageChanged: changed.add,
                    onPageSettled: settled.add,
                    // Indexing directly into `pages` guarantees any out-of-range
                    // build immediately throws a RangeError.
                    itemBuilder: (_, index) => Center(child: Text(pages[index])),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start on Page 1 of [Page 0, Page 1, Page 2].
        controller.jumpToPage(1);
        await tester.pumpAndSettle();
        changed.clear();
        settled.clear();

        // Begin an uncommitted swipe from Page 1 toward Page 2 (index 2).
        final drag = await tester.startGesture(const Offset(600, 300));
        await drag.moveBy(const Offset(-220, 0));
        await tester.pump();
        expect(find.text('Page 2'), findsOneWidget);

        // Remove Page 2 while the swipe is still active!
        rebuildParent(() => pages = ['Page 0', 'Page 1']);
        await tester.pump();
        expect(tester.takeException(), isNull);

        // Release the drag: must stay cleanly on Page 1 with no RangeError or
        // spurious page change events.
        await drag.up();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(controller.page, 1);
        expect(changed, isEmpty);
        expect(settled, isEmpty);
        expect(find.text('Page 1'), findsOneWidget);
      },
    );
  });
}
