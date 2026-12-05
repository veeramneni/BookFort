import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/core/feature_flags.dart';
import 'package:bookfort/core/pii_tokenizer.dart';
import 'package:bookfort/data/sample_library.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/services/ai_service.dart';
import 'package:bookfort/services/narration_web_stub.dart'
    if (dart.library.js_interop) 'package:bookfort/services/narration_web_impl.dart'
    as web_audio;

final narrationServiceProvider = Provider<NarrationService>((ref) {
  final service = NarrationService(ref);
  if (AppEnv.remote) {
    ref.listen(activeKidProvider.select((child) => child?.id), (_, _) {
      service._clearCache();
    });
    ref.listen(authStateProvider, (previous, next) {
      final current = next.asData?.value;
      final prior = previous?.asData?.value;
      if (current?.event == AuthChangeEvent.signedOut ||
          (current != null &&
              prior != null &&
              current.session?.user.id != prior.session?.user.id)) {
        service._clearCache();
      }
    });
    ref.listen(libraryProvider, (previous, next) {
      if (previous == null) return;
      final available = next.map((book) => book.id).toSet();
      for (final book in previous) {
        if (!available.contains(book.id)) service._evictBook(book.id);
      }
    });
  }
  ref.onDispose(service._dispose);
  return service;
});

// The server supplies one fixed narration voice for this cache's lifetime.
typedef _AudioKey = ({
  String userId,
  String bookId,
  String pageId,
  String ageBand,
  String text,
  String scrubbedText,
});

/// Storyteller narration powered by Gemini TTS on Vertex AI (`page-narrate`
/// Edge Function), played through a native `AVAudioPlayer`/`AVSpeechSynthesizer`
/// MethodChannel on Apple platforms, `MediaPlayer`/`TextToSpeech` on Android,
/// and HTML5 Audio / Web Speech on web.
class NarrationService {
  NarrationService(this._ref) {
    if (!kIsWeb) {
      _activeHandlerOwner = this;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onPlaybackComplete' &&
            _activeHandlerOwner == this) {
          _playingBookId = null;
          _isPlaying.value = false;
        }
      });
    }
  }

  final Ref _ref;
  static const _channel = MethodChannel('app.bookfort/narration');
  static const _sampleBookId = 'sample-moon-dragon';
  static const _maxCacheBytes = 8 * 1024 * 1024;
  static NarrationService? _activeHandlerOwner;
  final _local = LocalCoach();
  final Map<_AudioKey, Uint8List> _audioCache = {};
  final ValueNotifier<bool> _isPlaying = ValueNotifier(false);
  int _cacheBytes = 0;
  int _playbackRequest = 0;
  String? _playingBookId;

  static final _uuidRe = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  /// True while narration audio or device speech is actively playing.
  ValueListenable<bool> get isPlaying => _isPlaying;

  /// True on platforms where playback is implemented (iOS, Android, macOS, and web).
  static bool get isPlaybackSupported =>
      kIsWeb ||
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.macOS;

  Future<void> stop() async {
    _playbackRequest++;
    _playingBookId = null;
    if (_isPlaying.value) {
      _isPlaying.value = false;
    }
    if (kIsWeb) {
      await web_audio.stopPlatformAudio();
      return;
    }
    if (!isPlaybackSupported) return;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (_) {}
  }

  void _clearCache() {
    _audioCache.clear();
    _cacheBytes = 0;
    unawaited(stop());
  }

  void _dispose() {
    _clearCache();
    if (_activeHandlerOwner == this) {
      _activeHandlerOwner = null;
      if (!kIsWeb) {
        _channel.setMethodCallHandler(null);
      }
    }
    _isPlaying.dispose();
  }

  void _evictBook(String bookId) {
    final keys = _audioCache.keys.where((key) => key.bookId == bookId).toList();
    for (final key in keys) {
      _cacheBytes -= _audioCache.remove(key)!.lengthInBytes;
    }
    if (_playingBookId == bookId) unawaited(stop());
  }

  void _rememberAudio(_AudioKey key, Uint8List bytes) {
    if (bytes.lengthInBytes > _maxCacheBytes) return;
    _cacheBytes -= _audioCache.remove(key)?.lengthInBytes ?? 0;
    while (_cacheBytes + bytes.lengthInBytes > _maxCacheBytes) {
      _cacheBytes -= _audioCache.remove(_audioCache.keys.first)!.lengthInBytes;
    }
    _audioCache[key] = bytes;
    _cacheBytes += bytes.lengthInBytes;
  }

  /// Checks playback support, runs privacy/moderation, and narrates the page.
  /// Returns a kid-friendly message if unsupported, blocked, or playback fails.
  Future<String?> speakPage({
    required String bookId,
    required String pageId,
    required String text,
    required AgeBand ageBand,
    List<String> nicknames = const [],
    String? moderationToken,
  }) async {
    if (!isPlaybackSupported) {
      return 'Read-aloud is currently available on iOS, Android, macOS, and web.';
    }

    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return 'Write a few words first to hear them read aloud!';
    }

    final stopping = stop();
    final request = _playbackRequest;
    _playingBookId = bookId;
    await stopping;
    if (request != _playbackRequest) return null;

    final check = _local.moderate(trimmed);
    if (!check.allowed) {
      _playingBookId = null;
      return check.reason ??
          'Let\'s make sure this page is story-safe before reading aloud!';
    }

    final isSampleBook = bookId == _sampleBookId;
    final bundledAsset = bundledSampleAudioAsset(
      bookId: bookId,
      pageId: pageId,
      text: trimmed,
    );
    if (bundledAsset != null) {
      Uint8List? assetBytes;
      try {
        final data = await rootBundle.load(bundledAsset);
        if (request != _playbackRequest) return null;
        final loaded = data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        );
        if (loaded.isNotEmpty) {
          assetBytes = loaded;
        }
      } catch (_) {
        // Fall through to cloud / on-device narration if asset is unavailable.
      }
      if (assetBytes != null) {
        return _play(
          trimmed,
          assetBytes,
          request,
          mimeType: 'audio/mp4',
          ext: '.m4a',
        );
      }
    }

    Uint8List? wavBytes;
    if (kUseLiveAi &&
        AppEnv.remote &&
        (_uuidRe.hasMatch(bookId) || isSampleBook)) {
      final client = _ref.read(supabaseClientProvider);
      final userId = client.auth.currentUser?.id;
      if (userId == null) {
        if (!isSampleBook) {
          _playingBookId = null;
          return 'Sign in again to listen to this story.';
        }
      } else {
        final scrubbedText = PiiTokenizer(nicknames).scrubNicknames(trimmed);
        final cacheKey = (
          userId: userId,
          bookId: bookId,
          pageId: pageId,
          ageBand: ageBand.code,
          text: trimmed,
          scrubbedText: scrubbedText,
        );
        wavBytes = _audioCache.remove(cacheKey);
        if (wavBytes != null) {
          _audioCache[cacheKey] = wavBytes;
          return _play(trimmed, wavBytes, request);
        }

        try {
          final res = await client.functions
              .invoke(
                'page-narrate',
                body: {
                  'book_id': bookId,
                  'page_id': pageId,
                  'text': scrubbedText,
                  'age_band': ageBand.code,
                  'moderation_token': ?moderationToken,
                },
              )
              .timeout(const Duration(seconds: 25));
          if (request != _playbackRequest) return null;
          final data = res.data as Map<String, dynamic>;
          final audio = data['audio_base64'];
          if (audio is String && audio.isNotEmpty) {
            wavBytes = base64Decode(audio);
            _rememberAudio(cacheKey, wavBytes);
          } else if (data['audio_unavailable'] != true) {
            if (!isSampleBook) {
              _playingBookId = null;
              return 'Could not start read-aloud right now. Please try again!';
            }
          }
        } on FunctionException catch (error) {
          if (request != _playbackRequest) return null;
          if (error.status == 401 || error.status == 403) {
            _evictBook(bookId);
            if (!isSampleBook) {
              return 'We could not confirm access to read this story aloud.';
            }
          } else {
            final details = error.details;
            if ((error.status == 422 || error.status == 429) &&
                details is Map &&
                details['error'] is String) {
              _playingBookId = null;
              return details['error'] as String;
            }
            if (!isSampleBook) {
              _playingBookId = null;
              return 'Could not start read-aloud right now. Please try again!';
            }
          }
        } catch (_) {
          if (request != _playbackRequest) return null;
          if (!isSampleBook) {
            _playingBookId = null;
            return 'Could not start read-aloud right now. Please try again!';
          }
        }
      }
    }

    return _play(trimmed, wavBytes, request);
  }

  Future<String?> _play(
    String text,
    Uint8List? audioBytes,
    int request, {
    String mimeType = 'audio/wav',
    String ext = '.wav',
  }) async {
    if (request != _playbackRequest) return null;

    if (kIsWeb) {
      void handleComplete() {
        if (request == _playbackRequest) {
          _playingBookId = null;
          _isPlaying.value = false;
        }
      }

      String? err;
      if (audioBytes != null) {
        err = await web_audio.playPlatformWav(
          audioBytes,
          mimeType: mimeType,
          onComplete: handleComplete,
        );
      } else {
        err = await web_audio.speakPlatformFallback(
          text,
          onComplete: handleComplete,
        );
      }
      if (request != _playbackRequest) return null;
      if (err == null) {
        _isPlaying.value = true;
      } else {
        _playingBookId = null;
        _isPlaying.value = false;
      }
      return err;
    }

    try {
      if (audioBytes != null) {
        try {
          await _channel.invokeMethod<void>('playWav', {
            'bytes': audioBytes,
            'ext': ext,
          });
        } on PlatformException {
          // If native audio decode/playback fails, try on-device speech before failing.
          await _channel.invokeMethod<void>('speakFallback', {'text': text});
        }
      } else {
        await _channel.invokeMethod<void>('speakFallback', {'text': text});
      }
      if (request == _playbackRequest) {
        _isPlaying.value = true;
      }
      return null;
    } on MissingPluginException {
      _playingBookId = null;
      _isPlaying.value = false;
      return 'Read-aloud is currently available on iOS, Android, macOS, and web.';
    } catch (_) {
      _playingBookId = null;
      _isPlaying.value = false;
      return 'Could not start read-aloud right now. Please try again!';
    }
  }
}
