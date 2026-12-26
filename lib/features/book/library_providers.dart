import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/data/repositories/book_repository.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/data/sample_library.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/services/ai_service.dart';
import 'package:bookfort/services/app_config_service.dart';

String _id(String prefix) => '$prefix-${DateTime.now().microsecondsSinceEpoch}';

const _uuid = Uuid();

class _PermanentPageLimitException implements Exception {
  const _PermanentPageLimitException(this.message);
  final String message;

  @override
  String toString() => message;
}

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

const freeIllustrationLimit =
    'All illustrations for this month are used up! Ask a grown-up to check Parent Studio → Settings for BookFort Plus.';
const plusIllustrationLimit =
    'Your family has used all its Plus illustrations. More are available on the first of next month.';

String _friendlyAiError(Object e, String fallback) {
  final m = e.toString().toLowerCase();
  // Only the two monthly limit messages from _shared/auth.ts are paywall
  // signals. Database errors and Vertex quota errors are retryable failures.
  final message = e is StateError ? e.message.toLowerCase() : m;
  if (message.startsWith('monthly free plan illustration quota (')) {
    return freeIllustrationLimit;
  }
  if (message.startsWith('monthly bookfort plus illustration quota (')) {
    return plusIllustrationLimit;
  }
  if (m.contains('consent')) {
    return 'A grown-up needs to finish consent in Parent Studio first.';
  }
  if (m.contains('moderation') || m.contains('safety')) {
    return 'Let\'s check those words are story-safe, then try again!';
  }
  return fallback;
}

final bookRepositoryProvider = Provider<BookRepository>(
  (ref) => BookRepository(ref.watch(supabaseClientProvider)),
);

final isRemoteModeProvider = Provider<bool>((_) => AppEnv.remote);

class _PendingPageDraft {
  const _PendingPageDraft({
    required this.bookId,
    required this.pageId,
    required this.authorChildId,
    required this.text,
    this.pageNumber,
    this.isAlternateEnding = false,
    this.characterIds = const [],
  });

  final String bookId;
  final String pageId;
  final String authorChildId;
  final String text;
  final int? pageNumber;
  final bool isAlternateEnding;
  final List<String> characterIds;

  factory _PendingPageDraft.fromPage(String bookId, StoryPage page) =>
      _PendingPageDraft(
        bookId: bookId,
        pageId: page.id,
        authorChildId: page.authorChildId,
        text: page.text,
        pageNumber: page.pageNumber,
        isAlternateEnding: page.isAlternateEnding,
        characterIds: page.characterIds,
      );

  StoryPage toStoryPage() => StoryPage(
    id: pageId,
    authorChildId: authorChildId,
    pageNumber: pageNumber,
    text: text,
    characterIds: characterIds,
    isAlternateEnding: isAlternateEnding,
  );

  Map<String, dynamic> toJson() => {
    'book_id': bookId,
    'page_id': pageId,
    'author_child_id': authorChildId,
    'text': text,
    if (pageNumber != null) 'page_number': pageNumber,
    'is_alternate_ending': isAlternateEnding,
    'character_ids': characterIds,
  };

  static _PendingPageDraft? fromJson(Map<String, dynamic> j) {
    final bookId = j['book_id'] as String?;
    final pageId = j['page_id'] as String?;
    if (bookId == null || bookId.isEmpty || pageId == null || pageId.isEmpty) {
      return null;
    }
    return _PendingPageDraft(
      bookId: bookId,
      pageId: pageId,
      authorChildId: j['author_child_id'] as String? ?? '',
      text: j['text'] as String? ?? '',
      pageNumber: (j['page_number'] as num?)?.toInt(),
      isAlternateEnding: j['is_alternate_ending'] == true,
      characterIds: (j['character_ids'] as List?)?.cast<String>() ?? const [],
    );
  }
}

class LibraryNotifier extends Notifier<List<Book>> {
  LocalStore get _store => ref.read(localStoreProvider);
  AiService get _ai => ref.read(aiServiceProvider);

  BookRepository get _repo => ref.read(bookRepositoryProvider);
  bool get _remote => ref.read(isRemoteModeProvider);

  final Map<String, Timer> _debounce = {};
  /// Unacknowledged local page edits (`pageId -> bookId`). Preserved across
  /// refreshes, persisted to [LocalStore], and resent on Retry so a child's
  /// work is never overwritten or lost across restarts.
  final Map<String, String> _dirtyPages = {};
  /// Durable copy of unacknowledged cloud page edits mirrored to [LocalStore].
  final Map<String, _PendingPageDraft> _pendingDrafts = {};
  /// Pages with user-written text that the server permanently rejected due to a
  /// book page cap (`pageId -> bookId`). Kept out of `_dirtyPages` so they don't
  /// loop in the retry queue, while protected from `refresh()` so the author's
  /// words are never silently deleted.
  final Map<String, String> _localOnlyRejectedPages = {};
  /// Monotonic counter incremented on every local page edit. Tracks the latest
  /// local revision epoch per page (`pageId -> (bookId, epoch)`) so even if a
  /// newer save finishes *and* clears `_dirtyPages` while a slow `refresh()` is
  /// still loading artwork, the stale fetch response cannot overwrite it.
  int _mutationEpoch = 0;
  final Map<String, (String bookId, int epoch)> _pageEpochs = {};
  final Map<String, Future<String?>> _inFlightPublish = {};
  final Map<String, Future<({Book? book, String? error})>> _inFlightVerify = {};
  Future<void> _tail = Future.value();

  String _nid(String prefix) => _remote ? _uuid.v4() : _id(prefix);

  /// Next durable page number that never collides with any existing page.
  int _nextPageNumber(Book book, {bool ending = false}) {
    final pool = ending ? book.endings : book.mainPages;
    var maxNum = 0;
    for (var i = 0; i < pool.length; i++) {
      final n = pool[i].pageNumber ?? (i + 1);
      if (n > maxNum) maxNum = n;
    }
    return maxNum + 1;
  }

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
        debugPrint('BookFort sync error: $e');
        if (ref.mounted) {
          ref.read(syncErrorProvider.notifier).set(
            e is _PermanentPageLimitException ? e.message : _saveFailMsg,
          );
        }
        done.complete(false);
      }
    });
    return done.future;
  }

  String _draftScope() =>
      ref.read(parentProfileProvider).asData?.value?.id ?? 'default';

  void _loadPersistedDrafts() {
    _dirtyPages.clear();
    _pendingDrafts.clear();
    _localOnlyRejectedPages.clear();
    for (final raw in _store.readPendingPageDrafts(_draftScope())) {
      final draft = _PendingPageDraft.fromJson(raw);
      if (draft != null) {
        _pendingDrafts[draft.pageId] = draft;
        _dirtyPages[draft.pageId] = draft.bookId;
      }
    }
  }

  void _persistPendingDrafts() {
    if (!_remote) return;
    unawaited(
      _store.writePendingPageDrafts(
        _draftScope(),
        [for (final d in _pendingDrafts.values) d.toJson()],
      ),
    );
  }

  void _recordPendingDraft(String bookId, StoryPage page) {
    _dirtyPages[page.id] = bookId;
    _pendingDrafts[page.id] = _PendingPageDraft.fromPage(bookId, page);
    _persistPendingDrafts();
  }

  void _clearPendingDraft(String pageId) {
    final removedDirty = _dirtyPages.remove(pageId) != null;
    final removedDraft = _pendingDrafts.remove(pageId) != null;
    if (removedDirty || removedDraft) {
      _persistPendingDrafts();
    }
  }

  void _clearPendingDraftsForBook(String bookId) {
    _localOnlyRejectedPages.removeWhere((_, bId) => bId == bookId);
    final toRemove = <String>[
      for (final entry in _dirtyPages.entries)
        if (entry.value == bookId) entry.key,
      for (final entry in _pendingDrafts.entries)
        if (entry.value.bookId == bookId) entry.key,
    ];
    if (toRemove.isEmpty) return;
    for (final pageId in toRemove) {
      _dirtyPages.remove(pageId);
      _pendingDrafts.remove(pageId);
    }
    _persistPendingDrafts();
  }

  static String? _extractPageLimitError(Object e) {
    final msg = e.toString();
    if (!msg.contains('Maximum page limit')) return null;
    final match = RegExp(
      r'Maximum page limit \([^)]+\) reached for this book',
    ).firstMatch(msg);
    return match != null
        ? '${match.group(0)}.'
        : 'Maximum page limit reached for this book.';
  }

  Future<void> _syncPageNow(String bookId, String pageId) async {
    final book = byId(bookId);
    final inMemoryPage = book?.pages.where((p) => p.id == pageId).firstOrNull;
    final pendingDraft = _pendingDrafts[pageId];
    final page = inMemoryPage ?? pendingDraft?.toStoryPage();
    if (page == null) return;
    final idx = book?.pages.indexWhere((p) => p.id == pageId) ?? -1;
    final snapshotText = page.text;
    final pageNum = page.pageNumber ?? (idx >= 0 ? idx + 1 : 1);
    try {
      await _repo.savePage(
        bookId: bookId,
        page: page,
        pageNumber: pageNum,
      );
    } catch (e) {
      final limitErr = _extractPageLimitError(e);
      if (limitErr != null) {
        // Permanent server page-cap rejection: stop retrying in the outbox so
        // it cannot loop forever, but NEVER silently delete a page that has
        // written text or artwork.
        _clearPendingDraft(pageId);
        final latest = byId(
          bookId,
        )?.pages.where((p) => p.id == pageId).firstOrNull;
        final hasContent =
            snapshotText.trim().isNotEmpty ||
            (latest?.hasText ?? false) ||
            (latest?.hasImage ?? false) ||
            page.hasImage;
        if (!hasContent) {
          _pageEpochs.remove(pageId);
          _localOnlyRejectedPages.remove(pageId);
          _update(
            bookId,
            (b) => b.copyWith(
              pages: b.pages.where((p) => p.id != pageId).toList(),
            ),
          );
          if (ref.mounted) {
            unawaited(ref.read(appConfigProvider.notifier).refresh());
          }
          return;
        }

        // Preserve the draft page and its text in local state (even if it came
        // only from the persisted outbox) and surface a clear notice so the
        // author can copy or move their words.
        _localOnlyRejectedPages[pageId] = bookId;
        final preservedPage = (latest ?? page).copyWith(
          note:
              '$limitErr Your words are still here — copy or move them to another page.',
        );
        _update(bookId, (b) {
          final exists = b.pages.any((p) => p.id == pageId);
          final updatedPages = exists
              ? [for (final p in b.pages) p.id == pageId ? preservedPage : p]
              : [...b.pages, preservedPage];
          return b.copyWith(pages: updatedPages);
        });
        if (ref.mounted) {
          unawaited(ref.read(appConfigProvider.notifier).refresh());
        }
        throw _PermanentPageLimitException(limitErr);
      }
      rethrow;
    }
    // Only clear dirty flag & persisted draft if the child hasn't typed even newer text while saving.
    final latest = byId(bookId)?.pages.where((p) => p.id == pageId).firstOrNull;
    if (latest == null || latest.text == snapshotText) {
      _clearPendingDraft(pageId);
    }
  }

  void _schedulePageSync(String bookId, String pageId) {
    if (!_syncable(bookId)) return;
    final page = byId(bookId)?.pages.where((p) => p.id == pageId).firstOrNull;
    if (page != null) {
      _recordPendingDraft(bookId, page);
    } else {
      _dirtyPages[pageId] = bookId;
    }
    _debounce[pageId]?.cancel();
    _debounce[pageId] = Timer(const Duration(milliseconds: 700), () {
      _debounce.remove(pageId);
      _enqueue(() => _syncPageNow(bookId, pageId));
    });
  }

  /// Flushes every debounced or previously-failed page save before refreshing.
  Future<void> retryPendingSync() async {
    if (!_remote) return;
    for (final timer in _debounce.values) {
      timer.cancel();
    }
    _debounce.clear();
    final pending = Map<String, String>.from(_dirtyPages);
    var allSaved = true;
    for (final entry in pending.entries) {
      final ok = await _enqueue(() => _syncPageNow(entry.value, entry.key));
      if (!ok) allSaved = false;
    }
    if (allSaved) {
      await refresh();
    }
  }

  /// Loads this family's books from Supabase while preserving both unacknowledged
  /// local drafts AND any page edited/saved after this fetch began.
  Future<void> refresh() async {
    if (!_remote) return;
    try {
      // Flush any active debounce timers first so in-flight typing isn't dropped.
      if (_debounce.isNotEmpty) {
        final activeTimers = Map<String, Timer>.from(_debounce);
        _debounce.clear();
        for (final entry in activeTimers.entries) {
          entry.value.cancel();
          final bId = _dirtyPages[entry.key];
          if (bId != null) {
            await _enqueue(() => _syncPageNow(bId, entry.key));
          }
        }
      }
      await _tail;
      if (!ref.mounted) return;

      // Capture epoch right BEFORE hitting the server. Any local edit (even one
      // that finishes saving before this slow refresh returns) will have a higher
      // epoch and will win over the stale fetch response.
      final fetchStartEpoch = _mutationEpoch;

      final fetched = await _repo.fetchBooks();
      if (!ref.mounted) return;
      final recentByBook = await _repo.fetchRecentActivity();
      final hydrated = await Future.wait(
        fetched.map((b) async {
          final withArt = await _hydrateArt(b);
          final evs = recentByBook[b.id];
          return evs == null ? withArt : withArt.copyWith(activity: evs);
        }),
      );
      if (!ref.mounted) return;
      state = [
        ...mergeFetchedWithLocalRevisions(
          hydrated,
          fetchStartEpoch: fetchStartEpoch,
        ),
        ...state.where((b) => b.isSample),
      ];
      if (_dirtyPages.isEmpty && _localOnlyRejectedPages.isEmpty) {
        ref.read(syncErrorProvider.notifier).set(null);
      } else if (_dirtyPages.isNotEmpty) {
        // Attempt to flush any locally persisted or previously failed page
        // drafts now that remote books are loaded. Failures keep the drafts
        // in state and LocalStore and surface the retry banner.
        final pending = Map<String, String>.from(_dirtyPages);
        for (final entry in pending.entries) {
          if (_debounce.containsKey(entry.key)) continue;
          if (byId(entry.value) == null) continue;
          await _enqueue(() => _syncPageNow(entry.value, entry.key));
        }
      }
    } catch (e) {
      debugPrint('BookFort refresh error: $e');
      if (ref.mounted) {
        ref
            .read(syncErrorProvider.notifier)
            .set('Could not load your books. Check your connection.');
      }
    }
  }

  /// Merges server-fetched books against any currently dirty local page drafts
  /// AND any page edited/saved after [fetchStartEpoch] (even if its save
  /// already completed while this slow refresh was still in flight).
  @visibleForTesting
  List<Book> mergeFetchedWithLocalRevisions(
    List<Book> remoteBooks, {
    required int fetchStartEpoch,
  }) {
    final protectedPageIds = <String, String>{
      ..._dirtyPages,
      ..._localOnlyRejectedPages,
      for (final entry in _pageEpochs.entries)
        if (entry.value.$2 > fetchStartEpoch) entry.key: entry.value.$1,
    };
    if (protectedPageIds.isEmpty) return remoteBooks;

    final latestLocal = <String, StoryPage>{};
    for (final entry in protectedPageIds.entries) {
      final localPage =
          byId(entry.value)
              ?.pages
              .where((p) => p.id == entry.key)
              .firstOrNull ??
          _pendingDrafts[entry.key]?.toStoryPage();
      if (localPage != null) {
        latestLocal[entry.key] = localPage;
      }
    }
    if (latestLocal.isEmpty) return remoteBooks;

    return [
      for (final remote in remoteBooks)
        () {
          final mergedPages = <StoryPage>[
            for (final p in remote.pages)
              latestLocal.containsKey(p.id)
                  ? p.copyWith(
                      text: latestLocal[p.id]!.text,
                      pageNumber: latestLocal[p.id]!.pageNumber,
                    )
                  : p,
          ];
          for (final entry in latestLocal.entries) {
            if (protectedPageIds[entry.key] == remote.id &&
                !mergedPages.any((p) => p.id == entry.key)) {
              mergedPages.add(entry.value);
            }
          }
          mergedPages.sort((a, b) {
            final ae = a.isAlternateEnding ? 1 : 0;
            final be = b.isAlternateEnding ? 1 : 0;
            if (ae != be) return ae.compareTo(be);
            return (a.pageNumber ?? 9999).compareTo(b.pageNumber ?? 9999);
          });
          return remote.copyWith(pages: mergedPages);
        }(),
    ];
  }

  /// Exposes the current mutation epoch for testing slow-refresh merges.
  @visibleForTesting
  int get currentMutationEpochForTest => _mutationEpoch;

  /// Records a story milestone locally and (when in cloud mode) in `book_activity`.
  void _logEvent({
    required String bookId,
    required BookEventType type,
    required String summary,
    String? actorChildId,
    Map<String, dynamic>? snapshot,
  }) {
    final book = byId(bookId);
    if (book == null || book.isSample) return;
    final actorId = actorChildId ?? ref.read(activeKidProvider)?.id;
    final event = BookActivityEvent(
      id: _nid('evt'),
      bookId: bookId,
      actorChildId: actorId,
      eventType: type,
      summary: summary,
      snapshot: snapshot,
      createdAt: DateTime.now(),
    );
    _update(
      bookId,
      (b) => b.copyWith(activity: [event, ...b.activity].take(50).toList()),
    );
    if (_syncable(bookId)) {
      _enqueue(() async {
        try {
          await _repo.insertActivity(event);
        } catch (e) {
          // Do not surface a blocking sync error if the activity table isn't migrated yet.
          debugPrint('BookFort activity log skipped: $e');
        }
      });
    }
  }

  /// Restores a page's text AND artwork from a snapshot event.
  /// In cloud mode, persists the complete snapshot atomically via the server
  /// `restore_page_snapshot` RPC and only reports success after acknowledgement.
  /// Returns `null` on success, or an error message on failure.
  Future<String?> restorePageFromEvent(
    String bookId,
    BookActivityEvent event,
  ) async {
    final pageId = event.snapshotPageId;
    final text = event.snapshotText;
    if (pageId == null || text == null) {
      return 'This history item cannot be restored.';
    }
    final book = byId(bookId);
    if (book == null || book.isPublished) {
      return 'Reopen the book before restoring an earlier page.';
    }
    final idx = book.pages.indexWhere((p) => p.id == pageId);
    if (idx < 0) return 'That page is no longer in this book.';
    final targetPage = book.pages[idx];
    final active = ref.read(activeKidProvider);
    if (active != null && targetPage.authorChildId != active.id) {
      return 'You can only restore pages that you wrote.';
    }

    if (_syncable(bookId)) {
      _debounce.remove(pageId)?.cancel();
      // Wait for any earlier queued writes (e.g. activity insert) to settle first.
      await _enqueue(() async {});
      try {
        final row = await _repo.restorePageSnapshot(
          bookId: bookId,
          eventId: event.id,
        );
        final restoredPath = row['image_path'] as String?;
        String? freshUrl = event.snapshotImageRef;
        if (restoredPath != null &&
            restoredPath.isNotEmpty &&
            AiService.isSignedUrlExpired(freshUrl)) {
          freshUrl = await _ai.resolveImageUrl(
            bookId: bookId,
            imagePath: restoredPath,
            forceRefresh: true,
          );
        }
        _clearPendingDraft(pageId);
        _updatePage(
          bookId,
          pageId,
          (p) => p.copyWith(
            text: row['text'] as String? ?? text,
            imageRef: freshUrl ?? p.imageRef,
            imagePath: restoredPath ?? p.imagePath,
            scene: event.snapshotScene ?? p.scene,
            clearModeration: true,
            clearNote: true,
          ),
        );
        _pageEpochs[pageId] = (bookId, ++_mutationEpoch);
        await refresh();
        return null;
      } catch (e) {
        debugPrint('BookFort snapshot restore error: $e');
        return 'Could not restore that version right now. Check your connection and try again.';
      }
    }

    _updatePage(
      bookId,
      pageId,
      (p) => p.copyWith(
        text: text,
        imageRef: event.snapshotImageRef ?? p.imageRef,
        imagePath: event.snapshotImagePath ?? p.imagePath,
        scene: event.snapshotScene ?? p.scene,
        clearNote: true,
      ),
    );
    final who = active?.nickname ?? 'An author';
    _logEvent(
      bookId: bookId,
      type: BookEventType.pageRestored,
      actorChildId: active?.id,
      summary: '$who restored Page ${idx + 1} from history',
      snapshot: {
        'page_id': pageId,
        'page_number': idx + 1,
        'text': text,
        if (event.snapshotImagePath != null)
          'image_path': event.snapshotImagePath,
        if (event.snapshotImageRef != null) 'image_ref': event.snapshotImageRef,
        if (event.snapshotScene != null) 'scene': event.snapshotScene,
      },
    );
    return null;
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
      if (parent != null && parent.hasVerifiedConsent) {
        _loadPersistedDrafts();
        Future.microtask(refresh);
      }
      return const [];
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
        for (var i = 0; i < authors.length; i++)
          BookAuthor(
            childId: authors[i].id,
            nickname: authors[i].nickname,
            avatarKey: authors[i].avatarKey,
            isOwner: i == 0,
          ),
      ],
      pages: [
        StoryPage(
          id: _id('page'),
          authorChildId: authors.first.id,
          pageNumber: 1,
        ),
      ],
      createdAt: now,
      updatedAt: now,
    );
    state = [book, ...state];
    _save();
    _logEvent(
      bookId: id,
      type: BookEventType.bookCreated,
      actorChildId: authors.first.id,
      summary:
          '${authors.first.nickname} started "${book.title}" in ${book.artStyle.name} style',
    );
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
        for (var i = 0; i < authors.length; i++)
          BookAuthor(
            childId: authors[i].id,
            nickname: authors[i].nickname,
            avatarKey: authors[i].avatarKey,
            isOwner: i == 0,
          ),
      ],
      pages: [
        StoryPage(
          id: _uuid.v4(),
          authorChildId: authors.first.id,
          pageNumber: 1,
        ),
      ],
      createdAt: now,
      updatedAt: now,
    );
    state = [book, ...state];
    _recordPendingDraft(id, book.pages.first);
    _enqueue(() => _syncPageNow(id, book.pages.first.id));
    _logEvent(
      bookId: id,
      type: BookEventType.bookCreated,
      actorChildId: authors.first.id,
      summary:
          '${authors.first.nickname} started "${book.title}" in ${book.artStyle.name} style',
    );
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
    final who = ref.read(activeKidProvider)?.nickname ?? 'An author';
    _logEvent(
      bookId: bookId,
      type: BookEventType.bookUpdated,
      summary: '$who updated the title & idea for "$cleanTitle"',
    );
  }

  void rename(String bookId, String title) {
    final b = byId(bookId);
    if (b == null) return;
    updateBookMeta(bookId, title: title, storyIdea: b.storyIdea);
  }

  void deleteBook(String bookId) {
    final sync = _syncable(bookId);
    _clearPendingDraftsForBook(bookId);
    state = state.where((b) => b.id != bookId).toList();
    _save();
    if (sync) _enqueue(() => _repo.deleteBook(bookId));
  }

  /// Publishes the book locally if it has at least one written page and all
  /// pages and characters already have an explicit moderation pass for their
  /// exact text. Use [verifyAndPublish] to run moderation checks and wait for
  /// cloud persistence before confirming publication.
  bool publish(String bookId, {bool syncRemote = true}) {
    final book = byId(bookId);
    if (book == null) return false;
    if (book.isPublished) return true;
    final writtenPages = book.pages.where((p) => p.hasText).toList();
    if (writtenPages.isEmpty) return false;
    final allPagesClean = writtenPages.every((p) => p.hasVerifiedModeration);
    final allCharsClean = book.characters.every((c) => c.hasVerifiedModeration);
    if (!allPagesClean || !allCharsClean) {
      return false;
    }
    _update(bookId, (b) => b.copyWith(status: BookStatus.published));
    if (syncRemote && _syncable(bookId)) {
      _enqueue(() => _repo.setStatus(bookId, BookStatus.published));
    }
    final who = ref.read(activeKidProvider)?.nickname ?? book.byline;
    _logEvent(
      bookId: bookId,
      type: BookEventType.bookPublished,
      summary:
          '$who published "${book.title}" (${book.pages.length} pages, ${book.totalWords} words)',
    );
    return true;
  }

  String _verificationFingerprint(Book book) {
    final buf = StringBuffer()
      ..write(book.ageBand.code)
      ..write('\u0000')
      ..write(book.title)
      ..write('\u0000')
      ..write(book.storyIdea);
    for (final ch in book.characters) {
      buf
        ..write('\u0000c:')
        ..write(ch.id)
        ..write(':')
        ..write(ch.moderationInput);
    }
    for (final p in book.pages) {
      if (!p.hasText) continue;
      buf
        ..write('\u0000p:')
        ..write(p.id)
        ..write(':')
        ..write(p.text);
    }
    return buf.toString();
  }

  /// Requires at least one written page and an explicit moderation pass for
  /// the exact text of every page and character before sharing or publishing.
  /// Returns the exact verified [Book] snapshot when approved, or an [error]
  /// message when blocked or edited mid-check.
  Future<({Book? book, String? error})> verifyBookSnapshotForSharing(
    String bookId,
  ) {
    final book = byId(bookId);
    if (book == null) {
      return Future.value((book: null, error: 'Book not found.'));
    }
    final fingerprint = _verificationFingerprint(book);
    final dedupeKey = '$bookId\u0000$fingerprint';
    final existing = _inFlightVerify[dedupeKey];
    if (existing != null) return existing;

    final future = _runVerifyBookForSharing(bookId, fingerprint);
    _inFlightVerify[dedupeKey] = future;
    return future.whenComplete(() => _inFlightVerify.remove(dedupeKey));
  }

  /// Requires at least one written page and an explicit moderation pass for
  /// the exact text of every page and character before sharing or publishing.
  Future<String?> verifyBookForSharing(String bookId) async =>
      (await verifyBookSnapshotForSharing(bookId)).error;

  Future<({Book? book, String? error})> _runVerifyBookForSharing(
    String bookId,
    String expectedFingerprint,
  ) async {
    final book = byId(bookId);
    if (book == null) return (book: null, error: 'Book not found.');
    if (book.pages.where((p) => p.hasText).isEmpty) {
      return (
        book: null,
        error: 'Write at least one page before publishing or sharing your book!',
      );
    }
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
        return (
          book: null,
          error:
              metaCheck.reason ?? 'Please check the book title and story idea.',
        );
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
        return (
          book: null,
          error:
              check.reason ??
              'Character "${ch.name}" needs a quick safety edit before sharing.',
        );
      }
      final current = byId(bookId)?.characterById(ch.id);
      if (current == null || current.moderationInput != exactInput) {
        return (
          book: null,
          error:
              'Character "${ch.name}" was edited during checking. Please try again.',
        );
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
    if (latestBook == null) return (book: null, error: 'Book not found.');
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
        return (
          book: null,
          error:
              check.reason ??
              'Page ${i + 1} needs a quick edit before sharing.',
        );
      }
      final currentPage = byId(
        bookId,
      )?.pages.where((p) => p.id == page.id).firstOrNull;
      if (currentPage == null || currentPage.text != exactText) {
        return (
          book: null,
          error: 'Page ${i + 1} was edited while checking. Please try again.',
        );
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

    // Confirm the book content (title, story idea, characters, pages) did not
    // change while moderation checks were running.
    final verifiedBook = byId(bookId);
    if (verifiedBook == null ||
        _verificationFingerprint(verifiedBook) != expectedFingerprint) {
      return (
        book: null,
        error: 'Book was edited while checking safety. Please try again.',
      );
    }

    return (book: verifiedBook, error: null);
  }

  Future<String?> verifyAndPublish(String bookId) {
    final existing = _inFlightPublish[bookId];
    if (existing != null) return existing;
    if (byId(bookId)?.isPublished == true) return Future.value();

    final future = _runVerifyAndPublish(bookId);
    _inFlightPublish[bookId] = future;
    return future.whenComplete(() => _inFlightPublish.remove(bookId));
  }

  Future<String?> _runVerifyAndPublish(String bookId) async {
    final err = await verifyBookForSharing(bookId);
    if (err != null) return err;

    // Wait for pending page saves and the server status update to succeed
    // before marking the book published and celebrating.
    if (_syncable(bookId)) {
      final book = byId(bookId);
      if (book == null) return 'Book not found.';
      for (final p in book.pages) {
        if (_debounce.containsKey(p.id) || _dirtyPages.containsKey(p.id)) {
          _debounce.remove(p.id)?.cancel();
          final pageSaved = await _enqueue(() => _syncPageNow(bookId, p.id));
          if (!pageSaved) {
            return 'Could not save your latest pages before publishing. Check your connection and try again.';
          }
        }
      }
      final statusSaved = await _enqueue(
        () => _repo.setStatus(bookId, BookStatus.published),
      );
      if (!statusSaved) {
        return 'Could not publish right now. Check your connection and try again.';
      }
      if (!publish(bookId, syncRemote: false)) {
        // Revert server status if local text changed while saving.
        _enqueue(() => _repo.setStatus(bookId, BookStatus.draft));
        return 'Some pages were edited during checking. Please try again.';
      }
      return null;
    }

    if (!publish(bookId, syncRemote: false)) {
      return 'Some pages were edited during checking. Please try again.';
    }
    return null;
  }

  Future<String?> reopen(String bookId) async {
    if (_syncable(bookId)) {
      final ok = await _enqueue(() => _repo.setStatus(bookId, BookStatus.draft));
      if (!ok) {
        return 'Could not reopen the book right now. Check your connection and try again.';
      }
    }
    _update(bookId, (b) => b.copyWith(status: BookStatus.draft));
    return null;
  }

  // ------------------------------------------------------------- characters

  Future<String?> addCharacter({
    required String bookId,
    required String name,
    required String species,
    required String description,
    required String createdBy,
    VoidCallback? onSaved,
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
    onSaved?.call();
    final creator = existing?.authorById(createdBy)?.nickname ??
        ref.read(activeKidProvider)?.nickname ??
        'An author';
    _logEvent(
      bookId: bookId,
      type: BookEventType.characterAdded,
      actorChildId: createdBy,
      summary: '$creator invented ${character.name} (${character.species})',
    );
    return paintCharacter(bookId, character.id);
  }

  void addCharacterDetail(String bookId, String charId, String detail) {
    final trimmed = detail.trim();
    final charName = byId(bookId)?.characterById(charId)?.name ?? 'a character';
    _updateCharacter(
      bookId,
      charId,
      (c) => c.copyWith(
        extraDetails: [...c.extraDetails, trimmed],
        clearModeration: true,
      ),
    );
    if (_syncable(bookId)) {
      _enqueue(() async {
        final c = byId(bookId)?.characterById(charId);
        if (c != null) await _repo.updateCharacterDetails(charId, c.extraDetails);
      });
    }
    final who = ref.read(activeKidProvider)?.nickname ?? 'Co-author';
    _logEvent(
      bookId: bookId,
      type: BookEventType.characterUpdated,
      summary: '$who added "$trimmed" to $charName',
    );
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
      pageNumber: _nextPageNumber(book, ending: ending),
      isAlternateEnding: ending,
      characterIds: last?.characterIds ?? const [],
    );
    _pageEpochs[page.id] = (bookId, ++_mutationEpoch);
    _update(bookId, (b) => b.copyWith(pages: [...b.pages, page]));
    if (_syncable(bookId)) {
      _recordPendingDraft(bookId, page);
      _enqueue(() async {
        await _syncPageNow(bookId, page.id);
        for (final cid in page.characterIds) {
          await _repo.setPageCharacter(page.id, cid, present: true);
        }
      });
    }
    final pageNum = (byId(bookId)?.pages.length ?? 1);
    final who =
        book.authorById(authorId)?.nickname ??
        ref.read(activeKidProvider)?.nickname ??
        'An author';
    _logEvent(
      bookId: bookId,
      type: BookEventType.pageAdded,
      actorChildId: authorId,
      summary: ending
          ? '$who started an alternate ending'
          : '$who added Page $pageNum',
    );
    return page;
  }

  /// Deletes a page. In cloud mode, waits for the server's transactional
  /// `delete_page_and_renumber` RPC to succeed BEFORE mutating local state so
  /// device and server page numbers never diverge.
  Future<String?> deletePage(String bookId, String pageId) async {
    final book = byId(bookId);
    if (book == null || book.isPublished) return 'Reopen the book first.';
    final target = book.pages.where((p) => p.id == pageId).firstOrNull;
    if (target == null) return null;
    final active = ref.read(activeKidProvider);
    if (active != null && target.authorChildId != active.id) {
      return 'You can only delete pages that you wrote.';
    }

    _debounce.remove(pageId)?.cancel();
    final isLocalOnlyRejected = _localOnlyRejectedPages.containsKey(pageId);
    if (_syncable(bookId) && !isLocalOnlyRejected) {
      final ok = await _enqueue(() => _repo.deletePage(pageId));
      if (!ok) {
        return 'Could not delete that page right now. Check your connection and try again.';
      }
    }
    _localOnlyRejectedPages.remove(pageId);
    _clearPendingDraft(pageId);
    if (_dirtyPages.isEmpty && _localOnlyRejectedPages.isEmpty && ref.mounted) {
      ref.read(syncErrorProvider.notifier).set(null);
    }
    _pageEpochs.remove(pageId);
    _update(bookId, (b) {
      final remaining = b.pages.where((p) => p.id != pageId).toList();
      // Keep local page numbers aligned with the server's delete_page_and_renumber RPC.
      var mainNum = 0;
      final renumbered = <StoryPage>[
        for (final p in remaining)
          p.isAlternateEnding ? p : p.copyWith(pageNumber: ++mainNum),
      ];
      return b.copyWith(pages: renumbered);
    });
    return null;
  }

  Future<bool> _flushBookPages(String bookId) async {
    if (!_syncable(bookId)) return true;
    final book = byId(bookId);
    if (book == null) return false;
    for (final p in book.pages) {
      if (_debounce.containsKey(p.id) || _dirtyPages.containsKey(p.id)) {
        _debounce.remove(p.id)?.cancel();
        final saved = await _enqueue(() => _syncPageNow(bookId, p.id));
        if (!saved) return false;
      }
    }
    return true;
  }

  /// Inserts a new main page at 1-based [position] (1..mainPages.length + 1),
  /// or appends after all server main pages when [position] is `null`.
  /// In cloud mode, confirms server creation via `insert_page_at` BEFORE
  /// mutating local state so server page-cap rejections (including RLS-hidden
  /// co-author drafts) never open an unsavable page or pollute the retry queue.
  Future<(StoryPage?, String?)> insertPageAt(
    String bookId,
    String authorId, {
    int? position,
  }) async {
    final book = byId(bookId);
    if (book == null) return (null, 'Book not found.');
    if (book.isPublished) return (null, 'Reopen the book first.');
    if (_remote && book.isSample) return (null, _sampleMsg);

    final mainPages = book.mainPages;
    final maxMainPages = book.effectiveMaxMainPages(
      ref.read(currentAppConfigProvider).maxMainPagesPerBook,
    );
    if (maxMainPages != null && mainPages.length >= maxMainPages) {
      return (null, 'This book already has $maxMainPages pages.');
    }
    if (book.isCollaborative &&
        book.turnMode == TurnMode.takeTurns &&
        book.currentTurnChildId != null &&
        book.currentTurnChildId != authorId) {
      return (null, 'Wait for your turn before adding a page.');
    }

    final appendToEnd = position == null;
    final localTargetPos = appendToEnd
        ? mainPages.length + 1
        : position.clamp(1, mainPages.length + 1);
    final inheritFrom = localTargetPos > 1
        ? mainPages[localTargetPos - 2]
        : (mainPages.isNotEmpty ? mainPages.first : null);
    var assignedPos = appendToEnd
        ? _nextPageNumber(book)
        : localTargetPos;
    final pageId = _nid('page');
    final inheritedCharIds = inheritFrom?.characterIds ?? const <String>[];
    var effectiveCharIds = inheritedCharIds;

    if (_syncable(bookId)) {
      final flushed = await _flushBookPages(bookId);
      if (!flushed) {
        return (
          null,
          'Could not save your latest words first. Check your connection and try again.',
        );
      }
      String? limitError;
      var pageCreatedOnServer = false;
      final taggedCharIds = <String>[];
      final ok = await _enqueue(() async {
        try {
          assignedPos = await _repo.insertPageAt(
            bookId: bookId,
            pageId: pageId,
            authorChildId: authorId,
            position: appendToEnd ? null : localTargetPos,
          );
          pageCreatedOnServer = true;
        } catch (e) {
          limitError = _extractPageLimitError(e);
          rethrow;
        }
        // Best-effort character pre-tagging: the page row is already committed
        // on the server, so a transient/deleted-character tag failure must not
        // falsely report page creation failure or leave an orphaned server page.
        for (final cid in inheritedCharIds) {
          try {
            await _repo.setPageCharacter(pageId, cid, present: true);
            taggedCharIds.add(cid);
          } catch (e) {
            debugPrint('BookFort page character pre-tag skipped: $e');
          }
        }
      });
      if (!ok && !pageCreatedOnServer) {
        if (limitError != null) {
          if (ref.mounted) {
            ref.read(syncErrorProvider.notifier).set(null);
            unawaited(ref.read(appConfigProvider.notifier).refresh());
            unawaited(refresh());
          }
          return (null, limitError);
        }
        return (
          null,
          'Could not add a page right now. Check your connection and try again.',
        );
      }
      effectiveCharIds = taggedCharIds;
    }

    final newPage = StoryPage(
      id: pageId,
      authorChildId: authorId,
      pageNumber: assignedPos,
      characterIds: effectiveCharIds,
    );

    var needsNumberRefresh = false;
    final epoch = ++_mutationEpoch;
    _update(bookId, (b) {
      final mains = [...b.mainPages];
      if (appendToEnd) {
        final normalizedCount = mains.length + 1;
        if (assignedPos == normalizedCount) {
          // Matches server's contiguous 1..N normalization in `insert_page_at`.
          final renumberedMains = [
            for (var i = 0; i < mains.length; i++)
              mains[i].copyWith(pageNumber: i + 1),
            newPage.copyWith(pageNumber: normalizedCount),
          ];
          for (final p in renumberedMains) {
            _pageEpochs[p.id] = (bookId, epoch);
          }
          return b.copyWith(pages: [...renumberedMains, ...b.endings]);
        }
        // Server has additional (e.g. RLS-hidden) main pages; keep existing
        // page numbers distinct and refresh from server to sync numbering.
        needsNumberRefresh = _syncable(bookId);
        mains.add(newPage);
        _pageEpochs[newPage.id] = (bookId, epoch);
        return b.copyWith(pages: [...mains, ...b.endings]);
      }
      final insertIdx = (localTargetPos - 1).clamp(0, mains.length);
      mains.insert(insertIdx, newPage);
      final renumberedMains = [
        for (var i = 0; i < mains.length; i++)
          mains[i].copyWith(pageNumber: i + 1),
      ];
      for (final p in renumberedMains) {
        _pageEpochs[p.id] = (bookId, epoch);
      }
      return b.copyWith(pages: [...renumberedMains, ...b.endings]);
    });
    if (needsNumberRefresh && ref.mounted) {
      unawaited(refresh());
    }

    final who =
        book.authorById(authorId)?.nickname ??
        ref.read(activeKidProvider)?.nickname ??
        'An author';
    _logEvent(
      bookId: bookId,
      type: BookEventType.pageAdded,
      actorChildId: authorId,
      summary: appendToEnd
          ? '$who added Page $assignedPos'
          : '$who inserted Page $localTargetPos',
    );
    return (newPage, null);
  }

  /// Rearranges all main pages in [bookId] to match [orderedMainPageIds].
  /// Waits for the server's transactional RPC before updating local state.
  Future<String?> reorderMainPages(
    String bookId,
    List<String> orderedMainPageIds,
  ) async {
    final book = byId(bookId);
    if (book == null) return 'Book not found.';
    if (book.isPublished) return 'Reopen the book first.';
    if (_remote && book.isSample) return _sampleMsg;

    final currentMains = book.mainPages;
    if (orderedMainPageIds.length != currentMains.length) {
      return 'Page list is out of date. Please try again.';
    }
    final byPageId = {for (final p in currentMains) p.id: p};
    if (orderedMainPageIds.toSet().length != currentMains.length ||
        orderedMainPageIds.any((id) => !byPageId.containsKey(id))) {
      return 'Page list is out of date. Please try again.';
    }

    var changed = false;
    for (var i = 0; i < currentMains.length; i++) {
      if (currentMains[i].id != orderedMainPageIds[i]) {
        changed = true;
        break;
      }
    }
    if (!changed) return null;

    final active = ref.read(activeKidProvider);
    if (book.isCollaborative &&
        book.turnMode == TurnMode.takeTurns &&
        book.currentTurnChildId != null &&
        active != null &&
        book.currentTurnChildId != active.id) {
      return 'Wait for your turn before rearranging pages.';
    }

    if (_syncable(bookId)) {
      final flushed = await _flushBookPages(bookId);
      if (!flushed) {
        return 'Could not save your latest words first. Check your connection and try again.';
      }
      final ok = await _enqueue(
        () => _repo.reorderMainPages(
          bookId: bookId,
          pageIds: orderedMainPageIds,
        ),
      );
      if (!ok) {
        return 'Could not rearrange pages right now. Make sure the latest database update is applied and check your connection.';
      }
    }

    final epoch = ++_mutationEpoch;
    _update(bookId, (b) {
      final map = {for (final p in b.mainPages) p.id: p};
      final reordered = <StoryPage>[];
      for (var i = 0; i < orderedMainPageIds.length; i++) {
        final p = map[orderedMainPageIds[i]];
        if (p != null) {
          reordered.add(p.copyWith(pageNumber: i + 1));
          _pageEpochs[p.id] = (bookId, epoch);
        }
      }
      return b.copyWith(pages: [...reordered, ...b.endings]);
    });

    final who =
        ref.read(activeKidProvider)?.nickname ??
        (book.authors.isNotEmpty ? book.authors.first.nickname : 'An author');
    _logEvent(
      bookId: bookId,
      type: BookEventType.bookUpdated,
      actorChildId: ref.read(activeKidProvider)?.id,
      summary: '$who rearranged the pages',
    );
    return null;
  }

  void updatePageText(String bookId, String pageId, String text) {
    _pageEpochs[pageId] = (bookId, ++_mutationEpoch);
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

  /// Safety-checks the child's exact page draft (and optional art direction),
  /// then paints that exact draft. Returns a kid-friendly message when
  /// something needs fixing or if the draft changed during moderation.
  Future<String?> illustratePage(
    String bookId,
    String pageId, {
    String? artNote,
    String? referencePageImagePath,
  }) async {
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
        artNote: artNote,
        referencePageImagePath: referencePageImagePath,
      );

      final unchangedRemotePath =
          result.imagePath != null &&
          result.imagePath!.isNotEmpty &&
          result.imagePath == snapshotPage.imagePath;
      final missingRemotePath =
          _remote && (result.imagePath == null || result.imagePath!.isEmpty);
      if (unchangedRemotePath || missingRemotePath) {
        const failMsg =
            'Painting didn\'t finish—your previous picture is safe. Tap Repaint to try again!';
        _updatePage(
          bookId,
          pageId,
          (p) => p.copyWith(status: GenStatus.failed, note: failMsg),
        );
        return failMsg;
      }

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
      final latest = byId(bookId);
      final pageIdx = latest?.pages.indexWhere((p) => p.id == pageId) ?? -1;
      final pageLabel = pageIdx >= 0 ? 'Page ${pageIdx + 1}' : 'a page';
      final who =
          latest?.authorById(approvedPage.authorChildId)?.nickname ??
          ref.read(activeKidProvider)?.nickname ??
          'An author';
      _logEvent(
        bookId: bookId,
        type: BookEventType.pagePainted,
        actorChildId: approvedPage.authorChildId,
        summary: '$who painted $pageLabel (${approvedPage.wordCount} words)',
        snapshot: {
          'page_id': pageId,
          'page_number': pageIdx + 1,
          'text': textToIllustrate,
          if (result.imagePath != null) 'image_path': result.imagePath,
          if (result.imageUrl != null && result.imageUrl!.isNotEmpty)
            'image_ref': result.imageUrl,
          if (result.scene != null) 'scene': result.scene,
        },
      );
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

  Future<Map<String, String>> _resolveExpiredArtworkUrls(
    Book snapshot, {
    Duration? timeout,
    int maxConcurrency = 4,
  }) async {
    final pendingByPath = <String, String?>{};
    void consider(String? path, String? ref) {
      final trimmedPath = path?.trim() ?? '';
      if (trimmedPath.isEmpty) return;
      if (!AiService.isSignedUrlExpired(ref)) return;
      pendingByPath.putIfAbsent(trimmedPath, () => ref);
    }

    for (final c in snapshot.characters) {
      consider(c.imagePath, c.imageRef);
    }
    for (final p in snapshot.pages) {
      consider(p.imagePath, p.imageRef);
    }
    if (pendingByPath.isEmpty) return const {};

    final entries = pendingByPath.entries.toList();
    final freshByPath = <String, String>{};
    final workerCount = entries.length < maxConcurrency
        ? entries.length
        : maxConcurrency;
    var nextIndex = 0;

    Future<void> worker() async {
      while (true) {
        final idx = nextIndex++;
        if (idx >= entries.length) return;
        final entry = entries[idx];
        try {
          final future = _ai.resolveImageUrl(
            bookId: snapshot.id,
            imagePath: entry.key,
            imageRef: entry.value,
            forceRefresh: true,
          );
          final fresh = timeout != null
              ? await future.timeout(timeout)
              : await future;
          if (fresh != null && fresh.isNotEmpty && fresh != entry.value) {
            freshByPath[entry.key] = fresh;
          }
        } catch (_) {
          // Leave unresolved so caller can surface recovery / fallback UI.
        }
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));
    return freshByPath;
  }

  Book _mergeResolvedArtworkUrls(
    Book target,
    Map<String, String> freshByPath,
  ) {
    if (freshByPath.isEmpty) return target;
    var changed = false;

    final updatedChars = target.characters.map((c) {
      final path = c.imagePath?.trim();
      if (path != null && path.isNotEmpty) {
        final fresh = freshByPath[path];
        if (fresh != null &&
            fresh != c.imageRef &&
            AiService.isSignedUrlExpired(c.imageRef)) {
          changed = true;
          return c.copyWith(imageRef: fresh);
        }
      }
      return c;
    }).toList();

    final updatedPages = target.pages.map((p) {
      final path = p.imagePath?.trim();
      if (path != null && path.isNotEmpty) {
        final fresh = freshByPath[path];
        if (fresh != null &&
            fresh != p.imageRef &&
            AiService.isSignedUrlExpired(p.imageRef)) {
          changed = true;
          return p.copyWith(imageRef: fresh);
        }
      }
      return p;
    }).toList();

    return changed
        ? target.copyWith(characters: updatedChars, pages: updatedPages)
        : target;
  }

  /// Resolves expired signed URLs directly into an immutable [snapshot] without
  /// modifying live library/editor state. Used during PDF export so the exact
  /// verified snapshot is rendered without clobbering or absorbing concurrent
  /// edits.
  Future<Book> resolveBookArtworkSnapshot(
    Book snapshot, {
    Duration? timeout,
  }) async {
    final freshByPath = await _resolveExpiredArtworkUrls(
      snapshot,
      timeout: timeout,
    );
    return _mergeResolvedArtworkUrls(snapshot, freshByPath);
  }

  /// Refreshes any expired 7-day signed URLs (`imageRef`) on a book's pages and
  /// characters using their persisted storage object paths (`imagePath`).
  /// Merges fresh URLs onto the latest live book state so concurrent edits to
  /// titles, text, characters, or page order are never overwritten.
  Future<Book?> refreshBookArtwork(String bookId) async {
    final book = byId(bookId);
    if (book == null) return null;

    final freshByPath = await _resolveExpiredArtworkUrls(book);
    if (freshByPath.isNotEmpty) {
      _update(bookId, (latest) => _mergeResolvedArtworkUrls(latest, freshByPath));
    }
    return byId(bookId);
  }

  /// Take-turns mode: hands the book to the next co-author.
  /// - Flushes & moderates any unmoderated pages written by [fromChildId] so
  ///   a remote friend immediately sees them (RLS hides unmoderated friend pages).
  /// - Returns `(nextChildId, errorMessage)`. If `errorMessage != null`, the
  ///   turn was not handed off yet.
  Future<(String?, String?)> passTurn(String bookId, String fromChildId) async {
    var book = byId(bookId);
    if (book == null) return (null, 'Book not found.');
    final next = book.nextAuthorAfter(fromChildId);
    if (next == null || next == fromChildId) return (null, null);

    final nextIsLocal = ref.read(childrenProvider.notifier).byId(next) != null;

    // For cross-family handoff, save and moderate every written page by the
    // outgoing author so RLS makes them visible to the receiving friend.
    if (!nextIsLocal && _syncable(bookId)) {
      final nicknames = book.authors.map((a) => a.nickname).toList();
      final outgoingPages = book.pages
          .where((p) => p.authorChildId == fromChildId && p.hasText)
          .toList();
      for (final p in outgoingPages) {
        _debounce.remove(p.id)?.cancel();
        final saved = await _enqueue(() => _syncPageNow(bookId, p.id));
        if (!saved) return (null, _saveFailMsg);

        if (!p.hasVerifiedModeration) {
          final check = await _ai.moderate(
            p.text,
            book.ageBand,
            bookId: bookId,
            subjectType: 'page',
            subjectId: p.id,
            nicknames: nicknames,
          );
          if (!check.allowed) {
            _updatePage(
              bookId,
              p.id,
              (cur) => cur.copyWith(note: check.reason, clearModeration: true),
            );
            return (
              null,
              check.reason ??
                  'Check your page words before passing the turn to your friend!',
            );
          }
          _updatePage(
            bookId,
            p.id,
            (cur) => cur.copyWith(
              moderatedText: p.text,
              moderationToken: check.moderationToken,
              clearNote: true,
            ),
          );
        }
      }
      book = byId(bookId);
      if (book == null) return (null, 'Book not found.');
    }

    if (nextIsLocal) {
      final maxMainPages = book.effectiveMaxMainPages(
        ref.read(currentAppConfigProvider).maxMainPagesPerBook,
      );
      final canCreateNextPage =
          maxMainPages == null || book.mainPages.length < maxMainPages;
      final inheritedCharIds = book.mainPages.isEmpty
          ? const <String>[]
          : book.mainPages.last.characterIds;
      StoryPage? confirmedPage;
      String? limitNotice;

      if (_syncable(bookId)) {
        final flushed = await _flushBookPages(bookId);
        if (!flushed) return (null, _saveFailMsg);
        final turnOk = await _enqueue(() => _repo.setTurn(bookId, next));
        if (!turnOk) return (null, _saveFailMsg);

        if (canCreateNextPage) {
          final pageId = _nid('page');
          var assignedPos = _nextPageNumber(book);
          String? limitError;
          var pageCreatedOnServer = false;
          final taggedCharIds = <String>[];
          final pageOk = await _enqueue(() async {
            try {
              assignedPos = await _repo.insertPageAt(
                bookId: bookId,
                pageId: pageId,
                authorChildId: next,
                position: null,
              );
              pageCreatedOnServer = true;
            } catch (e) {
              limitError = _extractPageLimitError(e);
              rethrow;
            }
            for (final cid in inheritedCharIds) {
              try {
                await _repo.setPageCharacter(pageId, cid, present: true);
                taggedCharIds.add(cid);
              } catch (e) {
                debugPrint('BookFort turn page character pre-tag skipped: $e');
              }
            }
          });
          if (pageOk || pageCreatedOnServer) {
            confirmedPage = StoryPage(
              id: pageId,
              authorChildId: next,
              pageNumber: assignedPos,
              characterIds: taggedCharIds,
            );
          } else if (limitError != null) {
            limitNotice = limitError;
            if (ref.mounted) {
              ref.read(syncErrorProvider.notifier).set(null);
              unawaited(ref.read(appConfigProvider.notifier).refresh());
              unawaited(refresh());
            }
          }
        } else {
          limitNotice = 'This book already has $maxMainPages pages.';
        }
      } else if (canCreateNextPage) {
        confirmedPage = StoryPage(
          id: _nid('page'),
          authorChildId: next,
          pageNumber: _nextPageNumber(book),
          characterIds: inheritedCharIds,
        );
      } else {
        limitNotice = 'This book already has $maxMainPages pages.';
      }

      var needsNumberRefresh = false;
      final turnEpoch = ++_mutationEpoch;
      _update(bookId, (b) {
        if (confirmedPage == null) {
          return b.copyWith(currentTurnChildId: next);
        }
        final mains = [...b.mainPages];
        final normalizedCount = mains.length + 1;
        if (confirmedPage.pageNumber == normalizedCount) {
          final renumberedMains = [
            for (var i = 0; i < mains.length; i++)
              mains[i].copyWith(pageNumber: i + 1),
            confirmedPage.copyWith(pageNumber: normalizedCount),
          ];
          for (final p in renumberedMains) {
            _pageEpochs[p.id] = (bookId, turnEpoch);
          }
          return b.copyWith(
            currentTurnChildId: next,
            pages: [...renumberedMains, ...b.endings],
          );
        }
        needsNumberRefresh = _syncable(bookId);
        mains.add(confirmedPage);
        _pageEpochs[confirmedPage.id] = (bookId, turnEpoch);
        return b.copyWith(
          currentTurnChildId: next,
          pages: [...mains, ...b.endings],
        );
      });
      if (needsNumberRefresh && ref.mounted) {
        unawaited(refresh());
      }
      final fromName = book.authorById(fromChildId)?.nickname ?? 'Author';
      final toName = book.authorById(next)?.nickname ?? 'Friend';
      _logEvent(
        bookId: bookId,
        type: BookEventType.turnPassed,
        actorChildId: fromChildId,
        summary: '$fromName passed the turn to $toName',
      );
      return (next, limitNotice);
    }

    // Cross-family friend on another device: confirm the server handoff BEFORE
    // mutating local state or reporting success to the child.
    if (_syncable(bookId)) {
      final ok = await _enqueue(
        () => _repo.passTurnRemote(bookId: bookId, fromChildId: fromChildId),
      );
      if (!ok) return (null, _saveFailMsg);
    }
    _update(bookId, (b) => b.copyWith(currentTurnChildId: next));
    return (next, null);
  }

  /// Creates an expiring 72h invite code for a parent's own book.
  Future<Map<String, dynamic>> createBookInvite({
    required String bookId,
    required String inviterChildId,
  }) => _repo.createInvite(bookId: bookId, inviterChildId: inviterChildId);

  /// Looks up a friend's invite code so the receiving parent can review it first.
  Future<Map<String, dynamic>> lookupBookInvite(String code) =>
      _repo.lookupInvite(code);

  /// Accepts a friend's invite code for one of this parent's children and reloads the library.
  Future<void> acceptBookInvite({
    required String code,
    required String acceptingChildId,
  }) async {
    await _repo.acceptInviteByCode(
      code: code,
      acceptingChildId: acceptingChildId,
    );
    await refresh();
  }

  /// Revokes a co-author's access to [bookId].
  ///
  /// Callable by the book owner's parent (removes the co-author, revokes open
  /// invites, and returns the book to solo mode) or by the invited co-author's
  /// parent ([leavingSharedBook] = true, which removes the book from this
  /// family's library).
  Future<void> removeBookCoauthor({
    required String bookId,
    required String coauthorChildId,
    bool leavingSharedBook = false,
  }) async {
    final existing = byId(bookId);
    if (existing == null) return;

    var leftBook = leavingSharedBook;
    if (_syncable(bookId)) {
      final res = await _repo.removeBookCoauthor(
        bookId: bookId,
        coauthorChildId: coauthorChildId,
      );
      if (res['left_book'] == true) {
        leftBook = true;
      }
    }

    if (leftBook) {
      _clearPendingDraftsForBook(bookId);
      state = state.where((b) => b.id != bookId).toList();
      _save();
      if (_syncable(bookId)) {
        await refresh();
      }
      return;
    }

    final coauthorName =
        existing.authorById(coauthorChildId)?.nickname ?? 'Co-author';
    final remainingAuthors = existing.authors
        .where((a) => a.childId != coauthorChildId)
        .toList();
    final ownerId =
        existing.ownerAuthor?.childId ?? remainingAuthors.firstOrNull?.childId;

    _update(bookId, (b) {
      final updatedPages = ownerId == null
          ? b.pages
          : [
              for (final p in b.pages)
                p.authorChildId == coauthorChildId
                    ? p.copyWith(authorChildId: ownerId)
                    : p,
            ];
      final updatedChars = ownerId == null
          ? b.characters
          : [
              for (final c in b.characters)
                c.createdByChildId == coauthorChildId
                    ? c.copyWith(createdByChildId: ownerId)
                    : c,
            ];
      return b.copyWith(
        authors: remainingAuthors,
        turnMode: remainingAuthors.length < 2 ? TurnMode.solo : b.turnMode,
        currentTurnChildId: ownerId ?? b.currentTurnChildId,
        pages: updatedPages,
        characters: updatedChars,
      );
    });

    if (_syncable(bookId)) {
      await refresh();
    } else {
      _logEvent(
        bookId: bookId,
        actorChildId: ownerId,
        type: BookEventType.coauthorRemoved,
        summary: '$coauthorName was removed as co-author',
      );
    }
  }

  /// Cancels any open pending invite codes for [bookId].
  Future<int> revokeBookInvites(String bookId) async {
    if (!_syncable(bookId)) return 0;
    return _repo.revokeBookInvites(bookId);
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
