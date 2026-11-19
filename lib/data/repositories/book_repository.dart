import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:storypals/app/age_band_config.dart';
import 'package:storypals/data/models/book_models.dart';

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
    return [for (final r in rows) bookFromRow(r)];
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
    Future<void> Function()? beforeInsert,
  }) async {
    final updated = await _c
        .from('pages')
        .update({'text': page.text, 'page_number': pageNumber})
        .eq('id', page.id)
        .select('id');
    if (updated.isEmpty) {
      await beforeInsert?.call();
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

  Future<void> deletePage(String pageId) async {
    await _c.from('pages').delete().eq('id', pageId);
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

  Future<void> deleteBook(String bookId) async {
    await _c.from('books').delete().eq('id', bookId);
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

  static String _clip(String s, int n) => s.length > n ? s.substring(0, n) : s;

  // ------------------------------------------------------------ mapping

  static Book bookFromRow(Map<String, dynamic> r) {
    final members = _rows(r['book_members'])
      ..sort((a, b) {
        final ao = a['role'] == 'owner' ? 0 : 1;
        final bo = b['role'] == 'owner' ? 0 : 1;
        if (ao != bo) return ao.compareTo(bo);
        return '${a['joined_at']}'.compareTo('${b['joined_at']}');
      });
    final authors = <BookAuthor>[];
    for (final m in members) {
      final c = m['children'];
      if (c is Map<String, dynamic>) {
        authors.add(
          BookAuthor(
            childId: c['id'] as String,
            nickname: c['nickname'] as String,
            avatarKey: c['avatar_key'] as String? ?? 'dragon',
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

    return Book(
      id: r['id'] as String,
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
