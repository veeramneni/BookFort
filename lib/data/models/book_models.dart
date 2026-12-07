import 'package:flutter/material.dart';
import 'package:bookfort/app/age_band_config.dart';

// ---------------------------------------------------------------- art styles

class ArtStylePreset {
  const ArtStylePreset({
    required this.id,
    required this.name,
    required this.tagline,
    required this.color,
  });

  final String id;
  final String name;
  final String tagline;
  final Color color;

  String get previewAsset => 'assets/styles/$id.jpg';
}

const artStylePresets = <ArtStylePreset>[
  ArtStylePreset(
    id: 'watercolor',
    name: 'Watercolor',
    tagline: 'Soft dreamy washes',
    color: Color(0xFF5B8DB8),
  ),
  ArtStylePreset(
    id: 'crayon',
    name: 'Crayon & Pencil',
    tagline: 'Hand-drawn by you',
    color: Color(0xFFE0714F),
  ),
  ArtStylePreset(
    id: 'comic',
    name: 'Bold Comic',
    tagline: 'Bright action ink',
    color: Color(0xFFE8A21C),
  ),
  ArtStylePreset(
    id: 'papercut',
    name: 'Paper Cut-Out',
    tagline: 'Crafty paper layers',
    color: Color(0xFF2FA57D),
  ),
  ArtStylePreset(
    id: 'clay',
    name: 'Clay World',
    tagline: 'Squishy 3D figures',
    color: Color(0xFFB4587A),
  ),
  ArtStylePreset(
    id: 'inkwash',
    name: 'Ink & Wash',
    tagline: 'Classic pen & tint',
    color: Color(0xFF4F5D66),
  ),
];

ArtStylePreset artStyleById(String id) => artStylePresets.firstWhere(
  (s) => s.id == id,
  orElse: () => artStylePresets.first,
);

// ---------------------------------------------------------------- enums

enum GenStatus { idle, working, ready, failed }

/// How co-authors share the book. Phase 3 will sync this across devices;
/// today it powers pass-the-device collaboration on one tablet.
enum TurnMode {
  solo('Just me', 'You write every page.'),
  takeTurns('Take turns', 'Write a page, then pass to your friend.'),
  alternateEndings(
    'Two endings',
    'Write the story together, then each write your own ending.',
  );

  const TurnMode(this.label, this.description);
  final String label;
  final String description;
}

enum BookStatus { draft, published }

T _enumByName<T extends Enum>(List<T> values, Object? name, T fallback) {
  for (final v in values) {
    if (v.name == name) return v;
  }
  return fallback;
}

// ---------------------------------------------------------------- characters

class BookCharacter {
  const BookCharacter({
    required this.id,
    required this.name,
    required this.species,
    required this.kidDescription,
    required this.createdByChildId,
    this.extraDetails = const [],
    this.visualDescription,
    this.imageRef,
    this.imagePath,
    this.moderatedDescription,
    this.moderationToken,
    this.note,
    this.status = GenStatus.idle,
  });

  final String id;
  final String name;
  final String species;
  final String kidDescription;
  final String createdByChildId;

  /// "Add one detail" contributions from co-authors.
  final List<String> extraDetails;

  /// AI-locked visual spec used for every page (keeps characters consistent).
  final String? visualDescription;

  /// Displayable image: `asset:...` or `https://...`.
  final String? imageRef;

  /// Storage path of the reference sheet (sent to the illustrator & used to refresh expired URLs).
  final String? imagePath;

  /// Exact character text (`name. species. fullDescription`) that passed moderation.
  final String? moderatedDescription;

  /// Server-issued moderation pass for [moderatedDescription].
  final String? moderationToken;

  /// Transient moderation feedback.
  final String? note;

  final GenStatus status;

  String get fullDescription => [
    kidDescription,
    ...extraDetails,
  ].where((s) => s.trim().isNotEmpty).join('. ');

  String get moderationInput => [
    name,
    species,
    kidDescription,
    extraDetails.join('. '),
  ].where((s) => s.trim().isNotEmpty).join('. ');

  bool get hasVerifiedModeration =>
      moderatedDescription != null &&
      moderatedDescription == moderationInput &&
      moderationInput.trim().isNotEmpty;

  BookCharacter copyWith({
    String? createdByChildId,
    String? visualDescription,
    String? imageRef,
    String? imagePath,
    String? moderatedDescription,
    String? moderationToken,
    String? note,
    bool clearNote = false,
    bool clearModeration = false,
    GenStatus? status,
    List<String>? extraDetails,
  }) {
    final detailsChanged = extraDetails != null &&
        extraDetails.join('. ') != this.extraDetails.join('. ');
    final resetModeration = clearModeration || detailsChanged;
    return BookCharacter(
      id: id,
      name: name,
      species: species,
      kidDescription: kidDescription,
      createdByChildId: createdByChildId ?? this.createdByChildId,
      extraDetails: extraDetails ?? this.extraDetails,
      visualDescription: visualDescription ?? this.visualDescription,
      imageRef: imageRef ?? this.imageRef,
      imagePath: imagePath ?? this.imagePath,
      moderatedDescription: moderatedDescription ??
          (resetModeration ? null : this.moderatedDescription),
      moderationToken:
          moderationToken ?? (resetModeration ? null : this.moderationToken),
      note: clearNote ? null : (note ?? this.note),
      status: status ?? this.status,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'species': species,
    'kid_description': kidDescription,
    'created_by': createdByChildId,
    'extra_details': extraDetails,
    'visual_description': visualDescription,
    'image_ref': imageRef,
    'image_path': imagePath,
    'moderated_description': moderatedDescription,
    'moderation_token': moderationToken,
    'status': status == GenStatus.working ? GenStatus.idle.name : status.name,
  };

  factory BookCharacter.fromJson(Map<String, dynamic> j) => BookCharacter(
    id: j['id'] as String,
    name: j['name'] as String,
    species: j['species'] as String? ?? '',
    kidDescription: j['kid_description'] as String? ?? '',
    createdByChildId: j['created_by'] as String? ?? '',
    extraDetails: (j['extra_details'] as List?)?.cast<String>() ?? const [],
    visualDescription: j['visual_description'] as String?,
    imageRef: j['image_ref'] as String?,
    imagePath: j['image_path'] as String?,
    moderatedDescription: j['moderated_description'] as String?,
    moderationToken: j['moderation_token'] as String?,
    status: _enumByName(GenStatus.values, j['status'], GenStatus.idle),
  );
}

// ---------------------------------------------------------------- pages

class StoryPage {
  const StoryPage({
    required this.id,
    required this.authorChildId,
    this.pageNumber,
    this.text = '',
    this.characterIds = const [],
    this.imageRef,
    this.imagePath,
    this.scene,
    this.moderatedText,
    this.moderationToken,
    this.status = GenStatus.idle,
    this.isAlternateEnding = false,
    this.note,
  });

  final String id;

  /// The child who wrote this page. AI never writes [text].
  final String authorChildId;

  /// Durable page number (persisted in Supabase `pages.page_number`).
  final int? pageNumber;
  final String text;
  final List<String> characterIds;

  /// Displayable URL or `asset:` reference.
  final String? imageRef;

  /// Persistent storage object path (`books/<bookId>/pages/<pageId>-<ts>.png`)
  /// used to mint fresh signed URLs after the 7-day URL expiry.
  final String? imagePath;

  final String? scene;

  /// Exact page text that passed moderation.
  final String? moderatedText;

  /// Server-issued moderation pass for [moderatedText].
  final String? moderationToken;

  final GenStatus status;
  final bool isAlternateEnding;

  /// Transient, kid-friendly message (e.g. moderation feedback).
  final String? note;

  int get wordCount {
    final t = text.trim();
    return t.isEmpty ? 0 : t.split(RegExp(r'\s+')).length;
  }

  bool get hasText => text.trim().isNotEmpty;
  bool get hasImage =>
      (imageRef != null && imageRef!.isNotEmpty) ||
      (imagePath != null && imagePath!.isNotEmpty);

  /// True only when the exact current [text] has an explicit moderation pass.
  bool get hasVerifiedModeration =>
      moderatedText != null && moderatedText == text && hasText;

  StoryPage copyWith({
    String? authorChildId,
    int? pageNumber,
    String? text,
    List<String>? characterIds,
    String? imageRef,
    String? imagePath,
    String? scene,
    String? moderatedText,
    String? moderationToken,
    GenStatus? status,
    String? note,
    bool clearNote = false,
    bool clearModeration = false,
  }) {
    final textChanged = text != null && text != this.text;
    final resetModeration = clearModeration || textChanged;
    return StoryPage(
      id: id,
      authorChildId: authorChildId ?? this.authorChildId,
      pageNumber: pageNumber ?? this.pageNumber,
      text: text ?? this.text,
      characterIds: characterIds ?? this.characterIds,
      imageRef: imageRef ?? this.imageRef,
      imagePath: imagePath ?? this.imagePath,
      scene: scene ?? this.scene,
      moderatedText:
          moderatedText ?? (resetModeration ? null : this.moderatedText),
      moderationToken:
          moderationToken ?? (resetModeration ? null : this.moderationToken),
      status: status ?? this.status,
      isAlternateEnding: isAlternateEnding,
      note: clearNote ? null : (note ?? this.note),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'author': authorChildId,
    if (pageNumber != null) 'page_number': pageNumber,
    'text': text,
    'character_ids': characterIds,
    'image_ref': imageRef,
    'image_path': imagePath,
    'scene': scene,
    'moderated_text': moderatedText,
    'moderation_token': moderationToken,
    'status': status == GenStatus.working ? GenStatus.idle.name : status.name,
    'alt_ending': isAlternateEnding,
  };

  factory StoryPage.fromJson(Map<String, dynamic> j) => StoryPage(
    id: j['id'] as String,
    authorChildId: j['author'] as String? ?? '',
    pageNumber: j['page_number'] as int?,
    text: j['text'] as String? ?? '',
    characterIds: (j['character_ids'] as List?)?.cast<String>() ?? const [],
    imageRef: j['image_ref'] as String?,
    imagePath: j['image_path'] as String?,
    scene: j['scene'] as String?,
    moderatedText: j['moderated_text'] as String?,
    moderationToken: j['moderation_token'] as String?,
    status: _enumByName(GenStatus.values, j['status'], GenStatus.idle),
    isAlternateEnding: j['alt_ending'] as bool? ?? false,
  );
}

// ---------------------------------------------------------------- authors

class BookAuthor {
  const BookAuthor({
    required this.childId,
    required this.nickname,
    required this.avatarKey,
    this.isOwner = false,
  });

  final String childId;
  final String nickname;
  final String avatarKey;
  final bool isOwner;

  Map<String, dynamic> toJson() => {
    'child_id': childId,
    'nickname': nickname,
    'avatar': avatarKey,
    if (isOwner) 'is_owner': true,
  };

  factory BookAuthor.fromJson(Map<String, dynamic> j) => BookAuthor(
    childId: j['child_id'] as String,
    nickname: j['nickname'] as String,
    avatarKey: j['avatar'] as String? ?? 'dragon',
    isOwner: j['is_owner'] == true,
  );
}

// ---------------------------------------------------------------- book

class Book {
  const Book({
    required this.id,
    required this.title,
    required this.storyIdea,
    required this.artStyleId,
    required this.ageBand,
    required this.authors,
    required this.createdAt,
    required this.updatedAt,
    this.turnMode = TurnMode.solo,
    this.currentTurnChildId,
    this.characters = const [],
    this.pages = const [],
    this.activity = const [],
    this.status = BookStatus.draft,
    this.isSample = false,
    this.hasServerMaxMainPages = false,
    this.serverMaxMainPages,
  });

  final String id;
  final String title;
  final String storyIdea;
  final String artStyleId;
  final AgeBand ageBand;
  final List<BookAuthor> authors;
  final TurnMode turnMode;
  final String? currentTurnChildId;
  final List<BookCharacter> characters;
  final List<StoryPage> pages;
  final List<BookActivityEvent> activity;
  final BookStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isSample;

  /// True when [serverMaxMainPages] was resolved by the server for this book
  /// (accounting for any BookFort Plus co-author on collaborative books).
  final bool hasServerMaxMainPages;

  /// Server-resolved main-page cap for this book (`null` = unlimited when
  /// [hasServerMaxMainPages] is true).
  final int? serverMaxMainPages;

  /// Effective main-page cap for this book (`null` = unlimited).
  /// Prefers the server-resolved book cap when present and falls back to the
  /// signed-in parent's [fallbackMaxPages].
  int? effectiveMaxMainPages(int? fallbackMaxPages) =>
      hasServerMaxMainPages ? serverMaxMainPages : fallbackMaxPages;

  ArtStylePreset get artStyle => artStyleById(artStyleId);
  bool get isPublished => status == BookStatus.published;
  bool get isCollaborative => authors.length > 1;

  /// The primary owner of this book (falls back to the first listed author for
  /// legacy local snapshots saved before `isOwner` was persisted).
  BookAuthor? get ownerAuthor {
    for (final a in authors) {
      if (a.isOwner) return a;
    }
    return authors.isEmpty ? null : authors.first;
  }

  /// Invited co-authors (everyone other than [ownerAuthor]).
  List<BookAuthor> get coauthors {
    final ownerId = ownerAuthor?.childId;
    if (ownerId == null) return const [];
    return authors.where((a) => a.childId != ownerId).toList();
  }

  List<StoryPage> get mainPages =>
      pages.where((p) => !p.isAlternateEnding).toList();
  List<StoryPage> get endings =>
      pages.where((p) => p.isAlternateEnding).toList();

  String get byline {
    final names = authors.map((a) => a.nickname).toList();
    if (names.isEmpty) return '';
    if (names.length == 1) return names.first;
    return '${names.sublist(0, names.length - 1).join(', ')} & ${names.last}';
  }

  /// Paired cover artwork source from the first illustrated page (or character
  /// fallback) so [coverImageRef] and [coverImagePath] always belong to the
  /// same illustration.
  ({String? imageRef, String? imagePath})? get coverArtwork {
    for (final p in pages) {
      if (p.hasImage) {
        return (
          imageRef: p.imageRef != null && p.imageRef!.isNotEmpty
              ? p.imageRef
              : null,
          imagePath: p.imagePath != null && p.imagePath!.isNotEmpty
              ? p.imagePath
              : null,
        );
      }
    }
    for (final c in characters) {
      final hasRef = c.imageRef != null && c.imageRef!.isNotEmpty;
      final hasPath = c.imagePath != null && c.imagePath!.isNotEmpty;
      if (hasRef || hasPath) {
        return (
          imageRef: hasRef ? c.imageRef : null,
          imagePath: hasPath ? c.imagePath : null,
        );
      }
    }
    return null;
  }

  String? get coverImageRef => coverArtwork?.imageRef;

  String? get coverImagePath => coverArtwork?.imagePath;

  int get totalWords => pages.fold(0, (sum, p) => sum + p.wordCount);
  int get illustratedCount => pages.where((p) => p.hasImage).length;
  int get writtenCount => pages.where((p) => p.hasText).length;

  /// Words written per author: powers the "100% kid-written" authorship meter.
  Map<String, int> get wordsByAuthor {
    final map = <String, int>{for (final a in authors) a.childId: 0};
    for (final p in pages) {
      map[p.authorChildId] = (map[p.authorChildId] ?? 0) + p.wordCount;
    }
    return map;
  }

  BookAuthor? authorById(String childId) {
    for (final a in authors) {
      if (a.childId == childId) return a;
    }
    return null;
  }

  int authorIndex(String childId) {
    final i = authors.indexWhere((a) => a.childId == childId);
    return i < 0 ? 0 : i;
  }

  BookCharacter? characterById(String id) {
    for (final c in characters) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// Who writes next in take-turns mode.
  String? nextAuthorAfter(String childId) {
    if (authors.length < 2) return childId;
    final i = authorIndex(childId);
    return authors[(i + 1) % authors.length].childId;
  }

  Book copyWith({
    String? title,
    String? storyIdea,
    String? artStyleId,
    List<BookAuthor>? authors,
    TurnMode? turnMode,
    String? currentTurnChildId,
    List<BookCharacter>? characters,
    List<StoryPage>? pages,
    List<BookActivityEvent>? activity,
    BookStatus? status,
    bool? hasServerMaxMainPages,
    int? serverMaxMainPages,
    bool clearServerMaxMainPages = false,
  }) => Book(
    id: id,
    title: title ?? this.title,
    storyIdea: storyIdea ?? this.storyIdea,
    artStyleId: artStyleId ?? this.artStyleId,
    ageBand: ageBand,
    authors: authors ?? this.authors,
    turnMode: turnMode ?? this.turnMode,
    currentTurnChildId: currentTurnChildId ?? this.currentTurnChildId,
    characters: characters ?? this.characters,
    pages: pages ?? this.pages,
    activity: activity ?? this.activity,
    status: status ?? this.status,
    createdAt: createdAt,
    updatedAt: DateTime.now(),
    isSample: isSample,
    hasServerMaxMainPages:
        hasServerMaxMainPages ?? this.hasServerMaxMainPages,
    serverMaxMainPages: clearServerMaxMainPages
        ? null
        : (serverMaxMainPages ?? this.serverMaxMainPages),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'story_idea': storyIdea,
    'art_style': artStyleId,
    'age_band': ageBand.code,
    'authors': authors.map((a) => a.toJson()).toList(),
    'turn_mode': turnMode.name,
    'current_turn': currentTurnChildId,
    'characters': characters.map((c) => c.toJson()).toList(),
    'pages': pages.map((p) => p.toJson()).toList(),
    'activity': activity.map((e) => e.toJson()).toList(),
    'status': status.name,
    'created_at': createdAt.toIso8601String(),
    'updated_at': updatedAt.toIso8601String(),
    'is_sample': isSample,
    if (hasServerMaxMainPages) 'has_server_max_main_pages': true,
    if (hasServerMaxMainPages) 'server_max_main_pages': serverMaxMainPages,
  };

  factory Book.fromJson(Map<String, dynamic> j) => Book(
    id: j['id'] as String,
    title: j['title'] as String? ?? 'Untitled',
    storyIdea: j['story_idea'] as String? ?? '',
    artStyleId: j['art_style'] as String? ?? 'watercolor',
    ageBand: AgeBand.fromCode(j['age_band'] as String? ?? '8-10'),
    authors: ((j['authors'] as List?) ?? const [])
        .map((a) => BookAuthor.fromJson(a as Map<String, dynamic>))
        .toList(),
    turnMode: _enumByName(TurnMode.values, j['turn_mode'], TurnMode.solo),
    currentTurnChildId: j['current_turn'] as String?,
    characters: ((j['characters'] as List?) ?? const [])
        .map((c) => BookCharacter.fromJson(c as Map<String, dynamic>))
        .toList(),
    pages: ((j['pages'] as List?) ?? const [])
        .map((p) => StoryPage.fromJson(p as Map<String, dynamic>))
        .toList(),
    activity: ((j['activity'] as List?) ?? const [])
        .map((e) => BookActivityEvent.fromJson(e as Map<String, dynamic>))
        .toList(),
    status: _enumByName(BookStatus.values, j['status'], BookStatus.draft),
    createdAt: DateTime.tryParse(j['created_at'] as String? ?? '') ??
        DateTime.now(),
    updatedAt: DateTime.tryParse(j['updated_at'] as String? ?? '') ??
        DateTime.now(),
    isSample: j['is_sample'] as bool? ?? false,
    hasServerMaxMainPages: j['has_server_max_main_pages'] == true,
    serverMaxMainPages: (j['server_max_main_pages'] as num?)?.toInt(),
  );
}

class HelperSuggestion {
  const HelperSuggestion({required this.questions, required this.wordIdeas});
  final List<String> questions;
  final List<String> wordIdeas;
}

/// One opt-in spelling/grammar suggestion from Hoot. Never auto-applied;
/// the child chooses "Use this" or "Keep mine" one card at a time.
class TextFixSuggestion {
  const TextFixSuggestion({
    required this.original,
    required this.replacement,
    required this.reason,
    this.start,
    this.end,
  });

  final String original;
  final String replacement;
  final String reason;

  /// Exact character span `[start, end)` in the page text when checked.
  final int? start;
  final int? end;

  TextFixSuggestion shifted(int delta) => TextFixSuggestion(
    original: original,
    replacement: replacement,
    reason: reason,
    start: start == null ? null : start! + delta,
    end: end == null ? null : end! + delta,
  );

  /// Safely applies this fix to [currentText], checking the exact recorded span
  /// first (or falling back to a whole-word boundary match if no offsets were
  /// provided). Never replaces a substring inside a larger unrelated word
  /// (e.g. `cant` inside `cantaloupe`). Returns `(updatedText, replacedStart,
  /// delta)` or `null` if the target span no longer matches.
  (String, int, int)? applyTo(String currentText) {
    if (start != null &&
        end != null &&
        start! >= 0 &&
        end! <= currentText.length &&
        currentText.substring(start!, end!) == original) {
      final updated = currentText.replaceRange(start!, end!, replacement);
      return (updated, start!, replacement.length - original.length);
    }

    final match = findWholeWordSpan(currentText, original);
    if (match == null) return null;
    final updated = currentText.replaceRange(match.$1, match.$2, replacement);
    return (updated, match.$1, replacement.length - original.length);
  }

  /// Finds the first occurrence of [phrase] in [text] that respects word
  /// boundaries on any alphanumeric edge (so `"cant"` matches `"cant"` in
  /// `"The cantaloupe cant swim."` at index 15, NOT inside `"cantaloupe"`).
  static (int, int)? findWholeWordSpan(String text, String phrase) {
    if (phrase.isEmpty) return null;
    final startsWord = RegExp(r'^[A-Za-z0-9]').hasMatch(phrase);
    final endsWord = RegExp(r'[A-Za-z0-9]$').hasMatch(phrase);
    final pattern =
        '${startsWord ? r"(?<![A-Za-z0-9'])" : ''}'
        '${RegExp.escape(phrase)}'
        '${endsWord ? r"(?![A-Za-z0-9'])" : ''}';
    final m = RegExp(pattern).firstMatch(text);
    if (m == null) return null;
    return (m.start, m.end);
  }
}

class PolishResult {
  const PolishResult({required this.fixes, this.error});
  final List<TextFixSuggestion> fixes;
  final String? error;
}

// ---------------------------------------------------------------- activity

enum BookEventType {
  bookCreated('book_created', 'Started book'),
  bookUpdated('book_updated', 'Updated book'),
  characterAdded('character_added', 'Invented character'),
  characterUpdated('character_updated', 'Updated character'),
  pageAdded('page_added', 'Added page'),
  pagePainted('page_painted', 'Painted page'),
  pageRestored('page_restored', 'Restored page'),
  turnPassed('turn_passed', 'Passed turn'),
  bookPublished('book_published', 'Published book'),
  coauthorJoined('coauthor_joined', 'Friend joined'),
  coauthorRemoved('coauthor_removed', 'Co-author removed');

  const BookEventType(this.dbValue, this.label);
  final String dbValue;
  final String label;

  static BookEventType fromDb(String? value) => BookEventType.values.firstWhere(
    (e) => e.dbValue == value || e.name == value,
    orElse: () => BookEventType.bookUpdated,
  );
}

class BookActivityEvent {
  const BookActivityEvent({
    required this.id,
    required this.bookId,
    required this.eventType,
    required this.summary,
    required this.createdAt,
    this.actorChildId,
    this.snapshot,
  });

  final String id;
  final String bookId;
  final String? actorChildId;
  final BookEventType eventType;
  final String summary;
  final Map<String, dynamic>? snapshot;
  final DateTime createdAt;

  String? get snapshotPageId => snapshot?['page_id'] as String?;
  String? get snapshotText => snapshot?['text'] as String?;
  String? get snapshotImagePath => snapshot?['image_path'] as String?;
  String? get snapshotImageRef => snapshot?['image_ref'] as String?;
  String? get snapshotScene => snapshot?['scene'] as String?;

  bool get canRestorePage =>
      snapshotPageId != null &&
      snapshotText != null &&
      snapshotText!.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
    'id': id,
    'book_id': bookId,
    'actor_child_id': actorChildId,
    'event_type': eventType.dbValue,
    'summary': summary,
    if (snapshot != null) 'snapshot': snapshot,
    'created_at': createdAt.toUtc().toIso8601String(),
  };

  factory BookActivityEvent.fromJson(Map<String, dynamic> j) =>
      BookActivityEvent(
        id: j['id'] as String,
        bookId: j['book_id'] as String? ?? '',
        actorChildId: j['actor_child_id'] as String?,
        eventType: BookEventType.fromDb(j['event_type'] as String?),
        summary: j['summary'] as String? ?? '',
        snapshot: j['snapshot'] is Map<String, dynamic>
            ? j['snapshot'] as Map<String, dynamic>
            : (j['snapshot'] is Map
                  ? Map<String, dynamic>.from(j['snapshot'] as Map)
                  : null),
        createdAt:
            DateTime.tryParse(j['created_at'] as String? ?? '') ??
            DateTime.now(),
      );
}
