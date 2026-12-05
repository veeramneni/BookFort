import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

@JS('Audio')
extension type _JsAudio._(JSObject _) implements JSObject {
  external factory _JsAudio([String src]);
  external JSPromise<JSAny?> play();
  external void pause();
  external set currentTime(num value);
  external set onended(JSFunction? handler);
  external set onerror(JSFunction? handler);
}

@JS('window.speechSynthesis')
external _JsSpeechSynthesis? get _speechSynthesis;

extension type _JsSpeechSynthesis._(JSObject _) implements JSObject {
  external void cancel();
  external void speak(_JsSpeechUtterance utterance);
}

@JS('SpeechSynthesisUtterance')
extension type _JsSpeechUtterance._(JSObject _) implements JSObject {
  external factory _JsSpeechUtterance(String text);
  external set rate(num value);
  external set onend(JSFunction? handler);
  external set onerror(JSFunction? handler);
}

_JsAudio? _activeAudio;

Future<String?> playPlatformWav(
  Uint8List wavBytes, {
  String mimeType = 'audio/wav',
  void Function()? onComplete,
}) async {
  await stopPlatformAudio();
  try {
    final dataUri = 'data:$mimeType;base64,${base64Encode(wavBytes)}';
    final audio = _JsAudio(dataUri);
    var notified = false;
    void finish() {
      if (notified) return;
      notified = true;
      if (identical(_activeAudio, audio)) {
        _activeAudio = null;
      }
      onComplete?.call();
    }

    audio.onended = finish.toJS;
    audio.onerror = finish.toJS;
    _activeAudio = audio;
    await audio.play().toDart;
    return null;
  } catch (_) {
    _activeAudio = null;
    return 'Browser blocked audio playback. Tap the speaker button again to listen!';
  }
}

Future<String?> speakPlatformFallback(
  String text, {
  void Function()? onComplete,
}) async {
  await stopPlatformAudio();
  final synth = _speechSynthesis;
  if (synth == null) {
    return 'Read-aloud is not supported in this browser.';
  }
  try {
    final utterance = _JsSpeechUtterance(text)..rate = 0.95;
    var notified = false;
    void finish() {
      if (notified) return;
      notified = true;
      onComplete?.call();
    }

    utterance.onend = finish.toJS;
    utterance.onerror = finish.toJS;
    synth.speak(utterance);
    return null;
  } catch (_) {
    return 'Could not start read-aloud in this browser.';
  }
}

Future<void> stopPlatformAudio() async {
  try {
    _activeAudio?.pause();
    _activeAudio?.currentTime = 0;
  } catch (_) {}
  _activeAudio = null;
  try {
    _speechSynthesis?.cancel();
  } catch (_) {}
}
