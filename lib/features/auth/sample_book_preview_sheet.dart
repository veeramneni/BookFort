import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/sample_library.dart';
import 'package:bookfort/services/narration_service.dart';
import 'package:bookfort/ui/book_page_flip_view.dart';
import 'package:bookfort/ui/components.dart';

/// Opens a local, zero-backend interactive preview of the bundled sample book
/// ("The Moon Dragon") so parents can see and hear the finished magic before signing up.
///
/// Returns `true` if the user tapped the CTA to start creating their own book.
Future<bool> showSampleBookPreviewSheet(BuildContext context) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 940),
    builder: (_) => const _SampleBookPreviewSheet(),
  );
  return result ?? false;
}

class _SampleBookPreviewSheet extends ConsumerStatefulWidget {
  const _SampleBookPreviewSheet();

  @override
  ConsumerState<_SampleBookPreviewSheet> createState() =>
      _SampleBookPreviewSheetState();
}

class _SampleBookPreviewSheetState
    extends ConsumerState<_SampleBookPreviewSheet> {
  final _book = buildSampleBook(authorId: 'sample', authorName: 'Maya');
  final _pageController = BookPageFlipController();
  late final NarrationService _narration;
  int _pageIndex = 0;
  bool _audioEnabled = false;
  bool _narrating = false;
  int _readToken = 0;

  @override
  void initState() {
    super.initState();
    _narration = ref.read(narrationServiceProvider);
  }

  @override
  void dispose() {
    _readToken++;
    _narration.stop();
    _pageController.dispose();
    super.dispose();
  }

  void _goTo(int index) {
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeInOutCubic,
    );
  }

  Future<void> _speakPage(int index) async {
    final page = _book.pages[index];
    if (page.text.trim().isEmpty) return;
    final token = ++_readToken;
    setState(() => _narrating = true);
    try {
      final err = await _narration.speakPage(
        bookId: _book.id,
        pageId: page.id,
        text: page.text,
        ageBand: _book.ageBand,
      );
      if (!mounted || token != _readToken) return;
      if (err != null) {
        showSpToast(context, err, icon: Icons.info_outline_rounded);
      }
    } finally {
      if (mounted && token == _readToken) {
        setState(() => _narrating = false);
      }
    }
  }

  void _toggleAudio() {
    if (_audioEnabled) {
      _readToken++;
      setState(() {
        _audioEnabled = false;
        _narrating = false;
      });
      unawaited(_narration.stop());
      return;
    }
    setState(() => _audioEnabled = true);
    if (_pageController.isTurning) {
      // Turn is still in flight; arm the toggle and let onPageSettled start
      // playback once the destination page lands.
      return;
    }
    unawaited(_speakPage(_pageIndex));
  }

  void _handlePageChanged(int idx) {
    _readToken++;
    unawaited(_narration.stop());
    setState(() {
      _pageIndex = idx;
      _narrating = false;
    });
  }

  void _handlePageSettled(int idx) {
    if (!mounted || !_audioEnabled || _pageIndex != idx) return;
    unawaited(_speakPage(idx));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final pages = _book.pages;
    final isLast = _pageIndex == pages.length - 1;

    final windowSize = MediaQuery.sizeOf(context);
    final isWideWindow =
        windowSize.width >= 680 && windowSize.width > windowSize.height;
    final compactHeader = windowSize.width < 460;

    return FractionallySizedBox(
      heightFactor: 0.88,
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: isWideWindow ? 880 : 560),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_book.title, style: t.headlineSmall),
                          const SizedBox(height: 2),
                          Text(
                            'Sample book · 100% kid-written, illustrated by Hoot',
                            style: t.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    ValueListenableBuilder<bool>(
                      valueListenable: _narration.isPlaying,
                      builder: (context, isPlaying, _) {
                        final tooltip = _audioEnabled
                            ? 'Turn Off Read Aloud'
                            : 'Turn On Read Aloud';
                        final fg = _audioEnabled
                            ? Colors.white
                            : SpColors.inkSoft;
                        final bg = _audioEnabled
                            ? SpColors.grape
                            : Colors.white;
                        final border = _audioEnabled
                            ? SpColors.grape
                            : SpColors.line;
                        final icon = _narrating
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: fg,
                                ),
                              )
                            : Icon(
                                _audioEnabled
                                    ? (isPlaying
                                          ? Icons.graphic_eq_rounded
                                          : Icons.volume_up_rounded)
                                    : Icons.volume_off_rounded,
                                size: 19,
                                color: fg,
                              );
                        return Semantics(
                          button: true,
                          toggled: _audioEnabled,
                          label: tooltip,
                          child: Tooltip(
                            message: tooltip,
                            child: InkWell(
                              onTap: _toggleAudio,
                              borderRadius: BorderRadius.circular(999),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                padding: compactHeader
                                    ? const EdgeInsets.all(8)
                                    : const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 7,
                                      ),
                                decoration: BoxDecoration(
                                  color: _audioEnabled || !compactHeader
                                      ? bg
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(999),
                                  border: _audioEnabled || !compactHeader
                                      ? Border.all(color: border, width: 1.5)
                                      : null,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    icon,
                                    if (!compactHeader) ...[
                                      const SizedBox(width: 6),
                                      Text(
                                        _audioEnabled
                                            ? (isPlaying
                                                  ? 'Reading'
                                                  : 'Read Aloud On')
                                            : 'Read Aloud',
                                        style: t.labelMedium?.copyWith(
                                          color: fg,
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
                    ),
                    IconButton(
                      tooltip: 'Close preview',
                      onPressed: () => Navigator.of(context).pop(false),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final isSpread =
                          constraints.maxWidth >= 600 &&
                          constraints.maxWidth > constraints.maxHeight;
                      return BookPageFlipView(
                        controller: _pageController,
                        itemCount: pages.length,
                        twoPageSpread: isSpread,
                        onPageChanged: _handlePageChanged,
                        onPageSettled: _handlePageSettled,
                        itemBuilder: (context, index) {
                          final page = pages[index];
                          final leftDepth = index.clamp(0, 3);
                          final rightDepth = (pages.length - 1 - index).clamp(
                            0,
                            3,
                          );
                          if (isSpread) {
                            const cardPad = 18.0;
                            const spineGap = 36.0;
                            final stackAllowance = (leftDepth + rightDepth) * 3;
                            final innerW = math.max(
                              200.0,
                              constraints.maxWidth -
                                  8 -
                                  cardPad * 2 -
                                  stackAllowance,
                            );
                            final innerH = math.max(
                              120.0,
                              constraints.maxHeight - 8 - cardPad * 2,
                            );
                            final imageSize = math.min(
                              400.0,
                              math.min(innerH, (innerW - spineGap) / 2),
                            );
                            return Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 4,
                                ),
                                child: BookPageSurface(
                                  kind: BookSurfaceKind.twoPageSpread,
                                  leftStackDepth: leftDepth,
                                  rightStackDepth: rightDepth,
                                  padding: const EdgeInsets.all(cardPad),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      Expanded(
                                        child: Center(
                                          child: SizedBox.square(
                                            dimension: imageSize,
                                            child: ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    SpRadii.md,
                                                  ),
                                              child: SpImage(page.imageRef),
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: spineGap),
                                      Expanded(
                                        child: SingleChildScrollView(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                page.text,
                                                style: t.bodyLarge?.copyWith(
                                                  fontSize: 19,
                                                  height: 1.55,
                                                ),
                                              ),
                                              const SizedBox(height: 12),
                                              Text(
                                                'Page ${index + 1} of ${pages.length}',
                                                style: t.bodySmall,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }

                          final portraitMaxImage =
                              (constraints.maxHeight * 0.56).clamp(
                                180.0,
                                400.0,
                              );
                          return SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            child: BookPageSurface(
                              kind: BookSurfaceKind.singlePage,
                              rightStackDepth: rightDepth,
                              padding: const EdgeInsets.fromLTRB(
                                20,
                                14,
                                14,
                                14,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Center(
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth: portraitMaxImage,
                                        maxHeight: portraitMaxImage,
                                      ),
                                      child: AspectRatio(
                                        aspectRatio: 1,
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(
                                            SpRadii.md,
                                          ),
                                          child: SpImage(page.imageRef),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Text(
                                    page.text,
                                    style: t.bodyLarge?.copyWith(height: 1.5),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Page ${index + 1} of ${pages.length}',
                                    textAlign: TextAlign.end,
                                    style: t.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < pages.length; i++)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        width: i == _pageIndex ? 20 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: i == _pageIndex
                              ? SpColors.grape
                              : SpColors.line,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    if (_pageIndex > 0)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                        ),
                        onPressed: () => _goTo(_pageIndex - 1),
                        icon: const Icon(Icons.arrow_back_rounded, size: 18),
                        label: const Text('Back'),
                      )
                    else
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(false),
                        child: const Text('Close'),
                      ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: !isLast
                          ? FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: SpColors.grape,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                              ),
                              onPressed: () => _goTo(_pageIndex + 1),
                              icon: const Icon(
                                Icons.arrow_forward_rounded,
                                size: 18,
                              ),
                              label: const Text(
                                'Next',
                                overflow: TextOverflow.ellipsis,
                              ),
                            )
                          : FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: SpColors.grape,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                              ),
                              onPressed: () => Navigator.of(context).pop(true),
                              icon: const Icon(
                                Icons.auto_awesome_rounded,
                                size: 18,
                              ),
                              label: const Text(
                                'Make our book',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
