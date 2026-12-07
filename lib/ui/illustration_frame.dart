import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/ui/components.dart';

/// Square 8×8" page art with three states: painted, painting, and
/// "sketch" (not painted yet / offline).
class IllustrationFrame extends StatelessWidget {
  const IllustrationFrame({
    super.key,
    required this.style,
    this.imageRef,
    this.imagePath,
    this.bookId,
    this.painting = false,
    this.characters = const [],
    this.emptyHint = 'Write your page, then tap Paint!',
    this.radius = SpRadii.lg,
    this.onReport,
  });

  final ArtStylePreset style;
  final String? imageRef;
  final String? imagePath;
  final String? bookId;
  final bool painting;
  final List<BookCharacter> characters;
  final String emptyHint;
  final double radius;
  final VoidCallback? onReport;

  @override
  Widget build(BuildContext context) {
    final hasArtwork =
        (imageRef != null && imageRef!.isNotEmpty) ||
        (imagePath != null && imagePath!.isNotEmpty);
    return AspectRatio(
      aspectRatio: 1,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          boxShadow: SpShadows.soft,
          color: Colors.white,
        ),
        padding: const EdgeInsets.all(6),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius - 6),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 450),
            child: painting
                ? _Painting(key: const ValueKey('painting'), style: style)
                : hasArtwork
                    ? Stack(
                        key: ValueKey(imagePath ?? imageRef),
                        fit: StackFit.expand,
                        children: [
                          SpImage(
                            imageRef,
                            imagePath: imagePath,
                            bookId: bookId,
                          ),
                          if (onReport != null)
                            Positioned(
                              top: 8,
                              right: 8,
                              child: Material(
                                color: Colors.black.withValues(alpha: 0.48),
                                shape: const CircleBorder(),
                                clipBehavior: Clip.antiAlias,
                                child: IconButton(
                                  tooltip: 'Report content',
                                  constraints: const BoxConstraints.tightFor(
                                    width: 34,
                                    height: 34,
                                  ),
                                  padding: EdgeInsets.zero,
                                  iconSize: 18,
                                  color: Colors.white,
                                  onPressed: onReport,
                                  icon: const Icon(Icons.flag_outlined),
                                ),
                              ),
                            ),
                        ],
                      )
                    : _Sketch(
                        key: const ValueKey('sketch'),
                        style: style,
                        characters: characters,
                        hint: emptyHint,
                      ),
          ),
        ),
      ),
    );
  }
}

class _Painting extends StatelessWidget {
  const _Painting({super.key, required this.style});
  final ArtStylePreset style;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: style.color.withValues(alpha: 0.08),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Opacity(
            opacity: 0.18,
            child: Image.asset(style.previewAsset, fit: BoxFit.cover),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    boxShadow: SpShadows.soft,
                  ),
                  child: Icon(Icons.brush_rounded, size: 34, color: style.color),
                )
                    .animate(onPlay: (c) => c.repeat(reverse: true))
                    .rotate(begin: -0.04, end: 0.04, duration: 600.ms)
                    .scaleXY(begin: 0.96, end: 1.04, duration: 600.ms),
                const SizedBox(height: 14),
                Text(
                  'Painting in ${style.name}…',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 4),
                Text(
                  'This takes about 20 seconds',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Sketch extends StatelessWidget {
  const _Sketch({super.key, required this.style, required this.characters, required this.hint});
  final ArtStylePreset style;
  final List<BookCharacter> characters;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final compact = c.maxWidth < 220;
        return Container(
          decoration: BoxDecoration(
            color: SpColors.paper,
            border: Border.all(color: style.color.withValues(alpha: 0.25), width: 2),
          ),
          child: CustomPaint(
            painter: _DotGridPainter(style.color.withValues(alpha: 0.12)),
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(compact ? 8 : 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (characters.isNotEmpty)
                      Wrap(
                        spacing: -8,
                        children: [
                          for (final ch in characters.take(4))
                            CharacterAvatar(
                              character: ch,
                              size: compact ? 30 : 52,
                              color: style.color,
                            ),
                        ],
                      )
                    else
                      Icon(
                        Icons.draw_rounded,
                        size: compact ? 28 : 44,
                        color: style.color.withValues(alpha: 0.7),
                      ),
                    if (!compact) ...[
                      const SizedBox(height: 14),
                      Text(
                        hint,
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: SpColors.inkSoft,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DotGridPainter extends CustomPainter {
  _DotGridPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    const gap = 18.0;
    for (var x = gap / 2; x < size.width; x += gap) {
      for (var y = gap / 2; y < size.height; y += gap) {
        canvas.drawCircle(Offset(x, y), 1.4, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DotGridPainter old) => old.color != color;
}
