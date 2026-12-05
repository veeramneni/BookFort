import 'dart:typed_data';

/// Platform player contract for narration audio on non-MethodChannel targets.
Future<String?> playPlatformWav(
  Uint8List wavBytes, {
  String mimeType = 'audio/wav',
  void Function()? onComplete,
}) async => 'Read-aloud is not supported on this platform yet.';

Future<String?> speakPlatformFallback(
  String text, {
  void Function()? onComplete,
}) async => 'Read-aloud is not supported on this platform yet.';

Future<void> stopPlatformAudio() async {}
