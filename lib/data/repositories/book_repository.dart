import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/data/models/book_models.dart';

/// Supabase persistence for books, pages and characters.
/// Server-managed fields (image paths, moderation status, locked descriptions)
/// are never written from here; Edge Functions own them.
class BookRepository {
  BookRepository(this._c);
  final SupabaseClient _c;

  static const _select =
      '*, book_members(child_id, role, joined_at, children(id, nickname, avatar_key)),'
      ' pages(*, page_characters(character_id)), characters(*)';

  Future<List<Book>> fetchBooks() async {
    final rows = await _c
        .from('books')
        .select(_select)
        .order('created_at', ascending: false);

    // Cross-family co-authors are hidden from direct `children` selects by RLS
    // so `pin_hash` / `parent_id` / `age_band` are never exposed across
    // families. Only call the minimal display-profile RPC when a book has a
    // member whose `children` join was filtered out by RLS.
    final allBookIds = <String>[
      for (final r in rows)
        if (r['id'] is String) r['id'] as String,
    ];
    final bookIdsMissingAuthor = <String>[];
    for (final r in rows) {
      final hasUnresolved = _rows(
        r['book_members'],
      ).any((m) => m['children'] is! Map<String, dynamic>);
      if (hasUnresolved && r['id'] is String) {
        bookIdsMissingAuthor.add(r['id'] as String);
      }
    }

    final (coauthorProfiles, bookPageLimits) = await (
      bookIdsMissingAuthor.isNotEmpty
          ? _fetchCoauthorProfiles(bookIdsMissingAuthor)
          : Future.value(const <String, Map<String, dynamic>>{}),
      allBookIds.isNotEmpty
          ? _fetchBookPageLimits(allBookIds)
          : Future.value(const <String, int?>{}),
    ).wait;

    return [
      for (final r in rows)
        bookFromRow(
          r,
          coauthorProfiles: coauthorProfiles,
          bookPageLimits: bookPageLimits,
        ),
    ];
  }

  Future<Map<String, int?>> _fetchBookPageLimits(List<String> bookIds) async {
    try {
      final res = await _c.rpc<dynamic>(
        'get_books_effective_limits',
        params: {'p_book_ids': bookIds},
      );
      final out = <String, int?>{};
      for (final row in _rows(res)) {
        final bookId = row['book_id'] as String?;
        if (bookId == null) continue;
        final rawLimit = row['max_main_pages'];
        out[bookId] = rawLimit == null ? null : (rawLimit as num).toInt();
      }
      return out;
    } catch (_) {
      // Gracefully degrade if the app_config migration hasn't been applied yet.
      return const {};
    }
  }

  Future<Map<String, Map<String, dynamic>>> _fetchCoauthorProfiles(
    List<String> bookIds,
  ) async {
    try {
      final res = await _c.rpc<dynamic>(
        'list_book_coauthor_profiles',
        params: {'p_book_ids': bookIds},
      );
      final out = <String, Map<String, dynamic>>{};
      for (final row in _rows(res)) {
        final childId = row['child_id'] as String?;
        final nickname = row['nickname'] as String?;
        if (childId != null && nickname != null) {
          out[childId] = {
            'id': childId,
            'nickname': nickname,
            'avatar_key': row['avatar_key'] as String? ?? 'dragon',
          };
        }
      }
      return out;
    } catch (_) {
      return const {};
    }
  }

  Future<String> createBook({
    required String title,
    required String storyIdea,
    required String artStyleId,
    required AgeBand ageBand,
    required TurnMode turnMode,
    required String ownerChildId,
    String? coauthorChildId,
  }) async {
    final collab = coauthorChildId != null && coauthorChildId != ownerChildId;
    final row = await _c.rpc<Map<String, dynamic>>(
      'create_book_with_owner',
      params: {
        'p_title': title.trim().isEmpty ? 'My Story' : title.trim(),
        'p_story_idea': storyIdea.trim(),
        'p_art_style': artStyleId,
        'p_age_band': ageBand.code,
        'p_collab_mode': collab ? 'async' : 'solo',
        'p_turn_mode':
            turnMode == TurnMode.alternateEndings ? 'alternate_ending' : 'page',
        'p_owner_child_id': ownerChildId,
        'p_coauthor_child_id': collab ? coauthorChildId : null,
      },
    );
    return row['id'] as String;
  }

  Future<void> savePage({
    required String bookId,
    required StoryPage page,
    required int pageNumber,
  }) async {
    final updated = await _c
        .from('pages')
        .update({'text': page.text})
        .eq('id', page.id)
        .select('id');
    if (updated.isEmpty) {
      await _c.from('pages').insert({
        'id': page.id,
        'book_id': bookId,
        'page_number': pageNumber,
        'is_alternate_ending': page.isAlternateEnding,
        'author_child_id': page.authorChildId,
        'text': page.text,
      });
    }
  }

  /// Restores both page text and persisted artwork (`image_path` / `scene_prompt`)
  /// atomically on the server from a trusted `book_activity` snapshot.
  Future<Map<String, dynamic>> restorePageSnapshot({
    required String bookId,
    required String eventId,
  }) async {
    return await _c.rpc<Map<String, dynamic>>(
      'restore_page_snapshot',
      params: {'p_book_id': bookId, 'p_event_id': eventId},
    );
  }

  Future<void> deletePage(String pageId) async {
    await _c.rpc<void>(
      'delete_page_and_renumber',
      params: {'p_page_id': pageId},
    );
  }

  Future<int> insertPageAt({
    required String bookId,
    required String pageId,
    required String authorChildId,
    int? position,
  }) async {
    final res = await _c.rpc<dynamic>(
      'insert_page_at',
      params: {
        'p_book_id': bookId,
        'p_page_id': pageId,
        'p_author_child_id': authorChildId,
        'p_position': position,
      },
    );
    return (res as num?)?.toInt() ?? position ?? 1;
  }

  Future<void> reorderMainPages({
    required String bookId,
    required List<String> pageIds,
  }) async {
    await _c.rpc<void>(
      'reorder_book_pages',
      params: {'p_book_id': bookId, 'p_page_ids': pageIds},
    );
  }

  Future<void> setTurn(String bookId, String childId) async {
    await _c
        .from('books')
        .update({'current_turn_child_id': childId}).eq('id', bookId);
  }

  Future<void> setStatus(String bookId, BookStatus status) async {
    await _c
        .from('books')
        .update({'status': status == BookStatus.published ? 'published' : 'draft'})
        .eq('id', bookId);
  }

  Future<void> updateBookMeta(
    String bookId, {
    required String title,
    required String storyIdea,
  }) async {
    final t = title.trim().isEmpty ? 'My Story' : title.trim();
    final idea = storyIdea.trim();
    await _c
        .from('books')
        .update({
          'title': t.length > 80 ? t.substring(0, 80) : t,
          'story_idea': idea.isEmpty ? null : idea,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('id', bookId);
  }

  /// Deletes the book and cleans up all stored illustrations and cached
  /// narration audio via the `delete-book` Edge Function.
  Future<void> deleteBook(String bookId) async {
    await _c.functions.invoke('delete-book', body: {'book_id': bookId});
  }

  Future<void> insertCharacter(String bookId, BookCharacter ch) async {
    await _c.from('characters').insert({
      'id': ch.id,
      'book_id': bookId,
      'created_by_child_id': ch.createdByChildId,
      'name': _clip(ch.name, 40),
      'species': _clip(ch.species, 40),
      'kid_description': ch.kidDescription,
      'coauthor_detail':
          ch.extraDetails.isEmpty ? null : ch.extraDetails.join('\n'),
    });
  }

  Future<void> updateCharacterDetails(
    String characterId,
    List<String> details,
  ) async {
    await _c
        .from('characters')
        .update({'coauthor_detail': details.isEmpty ? null : details.join('\n')})
        .eq('id', characterId);
  }

  Future<void> deleteCharacter(String characterId) async {
    await _c.from('characters').delete().eq('id', characterId);
  }

  Future<void> setPageCharacter(
    String pageId,
    String characterId, {
    required bool present,
  }) async {
    if (present) {
      await _c.from('page_characters').upsert({
        'page_id': pageId,
        'character_id': characterId,
      }, ignoreDuplicates: true);
    } else {
      await _c
          .from('page_characters')
          .delete()
          .eq('page_id', pageId)
          .eq('character_id', characterId);
    }
  }

  Future<void> insertActivity(BookActivityEvent event) async {
    await _c.from('book_activity').insert({
      'id': event.id,
      'book_id': event.bookId,
      'actor_child_id': event.actorChildId,
      'event_type': event.eventType.dbValue,
      'summary': _clip(event.summary, 240),
      if (event.snapshot != null) 'snapshot': event.snapshot,
    });
  }

  Future<List<BookActivityEvent>> fetchActivityForBook(
    String bookId, {
    int limit = 40,
  }) async {
    try {
      final rows = await _c
          .from('book_activity')
          .select()
          .eq('book_id', bookId)
          .order('created_at', ascending: false)
          .limit(limit);
      return [for (final r in rows) BookActivityEvent.fromJson(r)];
    } catch (_) {
      // Gracefully degrade if the activity migration hasn't been pushed yet.
      return const [];
    }
  }

  Future<Map<String, List<BookActivityEvent>>> fetchRecentActivity({
    int limit = 60,
  }) async {
    try {
      final rows = await _c
          .from('book_activity')
          .select()
          .order('created_at', ascending: false)
          .limit(limit);
      final byBook = <String, List<BookActivityEvent>>{};
      for (final r in rows) {
        final ev = BookActivityEvent.fromJson(r);
        byBook.putIfAbsent(ev.bookId, () => []).add(ev);
      }
      return byBook;
    } catch (_) {
      return const {};
    }
  }

  Future<Map<String, dynamic>> createInvite({
    required String bookId,
    required String inviterChildId,
  }) async {
    return await _c.rpc<Map<String, dynamic>>(
      'create_book_invite',
      params: {
        'p_book_id': bookId,
        'p_inviter_child_id': inviterChildId,
      },
    );
  }

  Future<Map<String, dynamic>> lookupInvite(String code) async {
    return await _c.rpc<Map<String, dynamic>>(
      'lookup_book_invite',
      params: {'p_code': code.trim().toUpperCase()},
    );
  }

  Future<void> acceptInviteByCode({
    required String code,
    required String acceptingChildId,
  }) async {
    await _c.rpc<Map<String, dynamic>>(
      'accept_book_invite_by_code',
      params: {
        'p_code': code.trim().toUpperCase(),
        'p_accepting_child_id': acceptingChildId,
      },
    );
  }

  /// Revokes a co-author's access to [bookId] (callable by either the book
  /// owner's parent to remove a co-author, or the co-author's parent to leave).
  /// Returns the server payload (`removed`, `left_book`, `owner_child_id`).
  Future<Map<String, dynamic>> removeBookCoauthor({
    required String bookId,
    required String coauthorChildId,
  }) async {
    final res = await _c.rpc<dynamic>(
      'remove_book_coauthor',
      params: {
        'p_book_id': bookId,
        'p_coauthor_child_id': coauthorChildId,
      },
    );
    if (res is Map<String, dynamic>) return res;
    if (res is Map) return Map<String, dynamic>.from(res);
    return const {'removed': true};
  }

  /// Cancels any open pending invite codes for [bookId].
  Future<int> revokeBookInvites(String bookId) async {
    final res = await _c.rpc<dynamic>(
      'revoke_book_invites',
      params: {'p_book_id': bookId},
    );
    return (res as num?)?.toInt() ?? 0;
  }

  Future<String> passTurnRemote({
    required String bookId,
    required String fromChildId,
  }) async {
    final res = await _c.rpc<dynamic>(
      'pass_book_turn',
      params: {'p_book_id': bookId, 'p_from_child_id': fromChildId},
    );
    return '$res';
  }

  static String _clip(String s, int n) => s.length > n ? s.substring(0, n) : s;

  // ------------------------------------------------------------ mapping

  static Book bookFromRow(
    Map<String, dynamic> r, {
    Map<String, Map<String, dynamic>> coauthorProfiles = const {},
    Map<String, int?> bookPageLimits = const {},
  }) {
    final members = _rows(r['book_members'])
      ..sort((a, b) {
        final ao = a['role'] == 'owner' ? 0 : 1;
        final bo = b['role'] == 'owner' ? 0 : 1;
        if (ao != bo) return ao.compareTo(bo);
        return '${a['joined_at']}'.compareTo('${b['joined_at']}');
      });
    final authors = <BookAuthor>[];
    for (final m in members) {
      final childId = m['child_id'] as String?;
      final joined = m['children'];
      final c = joined is Map<String, dynamic>
          ? joined
          : (childId != null ? coauthorProfiles[childId] : null);
      if (c is Map<String, dynamic>) {
        authors.add(
          BookAuthor(
            childId: c['id'] as String,
            nickname: c['nickname'] as String,
            avatarKey: c['avatar_key'] as String? ?? 'dragon',
            isOwner: m['role'] == 'owner',
          ),
        );
      }
    }

    final pageRows = _rows(r['pages'])
      ..sort((a, b) {
        final ae = a['is_alternate_ending'] == true ? 1 : 0;
        final be = b['is_alternate_ending'] == true ? 1 : 0;
        if (ae != be) return ae.compareTo(be);
        return (a['page_number'] as int).compareTo(b['page_number'] as int);
      });
    final pages = [
      for (final p in pageRows)
        StoryPage(
          id: p['id'] as String,
          authorChildId: p['author_child_id'] as String,
          pageNumber: p['page_number'] as int?,
          text: p['text'] as String? ?? '',
          characterIds: [
            for (final pc in _rows(p['page_characters']))
              pc['character_id'] as String,
          ],
          imagePath: p['image_path'] as String?,
          scene: _scene(p['scene_prompt']),
          moderatedText: p['moderation_status'] == 'clean'
              ? (p['text'] as String? ?? '')
              : null,
          status: (p['image_path'] as String?)?.isNotEmpty == true
              ? GenStatus.ready
              : GenStatus.idle,
          isAlternateEnding: p['is_alternate_ending'] == true,
        ),
    ];

    final charRows = _rows(r['characters'])
      ..sort((a, b) => '${a['created_at']}'.compareTo('${b['created_at']}'));
    final characters = [
      for (final c in charRows)
        BookCharacter(
          id: c['id'] as String,
          name: c['name'] as String,
          species: c['species'] as String? ?? '',
          kidDescription: c['kid_description'] as String? ?? '',
          createdByChildId: c['created_by_child_id'] as String,
          extraDetails: ((c['coauthor_detail'] as String?) ?? '')
              .split('\n')
              .where((s) => s.trim().isNotEmpty)
              .toList(),
          visualDescription: _visual(c['locked_description']),
          imagePath: c['reference_image_path'] as String?,
          status: (c['reference_image_path'] as String?)?.isNotEmpty == true
              ? GenStatus.ready
              : GenStatus.idle,
        ),
    ];

    final collab = r['collab_mode'] as String? ?? 'solo';
    final turn = r['turn_mode'] as String? ?? 'page';
    final turnMode = collab == 'solo' || authors.length < 2
        ? TurnMode.solo
        : (turn == 'alternate_ending'
              ? TurnMode.alternateEndings
              : TurnMode.takeTurns);

    final bookId = r['id'] as String;
    final hasServerLimit = bookPageLimits.containsKey(bookId);
    final serverLimit = hasServerLimit ? bookPageLimits[bookId] : null;

    return Book(
      id: bookId,
      title: r['title'] as String? ?? 'Untitled',
      storyIdea: r['story_idea'] as String? ?? '',
      artStyleId: r['art_style'] as String? ?? 'watercolor',
      ageBand: AgeBand.fromCode(r['age_band'] as String? ?? '8-10'),
      authors: authors,
      turnMode: turnMode,
      currentTurnChildId: r['current_turn_child_id'] as String?,
      characters: characters,
      pages: pages,
      status: r['status'] == 'published'
          ? BookStatus.published
          : BookStatus.draft,
      createdAt: DateTime.tryParse('${r['created_at']}') ?? DateTime.now(),
      updatedAt: DateTime.tryParse('${r['updated_at']}') ?? DateTime.now(),
      hasServerMaxMainPages: hasServerLimit,
      serverMaxMainPages: serverLimit,
    );
  }

  static List<Map<String, dynamic>> _rows(Object? v) => [
    if (v is List)
      for (final e in v)
        if (e is Map<String, dynamic>) e,
  ];

  static String? _scene(Object? v) {
    if (v is Map && v['scene'] is String) return v['scene'] as String;
    if (v is String) return v;
    return null;
  }

  static String? _visual(Object? v) {
    if (v is Map && v['visual_description'] is String) {
      return v['visual_description'] as String;
    }
    return null;
  }
}
