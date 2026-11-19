import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:storypals/app/theme.dart';
import 'package:storypals/ui/components.dart';

/// Tap-to-talk microphone. Uses on-device recognition where available;
/// audio is never stored (COPPA voice exception).
class VoiceButton extends StatefulWidget {
  const VoiceButton({
    super.key,
    required this.onText,
    this.size = 52,
    this.label,
  });

  final ValueChanged<String> onText;
  final double size;
  final String? label;

  @override
  State<VoiceButton> createState() => _VoiceButtonState();
}

class _VoiceButtonState extends State<VoiceButton> {
  static final SpeechToText _speech = SpeechToText();
  static bool _initialized = false;
  bool _listening = false;
  String _partial = '';

  @override
  void dispose() {
    if (_listening) _speech.stop();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_listening) {
      await _speech.stop();
      return;
    }
    try {
      if (!_initialized) {
        _initialized = await _speech.initialize(
          onStatus: (s) {
            if ((s == 'done' || s == 'notListening') && mounted) {
              setState(() => _listening = false);
            }
          },
          onError: (_) {
            if (mounted) setState(() => _listening = false);
          },
        );
      }
      if (!_initialized) {
        if (mounted) {
          showSpToast(
            context,
            'Talking isn\'t available here. Try typing instead!',
            icon: Icons.mic_off_rounded,
          );
        }
        return;
      }
      setState(() {
        _listening = true;
        _partial = '';
      });
      await _speech.listen(
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
        ),
        onResult: (r) {
          if (!mounted) return;
          setState(() => _partial = r.recognizedWords);
          if (r.finalResult && r.recognizedWords.trim().isNotEmpty) {
            widget.onText(_capitalize(r.recognizedWords.trim()));
          }
        },
      );
    } catch (_) {
      if (mounted) {
        setState(() => _listening = false);
        showSpToast(context, 'The microphone is busy. Try typing instead!');
      }
    }
  }

  String _capitalize(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  @override
  Widget build(BuildContext context) {
    final color = _listening ? SpColors.coral : SpColors.grape;
    final button = Pressable(
      onTap: _toggle,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (_listening)
            Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: SpColors.coral.withValues(alpha: 0.25),
              ),
            )
                .animate(onPlay: (c) => c.repeat())
                .scaleXY(begin: 1, end: 1.5, duration: 900.ms)
                .fadeOut(duration: 900.ms),
          Container(
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color,
              boxShadow: [
                BoxShadow(
                  color: color.withValues(alpha: 0.35),
                  blurRadius: 14,
                  offset: const Offset(0, 6),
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
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(message: _listening ? 'Stop' : 'Tap and talk', child: button),
        if (widget.label != null || _listening) ...[
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 220),
            child: Text(
              _listening
                  ? (_partial.isEmpty ? 'Listening…' : _partial)
                  : widget.label!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: _listening ? SpColors.coral : SpColors.inkSoft,
              ),
            ),
          ),
        ],
      ],
    );
  }
}
