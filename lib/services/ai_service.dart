import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:storypals/app/age_band_config.dart';
import 'package:storypals/core/env.dart';
import 'package:storypals/core/feature_flags.dart';
import 'package:storypals/core/pii_tokenizer.dart';
import 'package:storypals/data/models/book_models.dart';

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
      if (_liveEnabled && data?['error'] != null) {
        throw StateError(data!['error'] as String);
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
  }) async {
    final nicknames = book.authors.map((a) => a.nickname).toList();
    final scrub = PiiTokenizer(nicknames);
    final index = book.pages.indexWhere((p) => p.id == page.id);
    final previous = index > 0 ? book.pages[index - 1].text : '';
    final present = page.characterIds.isEmpty
        ? book.characters
        : book.characters.where((c) => page.characterIds.contains(c.id));

    // Ensure previous page and character descriptions also pass privacy/safety checks.
    if (previous.trim().isNotEmpty) {
      final prevCheck = _local.moderate(previous);
      if (!prevCheck.allowed) {
        throw StateError(prevCheck.reason!);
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
      if (_liveEnabled && data?['error'] != null) {
        throw StateError(data!['error'] as String);
      }
      await Future<void>.delayed(const Duration(milliseconds: 700));
      return IllustrationResult(
        scene: scrub.scrubNicknames(page.text),
        imagePath: page.imagePath,
      );
    }
    final imagePath = data['image_path'] as String?;
    final imageUrl = data['image_url'] as String?;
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

  static const _openers = {
    AgeBand.ages5to7: [
      'Who is in your story?',
      'Is it daytime or nighttime?',
      'Where does your story happen?',
      'Is your hero happy or worried?',
    ],
    AgeBand.ages8to10: [
      'Where are we when the story begins?',
      'What does your hero want more than anything?',
      'What is the very first thing we see?',
      'What makes today different from every other day?',
    ],
    AgeBand.ages11to13: [
      'What first line would make a reader curious?',
      'What does your main character want, and what stops them?',
      'Which sense could you open with: a sound, smell, or sight?',
    ],
  };

  static const _middles = {
    AgeBand.ages5to7: [
      'What happens next?',
      'What sound do they hear?',
      'Who comes to help?',
      'How do they feel now?',
      'What surprise pops out?',
    ],
    AgeBand.ages8to10: [
      'What sound or smell is around them right now?',
      'What problem makes this moment tricky?',
      'What does your character say out loud?',
      'What secret detail is hiding nearby?',
      'How does your character feel, and how do we know?',
      'What would surprise the reader on the next page?',
    ],
    AgeBand.ages11to13: [
      'What could your character say that shows how they feel?',
      'What tiny detail would make this scene feel real?',
      'How could things get harder before they get better?',
      'What is your character thinking but not saying?',
      'Could you end this page on a mini cliffhanger?',
    ],
  };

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
        ? _pick(_openers[ageBand]!, 3)
        : _pick(_middles[ageBand]!, 3);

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
