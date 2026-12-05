import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/core/feature_flags.dart';
import 'package:bookfort/core/pii_tokenizer.dart';
import 'package:bookfort/data/models/book_models.dart';

class ModerationResult {
  const ModerationResult({
    required this.allowed,
    this.reason,
    this.textHash,
    this.moderationToken,
  });

  final bool allowed;
  final String? reason;
  final String? textHash;
  final String? moderationToken;

  static const ok = ModerationResult(allowed: true);
}

class CharacterResult {
  const CharacterResult({
    this.visualDescription,
    this.imageUrl,
    this.imagePath,
    this.moderatedDescription,
    this.moderationToken,
  });

  final String? visualDescription;
  final String? imageUrl;
  final String? imagePath;
  final String? moderatedDescription;
  final String? moderationToken;
}

class IllustrationResult {
  const IllustrationResult({
    this.scene,
    this.imageUrl,
    this.imagePath,
    this.characterIds,
  });

  final String? scene;
  final String? imageUrl;
  final String? imagePath;
  final List<String>? characterIds;
}

/// Whether the live AI artist answered on its last attempt (null = unknown).
class AiStatusNotifier extends Notifier<bool?> {
  @override
  bool? build() => null;
  void set(bool value) => state = value;
}

final aiOnlineProvider = NotifierProvider<AiStatusNotifier, bool?>(
  AiStatusNotifier.new,
);

final aiServiceProvider = Provider<AiService>((ref) => AiService(ref));

/// Single entry point for every AI capability. Kids remain the authors:
/// the AI only asks questions, checks safety, and paints pictures.
class AiService {
  AiService(this._ref);
  final Ref _ref;
  final _local = LocalCoach();
  final Map<String, String> _signedUrlCache = {};

  bool get _liveEnabled => kUseLiveAi && AppEnv.remote;

  static final _uuidRe = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  /// Live AI only applies to real cloud books; the bundled sample book and
  /// book-less calls (like a title check) stay on-device.
  bool _liveFor(String? bookId) =>
      _liveEnabled && bookId != null && _uuidRe.hasMatch(bookId);

  /// Checks whether a storage path belongs strictly to [bookId].
  static bool isBookScopedPath(
    String bookId,
    String? storagePath, {
    String? folder,
  }) {
    if (storagePath == null || storagePath.trim().isEmpty) return false;
    final trimmed = storagePath.trim();
    if (trimmed.contains('..') ||
        trimmed.contains(r'\') ||
        trimmed.contains('//') ||
        trimmed.startsWith('/')) {
      return false;
    }
    final parts = trimmed.split('/');
    if (parts.length != 4 || parts[0] != 'books' || parts[1] != bookId) {
      return false;
    }
    if (folder != null && parts[2] != folder) return false;
    if (parts[2] != 'characters' && parts[2] != 'pages') return false;
    return RegExp(
      r'^[A-Za-z0-9_-]{1,96}\.(?:png|jpg|jpeg|webp)$',
    ).hasMatch(parts[3]);
  }

  /// Extracts `<bookId>` from `books/<bookId>/(pages|characters)/<file>`.
  static String? bookIdFromStoragePath(String? storagePath) {
    if (storagePath == null || storagePath.trim().isEmpty) return null;
    final parts = storagePath.trim().split('/');
    if (parts.length == 4 && parts[0] == 'books' && parts[1].isNotEmpty) {
      return parts[1];
    }
    return null;
  }

  /// Detects whether a signed URL is missing or its JWT `exp` has passed.
  static bool isSignedUrlExpired(String? url, {DateTime? now}) {
    if (url == null || url.trim().isEmpty) return true;
    final trimmed = url.trim();
    if (trimmed.startsWith('asset:')) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return true;
    final token = uri.queryParameters['token'];
    if (token == null || token.isEmpty) return false;
    final parts = token.split('.');
    if (parts.length != 3) return true;
    try {
      final normalized = base64Url.normalize(parts[1]);
      final payload =
          jsonDecode(utf8.decode(base64Url.decode(normalized)))
              as Map<String, dynamic>;
      final exp = payload['exp'];
      if (exp is num) {
        final checkTime = (now ?? DateTime.now()).add(
          const Duration(minutes: 2),
        );
        return DateTime.fromMillisecondsSinceEpoch(
          exp.toInt() * 1000,
          isUtc: true,
        ).isBefore(checkTime.toUtc());
      }
    } catch (_) {
      return true;
    }
    return false;
  }

  Future<Map<String, dynamic>?> _invoke(
    String fn,
    Map<String, dynamic> body, {
    Duration timeout = const Duration(seconds: 25),
  }) async {
    if (!_liveEnabled) return null;
    try {
      final res = await Supabase.instance.client.functions
          .invoke(fn, body: body)
          .timeout(timeout);
      final data = res.data;
      if (data is Map<String, dynamic> && data['error'] == null) {
        _ref.read(aiOnlineProvider.notifier).set(true);
        return data;
      }
      if (data is Map<String, dynamic>) {
        return data;
      }
    } on FunctionException catch (e) {
      // Surface the server's JSON error body (quota, consent, moderation reason).
      final d = e.details;
      if (d is Map<String, dynamic>) return d;
      if (d is String && d.isNotEmpty) return {'error': d};
    } catch (_) {
      // Handled by caller (fail-closed for moderation; offline fallback for coaching).
    }
    _ref.read(aiOnlineProvider.notifier).set(false);
    return null;
  }

  /// Batch-signs storage paths (max 40 per request) for one book.
  Future<Map<String, String>> signUrls({
    required String bookId,
    required List<String> paths,
  }) async {
    final out = <String, String>{};
    if (!_liveFor(bookId)) return out;
    for (var i = 0; i < paths.length; i += 40) {
      final chunk = paths
          .sublist(i, (i + 40).clamp(0, paths.length))
          .where((p) => isBookScopedPath(bookId, p))
          .toList();
      if (chunk.isEmpty) continue;
      final data = await _invoke('page-illustrate', {
        'action': 'sign_urls',
        'book_id': bookId,
        'image_paths': chunk,
      });
      final urls = data?['urls'];
      if (urls is Map) {
        for (final e in urls.entries) {
          if (e.value is String && (e.value as String).isNotEmpty) {
            out['${e.key}'] = e.value as String;
            _signedUrlCache['${e.key}'] = e.value as String;
          }
        }
      }
    }
    return out;
  }

  Future<HelperSuggestion> coach({
    required AgeBand ageBand,
    required String storyIdea,
    required String pageText,
    String previousText = '',
    String? bookId,
    List<String> nicknames = const [],
  }) async {
    final combinedRaw = [
      storyIdea,
      previousText,
      pageText,
    ].where((s) => s.trim().isNotEmpty).join('\n');

    ModerationResult? modCheck;
    if (combinedRaw.trim().isNotEmpty) {
      modCheck = await moderate(
        combinedRaw,
        ageBand,
        bookId: bookId,
        subjectType: 'helper',
        nicknames: nicknames,
      );
      if (!modCheck.allowed) {
        return HelperSuggestion(
          questions: [
            modCheck.reason ??
                'Can we rewrite that part using kind, story-safe words?',
          ],
          wordIdeas: const ['friendly', 'curious', 'brave'],
        );
      }
    }

    final scrub = PiiTokenizer(nicknames);
    final data = (bookId != null && !_uuidRe.hasMatch(bookId))
        ? null
        : await _invoke('story-helper', {
      'book_id': ?bookId,
      'age_band': ageBand.code,
      'story_idea': scrub.scrubNicknames(storyIdea),
      'page_text': scrub.scrubNicknames(pageText),
      'previous_text': scrub.scrubNicknames(previousText),
      'moderation_token': ?modCheck?.moderationToken,
    });
    if (data != null && data['error'] == null) {
      final q = (data['questions'] as List?)?.cast<String>() ?? const [];
      final w = (data['word_ideas'] as List?)?.cast<String>() ?? const [];
      if (q.isNotEmpty) return HelperSuggestion(questions: q, wordIdeas: w);
    }
    return _local.coach(ageBand: ageBand, pageText: pageText);
  }

  /// Opt-in spelling & grammar polish. Returns small, kid-approved span fixes
  /// without ever rewriting the story or adding new plot.
  Future<PolishResult> polishPage({
    required AgeBand ageBand,
    required String pageText,
    String? bookId,
    List<String> nicknames = const [],
    List<String> characterNames = const [],
  }) async {
    final trimmed = pageText.trim();
    if (trimmed.isEmpty) {
      return const PolishResult(fixes: []);
    }

    final modCheck = await moderate(
      trimmed,
      ageBand,
      bookId: bookId,
      subjectType: 'helper',
      nicknames: nicknames,
    );
    if (!modCheck.allowed) {
      return PolishResult(
        fixes: const [],
        error:
            modCheck.reason ??
            'Let\'s make sure this page is story-safe first!',
      );
    }

    final scrub = PiiTokenizer(nicknames);
    final scrubbed = scrub.scrubNicknames(pageText);
    final data = (bookId != null && !_uuidRe.hasMatch(bookId))
        ? null
        : await _invoke('story-helper', {
            'mode': 'polish',
            'book_id': ?bookId,
            'age_band': ageBand.code,
            'page_text': scrubbed,
            'character_names': [
              for (final n in characterNames) scrub.scrubNicknames(n),
            ],
            'moderation_token': ?modCheck.moderationToken,
          });

    if (data != null && data['error'] == null && data['fixes'] is List) {
      final fixes = <TextFixSuggestion>[];
      for (final raw in (data['fixes'] as List)) {
        if (raw is! Map) continue;
        final orig = scrub.restoreNicknames('${raw['original'] ?? ''}').trim();
        final repl =
            scrub.restoreNicknames('${raw['replacement'] ?? ''}').trim();
        final reason = '${raw['reason'] ?? 'Helpful polish'}'.trim();
        if (orig.isNotEmpty && repl.isNotEmpty && orig != repl) {
          final span = TextFixSuggestion.findWholeWordSpan(pageText, orig);
          if (span != null) {
            fixes.add(
              TextFixSuggestion(
                original: orig,
                replacement: repl,
                reason: reason,
                start: span.$1,
                end: span.$2,
              ),
            );
          }
        }
      }
      return PolishResult(fixes: fixes);
    }

    return PolishResult(fixes: _local.polish(pageText));
  }

  /// Runs instant on-device PII & safety checks, then server moderation when live.
  /// Fails closed if the server moderation call fails or returns an error.
  Future<ModerationResult> moderate(
    String text,
    AgeBand ageBand, {
    String? bookId,
    String? subjectType,
    String? subjectId,
    List<String> nicknames = const [],
  }) async {
    // 1. Always run the instant on-device PII & unkind checks on raw text first.
    final local = _local.moderate(text);
    if (!local.allowed) return local;

    final cloudBook = bookId == null || _uuidRe.hasMatch(bookId);
    if (!_liveEnabled || !cloudBook) {
      return ModerationResult.ok;
    }

    final scrub = PiiTokenizer(nicknames);
    final scrubbed = scrub.scrubNicknames(text);
    final data = await _invoke('moderate-text', {
      'text': scrubbed,
      'age_band': ageBand.code,
      'book_id': ?bookId,
      'subject_type': ?subjectType,
      'subject_id': ?subjectId,
    }, timeout: const Duration(seconds: 25));

    // Fail closed when live moderation fails, times out, or does not explicitly allow.
    if (data == null || data['allowed'] != true) {
      return ModerationResult(
        allowed: false,
        reason:
            data?['reason'] as String? ??
            'Safety check could not be completed right now. Please try again in a moment.',
      );
    }

    return ModerationResult(
      allowed: true,
      textHash: data['text_hash'] as String?,
      moderationToken: data['moderation_token'] as String?,
    );
  }

  Future<CharacterResult> generateCharacter({
    required String bookId,
    required String artStyle,
    required BookCharacter character,
    AgeBand ageBand = AgeBand.ages8to10,
    List<String> nicknames = const [],
    String? moderationToken,
    String? textHash,
  }) async {
    final scrub = PiiTokenizer(nicknames);
    final exactInput = character.moderationInput;

    var token = moderationToken;
    var hash = textHash;
    if (token == null) {
      final check = await moderate(
        exactInput,
        ageBand,
        bookId: bookId,
        subjectType: 'character',
        subjectId: character.id,
        nicknames: nicknames,
      );
      if (!check.allowed) {
        throw StateError(
          check.reason ?? 'Character description did not pass safety check.',
        );
      }
      token = check.moderationToken;
      hash = check.textHash;
    }

    final scrubbedName = scrub.scrubNicknames(character.name);
    final scrubbedSpecies = scrub.scrubNicknames(character.species);
    final scrubbedDesc = scrub.scrubNicknames(character.kidDescription);
    final scrubbedExtra = [
      for (final d in character.extraDetails) scrub.scrubNicknames(d),
    ];

    final data = await _invoke('character-generate', {
      'book_id': bookId,
      'character_id': character.id,
      'art_style': artStyle,
      'age_band': ageBand.code,
      'name': scrubbedName,
      'species': scrubbedSpecies,
      'kid_description': scrubbedDesc,
      'extra_details': scrubbedExtra,
      'moderation_token': ?token,
      'text_hash': ?hash,
    }, timeout: const Duration(seconds: 120));
    if (data == null || data['error'] != null) {
      if (_liveFor(bookId)) {
        throw StateError(
          (data?['error'] as String?) ??
              'Character painting timed out. Please try again!',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 600));
      return CharacterResult(
        visualDescription: '$scrubbedSpecies. ${scrub.scrubNicknames(character.fullDescription)}',
        moderatedDescription: exactInput,
        moderationToken: token,
      );
    }
    final imagePath = data['image_path'] as String?;
    final imageUrl = data['image_url'] as String?;
    if (_liveFor(bookId) && (imagePath == null || imagePath.isEmpty)) {
      throw StateError('No new character artwork was returned. Please try again!');
    }
    if (imagePath != null && imageUrl != null && imageUrl.isNotEmpty) {
      _signedUrlCache[imagePath] = imageUrl;
    }
    return CharacterResult(
      visualDescription: data['visual_description'] as String?,
      imageUrl: imageUrl,
      imagePath: imagePath,
      moderatedDescription: exactInput,
      moderationToken: token,
    );
  }

  Future<IllustrationResult> illustratePage({
    required Book book,
    required StoryPage page,
    String? moderationToken,
    String? textHash,
    String? artNote,
    String? referencePageImagePath,
  }) async {
    final nicknames = book.authors.map((a) => a.nickname).toList();
    final scrub = PiiTokenizer(nicknames);
    final index = book.pages.indexWhere((p) => p.id == page.id);
    final previous = index > 0 ? book.pages[index - 1].text : '';
    final present = page.characterIds.isEmpty
        ? book.characters
        : book.characters.where((c) => page.characterIds.contains(c.id));

    // Ensure previous page, art direction, and character descriptions also pass privacy/safety checks.
    if (previous.trim().isNotEmpty) {
      final prevCheck = _local.moderate(previous);
      if (!prevCheck.allowed) {
        throw StateError(prevCheck.reason!);
      }
    }
    final cleanNote = artNote?.trim() ?? '';
    if (cleanNote.isNotEmpty) {
      final noteCheck = _local.moderate(cleanNote);
      if (!noteCheck.allowed) {
        throw StateError(noteCheck.reason!);
      }
    }
    for (final c in present) {
      final charCheck = _local.moderate(c.moderationInput);
      if (!charCheck.allowed) {
        throw StateError(charCheck.reason!);
      }
    }

    final token = moderationToken ?? page.moderationToken;
    final data = await _invoke('page-illustrate', {
      'book_id': book.id,
      'page_id': page.id,
      'art_style': book.artStyleId,
      'age_band': book.ageBand.code,
      'page_text': scrub.scrubNicknames(page.text),
      'previous_text': scrub.scrubNicknames(previous),
      if (cleanNote.isNotEmpty) 'art_note': scrub.scrubNicknames(cleanNote),
      if (isBookScopedPath(book.id, referencePageImagePath, folder: 'pages'))
        'reference_page_image_path': referencePageImagePath,
      'moderation_token': ?token,
      'text_hash': ?textHash,
      'characters': [
        for (final c in present)
          {
            'id': c.id,
            'name': scrub.scrubNicknames(c.name),
            'species': scrub.scrubNicknames(c.species),
            'visual_description': scrub.scrubNicknames(
              c.visualDescription ?? c.fullDescription,
            ),
            if (isBookScopedPath(book.id, c.imagePath, folder: 'characters'))
              'image_path': c.imagePath,
          },
      ],
    }, timeout: const Duration(seconds: 120));
    if (data == null || data['error'] != null) {
      if (_liveFor(book.id)) {
        throw StateError(
          (data?['error'] as String?) ??
              'Painting timed out—your previous picture is safe. Tap Repaint to try again!',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 700));
      return IllustrationResult(scene: scrub.scrubNicknames(page.text));
    }
    final imagePath = data['image_path'] as String?;
    final imageUrl = data['image_url'] as String?;
    if (_liveFor(book.id) &&
        (imagePath == null ||
            imagePath.isEmpty ||
            imagePath == page.imagePath)) {
      throw StateError(
        'No new illustration was created—your previous picture is safe. Try again!',
      );
    }
    if (imagePath != null && imageUrl != null && imageUrl.isNotEmpty) {
      _signedUrlCache[imagePath] = imageUrl;
    }
    return IllustrationResult(
      scene: data['scene'] as String?,
      imageUrl: imageUrl,
      imagePath: imagePath,
      characterIds: (data['characters_present'] as List?)?.cast<String>(),
    );
  }

  /// Resolves a usable URL for an artwork object. If [imageRef] is missing or
  /// expired after 7 days, verifies book access and fetches a fresh signed URL
  /// for the persisted [imagePath].
  Future<String?> resolveImageUrl({
    String? bookId,
    String? imagePath,
    String? imageRef,
    bool forceRefresh = false,
  }) async {
    if (imageRef != null && imageRef.startsWith('asset:')) {
      return imageRef;
    }
    if (!forceRefresh &&
        imageRef != null &&
        imageRef.isNotEmpty &&
        !isSignedUrlExpired(imageRef)) {
      return imageRef;
    }
    if (imagePath == null || imagePath.trim().isEmpty) {
      return (imageRef != null &&
              imageRef.isNotEmpty &&
              !isSignedUrlExpired(imageRef))
          ? imageRef
          : null;
    }

    final resolvedBookId = bookId ?? bookIdFromStoragePath(imagePath);
    if (resolvedBookId == null ||
        !isBookScopedPath(resolvedBookId, imagePath)) {
      return null;
    }

    if (!forceRefresh) {
      final cached = _signedUrlCache[imagePath];
      if (cached != null && !isSignedUrlExpired(cached)) {
        return cached;
      }
    }

    final data = await _invoke('page-illustrate', {
      'action': 'sign_url',
      'book_id': resolvedBookId,
      'image_path': imagePath,
    });
    final freshUrl = data?['image_url'] as String?;
    if (freshUrl != null && freshUrl.isNotEmpty) {
      _signedUrlCache[imagePath] = freshUrl;
      return freshUrl;
    }
    return null;
  }
}

/// On-device fallback: context-aware questions and word ideas that never
/// write the story for the child.
class LocalCoach {
  LocalCoach([Random? random]) : _rng = random ?? Random();
  final Random _rng;

  static const _openers = [
    'Who is in your story?',
    'Where are we when the story begins?',
    'What does your hero want most?',
    'What is the very first thing we see?',
    'What makes today feel special or surprising?',
  ];

  static const _middles = [
    'What happens next?',
    'What sound or smell is around them right now?',
    'What problem makes this moment tricky?',
    'What does your character say out loud?',
    'Who comes to help—or what surprise pops up?',
    'How does your character feel right now?',
  ];

  static const _wordThemes = <String, List<String>>{
    'night|dark|moon|star|sky': [
      'glowing',
      'twinkled',
      'shadows',
      'silver light',
      'hushed',
    ],
    'forest|tree|wood|jungle': [
      'rustling',
      'mossy',
      'tangled',
      'whispering leaves',
      'crunch',
    ],
    'sea|ocean|water|beach|wave': [
      'splashed',
      'salty breeze',
      'sparkling',
      'swirled',
      'deep blue',
    ],
    'space|rocket|planet|alien': [
      'zoomed',
      'zero gravity',
      'blinking',
      'galaxy',
      'whooshed',
    ],
    'scared|afraid|worried|nervous': [
      'trembled',
      'gulped',
      'brave',
      'deep breath',
      'tiptoed',
    ],
    'happy|fun|party|laugh': [
      'giggled',
      'cheered',
      'twirled',
      'bouncy',
      'beaming',
    ],
    'dragon|monster|castle': [
      'roared',
      'enormous',
      'ancient',
      'smoky',
      'treasure',
    ],
  };

  static const _generalWords = [
    'suddenly',
    'whispered',
    'mysterious',
    'zoomed',
    'courage',
    'shimmering',
    'peeked',
    'giant',
    'tiny',
    'sneaky',
    'gasped',
  ];

  List<T> _pick<T>(List<T> pool, int n) {
    final copy = [...pool]..shuffle(_rng);
    return copy.take(n).toList();
  }

  Future<HelperSuggestion> coach({
    required AgeBand ageBand,
    required String pageText,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 450));
    final text = pageText.toLowerCase();
    final questions = text.trim().isEmpty
        ? _pick(_openers, 3)
        : _pick(_middles, 3);

    final themed = <String>[];
    for (final entry in _wordThemes.entries) {
      if (RegExp(entry.key).hasMatch(text)) themed.addAll(entry.value);
    }
    final words = <String>{
      ..._pick(themed, 3),
      ..._pick(_generalWords, 5),
    }.where((w) => !text.contains(w)).take(5).toList();

    return HelperSuggestion(questions: questions, wordIdeas: words);
  }

  static const _commonKidTypos = <String, (String, String)>{
    'teh': ('the', 'Spelling fix'),
    'becuase': ('because', 'Spelling fix'),
    'freind': ('friend', 'Spelling fix'),
    'freinds': ('friends', 'Spelling fix'),
    'runned': ('ran', 'Past tense'),
    'goed': ('went', 'Past tense'),
    'flied': ('flew', 'Past tense'),
    'eated': ('ate', 'Past tense'),
    'dont': ("don't", 'Add apostrophe'),
    'cant': ("can't", 'Add apostrophe'),
    'didnt': ("didn't", 'Add apostrophe'),
    'wasnt': ("wasn't", 'Add apostrophe'),
  };

  /// Lightweight on-device fallback for offline demo mode.
  List<TextFixSuggestion> polish(String pageText) {
    final fixes = <TextFixSuggestion>[];
    final usedSpans = <(int, int)>[];

    bool overlaps(int s, int e) => usedSpans.any((r) => s < r.$2 && e > r.$1);

    void addFix(int start, int end, String replacement, String reason) {
      if (fixes.length >= 5) return;
      if (start < 0 || end > pageText.length || start >= end) return;
      if (overlaps(start, end)) return;
      final original = pageText.substring(start, end);
      if (original == replacement) return;
      usedSpans.add((start, end));
      fixes.add(
        TextFixSuggestion(
          original: original,
          replacement: replacement,
          reason: reason,
          start: start,
          end: end,
        ),
      );
    }

    // 1. Standalone lowercase "i"
    for (final m in RegExp(r'\bi\b').allMatches(pageText)) {
      addFix(m.start, m.end, 'I', 'Capital "I"');
      break;
    }

    // 2. Common typos & irregular past tenses (whole words only, exact offsets)
    for (final m in RegExp(r'\b[A-Za-z]+\b').allMatches(pageText)) {
      final word = m.group(0)!;
      final hit = _commonKidTypos[word.toLowerCase()];
      if (hit != null) {
        final isCap = word[0] == word[0].toUpperCase();
        final repl = isCap
            ? hit.$1[0].toUpperCase() + hit.$1.substring(1)
            : hit.$1;
        addFix(m.start, m.end, repl, hit.$2);
      }
    }

    // 3. Lowercase first word of the page
    final firstWord = RegExp(r'^\s*([a-z]+)').firstMatch(pageText);
    if (firstWord != null) {
      final w = firstWord.group(1)!;
      final wordStart = firstWord.end - w.length;
      addFix(
        wordStart,
        firstWord.end,
        w[0].toUpperCase() + w.substring(1),
        'Capital start',
      );
    }

    // 4. Missing ending punctuation
    final trimmed = pageText.trimRight();
    if (trimmed.isNotEmpty && !RegExp(r'[.!?"]$').hasMatch(trimmed)) {
      final lastWord = RegExp(r'\S+$').firstMatch(trimmed);
      if (lastWord != null) {
        addFix(lastWord.start, lastWord.end, '${lastWord.group(0)}.', 'Ending period');
      }
    }

    return fixes;
  }

  static final _unkind = RegExp(
    r'\b(stupid|idiot|dumb|hate you|shut up)\b',
    caseSensitive: false,
  );

  ModerationResult moderate(String text) {
    final pii = PiiTokenizer.detectPersonalInfo(text);
    if (pii.isNotEmpty) {
      return const ModerationResult(
        allowed: false,
        reason:
            'Looks like there\'s real-life info (like an address or phone number). Let\'s keep that secret!',
      );
    }
    if (_unkind.hasMatch(text)) {
      return const ModerationResult(
        allowed: false,
        reason:
            'Picture books are for everyone. Can you say that part in a gentler way?',
      );
    }
    return ModerationResult.ok;
  }
}
