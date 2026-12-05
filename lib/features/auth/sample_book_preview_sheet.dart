import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/sample_library.dart';
import 'package:bookfort/services/narration_service.dart';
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
  final _pageController = PageController();
  late final NarrationService _narration;
  int _pageIndex = 0;
  bool _narrating = false;

  @override
  void initState() {
    super.initState();
    _narration = ref.read(narrationServiceProvider);
  }

  @override
  void dispose() {
    _narration.stop();
    _pageController.dispose();
    super.dispose();
  }

  void _goTo(int index) {
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOut,
    );
  }

  Future<void> _speakCurrentPage() async {
    final page = _book.pages[_pageIndex];
    if (page.text.trim().isEmpty || _narrating) return;
    setState(() => _narrating = true);
    try {
      final err = await _narration.speakPage(
        bookId: _book.id,
        pageId: page.id,
        text: page.text,
        ageBand: _book.ageBand,
      );
      if (err != null && mounted) {
        showSpToast(context, err, icon: Icons.info_outline_rounded);
      }
    } finally {
      if (mounted) setState(() => _narrating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final pages = _book.pages;
    final isLast = _pageIndex == pages.length - 1;

    final windowSize = MediaQuery.sizeOf(context);
    final isWideWindow =
        windowSize.width >= 680 && windowSize.width > windowSize.height;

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
                      builder: (context, isPlaying, _) => IconButton(
                        tooltip: isPlaying
                            ? 'Stop Reading Aloud'
                            : 'Read This Page Aloud',
                        onPressed: _narrating
                            ? null
                            : isPlaying
                            ? () => _narration.stop()
                            : _speakCurrentPage,
                        icon: _narrating
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                isPlaying
                                    ? Icons.stop_circle_rounded
                                    : Icons.volume_up_rounded,
                                color: isPlaying ? SpColors.grape : null,
                              ),
                      ),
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
                      return PageView.builder(
                        controller: _pageController,
                        itemCount: pages.length,
                        onPageChanged: (idx) {
                          _narration.stop();
                          setState(() => _pageIndex = idx);
                        },
                        itemBuilder: (context, index) {
                          final page = pages[index];
                          if (isSpread) {
                            const cardPad = 18.0;
                            const gap = 22.0;
                            final innerW = math.max(
                              200.0,
                              constraints.maxWidth - 4 - cardPad * 2,
                            );
                            final innerH = math.max(
                              120.0,
                              constraints.maxHeight - 8 - cardPad * 2,
                            );
                            final imageSize = math.min(
                              420.0,
                              math.min(innerH, (innerW - gap) * 0.50),
                            );
                            return Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                  vertical: 4,
                                ),
                                child: SpCard(
                                  padding: const EdgeInsets.all(cardPad),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      SizedBox.square(
                                        dimension: imageSize,
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(
                                            SpRadii.md,
                                          ),
                                          child: SpImage(page.imageRef),
                                        ),
                                      ),
                                      const SizedBox(width: gap),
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
                            child: SpCard(
                              padding: const EdgeInsets.all(14),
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
