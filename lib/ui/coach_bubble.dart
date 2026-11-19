import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:storypals/app/theme.dart';
import 'package:storypals/data/models/book_models.dart';
import 'package:storypals/ui/components.dart';

/// "Hoot", the StoryPals writing coach. Asks questions, offers words,
/// and never writes the story.
class CoachBubble extends StatelessWidget {
  const CoachBubble({
    super.key,
    required this.suggestion,
    required this.onWord,
    required this.onClose,
    this.onMore,
    this.loading = false,
  });

  final HelperSuggestion? suggestion;
  final bool loading;
  final ValueChanged<String> onWord;
  final VoidCallback onClose;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Hoot(),
        const SizedBox(width: 10),
        Expanded(
          child: Container(
            padding: const EdgeInsets.fromLTRB(18, 14, 8, 16),
            decoration: BoxDecoration(
              color: SpColors.sunshineSoft,
              borderRadius: const BorderRadius.only(
                topRight: Radius.circular(SpRadii.lg),
                bottomLeft: Radius.circular(SpRadii.lg),
                bottomRight: Radius.circular(SpRadii.lg),
                topLeft: Radius.circular(6),
              ),
              border: Border.all(color: SpColors.sunshine.withValues(alpha: 0.5), width: 1.5),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text('Hoot asks…', style: t.titleSmall?.copyWith(color: const Color(0xFF9A6B00))),
                    ),
                    if (onMore != null && !loading)
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Different questions',
                        onPressed: onMore,
                        icon: const Icon(Icons.refresh_rounded, size: 20),
                      ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Close',
                      onPressed: onClose,
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
                if (loading || suggestion == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        for (var i = 0; i < 3; i++)
                          Container(
                            width: 8,
                            height: 8,
                            margin: const EdgeInsets.only(right: 6),
                            decoration: const BoxDecoration(
                              color: Color(0xFFCC9A1E),
                              shape: BoxShape.circle,
                            ),
                          )
                              .animate(onPlay: (c) => c.repeat(reverse: true), delay: (i * 140).ms)
                              .moveY(begin: 0, end: -5, duration: 380.ms),
                      ],
                    ),
                  )
                else ...[
                  for (final (i, q) in suggestion!.questions.indexed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6, right: 10),
                      child: Text('• $q', style: t.bodyLarge),
                    ).animate().fadeIn(delay: (i * 120).ms).slideX(begin: 0.05),
                  if (suggestion!.wordIdeas.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text('Tap a word to use it:', style: t.labelMedium?.copyWith(color: SpColors.inkSoft)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final w in suggestion!.wordIdeas)
                          Pressable(
                            onTap: () => onWord(w),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(color: SpColors.sunshine, width: 1.5),
                              ),
                              child: Text('+ $w', style: t.labelMedium),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ],
    ).animate().fadeIn(duration: 250.ms).slideY(begin: 0.08, curve: Curves.easeOut);
  }
}

class _Hoot extends StatelessWidget {
  const _Hoot();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 48,
      height: 48,
      alignment: Alignment.center,
      decoration: const BoxDecoration(color: SpColors.sunshine, shape: BoxShape.circle),
      child: const Text('🦉', style: TextStyle(fontSize: 26)),
    );
  }
}

/// One-shot celebratory confetti burst.
class ConfettiBurst extends StatefulWidget {
  const ConfettiBurst({super.key});

  @override
  State<ConfettiBurst> createState() => _ConfettiBurstState();
}

class _ConfettiBurstState extends State<ConfettiBurst> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2600),
  )..forward();
  late final List<_Bit> _bits = List.generate(70, (i) => _Bit(Random(i)));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, _) => CustomPaint(
          size: Size.infinite,
          painter: _ConfettiPainter(_bits, _c.value),
        ),
      ),
    );
  }
}

class _Bit {
  _Bit(Random r)
    : x = r.nextDouble(),
      speed = 0.6 + r.nextDouble() * 0.8,
      drift = (r.nextDouble() - 0.5) * 0.3,
      spin = r.nextDouble() * 6,
      size = 6 + r.nextDouble() * 8,
      color = SpColors.authorPalette[r.nextInt(SpColors.authorPalette.length)];
  final double x, speed, drift, spin, size;
  final Color color;
}

class _ConfettiPainter extends CustomPainter {
  _ConfettiPainter(this.bits, this.t);
  final List<_Bit> bits;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    for (final b in bits) {
      final y = -40 + (size.height + 80) * t * b.speed;
      final x = size.width * (b.x + b.drift * t);
      final paint = Paint()..color = b.color.withValues(alpha: (1 - t).clamp(0, 1));
      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(b.spin * t * 6);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset.zero, width: b.size, height: b.size * 0.55),
          const Radius.circular(2),
        ),
        paint,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _ConfettiPainter old) => old.t != t;
}
