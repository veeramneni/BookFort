import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:storypals/app/age_band_config.dart';
import 'package:storypals/core/env.dart';
import 'package:storypals/core/local_store.dart';
import 'package:storypals/data/repositories/book_repository.dart';
import 'package:storypals/data/models/book_models.dart';
import 'package:storypals/data/models/child_profile.dart';
import 'package:storypals/data/sample_library.dart';
import 'package:storypals/features/family/family_providers.dart';
import 'package:storypals/services/ai_service.dart';

String _id(String prefix) => '$prefix-${DateTime.now().microsecondsSinceEpoch}';

const _uuid = Uuid();

/// Non-null when the last cloud save failed (shown as a banner with Retry).
class SyncErrorNotifier extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? v) => state = v;
}

final syncErrorProvider = NotifierProvider<SyncErrorNotifier, String?>(
  SyncErrorNotifier.new,
);

const _sampleMsg =
    'This is a sample book. Start your own story to paint real pictures!';
const _saveFailMsg =
    'We could not save that. Check your connection and try again.';

String _friendlyAiError(Object e, String fallback) {
  final m = e.toString().toLowerCase();
  if (m.contains('quota')) {
    return 'All paintings for this month are used up. Ask a grown-up!';
  }
  if (m.contains('consent')) {
    return 'A grown-up needs to finish consent in Parent Studio first.';
  }
  if (m.contains('moderation') || m.contains('safety')) {
    return 'Let\'s check those words are story-safe, then try again!';
  }
  return fallback;
}

class LibraryNotifier extends Notifier<List<Book>> {
  LocalStore get _store => ref.read(localStoreProvider);
  AiService get _ai => ref.read(aiServiceProvider);

  BookRepository get _repo =>
      BookRepository(ref.read(supabaseClientProvider));
  bool get _remote => AppEnv.remote;

  final Map<String, Timer> _debounce = {};
  Future<void> _tail = Future.value();

  String _nid(String prefix) => _remote ? _uuid.v4() : _id(prefix);

  /// True when [bookId] is a real cloud book that should be mirrored.
  bool _syncable(String bookId) {
    if (!_remote) return false;
    final b = byId(bookId);
    return b != null && !b.isSample;
  }

  /// Runs [op] after every earlier cloud write, in order. Never throws.
  Future<bool> _enqueue(Future<void> Function() op) {
    final done = Completer<bool>();
    _tail = _tail.then((_) async {
      try {
        await op();
        if (ref.mounted) ref.read(syncErrorProvider.notifier).set(null);
        done.complete(true);
      } catch (e) {
        debugPrint('StoryPals sync error: $e');
        if (ref.mounted) {
          ref.read(syncErrorProvider.notifier).set(_saveFailMsg);
        }
        done.complete(false);
      }
    });
    return done.future;
  }

  Future<void> _syncPageNow(String bookId, String pageId) async {
    final book = byId(bookId);
    if (book == null) return;
    final idx = book.pages.indexWhere((p) => p.id == pageId);
    if (idx < 0) return;
    final page = book.pages[idx];
    await _repo.savePage(
      bookId: bookId,
      page: page,
      pageNumber: (idx + 1).clamp(1, 30),
      beforeInsert: book.isCollaborative
          ? () => _repo.setTurn(bookId, page.authorChildId)
          : null,
    );
  }

  void _schedulePageSync(String bookId, String pageId) {
    if (!_syncable(bookId)) return;
    _debounce[pageId]?.cancel();
    _debounce[pageId] = Timer(const Duration(milliseconds: 700), () {
      _debounce.remove(pageId);
      _enqueue(() => _syncPageNow(bookId, pageId));
    });
  }

  /// Loads this family's books from Supabase (sample book stays at the end).
  Future<void> refresh() async {
    if (!_remote) return;
    try {
      await _tail;
      final fetched = await _repo.fetchBooks();
      final hydrated = await Future.wait(fetched.map(_hydrateArt));
      if (!ref.mounted) return;
      state = [...hydrated, ...state.where((b) => b.isSample)];
      ref.read(syncErrorProvider.notifier).set(null);
    } catch (e) {
      debugPrint('StoryPals refresh error: $e');
      if (ref.mounted) {
        ref
            .read(syncErrorProvider.notifier)
            .set('Could not load your books. Check your connection.');
      }
    }
  }

  /// Mints signed URLs for every stored image in one batch per book.
  Future<Book> _hydrateArt(Book b) async {
    final paths = <String>{
      for (final p in b.pages)
        if (p.imagePath != null && p.imagePath!.isNotEmpty) p.imagePath!,
      for (final c in b.characters)
        if (c.imagePath != null && c.imagePath!.isNotEmpty) c.imagePath!,
    }.toList();
    if (paths.isEmpty) return b;
    final urls = await _ai.signUrls(bookId: b.id, paths: paths);
    if (urls.isEmpty) return b;
    return b.copyWith(
      characters: [
        for (final c in b.characters)
          urls[c.imagePath] != null
              ? c.copyWith(imageRef: urls[c.imagePath])
              : c,
      ],
      pages: [
        for (final p in b.pages)
          urls[p.imagePath] != null
              ? p.copyWith(imageRef: urls[p.imagePath])
              : p,
      ],
    );
  }

  @override
  List<Book> build() {
    ref.onDispose(() {
      for (final t in _debounce.values) {
        t.cancel();
      }
      _debounce.clear();
    });
    if (_remote) {
      final parent = ref.watch(parentProfileProvider).asData?.value;
      final sample = buildSampleBook(
        authorId: 'sample-author',
        authorName: 'Maya',
      );
      if (parent != null && parent.hasVerifiedConsent) {
        Future.microtask(refresh);
      }
      return [sample];
    }
    final store = ref.watch(localStoreProvider);
    final saved = store.readBooks().map(Book.fromJson).toList();
    if (saved.isNotEmpty) return saved;

    final kids = ref.read(childrenProvider);
    final first = kids.isEmpty ? null : kids.first;
    final sample = buildSampleBook(
      authorId: first?.id ?? 'kid-maya',
      authorName: first?.nickname ?? 'Maya',
    );
    store.writeBooks([sample.toJson()]);
    return [sample];
  }

  void _save() {
    if (!_remote) _store.writeBooks(state.map((b) => b.toJson()).toList());
  }

  Book? byId(String id) {
    for (final b in state) {
      if (b.id == id) return b;
    }
    return null;
  }

  void _update(String bookId, Book Function(Book) fn) {
    state = [for (final b in state) b.id == bookId ? fn(b) : b];
    _save();
  }

  void _updatePage(
    String bookId,
    String pageId,
    StoryPage Function(StoryPage) fn,
  ) {
    _update(
      bookId,
      (b) => b.copyWith(
        pages: [for (final p in b.pages) p.id == pageId ? fn(p) : p],
      ),
    );
  }

  void _updateCharacter(
    String bookId,
    String charId,
    BookCharacter Function(BookCharacter) fn,
  ) {
    _update(
      bookId,
      (b) => b.copyWith(
        characters: [for (final c in b.characters) c.id == charId ? fn(c) : c],
      ),
    );
  }

  // ------------------------------------------------------------- books

  Book createBook({
    required String title,
    required String storyIdea,
    required String artStyleId,
    required AgeBand ageBand,
    required List<ChildProfile> authors,
    required TurnMode turnMode,
  }) {
    final id = _id('book');
    final now = DateTime.now();
    final book = Book(
      id: id,
      title: title.trim().isEmpty ? 'My Story' : title.trim(),
      storyIdea: storyIdea.trim(),
      artStyleId: artStyleId,
      ageBand: ageBand,
      turnMode: authors.length < 2 ? TurnMode.solo : turnMode,
      currentTurnChildId: authors.first.id,
      authors: [
        for (final a in authors)
          BookAuthor(
            childId: a.id,
            nickname: a.nickname,
            avatarKey: a.avatarKey,
          ),
      ],
      pages: [StoryPage(id: _id('page'), authorChildId: authors.first.id)],
      createdAt: now,
      updatedAt: now,
    );
    state = [book, ...state];
    _save();
    return book;
  }

  /// Cloud variant of [createBook]: the server creates the book + owner
  /// membership (RPC), then the first page is saved. Throws on RPC failure.
  Future<Book> createBookRemote({
    required String title,
    required String storyIdea,
    required String artStyleId,
    required AgeBand ageBand,
    required List<ChildProfile> authors,
    required TurnMode turnMode,
  }) async {
    final mode = authors.length < 2 ? TurnMode.solo : turnMode;
    final id = await _repo.createBook(
      title: title,
      storyIdea: storyIdea,
      artStyleId: artStyleId,
      ageBand: ageBand,
      turnMode: mode,
      ownerChildId: authors.first.id,
      coauthorChildId: authors.length > 1 ? authors[1].id : null,
    );
    final now = DateTime.now();
    final book = Book(
      id: id,
      title: title.trim().isEmpty ? 'My Story' : title.trim(),
      storyIdea: storyIdea.trim(),
      artStyleId: artStyleId,
      ageBand: ageBand,
      turnMode: mode,
      currentTurnChildId: authors.first.id,
      authors: [
        for (final a in authors)
          BookAuthor(
            childId: a.id,
            nickname: a.nickname,
            avatarKey: a.avatarKey,
          ),
      ],
      pages: [StoryPage(id: _uuid.v4(), authorChildId: authors.first.id)],
      createdAt: now,
      updatedAt: now,
    );
    state = [book, ...state];
    _enqueue(() => _syncPageNow(id, book.pages.first.id));
    return book;
  }

  void updateBookMeta(
    String bookId, {
    required String title,
    required String storyIdea,
  }) {
    final cleanTitle = title.trim().isEmpty ? 'My Story' : title.trim();
    final cleanIdea = storyIdea.trim();
    _update(
      bookId,
      (b) => b.copyWith(title: cleanTitle, storyIdea: cleanIdea),
    );
    if (_syncable(bookId)) {
      _enqueue(
        () => _repo.updateBookMeta(
          bookId,
          title: cleanTitle,
          storyIdea: cleanIdea,
        ),
      );
    }
  }

  void rename(String bookId, String title) {
    final b = byId(bookId);
    if (b == null) return;
    updateBookMeta(bookId, title: title, storyIdea: b.storyIdea);
  }

  void deleteBook(String bookId) {
    final sync = _syncable(bookId);
    state = state.where((b) => b.id != bookId).toList();
    _save();
    if (sync) _enqueue(() => _repo.deleteBook(bookId));
  }

  /// Publishes the book if all pages and characters already have an explicit
  /// moderation pass for their exact text. Use [verifyAndPublish] to run
  /// moderation checks before publishing.
  bool publish(String bookId) {
    final book = byId(bookId);
    if (book == null) return false;
    final allPagesClean = book.pages
        .where((p) => p.hasText)
        .every((p) => p.hasVerifiedModeration);
    final allCharsClean = book.characters.every((c) => c.hasVerifiedModeration);
    if (!allPagesClean || !allCharsClean) {
      return false;
    }
    _update(bookId, (b) => b.copyWith(status: BookStatus.published));
    if (_syncable(bookId)) {
      _enqueue(() => _repo.setStatus(bookId, BookStatus.published));
    }
    return true;
  }

  /// Requires an explicit moderation pass for the exact text of every page and
  /// character in the book before sharing or publishing.
  Future<String?> verifyBookForSharing(String bookId) async {
    final book = byId(bookId);
    if (book == null) return 'Book not found.';
    final nicknames = book.authors.map((a) => a.nickname).toList();

    // 1. Check book title and story idea.
    final metaText = [
      book.title,
      book.storyIdea,
    ].where((s) => s.trim().isNotEmpty).join('. ');
    if (metaText.isNotEmpty) {
      final metaCheck = await _ai.moderate(
        metaText,
        book.ageBand,
        bookId: bookId,
        subjectType: 'helper',
        nicknames: nicknames,
      );
      if (!metaCheck.allowed) {
        return metaCheck.reason ??
            'Please check the book title and story idea.';
      }
    }

    // 2. Require an explicit pass for every character's exact description.
    for (final ch in book.characters) {
      if (ch.hasVerifiedModeration) continue;
      final exactInput = ch.moderationInput;
      final check = await _ai.moderate(
        exactInput,
        book.ageBand,
        bookId: bookId,
        subjectType: 'character',
        subjectId: ch.id,
        nicknames: nicknames,
      );
      if (!check.allowed) {
        _updateCharacter(
          bookId,
          ch.id,
          (c) => c.copyWith(note: check.reason, clearModeration: true),
        );
        return check.reason ??
            'Character "${ch.name}" needs a quick safety edit before sharing.';
      }
      final current = byId(bookId)?.characterById(ch.id);
      if (current == null || current.moderationInput != exactInput) {
        return 'Character "${ch.name}" was edited during checking. Please try again.';
      }
      _updateCharacter(
        bookId,
        ch.id,
        (c) => c.copyWith(
          moderatedDescription: exactInput,
          moderationToken: check.moderationToken,
          clearNote: true,
        ),
      );
    }

    // 3. Require an explicit pass for every written page's exact current text.
    final latestBook = byId(bookId);
    if (latestBook == null) return 'Book not found.';
    for (var i = 0; i < latestBook.pages.length; i++) {
      final page = latestBook.pages[i];
      if (!page.hasText || page.hasVerifiedModeration) continue;
      final exactText = page.text;
      final check = await _ai.moderate(
        exactText,
        latestBook.ageBand,
        bookId: bookId,
        subjectType: 'page',
        subjectId: page.id,
        nicknames: nicknames,
      );
      if (!check.allowed) {
        _updatePage(
          bookId,
          page.id,
          (p) => p.copyWith(note: check.reason, clearModeration: true),
        );
        return check.reason ??
            'Page ${i + 1} needs a quick edit before sharing.';
      }
      final currentPage = byId(
        bookId,
      )?.pages.where((p) => p.id == page.id).firstOrNull;
      if (currentPage == null || currentPage.text != exactText) {
        return 'Page ${i + 1} was edited while checking. Please try again.';
      }
      _updatePage(
        bookId,
        page.id,
        (p) => p.copyWith(
          moderatedText: exactText,
          moderationToken: check.moderationToken,
          clearNote: true,
        ),
      );
    }

    return null;
  }

  Future<String?> verifyAndPublish(String bookId) async {
    final err = await verifyBookForSharing(bookId);
    if (err != null) return err;
    if (!publish(bookId)) {
      return 'Some pages were edited during checking. Please try again.';
    }
    return null;
  }

  void reopen(String bookId) {
    _update(bookId, (b) => b.copyWith(status: BookStatus.draft));
    if (_syncable(bookId)) {
      _enqueue(() => _repo.setStatus(bookId, BookStatus.draft));
    }
  }

  // ------------------------------------------------------------- characters

  Future<String?> addCharacter({
    required String bookId,
    required String name,
    required String species,
    required String description,
    required String createdBy,
  }) async {
    final existing = byId(bookId);
    if (_remote && (existing == null || existing.isSample)) return _sampleMsg;
    final character = BookCharacter(
      id: _nid('char'),
      name: name.trim(),
      species: species.trim().isEmpty ? 'Hero' : species.trim(),
      kidDescription: description.trim(),
      createdByChildId: createdBy,
    );
    _update(
      bookId,
      (b) => b.copyWith(characters: [...b.characters, character]),
    );
    if (_syncable(bookId)) {
      final saved = await _enqueue(() => _repo.insertCharacter(bookId, character));
      if (!saved) {
        removeCharacter(bookId, character.id, remoteToo: false);
        return _saveFailMsg;
      }
    }
    return paintCharacter(bookId, character.id);
  }

  void addCharacterDetail(String bookId, String charId, String detail) {
    _updateCharacter(
      bookId,
      charId,
      (c) => c.copyWith(
        extraDetails: [...c.extraDetails, detail.trim()],
        clearModeration: true,
      ),
    );
    if (_syncable(bookId)) {
      _enqueue(() async {
        final c = byId(bookId)?.characterById(charId);
        if (c != null) await _repo.updateCharacterDetails(charId, c.extraDetails);
      });
    }
  }

  void removeCharacter(String bookId, String charId, {bool remoteToo = true}) {
    if (remoteToo && _syncable(bookId)) {
      _enqueue(() => _repo.deleteCharacter(charId));
    }
    _update(
      bookId,
      (b) => b.copyWith(
        characters: b.characters.where((c) => c.id != charId).toList(),
        pages: [
          for (final p in b.pages)
            p.copyWith(
              characterIds: p.characterIds.where((id) => id != charId).toList(),
            ),
        ],
      ),
    );
  }

  Future<String?> paintCharacter(String bookId, String charId) async {
    final book = byId(bookId);
    final snapshotChar = book?.characterById(charId);
    if (book == null || snapshotChar == null) return null;
    if (_remote) {
      if (book.isSample) return _sampleMsg;
      await _enqueue(() async {}); // let pending cloud saves land first
    }

    final exactInput = snapshotChar.moderationInput;
    final nicknames = book.authors.map((a) => a.nickname).toList();

    _updateCharacter(
      bookId,
      charId,
      (c) => c.copyWith(status: GenStatus.working, clearNote: true),
    );

    final check = await _ai.moderate(
      exactInput,
      book.ageBand,
      bookId: bookId,
      subjectType: 'character',
      subjectId: charId,
      nicknames: nicknames,
    );
    if (!check.allowed) {
      _updateCharacter(
        bookId,
        charId,
        (c) => c.copyWith(
          status: GenStatus.idle,
          note: check.reason,
          clearModeration: true,
        ),
      );
      return check.reason;
    }

    // Ensure the character description was not modified while moderation was running.
    final afterModChar = byId(bookId)?.characterById(charId);
    if (afterModChar == null || afterModChar.moderationInput != exactInput) {
      const msg =
          'Character details changed while checking safety. Tap Repaint to try again!';
      _updateCharacter(
        bookId,
        charId,
        (c) =>
            c.copyWith(status: GenStatus.idle, note: msg, clearModeration: true),
      );
      return msg;
    }

    try {
      final result = await _ai.generateCharacter(
        bookId: bookId,
        artStyle: book.artStyleId,
        character: snapshotChar,
        ageBand: book.ageBand,
        nicknames: nicknames,
        moderationToken: check.moderationToken,
        textHash: check.textHash,
      );
      _updateCharacter(bookId, charId, (c) {
        final stillMatches = c.moderationInput == exactInput;
        return c.copyWith(
          visualDescription: result.visualDescription,
          imageRef: result.imageUrl,
          imagePath: result.imagePath,
          moderatedDescription: stillMatches ? exactInput : null,
          moderationToken: stillMatches ? check.moderationToken : null,
          clearModeration: !stillMatches,
          status: GenStatus.ready,
        );
      });
      return null;
    } catch (e) {
      _updateCharacter(
        bookId,
        charId,
        (c) => c.copyWith(status: GenStatus.failed),
      );
      return _friendlyAiError(
        e,
        'The character brush slipped! Try again in a moment.',
      );
    }
  }

  // ------------------------------------------------------------- pages

  StoryPage addPage(String bookId, String authorId, {bool ending = false}) {
    final book = byId(bookId)!;
    final last = book.mainPages.isEmpty ? null : book.mainPages.last;
    final page = StoryPage(
      id: _nid('page'),
      authorChildId: authorId,
      isAlternateEnding: ending,
      characterIds: last?.characterIds ?? const [],
    );
    _update(bookId, (b) => b.copyWith(pages: [...b.pages, page]));
    if (_syncable(bookId)) {
      _enqueue(() async {
        await _syncPageNow(bookId, page.id);
        for (final cid in page.characterIds) {
          await _repo.setPageCharacter(page.id, cid, present: true);
        }
      });
    }
    return page;
  }

  void deletePage(String bookId, String pageId) {
    _debounce.remove(pageId)?.cancel();
    if (_syncable(bookId)) _enqueue(() => _repo.deletePage(pageId));
    _update(
      bookId,
      (b) => b.copyWith(pages: b.pages.where((p) => p.id != pageId).toList()),
    );
  }

  void updatePageText(String bookId, String pageId, String text) {
    _updatePage(bookId, pageId, (p) => p.copyWith(text: text, clearNote: true));
    _schedulePageSync(bookId, pageId);
  }

  void toggleCharacter(String bookId, String pageId, String charId) {
    final had = byId(bookId)
            ?.pages
            .where((p) => p.id == pageId)
            .firstOrNull
            ?.characterIds
            .contains(charId) ??
        false;
    if (_syncable(bookId)) {
      _enqueue(
        () => _repo.setPageCharacter(pageId, charId, present: !had),
      );
    }
    _updatePage(bookId, pageId, (p) {
      final has = p.characterIds.contains(charId);
      return p.copyWith(
        characterIds: has
            ? p.characterIds.where((c) => c != charId).toList()
            : [...p.characterIds, charId],
      );
    });
  }

  /// Safety-checks the child's exact page draft, then paints that exact draft.
  /// Returns a kid-friendly message when something needs fixing or if the draft
  /// changed during moderation.
  Future<String?> illustratePage(String bookId, String pageId) async {
    var book = byId(bookId);
    if (book == null) return null;
    var snapshotPage = book.pages.where((p) => p.id == pageId).firstOrNull;
    if (snapshotPage == null) return null;
    if (!snapshotPage.hasText) {
      return 'Write a few words first, then we can paint it!';
    }
    if (_remote) {
      if (book.isSample) return _sampleMsg;
      // Make sure the cloud copy has the newest text before it is checked.
      _debounce.remove(pageId)?.cancel();
      final saved = await _enqueue(() => _syncPageNow(bookId, pageId));
      if (!saved) return _saveFailMsg;
      book = byId(bookId);
      snapshotPage = book?.pages.where((p) => p.id == pageId).firstOrNull;
      if (book == null || snapshotPage == null) return null;
    }

    // Snapshot the exact draft before moderation so a newer unmoderated edit
    // can never be sent to illustration.
    final textToIllustrate = snapshotPage.text;
    final nicknames = book.authors.map((a) => a.nickname).toList();

    _updatePage(
      bookId,
      pageId,
      (p) => p.copyWith(status: GenStatus.working, clearNote: true),
    );

    final check = await _ai.moderate(
      textToIllustrate,
      book.ageBand,
      bookId: bookId,
      subjectType: 'page',
      subjectId: pageId,
      nicknames: nicknames,
    );
    if (!check.allowed) {
      _updatePage(
        bookId,
        pageId,
        (p) => p.copyWith(
          status: GenStatus.idle,
          note: check.reason,
          clearModeration: true,
        ),
      );
      return check.reason;
    }

    // Verify the editor draft did not change while moderation was in flight.
    final afterModBook = byId(bookId);
    final afterModPage = afterModBook?.pages
        .where((p) => p.id == pageId)
        .firstOrNull;
    if (afterModBook == null ||
        afterModPage == null ||
        afterModPage.text != textToIllustrate) {
      const staleMsg =
          'Your words changed while we were checking them. Tap Paint This Page again!';
      _updatePage(
        bookId,
        pageId,
        (p) => p.copyWith(
          status: GenStatus.idle,
          note: staleMsg,
          clearModeration: true,
        ),
      );
      return staleMsg;
    }

    final approvedPage = afterModPage.copyWith(
      text: textToIllustrate,
      moderatedText: textToIllustrate,
      moderationToken: check.moderationToken,
    );

    try {
      final result = await _ai.illustratePage(
        book: afterModBook,
        page: approvedPage,
        moderationToken: check.moderationToken,
        textHash: check.textHash,
      );

      String? postPaintNote;
      _updatePage(bookId, pageId, (p) {
        final stillSameDraft = p.text == textToIllustrate;
        if (!stillSameDraft) {
          postPaintNote =
              'You edited your words while painting—tap Paint again to match your new words!';
        }
        return p.copyWith(
          imageRef: result.imageUrl,
          imagePath: result.imagePath ?? p.imagePath,
          scene: result.scene,
          moderatedText: stillSameDraft ? textToIllustrate : null,
          moderationToken: stillSameDraft ? check.moderationToken : null,
          clearModeration: !stillSameDraft,
          note: postPaintNote,
          status: GenStatus.ready,
        );
      });
      return postPaintNote;
    } catch (e) {
      _updatePage(
        bookId,
        pageId,
        (p) => p.copyWith(status: GenStatus.failed),
      );
      return _friendlyAiError(
        e,
        'The paintbrush slipped! Try again in a moment.',
      );
    }
  }

  /// Refreshes any expired 7-day signed URLs (`imageRef`) on a book's pages and
  /// characters using their persisted storage object paths (`imagePath`).
  Future<Book?> refreshBookArtwork(String bookId) async {
    final book = byId(bookId);
    if (book == null) return null;

    var changed = false;
    final updatedChars = <BookCharacter>[];
    for (final c in book.characters) {
      if (c.imagePath != null &&
          c.imagePath!.isNotEmpty &&
          AiService.isSignedUrlExpired(c.imageRef)) {
        final fresh = await _ai.resolveImageUrl(
          bookId: book.id,
          imagePath: c.imagePath,
          imageRef: c.imageRef,
          forceRefresh: true,
        );
        if (fresh != null && fresh.isNotEmpty && fresh != c.imageRef) {
          updatedChars.add(c.copyWith(imageRef: fresh));
          changed = true;
          continue;
        }
      }
      updatedChars.add(c);
    }

    final updatedPages = <StoryPage>[];
    for (final p in book.pages) {
      if (p.imagePath != null &&
          p.imagePath!.isNotEmpty &&
          AiService.isSignedUrlExpired(p.imageRef)) {
        final fresh = await _ai.resolveImageUrl(
          bookId: book.id,
          imagePath: p.imagePath,
          imageRef: p.imageRef,
          forceRefresh: true,
        );
        if (fresh != null && fresh.isNotEmpty && fresh != p.imageRef) {
          updatedPages.add(p.copyWith(imageRef: fresh));
          changed = true;
          continue;
        }
      }
      updatedPages.add(p);
    }

    if (changed) {
      _update(
        bookId,
        (b) => b.copyWith(characters: updatedChars, pages: updatedPages),
      );
    }
    return byId(bookId);
  }

  /// Take-turns mode: hands the book to the next co-author and opens a
  /// fresh page for them. Returns the next author's child id.
  String? passTurn(String bookId, String fromChildId) {
    final book = byId(bookId);
    if (book == null) return null;
    final next = book.nextAuthorAfter(fromChildId);
    if (next == null) return null;
    final page = StoryPage(
      id: _nid('page'),
      authorChildId: next,
      characterIds: book.mainPages.isEmpty
          ? const []
          : book.mainPages.last.characterIds,
    );
    _update(
      bookId,
      (b) => b.copyWith(currentTurnChildId: next, pages: [...b.pages, page]),
    );
    if (_syncable(bookId)) {
      _enqueue(() async {
        await _syncPageNow(bookId, page.id);
        for (final cid in page.characterIds) {
          await _repo.setPageCharacter(page.id, cid, present: true);
        }
      });
    }
    return next;
  }
}

final libraryProvider = NotifierProvider<LibraryNotifier, List<Book>>(
  LibraryNotifier.new,
);

/// Convenience lookup that rebuilds when the book changes.
final bookProvider = Provider.family<Book?, String>((ref, id) {
  final books = ref.watch(libraryProvider);
  for (final b in books) {
    if (b.id == id) return b;
  }
  return null;
});
