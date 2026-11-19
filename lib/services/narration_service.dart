import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:storypals/app/age_band_config.dart';
import 'package:storypals/core/env.dart';
import 'package:storypals/core/feature_flags.dart';
import 'package:storypals/core/pii_tokenizer.dart';
import 'package:storypals/services/ai_service.dart';

final narrationServiceProvider = Provider<NarrationService>(
  (ref) => NarrationService(ref),
);

/// Storyteller narration powered by Gemini TTS on Vertex AI (`page-narrate`
/// Edge Function), played through a lightweight native `AVAudioPlayer` /
/// `AVSpeechSynthesizer` MethodChannel with zero CocoaPods dependencies.
class NarrationService {
  NarrationService(this._ref);
  final Ref _ref;
  static const _channel = MethodChannel('com.storypals/narration');
  final Map<String, Uint8List> _audioCache = {};

  Future<void> stop() async {
    if (kIsWeb) return;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {}
  }

  /// Checks privacy/moderation and narrates the page. Returns a kid-friendly
  /// moderation reason when the text cannot be narrated.
  Future<String?> speakPage({
    required String bookId,
    required String pageId,
    required String text,
    required AgeBand ageBand,
    List<String> nicknames = const [],
    String? moderationToken,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;

    await stop();

    // Enforce the same privacy & safety moderation checks before narration.
    var token = moderationToken;
    String? textHash;
    final ai = _ref.read(aiServiceProvider);
    final check = await ai.moderate(
      trimmed,
      ageBand,
      bookId: bookId,
      subjectType: 'page',
      subjectId: pageId,
      nicknames: nicknames,
    );
    if (!check.allowed) {
      return check.reason ??
          'Let\'s make sure this page is story-safe before reading aloud!';
    }
    token ??= check.moderationToken;
    textHash = check.textHash;

    final scrub = PiiTokenizer(nicknames);
    final scrubbedForAi = scrub.scrubNicknames(trimmed);
    final cacheKey = '$pageId:${scrubbedForAi.hashCode}';
    Uint8List? wavBytes = _audioCache[cacheKey];

    if (wavBytes == null && kUseLiveAi && AppEnv.isConfigured) {
      try {
        final res = await Supabase.instance.client.functions
            .invoke(
              'page-narrate',
              body: {
                'book_id': bookId,
                'page_id': pageId,
                'text': scrubbedForAi,
                'age_band': ageBand.code,
                'moderation_token': ?token,
                'text_hash': ?textHash,
              },
            )
            .timeout(const Duration(seconds: 25));
        final data = res.data;
        if (data is Map<String, dynamic> && data['audio_base64'] is String) {
          wavBytes = base64Decode(data['audio_base64'] as String);
          _audioCache[cacheKey] = wavBytes;
        }
      } catch (_) {
        // Fall through to native speech fallback if function isn't deployed yet.
      }
    }

    if (kIsWeb) return null;
    try {
      if (wavBytes != null) {
        await _channel.invokeMethod<void>('playWav', {'bytes': wavBytes});
      } else {
        await _channel.invokeMethod<void>('speakFallback', {'text': trimmed});
      }
    } catch (_) {}
    return null;
  }
}
