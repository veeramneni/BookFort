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

typedef _CloudAudioResult = ({
  Uint8List? bytes,
  bool audioUnavailable,
  String? errorMessage,
  bool accessDenied,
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

  /// Optional test hook overriding cloud `page-narrate` invocation without
  /// requiring a live Supabase project.
  @visibleForTesting
  static Future<Map<String, dynamic>> Function(Map<String, dynamic> body)?
  cloudNarrateInvokerForTest;

  final Ref _ref;
  static const _channel = MethodChannel('app.bookfort/narration');
  static const _sampleBookId = 'sample-moon-dragon';
  static const _maxCacheBytes = 8 * 1024 * 1024;
  static NarrationService? _activeHandlerOwner;
  final _local = LocalCoach();
  final Map<_AudioKey, Uint8List> _audioCache = {};
  final Map<_AudioKey, Future<_CloudAudioResult>> _inFlightAudioFetches = {};
  final ValueNotifier<bool> _isPlaying = ValueNotifier(false);
  int _cacheEpoch = 0;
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
    _cacheEpoch++;
    _audioCache.clear();
    _inFlightAudioFetches.clear();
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
    _inFlightAudioFetches.removeWhere((key, _) => key.bookId == bookId);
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

  bool _canUseCloudNarration(String bookId, bool isSampleBook) {
    if (cloudNarrateInvokerForTest != null) {
      return _uuidRe.hasMatch(bookId) || isSampleBook;
    }
    return kUseLiveAi &&
        AppEnv.remote &&
        (_uuidRe.hasMatch(bookId) || isSampleBook);
  }

  String? _cloudUserId() {
    if (cloudNarrateInvokerForTest != null) return 'test-user';
    return _ref.read(supabaseClientProvider).auth.currentUser?.id;
  }

  /// Shares one in-flight cloud TTS fetch per [_AudioKey] across both
  /// `prefetchPage` and `speakPage`, preventing duplicate Edge Function calls.
  Future<_CloudAudioResult> _fetchOrJoinCloudAudio({
    required _AudioKey cacheKey,
    required bool isSampleBook,
    String? moderationToken,
  }) {
    final cached = _audioCache.remove(cacheKey);
    if (cached != null) {
      _audioCache[cacheKey] = cached;
      return Future.value((
        bytes: cached,
        audioUnavailable: false,
        errorMessage: null,
        accessDenied: false,
      ));
    }

    final existing = _inFlightAudioFetches[cacheKey];
    if (existing != null) return existing;

    final epoch = _cacheEpoch;
    final body = <String, dynamic>{
      'book_id': cacheKey.bookId,
      'page_id': cacheKey.pageId,
      'text': cacheKey.scrubbedText,
      'age_band': cacheKey.ageBand,
      'moderation_token': ?moderationToken,
    };

    late final Future<_CloudAudioResult> pending;
    pending = () async {
      try {
        final Map<String, dynamic> data;
        final testInvoker = cloudNarrateInvokerForTest;
        if (testInvoker != null) {
          data = await testInvoker(body);
        } else {
          final client = _ref.read(supabaseClientProvider);
          final res = await client.functions
              .invoke('page-narrate', body: body)
              .timeout(const Duration(seconds: 25));
          data = res.data as Map<String, dynamic>;
        }
        final audio = data['audio_base64'];
        if (audio is String && audio.isNotEmpty) {
          final bytes = base64Decode(audio);
          if (epoch == _cacheEpoch &&
              identical(_inFlightAudioFetches[cacheKey], pending)) {
            _rememberAudio(cacheKey, bytes);
          }
          return (
            bytes: bytes,
            audioUnavailable: false,
            errorMessage: null,
            accessDenied: false,
          );
        }
        if (data['audio_unavailable'] == true) {
          return (
            bytes: null,
            audioUnavailable: true,
            errorMessage: null,
            accessDenied: false,
          );
        }
        return (
          bytes: null,
          audioUnavailable: false,
          errorMessage: isSampleBook
              ? null
              : 'Could not start read-aloud right now. Please try again!',
          accessDenied: false,
        );
      } on FunctionException catch (error) {
        if (error.status == 401 || error.status == 403) {
          return (
            bytes: null,
            audioUnavailable: false,
            errorMessage: isSampleBook
                ? null
                : 'We could not confirm access to read this story aloud.',
            accessDenied: true,
          );
        }
        final details = error.details;
        if ((error.status == 422 || error.status == 429) &&
            details is Map &&
            details['error'] is String) {
          return (
            bytes: null,
            audioUnavailable: false,
            errorMessage: details['error'] as String,
            accessDenied: false,
          );
        }
        return (
          bytes: null,
          audioUnavailable: false,
          errorMessage: isSampleBook
              ? null
              : 'Could not start read-aloud right now. Please try again!',
          accessDenied: false,
        );
      } catch (_) {
        return (
          bytes: null,
          audioUnavailable: false,
          errorMessage: isSampleBook
              ? null
              : 'Could not start read-aloud right now. Please try again!',
          accessDenied: false,
        );
      } finally {
        if (identical(_inFlightAudioFetches[cacheKey], pending)) {
          _inFlightAudioFetches.remove(cacheKey);
        }
      }
    }();

    _inFlightAudioFetches[cacheKey] = pending;
    return pending;
  }

  /// Quietly warms the in-memory audio cache for an upcoming page so turning
  /// to it in auto-read mode starts playback immediately. Never throws or
  /// interrupts active narration.
  Future<void> prefetchPage({
    required String bookId,
    required String pageId,
    required String text,
    required AgeBand ageBand,
    List<String> nicknames = const [],
    String? moderationToken,
  }) async {
    if (!isPlaybackSupported) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    if (!_local.moderate(trimmed).allowed) return;

    final isSampleBook = bookId == _sampleBookId;
    if (bundledSampleAudioAsset(
          bookId: bookId,
          pageId: pageId,
          text: trimmed,
        ) !=
        null) {
      // Bundled sample assets load locally in milliseconds; no prefetch needed.
      return;
    }

    if (!_canUseCloudNarration(bookId, isSampleBook)) return;
    final userId = _cloudUserId();
    if (userId == null) return;

    final scrubbedText = PiiTokenizer(nicknames).scrubNicknames(trimmed);
    final cacheKey = (
      userId: userId,
      bookId: bookId,
      pageId: pageId,
      ageBand: ageBand.code,
      text: trimmed,
      scrubbedText: scrubbedText,
    );
    await _fetchOrJoinCloudAudio(
      cacheKey: cacheKey,
      isSampleBook: isSampleBook,
      moderationToken: moderationToken,
    );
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
      if (request == _playbackRequest) _playingBookId = null;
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
    if (_canUseCloudNarration(bookId, isSampleBook)) {
      final userId = _cloudUserId();
      if (userId == null) {
        if (!isSampleBook) {
          if (request == _playbackRequest) _playingBookId = null;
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
        final result = await _fetchOrJoinCloudAudio(
          cacheKey: cacheKey,
          isSampleBook: isSampleBook,
          moderationToken: moderationToken,
        );
        if (request != _playbackRequest) return null;
        if (result.accessDenied) {
          _evictBook(bookId);
        }
        if (result.bytes != null) {
          wavBytes = result.bytes;
        } else if (result.errorMessage != null) {
          _playingBookId = null;
          return result.errorMessage;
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
          // Do not start fallback speech if this request was canceled while
          // playWav was pending.
          if (request != _playbackRequest) return null;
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
      if (request != _playbackRequest) return null;
      _playingBookId = null;
      _isPlaying.value = false;
      return 'Read-aloud is currently available on iOS, Android, macOS, and web.';
    } catch (_) {
      if (request != _playbackRequest) return null;
      _playingBookId = null;
      _isPlaying.value = false;
      return 'Could not start read-aloud right now. Please try again!';
    }
  }
}
