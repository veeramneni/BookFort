import 'package:flutter/material.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/ui/components.dart';

/// A tactile hardcover: cover art, title band, spine shading.
class BookCover extends StatelessWidget {
  const BookCover({super.key, required this.book, this.width = 160, this.showTitle = true});

  final Book book;
  final double width;
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    final style = book.artStyle;
    final artwork = book.coverArtwork;
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(6),
      bottomLeft: const Radius.circular(6),
      topRight: Radius.circular(width * 0.08),
      bottomRight: Radius.circular(width * 0.08),
    );

    return SizedBox(
      width: width,
      child: AspectRatio(
        aspectRatio: 0.86,
        child: DecoratedBox(
          decoration: BoxDecoration(borderRadius: radius, boxShadow: SpShadows.lifted),
          child: ClipRRect(
            borderRadius: radius,
            child: Stack(
              fit: StackFit.expand,
              children: [
                SpImage(
                  artwork?.imageRef,
                  imagePath: artwork?.imagePath,
                  bookId: book.id,
                  fallback: _ArtFallback(style: style, title: book.title),
                ),
                // Spine shading for a "real book" feel.
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: width * 0.09,
                  child: const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [Color(0x55000000), Color(0x11000000), Color(0x00000000)],
                      ),
                    ),
                  ),
                ),
                if (showTitle)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      padding: EdgeInsets.fromLTRB(width * 0.12, 24, 10, 10),
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Color(0x00000000), Color(0xCC1B1535)],
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            book.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: SpTheme.display,
                              fontWeight: FontWeight.w700,
                              fontSize: (width * 0.105).clamp(12, 30),
                              height: 1.05,
                              color: Colors.white,
                            ),
                          ),
                          if (width > 120) ...[
                            const SizedBox(height: 2),
                            Text(
                              'by ${book.byline}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: SpTheme.body,
                                fontWeight: FontWeight.w700,
                                fontSize: (width * 0.068).clamp(10, 16),
                                color: Colors.white.withValues(alpha: 0.85),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ArtFallback extends StatelessWidget {
  const _ArtFallback({required this.style, required this.title});
  final ArtStylePreset style;
  final String title;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [style.color, Color.lerp(style.color, SpColors.ink, 0.45)!],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            right: -20,
            top: -20,
            child: Icon(
              Icons.auto_stories_rounded,
              size: 140,
              color: Colors.white.withValues(alpha: 0.12),
            ),
          ),
          Positioned(
            left: 18,
            top: 16,
            child: Icon(Icons.star_rounded, color: Colors.white.withValues(alpha: 0.5)),
          ),
        ],
      ),
    );
  }
}
