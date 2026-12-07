import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/ui/components.dart';

/// Tap-to-talk microphone. Strictly enforces on-device recognition (`onDevice: true`);
/// audio never leaves the device and is never stored (COPPA voice exception).
///
/// When [controller] is supplied, spoken words stream live directly into the
/// text field as the child talks, and [onChanged] is called with the full
/// updated text on every partial and final update.
class VoiceButton extends StatefulWidget {
  const VoiceButton({
    super.key,
    this.controller,
    this.onChanged,
    this.onText,
    this.size = 52,
    this.label,
    this.enabled = true,
  }) : assert(
         controller != null || onText != null,
         'Provide either controller or onText to VoiceButton',
       );

  /// Target text field controller for live in-field dictation.
  final TextEditingController? controller;

  /// Called with the full text in [controller] whenever dictation updates it.
  final ValueChanged<String>? onChanged;

  /// Legacy callback receiving only the newly dictated phrase when [controller]
  /// is not provided.
  final ValueChanged<String>? onText;

  final double size;
  final String? label;
  final bool enabled;

  static const _speechPrivacyChannel = MethodChannel(
    'app.bookfort/speech_privacy',
  );

  /// Test hook for overriding the native on-device speech availability check.
  @visibleForTesting
  static Future<bool> Function({String? localeId})?
  onDeviceAvailabilityCheckForTest;

  /// Fails closed unless the platform guarantees strictly on-device speech
  /// recognition (Android API 31+ `SpeechRecognizer.isOnDeviceRecognitionAvailable`
  /// or iOS 13+ `SFSpeechRecognizer.supportsOnDeviceRecognition`). This ensures
  /// `speech_to_text` on Android never falls back to a cloud recognizer.
  @visibleForTesting
  static Future<bool> checkOnDeviceRecognitionAvailable({
    String? localeId,
    bool? isWebOverride,
    TargetPlatform? platformOverride,
  }) async {
    final isWeb = isWebOverride ?? kIsWeb;
    if (isWeb) return false;

    final override = onDeviceAvailabilityCheckForTest;
    if (override != null) {
      try {
        return await override(localeId: localeId);
      } catch (_) {
        return false;
      }
    }

    final platform = platformOverride ?? defaultTargetPlatform;
    if (platform != TargetPlatform.android && platform != TargetPlatform.iOS) {
      return false;
    }

    try {
      final supported = await _speechPrivacyChannel.invokeMethod<bool>(
        'isOnDeviceRecognitionAvailable',
        {'localeId': ?localeId},
      );
      return supported == true;
    } catch (_) {
      // Fail closed so child voice audio is never routed to a cloud recognizer.
      return false;
    }
  }

  /// Builds speech-to-text options that strictly require on-device recognition
  /// so child voice audio never leaves the device.
  @visibleForTesting
  static SpeechListenOptions buildListenOptions({String? localeId}) =>
      SpeechListenOptions(
        localeId: localeId,
        listenFor: const Duration(seconds: 60),
        pauseFor: const Duration(seconds: 4),
        partialResults: true,
        onDevice: true,
        cancelOnError: false,
        autoPunctuation: true,
        listenMode: ListenMode.dictation,
      );

  /// Combines an existing [baseText] with a newly spoken [phrase], capitalizing
  /// the first letter of the spoken phrase when starting a new sentence.
  static String combineDictation(String baseText, String phrase) {
    final cleanPhrase = phrase.trim();
    if (cleanPhrase.isEmpty) return baseText;
    final cleanBase = baseText.trimRight();
    final shouldCap =
        cleanBase.isEmpty || RegExp(r'[.!?]\s*$').hasMatch(cleanBase);
    final formatted = shouldCap
        ? cleanPhrase[0].toUpperCase() + cleanPhrase.substring(1)
        : cleanPhrase;
    return cleanBase.isEmpty ? formatted : '$cleanBase $formatted';
  }

  @override
  State<VoiceButton> createState() => _VoiceButtonState();
}

class _VoiceButtonState extends State<VoiceButton> {
  static final SpeechToText _speech = SpeechToText();
  static const _narrationChannel = MethodChannel('app.bookfort/narration');
  static bool _initialized = false;
  static String? _resolvedLocaleId;
  // Route plugin-level / native channel callbacks to whichever VoiceButton
  // instance is currently listening (instead of trapping the first screen's closure).
  static void Function(String status)? _activeStatusHandler;
  static void Function(String errorMsg)? _activeErrorHandler;
  static void Function(String words, bool finalResult)? _activeResultHandler;
  static void Function(double level)? _activeSoundLevelHandler;
  static bool _nativeChannelHandlerRegistered = false;
  static int _globalSession = 0;

  bool _listening = false;
  bool _starting = false;
  bool _committed = false;
  bool _usingNativeAndroidChannel = false;
  int _mySession = 0;
  String _baseText = '';
  String _lastTranscript = '';
  String? _lastErrorMsg;
  double _soundLevel = 0;
  Timer? _fallbackCommitTimer;

  static void _ensureNativeChannelHandler() {
    if (_nativeChannelHandlerRegistered) return;
    _nativeChannelHandlerRegistered = true;
    VoiceButton._speechPrivacyChannel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onStatus':
          final status = call.arguments as String?;
          if (status != null) _activeStatusHandler?.call(status);
        case 'onError':
          final err = call.arguments as String?;
          if (err != null) _activeErrorHandler?.call(err);
        case 'onResult':
          final args = call.arguments as Map?;
          final words = (args?['words'] as String?) ?? '';
          final isFinal = args?['finalResult'] == true;
          _activeResultHandler?.call(words, isFinal);
        case 'onSoundLevel':
          final level = (call.arguments as num?)?.toDouble();
          if (level != null) _activeSoundLevelHandler?.call(level);
      }
    });
  }

  bool get _isAndroidNativeMode =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void dispose() {
    _fallbackCommitTimer?.cancel();
    if (_listening || _starting) {
      _clearGlobalHandlersIfMine();
      if (_usingNativeAndroidChannel) {
        VoiceButton._speechPrivacyChannel
            .invokeMethod<void>('cancelOnDeviceListening')
            .catchError((_) {});
      } else {
        _speech.stop();
      }
    }
    super.dispose();
  }

  void _clearGlobalHandlersIfMine() {
    if (_mySession == _globalSession) {
      _activeStatusHandler = null;
      _activeErrorHandler = null;
      _activeResultHandler = null;
      _activeSoundLevelHandler = null;
    }
  }

  /// Streams live partial or final words directly into [widget.controller]
  /// (when provided) so the child sees their words appear right in the story
  /// box instead of under the Speak button.
  void _applyLiveTranscript(String rawWords) {
    final trimmed = rawWords.trim();
    if (trimmed.isEmpty) return;
    _lastTranscript = trimmed;

    final controller = widget.controller;
    if (controller == null) return;

    final combined = VoiceButton.combineDictation(_baseText, trimmed);
    if (controller.text != combined) {
      controller.value = TextEditingValue(
        text: combined,
        selection: TextSelection.collapsed(offset: combined.length),
      );
      widget.onChanged?.call(combined);
    }
  }

  /// Finalizes the spoken transcript exactly once. Ignores empty payloads so a
  /// trailing empty `finalResult` from iOS `stop()` never cancels a valid
  /// fallback commit or erases words already spoken.
  void _commitFinal(String words) {
    final trimmed = words.trim();
    if (trimmed.isEmpty) return;
    _fallbackCommitTimer?.cancel();
    _fallbackCommitTimer = null;
    if (_committed) return;
    _committed = true;

    if (widget.controller != null) {
      _applyLiveTranscript(trimmed);
    } else {
      final formatted = trimmed[0].toUpperCase() + trimmed.substring(1);
      widget.onText?.call(formatted);
    }
  }

  /// Ends listening visually right away, but waits briefly (400ms) before
  /// finalizing `_lastTranscript` so a platform `finalResult` delivered right
  /// after `notListening` / `stop()` always wins.
  void _scheduleFallbackCommit(String fallbackWords) {
    final trimmed = fallbackWords.trim();
    if (_committed || trimmed.isEmpty) return;
    _fallbackCommitTimer?.cancel();
    _fallbackCommitTimer = Timer(const Duration(milliseconds: 400), () {
      if (!mounted) return;
      _commitFinal(trimmed);
    });
  }

  void _endListeningUi({required bool schedulePartialFallback}) {
    final bestSoFar = _lastTranscript;
    if (mounted && (_listening || _soundLevel != 0)) {
      setState(() {
        _listening = false;
        _soundLevel = 0;
      });
    }
    if (schedulePartialFallback && bestSoFar.isNotEmpty) {
      _scheduleFallbackCommit(bestSoFar);
    }
  }

  String _friendlyError(String errorMsg) {
    final lower = errorMsg.toLowerCase();
    if (lower.contains('permission') || lower.contains('disabled')) {
      return 'Enable Microphone & Speech Recognition for BookFort in device Settings, then try again.';
    }
    if (lower.contains('on_device') ||
        lower.contains('ondevice') ||
        lower.contains('assets_not_installed') ||
        lower.contains('language_unavailable')) {
      return 'On-device speech recognition isn\'t ready on this device yet. Enable Dictation in device Settings or type your story!';
    }
    if (lower.contains('network')) {
      return 'BookFort only uses on-device dictation to keep voices private. Enable offline Dictation in device Settings or type your story!';
    }
    return 'Couldn\'t start on-device listening ($errorMsg). Try tapping Speak again or typing!';
  }

  Future<void> _toggle() async {
    if (!widget.enabled) return;
    HapticFeedback.selectionClick();
    if (_starting) return;

    if (kIsWeb) {
      if (mounted) {
        showSpToast(
          context,
          'On-device voice dictation is available on iOS and Android. Type your story here on the web!',
          icon: Icons.mic_off_rounded,
        );
      }
      return;
    }

    if (_listening) {
      final bestSoFar = _lastTranscript;
      final wasNativeAndroid = _usingNativeAndroidChannel;
      _clearGlobalHandlersIfMine();
      if (mounted) {
        setState(() {
          _listening = false;
          _soundLevel = 0;
        });
      }
      _scheduleFallbackCommit(bestSoFar);
      try {
        if (wasNativeAndroid) {
          await VoiceButton._speechPrivacyChannel.invokeMethod<void>(
            'stopOnDeviceListening',
          );
        } else {
          await _speech.stop();
          if (_speech.isListening) {
            await _speech.cancel();
          }
        }
      } catch (_) {}
      return;
    }

    _starting = true;
    try {
      if (_isAndroidNativeMode) {
        await _startAndroidStrictOnDeviceListening();
        return;
      }

      // Strictly verify native on-device speech recognition BEFORE invoking
      // speech_to_text on iOS.
      final onDeviceSupported =
          await VoiceButton.checkOnDeviceRecognitionAvailable(
            localeId: _resolvedLocaleId,
          );
      if (!onDeviceSupported) {
        if (mounted) {
          showSpToast(
            context,
            'On-device voice dictation isn\'t available on this device. You can type your story instead!',
            icon: Icons.mic_off_rounded,
          );
        }
        return;
      }
      // Stop any active narration playback on Apple devices before opening the
      // microphone so iOS AVAudioSession switches cleanly.
      if (!kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.iOS ||
              defaultTargetPlatform == TargetPlatform.macOS)) {
        try {
          await _narrationChannel.invokeMethod<void>('stop');
        } catch (_) {}
      }

      // Stop any previous session BEFORE registering our new handlers so a
      // trailing `notListening` event from the old session cannot cancel this one.
      if (_speech.isListening) {
        _activeStatusHandler = null;
        _activeErrorHandler = null;
        await _speech.stop();
      }

      if (!_initialized) {
        _initialized = await _speech.initialize(
          options: [SpeechToText.androidNoBluetooth],
          onStatus: (s) => _activeStatusHandler?.call(s),
          onError: (e) => _activeErrorHandler?.call(e.errorMsg),
        );
      }
      final hasPerm = _initialized && await _speech.hasPermission;
      if (!_initialized || !hasPerm) {
        // Allow retrying initialization next tap in case the user flips Settings.
        _initialized = false;
        if (mounted) {
          showSpToast(
            context,
            'Please turn on Microphone & Speech Recognition for BookFort in iPad Settings.',
            icon: Icons.mic_off_rounded,
          );
        }
        return;
      }

      if (_resolvedLocaleId == null) {
        try {
          final sys = await _speech.systemLocale();
          _resolvedLocaleId = sys?.localeId;
        } catch (_) {}
      }

      _usingNativeAndroidChannel = false;
      final session = ++_globalSession;
      _mySession = session;
      _fallbackCommitTimer?.cancel();
      _committed = false;
      _lastTranscript = '';
      _lastErrorMsg = null;
      _soundLevel = 0;
      _baseText = widget.controller?.text.trimRight() ?? '';

      var sawListeningStatus = false;
      var startupFailed = false;

      // Register handlers BEFORE calling listen() so startup errors or early
      // status transitions are always captured cleanly.
      _activeStatusHandler = (s) {
        if (!mounted || _mySession != session) return;
        if (s == 'listening') {
          sawListeningStatus = true;
          if (!_listening) setState(() => _listening = true);
          return;
        }
        if (s == 'done' || s == 'notListening' || s == 'doneNoResult') {
          if (_starting && !sawListeningStatus) {
            startupFailed = true;
          }
          _endListeningUi(schedulePartialFallback: true);
        }
      };
      _activeErrorHandler = (errorMsg) {
        if (!mounted || _mySession != session) return;
        _lastErrorMsg = errorMsg;
        if (_starting) startupFailed = true;
        final hadWords = _lastTranscript.trim().isNotEmpty;
        _endListeningUi(schedulePartialFallback: true);
        if (!hadWords &&
            errorMsg != 'error_no_match' &&
            errorMsg != 'error_speech_timeout') {
          showSpToast(
            context,
            _friendlyError(errorMsg),
            icon: Icons.mic_off_rounded,
          );
        }
      };

      await _speech.listen(
        onSoundLevelChange: (level) {
          if (!mounted || _mySession != session || !_listening) return;
          // iOS reports dB roughly in [-50, 0]; normalize to [0, 1] for subtle pulse.
          final norm = ((level + 45) / 45).clamp(0.0, 1.0);
          if ((norm - _soundLevel).abs() > 0.08) {
            setState(() => _soundLevel = norm);
          }
        },
        listenOptions: VoiceButton.buildListenOptions(
          localeId: _resolvedLocaleId,
        ),
        onResult: (r) {
          if (!mounted || _mySession != session) return;
          final spoken = r.recognizedWords.trim();
          if (spoken.isNotEmpty) {
            _applyLiveTranscript(spoken);
          }
          if (r.finalResult) {
            final best = spoken.isNotEmpty ? spoken : _lastTranscript;
            if (best.isNotEmpty) {
              _commitFinal(best);
            }
            _endListeningUi(schedulePartialFallback: false);
          }
        },
      );

      if (!mounted || _mySession != session) return;

      // Verify the recognizer actually started; never leave the UI stuck on
      // "Listening…" if iOS rejected the session.
      final actuallyListening =
          !startupFailed && (_speech.isListening || sawListeningStatus);
      if (actuallyListening) {
        if (!_listening) setState(() => _listening = true);
      } else {
        _clearGlobalHandlersIfMine();
        if (_listening) setState(() => _listening = false);
        if (_lastErrorMsg == null) {
          showSpToast(
            context,
            'Microphone didn\'t start. Tap Speak again or check iPad Settings → BookFort.',
            icon: Icons.mic_off_rounded,
          );
        }
      }
    } catch (e) {
      _clearGlobalHandlersIfMine();
      _fallbackCommitTimer?.cancel();
      if (mounted) {
        setState(() {
          _listening = false;
          _soundLevel = 0;
        });
        showSpToast(
          context,
          'The microphone is busy. Try tapping Speak again or typing!',
          icon: Icons.mic_off_rounded,
        );
      }
    } finally {
      _starting = false;
    }
  }

  /// Starts speech dictation on Android strictly through BookFort's native
  /// `SpeechRecognizer.createOnDeviceSpeechRecognizer` channel, bypassing
  /// `speech_to_text`'s default-recognizer fallback completely.
  Future<void> _startAndroidStrictOnDeviceListening() async {
    final testCheck = VoiceButton.onDeviceAvailabilityCheckForTest;
    if (testCheck != null) {
      final allowed = await VoiceButton.checkOnDeviceRecognitionAvailable(
        localeId: _resolvedLocaleId,
      );
      if (!allowed) {
        if (mounted) {
          showSpToast(
            context,
            'On-device voice dictation isn\'t available on this device. You can type your story instead!',
            icon: Icons.mic_off_rounded,
          );
        }
        return;
      }
    }

    _ensureNativeChannelHandler();
    _usingNativeAndroidChannel = true;

    final session = ++_globalSession;
    _mySession = session;
    _fallbackCommitTimer?.cancel();
    _committed = false;
    _lastTranscript = '';
    _lastErrorMsg = null;
    _soundLevel = 0;
    _baseText = widget.controller?.text.trimRight() ?? '';

    _activeStatusHandler = (s) {
      if (!mounted || _mySession != session) return;
      if (s == 'listening') {
        if (!_listening) setState(() => _listening = true);
        return;
      }
      if (s == 'done' || s == 'notListening' || s == 'doneNoResult') {
        _endListeningUi(schedulePartialFallback: true);
      }
    };
    _activeErrorHandler = (errorMsg) {
      if (!mounted || _mySession != session) return;
      _lastErrorMsg = errorMsg;
      final hadWords = _lastTranscript.trim().isNotEmpty;
      _endListeningUi(schedulePartialFallback: true);
      if (!hadWords &&
          errorMsg != 'error_no_match' &&
          errorMsg != 'error_speech_timeout') {
        showSpToast(
          context,
          _friendlyError(errorMsg),
          icon: Icons.mic_off_rounded,
        );
      }
    };
    _activeSoundLevelHandler = (level) {
      if (!mounted || _mySession != session || !_listening) return;
      // Android RMS dB is roughly in [-2, 10]; normalize to [0, 1].
      final norm = ((level + 2) / 12).clamp(0.0, 1.0);
      if ((norm - _soundLevel).abs() > 0.08) {
        setState(() => _soundLevel = norm);
      }
    };
    _activeResultHandler = (words, finalResult) {
      if (!mounted || _mySession != session) return;
      final spoken = words.trim();
      if (spoken.isNotEmpty) {
        _applyLiveTranscript(spoken);
      }
      if (finalResult) {
        final best = spoken.isNotEmpty ? spoken : _lastTranscript;
        if (best.isNotEmpty) {
          _commitFinal(best);
        }
        _endListeningUi(schedulePartialFallback: false);
      }
    };

    try {
      final started = await VoiceButton._speechPrivacyChannel
          .invokeMethod<bool>('startOnDeviceListening', {
            'localeId': ?_resolvedLocaleId,
            'pauseForMs': 4000,
          });
      if (!mounted || _mySession != session) return;
      if (started == true) {
        if (!_listening) setState(() => _listening = true);
      } else {
        _clearGlobalHandlersIfMine();
        if (_listening) setState(() => _listening = false);
        showSpToast(
          context,
          'On-device voice dictation isn\'t available on this device. You can type your story instead!',
          icon: Icons.mic_off_rounded,
        );
      }
    } on PlatformException catch (e) {
      _clearGlobalHandlersIfMine();
      _fallbackCommitTimer?.cancel();
      if (!mounted) return;
      setState(() {
        _listening = false;
        _soundLevel = 0;
      });
      final msg = switch (e.code) {
        'on_device_unavailable' =>
          'On-device voice dictation isn\'t available on this device. You can type your story instead!',
        'permission_denied' =>
          'Enable Microphone permission for BookFort in device Settings, then try again.',
        _ => _friendlyError(e.code),
      };
      showSpToast(context, msg, icon: Icons.mic_off_rounded);
    } catch (_) {
      _clearGlobalHandlersIfMine();
      _fallbackCommitTimer?.cancel();
      if (!mounted) return;
      setState(() {
        _listening = false;
        _soundLevel = 0;
      });
      showSpToast(
        context,
        'On-device voice dictation isn\'t available on this device. You can type your story instead!',
        icon: Icons.mic_off_rounded,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = _listening ? SpColors.coral : SpColors.grape;
    final haloSize = widget.size + (_listening ? 12 + (_soundLevel * 12) : 0);

    // Entire column (circle + label) is one generous Material tap target with
    // IgnorePointer on the decorative halo so stopping works on the first tap
    // anywhere on the button or its "Stop" label.
    return Semantics(
      button: true,
      enabled: widget.enabled,
      label: _listening ? 'Stop listening' : (widget.label ?? 'Speak'),
      child: Opacity(
        opacity: widget.enabled ? 1.0 : 0.45,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: widget.enabled ? _toggle : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: widget.size + 14,
                  height: widget.size + 14,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      if (_listening)
                        IgnorePointer(
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 120),
                            width: haloSize,
                            height: haloSize,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: SpColors.coral.withValues(alpha: 0.24),
                            ),
                          ),
                        ),
                      Container(
                        width: widget.size,
                        height: widget.size,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: color,
                          boxShadow: [
                            BoxShadow(
                              color: color.withValues(alpha: 0.35),
                              blurRadius: 12,
                              offset: const Offset(0, 5),
                            ),
                          ],
                        ),
                        child: Icon(
                          _listening ? Icons.stop_rounded : Icons.mic_rounded,
                          color: Colors.white,
                          size: widget.size * 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.label != null || _listening) ...[
                  const SizedBox(height: 2),
                  Text(
                    _listening ? 'Stop' : widget.label!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: _listening ? SpColors.coral : SpColors.inkSoft,
                      fontWeight: _listening
                          ? FontWeight.w800
                          : FontWeight.w700,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }
}
