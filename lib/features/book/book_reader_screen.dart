import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/services/content_report_service.dart';
import 'package:bookfort/services/narration_service.dart';
import 'package:bookfort/ui/book_page_flip_view.dart';
import 'package:bookfort/ui/coach_bubble.dart';
import 'package:bookfort/ui/components.dart';
import 'package:bookfort/ui/history_sheet.dart';
import 'package:bookfort/ui/illustration_frame.dart';
import 'package:bookfort/ui/report_content_sheet.dart';

class BookReaderScreen extends ConsumerStatefulWidget {
  const BookReaderScreen({super.key, required this.bookId});

  final String bookId;

  @override
  ConsumerState<BookReaderScreen> createState() => _BookReaderScreenState();
}

class _BookReaderScreenState extends ConsumerState<BookReaderScreen> {
  final _controller = BookPageFlipController();
  late final NarrationService _narration;
  int _slide = 0;
  bool _celebrate = false;
  bool _audioEnabled = false;
  bool _narrating = false;
  bool _publishing = false;
  int _readToken = 0;
  final Set<String> _narratedPageIds = {};

  @override
  void initState() {
    super.initState();
    _narration = ref.read(narrationServiceProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(libraryProvider.notifier).refreshBookArtwork(widget.bookId);
      }
    });
  }

  @override
  void dispose() {
    _readToken++;
    _narration.stop();
    _controller.dispose();
    super.dispose();
  }

  StoryPage? _storyPageForSlide(Book book, int slide) {
    if (slide < 1 || slide > book.pages.length) return null;
    return book.pages[slide - 1];
  }

  void _prefetchNextPage(Book book, int currentSlide) {
    if (!_audioEnabled) return;
    final nextSlide = currentSlide + 1;
    final nextPage = _storyPageForSlide(book, nextSlide);
    if (nextPage == null || nextPage.text.trim().isEmpty) return;
    unawaited(
      _narration.prefetchPage(
        bookId: book.id,
        pageId: nextPage.id,
        text: nextPage.text,
        ageBand: book.ageBand,
        nicknames: book.authors.map((a) => a.nickname).toList(),
        moderationToken: nextPage.hasVerifiedModeration
            ? nextPage.moderationToken
            : null,
      ),
    );
  }

  Future<void> _speak(
    Book book,
    StoryPage page, {
    required int slideIndex,
    bool silentBlank = false,
  }) async {
    if (page.text.trim().isEmpty) {
      if (!silentBlank && mounted) {
        showSpToast(
          context,
          'Write a few words first to hear them read aloud!',
          icon: Icons.info_outline_rounded,
        );
      }
      return;
    }

    final token = ++_readToken;
    setState(() => _narrating = true);
    try {
      final err = await _narration.speakPage(
        bookId: book.id,
        pageId: page.id,
        text: page.text,
        ageBand: book.ageBand,
        nicknames: book.authors.map((a) => a.nickname).toList(),
        moderationToken: page.hasVerifiedModeration
            ? page.moderationToken
            : null,
      );
      if (!mounted || token != _readToken) return;
      if (err != null) {
        showSpToast(context, err, icon: Icons.info_outline_rounded);
      } else {
        setState(() => _narratedPageIds.add(page.id));
        _prefetchNextPage(book, slideIndex);
      }
    } finally {
      if (mounted && token == _readToken) {
        setState(() => _narrating = false);
      }
    }
  }

  void _toggleAudio(Book book) {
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
    if (_controller.isTurning) {
      // Turn is still in flight; arm the toggle and let onPageSettled start
      // playback once the destination page lands.
      final targetPage = _storyPageForSlide(book, _slide);
      if (targetPage != null && targetPage.text.trim().isNotEmpty) {
        _prefetchNextPage(book, _slide - 1);
      }
      return;
    }
    final currentPage = _storyPageForSlide(book, _slide);
    if (currentPage != null) {
      if (currentPage.text.trim().isNotEmpty) {
        unawaited(
          _speak(book, currentPage, slideIndex: _slide, silentBlank: true),
        );
      } else {
        _prefetchNextPage(book, _slide);
      }
    } else if (_slide == 0) {
      // Armed from the cover: warm Page 1 so opening the book speaks right away.
      _prefetchNextPage(book, 0);
    }
  }

  /// Fired when a turn commits: update page indicator and stop old audio immediately.
  void _handlePageChanged(int newSlide) {
    _readToken++;
    unawaited(_narration.stop());
    setState(() {
      _slide = newSlide;
      _narrating = false;
    });
  }

  /// Fired when the page finishes landing: start auto-reading the visible page.
  void _handlePageSettled(Book book, int settledSlide) {
    if (!mounted || !_audioEnabled || _slide != settledSlide) return;
    final latestBook = ref.read(bookProvider(widget.bookId)) ?? book;
    if (settledSlide == 0) {
      _prefetchNextPage(latestBook, 0);
      return;
    }
    final page = _storyPageForSlide(latestBook, settledSlide);
    if (page == null) return;
    if (page.text.trim().isEmpty) {
      _prefetchNextPage(latestBook, settledSlide);
      return;
    }
    unawaited(
      _speak(latestBook, page, slideIndex: settledSlide, silentBlank: true),
    );
  }

  Future<void> _exportPdf(Book book) =>
      exportBookPdfWithRecovery(context, ref, book);

  Future<void> _publishBook(Book book) async {
    if (_publishing || book.isPublished) return;
    final blankPages = <int>[
      for (var i = 0; i < book.pages.length; i++)
        if (!book.pages[i].hasText) i + 1,
    ];
    final writtenCount = book.pages.length - blankPages.length;
    if (writtenCount == 0) {
      showSpToast(
        context,
        'Write at least one page before finishing your book!',
        icon: Icons.info_outline_rounded,
      );
      return;
    }

    if (blankPages.isNotEmpty) {
      final list = blankPages.map((n) => 'Page $n').join(', ');
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Finish with blank pages?'),
          content: Text(
            'You still have blank pages ($list). They will be included as empty pages in your finished book.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Go Back & Write'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: SpColors.grape,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Finish Anyway'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }

    setState(() => _publishing = true);
    try {
      final err = await ref
          .read(libraryProvider.notifier)
          .verifyAndPublish(book.id);
      if (!mounted) return;
      if (err != null) {
        showSpToast(context, err, icon: Icons.info_outline_rounded);
        return;
      }
      setState(() => _celebrate = true);
      showSpToast(
        context,
        'Book finished! "${book.title}" is saved and ready to read or print.',
        icon: Icons.celebration_rounded,
      );
    } finally {
      if (mounted) setState(() => _publishing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = ref.watch(bookProvider(widget.bookId));
    if (book == null) {
      return Scaffold(
        appBar: AppBar(
          actions: [
            IconButton(
              tooltip: 'Back to Bookshelf',
              onPressed: () => context.go('/kid'),
              icon: const Icon(Icons.home_rounded),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Book not found'),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => context.go('/kid'),
                icon: const Icon(Icons.home_rounded),
                label: const Text('Back to Bookshelf'),
              ),
            ],
          ),
        ),
      );
    }

    // Slides: 0 = Cover, 1..N = Pages, N+1 = Back Cover (Authorship Meter)
    final totalSlides = book.pages.length + 2;
    final visibleSlide = _slide.clamp(0, totalSlides - 1);
    final compactBar = MediaQuery.sizeOf(context).width < 460;
    final currentPage = _storyPageForSlide(book, visibleSlide);
    final showFixedAudioControl =
        _audioEnabled &&
        currentPage != null &&
        currentPage.text.trim().isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: compactBar ? 4 : null,
        title: Text(
          book.title,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          ValueListenableBuilder<bool>(
            valueListenable: _narration.isPlaying,
            builder: (context, isPlaying, _) {
              final showReportNarration =
                  currentPage != null &&
                  (isPlaying || _narratedPageIds.contains(currentPage.id));
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ReadAloudToggleButton(
                    enabled: _audioEnabled,
                    isPlaying: isPlaying,
                    isLoading: _narrating,
                    compact: compactBar,
                    onPressed: () => _toggleAudio(book),
                  ),
                  if (showReportNarration)
                    IconButton(
                      tooltip: 'Report narration',
                      visualDensity: compactBar ? VisualDensity.compact : null,
                      onPressed: () => showReportContentSheet(
                        context,
                        contentType: ReportedContentType.pageNarration,
                        bookId: book.id,
                        targetId: currentPage.id,
                        outputExcerpt: currentPage.text,
                      ),
                      icon: const Icon(Icons.flag_outlined, size: 20),
                    ),
                ],
              );
            },
          ),
          if (!book.isSample)
            IconButton(
              tooltip: 'Story Log & History',
              visualDensity: compactBar ? VisualDensity.compact : null,
              onPressed: () => showBookHistorySheet(context, ref, book.id),
              icon: const Icon(Icons.history_rounded),
            ),
          IconButton(
            tooltip: 'Edit Story',
            visualDensity: compactBar ? VisualDensity.compact : null,
            onPressed: () => context.go('/kid/book/${book.id}/write'),
            icon: const Icon(Icons.edit_note_rounded),
          ),
          IconButton(
            tooltip: 'Back to Bookshelf',
            visualDensity: compactBar ? VisualDensity.compact : null,
            onPressed: () => context.go('/kid'),
            icon: const Icon(Icons.home_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: EdgeInsets.fromLTRB(
            compactBar ? 12 : 16,
            10,
            compactBar ? 12 : 16,
            12,
          ),
          decoration: const BoxDecoration(
            color: SpColors.card,
            border: Border(top: BorderSide(color: SpColors.line)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: OutlinedButton.icon(
                  style: compactBar
                      ? OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                        )
                      : null,
                  onPressed: () => _exportPdf(book),
                  icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                  label: const Text(
                    '8×8" PDF',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              if (!book.isPublished)
                Flexible(
                  child: FilledButton.icon(
                    style: compactBar
                        ? FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                          )
                        : null,
                    onPressed: _publishing ? null : () => _publishBook(book),
                    icon: _publishing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.celebration_rounded, size: 18),
                    label: Text(
                      _publishing ? 'Finishing…' : 'Finish My Book',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
              else
                Flexible(
                  child: FilledButton.tonalIcon(
                    style: compactBar
                        ? FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                          )
                        : null,
                    onPressed: () => context.go('/kid'),
                    icon: const Icon(Icons.home_rounded, size: 18),
                    label: const Text(
                      'Bookshelf',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      body: Stack(
        children: [
          Column(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final isTwoPageSpread =
                        constraints.maxWidth >= 640 &&
                        constraints.maxWidth > constraints.maxHeight;
                    return BookPageFlipView(
                      controller: _controller,
                      itemCount: totalSlides,
                      twoPageSpread: isTwoPageSpread,
                      onPageChanged: _handlePageChanged,
                      onPageSettled: (i) => _handlePageSettled(book, i),
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return _CoverSlide(
                            book: book,
                            rightStackDepth: math.min(3, book.pages.length),
                          );
                        }
                        if (index == totalSlides - 1) {
                          return _AuthorshipSlide(
                            book: book,
                            leftStackDepth: math.min(3, book.pages.length),
                            onExportPdf: () => _exportPdf(book),
                          );
                        }
                        final page = book.pages[index - 1];
                        return _StoryPageSlide(
                          book: book,
                          page: page,
                          pageNumber: index,
                          leftStackDepth: index.clamp(1, 3),
                          rightStackDepth: (totalSlides - 1 - index).clamp(
                            1,
                            3,
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
              // Fixed replay / status bar stays visible without scrolling on short screens.
              if (showFixedAudioControl)
                ValueListenableBuilder<bool>(
                  valueListenable: _narration.isPlaying,
                  builder: (context, isPlaying, _) => Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: Center(
                      child: _PageAudioChip(
                        isPlaying: isPlaying,
                        isLoading: _narrating || _controller.isTurning,
                        onReplay: () => _speak(
                          book,
                          currentPage,
                          slideIndex: visibleSlide,
                          silentBlank: true,
                        ),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final compact = constraints.maxWidth < 460;
                    final btnPadding = compact
                        ? const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          )
                        : null;
                    return Row(
                      children: [
                        OutlinedButton.icon(
                          style: btnPadding == null
                              ? null
                              : OutlinedButton.styleFrom(
                                  padding: btnPadding,
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                          onPressed: visibleSlide > 0
                              ? () => _controller.previousPage()
                              : null,
                          icon: const Icon(
                            Icons.chevron_left_rounded,
                            size: 18,
                          ),
                          label: Text(compact ? 'Prev' : 'Previous'),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            visibleSlide == 0
                                ? 'Front Cover'
                                : (visibleSlide == totalSlides - 1
                                      ? 'About the Authors'
                                      : 'Page $visibleSlide of ${book.pages.length}'),
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelLarge,
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          style: btnPadding == null
                              ? null
                              : FilledButton.styleFrom(
                                  padding: btnPadding,
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                          onPressed: visibleSlide < totalSlides - 1
                              ? () => _controller.nextPage()
                              : null,
                          icon: const Icon(
                            Icons.chevron_right_rounded,
                            size: 18,
                          ),
                          label: Text(compact ? 'Next' : 'Next Page'),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
          if (_celebrate) const Positioned.fill(child: ConfettiBurst()),
        ],
      ),
    );
  }
}

/// Persistent ON/OFF toggle for auto-reading each page aloud as the reader
/// turns through the book.
class _ReadAloudToggleButton extends StatelessWidget {
  const _ReadAloudToggleButton({
    required this.enabled,
    required this.isPlaying,
    required this.isLoading,
    required this.compact,
    required this.onPressed,
  });

  final bool enabled;
  final bool isPlaying;
  final bool isLoading;
  final bool compact;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tooltip = enabled ? 'Turn Off Read Aloud' : 'Turn On Read Aloud';
    final fg = enabled ? Colors.white : SpColors.inkSoft;
    final bg = enabled ? SpColors.grape : Colors.white;
    final border = enabled ? SpColors.grape : SpColors.line;

    final iconWidget = isLoading
        ? SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2, color: fg),
          )
        : Icon(
            enabled
                ? (isPlaying
                      ? Icons.graphic_eq_rounded
                      : Icons.volume_up_rounded)
                : Icons.volume_off_rounded,
            size: 19,
            color: fg,
          );

    if (compact) {
      return Semantics(
        button: true,
        toggled: enabled,
        label: tooltip,
        child: Tooltip(
          message: tooltip,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: InkWell(
              onTap: onPressed,
              borderRadius: BorderRadius.circular(999),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: enabled ? bg : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                  border: enabled
                      ? Border.all(color: border, width: 1.5)
                      : null,
                ),
                child: iconWidget,
              ),
            ),
          ),
        ),
      );
    }

    return Semantics(
      button: true,
      toggled: enabled,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(999),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: border, width: 1.5),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  iconWidget,
                  const SizedBox(width: 6),
                  Text(
                    enabled
                        ? (isPlaying ? 'Reading' : 'Read Aloud On')
                        : 'Read Aloud',
                    style: Theme.of(
                      context,
                    ).textTheme.labelMedium?.copyWith(color: fg),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PageAudioChip extends StatelessWidget {
  const _PageAudioChip({
    required this.isPlaying,
    required this.isLoading,
    required this.onReplay,
  });

  final bool isPlaying;
  final bool isLoading;
  final VoidCallback onReplay;

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return const Pill(
        label: 'Starting read-aloud…',
        icon: Icons.volume_up_rounded,
        color: SpColors.grape,
      );
    }
    if (isPlaying) {
      return const Pill(
        label: 'Reading aloud',
        icon: Icons.graphic_eq_rounded,
        color: SpColors.grape,
      );
    }
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onReplay,
        borderRadius: BorderRadius.circular(999),
        child: const Pill(
          label: 'Read again',
          icon: Icons.replay_rounded,
          color: SpColors.grape,
        ),
      ),
    );
  }
}

class _CoverSlide extends StatelessWidget {
  const _CoverSlide({required this.book, required this.rightStackDepth});

  final Book book;
  final int rightStackDepth;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final artwork = book.coverArtwork;
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWideSpread =
            constraints.maxWidth >= 640 &&
            constraints.maxWidth > constraints.maxHeight;
        final outerVPad = constraints.maxHeight < 340 ? 10.0 : 16.0;
        final outerHPad = isWideSpread ? 24.0 : 20.0;
        final cardPad = constraints.maxHeight < 340 ? 16.0 : 24.0;

        if (isWideSpread) {
          final maxCardWidth = math.min(
            960.0,
            constraints.maxWidth - outerHPad * 2,
          );
          final maxCardHeight = math.max(
            180.0,
            constraints.maxHeight - outerVPad * 2,
          );
          final innerWidth = math.max(200.0, maxCardWidth - cardPad * 2 - 12);
          final innerHeight = math.max(120.0, maxCardHeight - cardPad * 2);
          const gap = 28.0;
          final imageSize = math.min(
            440.0,
            math.min(innerHeight, (innerWidth - gap) * 0.48),
          );

          return Center(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: outerHPad,
                vertical: outerVPad,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxCardWidth,
                  maxHeight: maxCardHeight,
                ),
                child: BookPageSurface(
                  kind: BookSurfaceKind.frontCover,
                  rightStackDepth: rightStackDepth,
                  padding: EdgeInsets.fromLTRB(
                    cardPad + 8,
                    cardPad,
                    cardPad,
                    cardPad,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox.square(
                        dimension: imageSize,
                        child: IllustrationFrame(
                          style: book.artStyle,
                          imageRef: artwork?.imageRef,
                          imagePath: artwork?.imagePath,
                          bookId: book.id,
                          characters: book.characters,
                          emptyHint: book.storyIdea,
                          onReport: () => showReportContentSheet(
                            context,
                            contentType: ReportedContentType.bookCover,
                            bookId: book.id,
                            targetId: book.id,
                            outputExcerpt:
                                artwork?.imagePath ?? artwork?.imageRef,
                          ),
                        ),
                      ),
                      const SizedBox(width: gap),
                      Expanded(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(book.title, style: t.headlineLarge),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  AuthorStack(authors: book.authors, size: 32),
                                  const SizedBox(width: 10),
                                  Flexible(
                                    child: Text(
                                      'Written by ${book.byline}',
                                      style: t.titleMedium?.copyWith(
                                        color: SpColors.inkSoft,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 16),
                              Pill(
                                label:
                                    '100% Kid-Authored · ${book.artStyle.name}',
                                icon: Icons.verified_rounded,
                                color: SpColors.mint,
                              ),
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

        final portraitMaxImage = (constraints.maxHeight * 0.54).clamp(
          180.0,
          420.0,
        );
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: BookPageSurface(
                kind: BookSurfaceKind.frontCover,
                rightStackDepth: rightStackDepth,
                padding: const EdgeInsets.fromLTRB(26, 22, 22, 22),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: portraitMaxImage,
                        maxHeight: portraitMaxImage,
                      ),
                      child: IllustrationFrame(
                        style: book.artStyle,
                        imageRef: artwork?.imageRef,
                        imagePath: artwork?.imagePath,
                        bookId: book.id,
                        characters: book.characters,
                        emptyHint: book.storyIdea,
                        onReport: () => showReportContentSheet(
                          context,
                          contentType: ReportedContentType.bookCover,
                          bookId: book.id,
                          targetId: book.id,
                          outputExcerpt:
                              artwork?.imagePath ?? artwork?.imageRef,
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      book.title,
                      textAlign: TextAlign.center,
                      style: t.headlineLarge,
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        AuthorStack(authors: book.authors, size: 30),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Written by ${book.byline}',
                            style: t.titleMedium?.copyWith(
                              color: SpColors.inkSoft,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Pill(
                      label: '100% Kid-Authored · ${book.artStyle.name}',
                      icon: Icons.verified_rounded,
                      color: SpColors.mint,
                    ),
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

class _StoryPageSlide extends StatelessWidget {
  const _StoryPageSlide({
    required this.book,
    required this.page,
    required this.pageNumber,
    required this.leftStackDepth,
    required this.rightStackDepth,
  });

  final Book book;
  final StoryPage page;
  final int pageNumber;
  final int leftStackDepth;
  final int rightStackDepth;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final author = book.authorById(page.authorChildId);
    final chars = book.characters
        .where((c) => page.characterIds.contains(c.id))
        .toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWideSpread =
            constraints.maxWidth >= 640 &&
            constraints.maxWidth > constraints.maxHeight;
        final outerVPad = constraints.maxHeight < 340 ? 10.0 : 16.0;
        final outerHPad = isWideSpread ? 24.0 : 20.0;
        final cardPad = constraints.maxHeight < 340 ? 16.0 : 24.0;

        if (isWideSpread) {
          final maxCardWidth = math.min(
            960.0,
            constraints.maxWidth - outerHPad * 2,
          );
          final maxCardHeight = math.max(
            180.0,
            constraints.maxHeight - outerVPad * 2,
          );
          final stackAllowance = (leftStackDepth + rightStackDepth) * 3.0;
          final innerWidth = math.max(
            200.0,
            maxCardWidth - cardPad * 2 - stackAllowance,
          );
          final innerHeight = math.max(120.0, maxCardHeight - cardPad * 2);
          const spineGap = 44.0;
          final halfInnerWidth = math.max(100.0, (innerWidth - spineGap) / 2);
          final imageSize = math.min(
            440.0,
            math.min(innerHeight, halfInnerWidth),
          );

          return Center(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: outerHPad,
                vertical: outerVPad,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxCardWidth,
                  maxHeight: maxCardHeight,
                ),
                child: BookPageSurface(
                  kind: BookSurfaceKind.twoPageSpread,
                  leftStackDepth: leftStackDepth,
                  rightStackDepth: rightStackDepth,
                  padding: EdgeInsets.all(cardPad),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Left facing page: square illustration centered on its page.
                      Expanded(
                        child: Center(
                          child: SizedBox.square(
                            dimension: imageSize,
                            child: IllustrationFrame(
                              style: book.artStyle,
                              imageRef: page.imageRef,
                              imagePath: page.imagePath,
                              bookId: book.id,
                              characters: chars.isEmpty
                                  ? book.characters
                                  : chars,
                              emptyHint: page.text,
                              onReport: () => showReportContentSheet(
                                context,
                                contentType:
                                    ReportedContentType.pageIllustration,
                                bookId: book.id,
                                targetId: page.id,
                                outputExcerpt: page.imagePath ?? page.imageRef,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: spineGap),
                      // Right facing page: scrollable story text.
                      Expanded(
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (page.isAlternateEnding) ...[
                                Pill(
                                  label:
                                      'Alternate Ending by ${author?.nickname ?? "Author"}',
                                  icon: Icons.call_split_rounded,
                                  color: SpColors.coral,
                                ),
                                const SizedBox(height: 12),
                              ],
                              Text(
                                page.text.isEmpty
                                    ? '(No words on this page yet)'
                                    : page.text,
                                style: t.bodyLarge?.copyWith(
                                  fontSize: 21,
                                  height: 1.6,
                                ),
                              ),
                              if (book.isCollaborative && author != null) ...[
                                const SizedBox(height: 16),
                                Text(
                                  'Page $pageNumber · Written by ${author.nickname}',
                                  style: t.bodySmall,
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

        final portraitMaxImage = (constraints.maxHeight * 0.54).clamp(
          180.0,
          440.0,
        );
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: BookPageSurface(
                kind: BookSurfaceKind.singlePage,
                rightStackDepth: rightStackDepth,
                padding: const EdgeInsets.fromLTRB(26, 22, 22, 22),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (page.isAlternateEnding) ...[
                      Pill(
                        label:
                            'Alternate Ending by ${author?.nickname ?? "Author"}',
                        icon: Icons.call_split_rounded,
                        color: SpColors.coral,
                      ),
                      const SizedBox(height: 12),
                    ],
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: portraitMaxImage,
                        maxHeight: portraitMaxImage,
                      ),
                      child: IllustrationFrame(
                        style: book.artStyle,
                        imageRef: page.imageRef,
                        imagePath: page.imagePath,
                        bookId: book.id,
                        characters: chars.isEmpty ? book.characters : chars,
                        emptyHint: page.text,
                        onReport: () => showReportContentSheet(
                          context,
                          contentType: ReportedContentType.pageIllustration,
                          bookId: book.id,
                          targetId: page.id,
                          outputExcerpt: page.imagePath ?? page.imageRef,
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      page.text.isEmpty
                          ? '(No words on this page yet)'
                          : page.text,
                      textAlign: TextAlign.center,
                      style: t.bodyLarge?.copyWith(fontSize: 19, height: 1.55),
                    ),
                    if (book.isCollaborative && author != null) ...[
                      const SizedBox(height: 14),
                      Text(
                        'Page $pageNumber · Written by ${author.nickname}',
                        style: t.bodySmall,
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

class _AuthorshipSlide extends StatelessWidget {
  const _AuthorshipSlide({
    required this.book,
    required this.leftStackDepth,
    required this.onExportPdf,
  });

  final Book book;
  final int leftStackDepth;
  final VoidCallback onExportPdf;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final wordsByAuthor = book.wordsByAuthor;

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: BookPageSurface(
            kind: BookSurfaceKind.backCover,
            leftStackDepth: leftStackDepth,
            padding: const EdgeInsets.fromLTRB(28, 28, 32, 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.workspace_premium_rounded,
                  size: 56,
                  color: SpColors.sunshine,
                ),
                const SizedBox(height: 12),
                Text('100% Written by Kids', style: t.headlineMedium),
                const SizedBox(height: 6),
                Text(
                  'Every sentence in "${book.title}" was written or spoken by its young authors.',
                  textAlign: TextAlign.center,
                  style: t.bodyMedium?.copyWith(color: SpColors.inkSoft),
                ),
                const SizedBox(height: 20),
                for (var i = 0; i < book.authors.length; i++) ...[
                  Row(
                    children: [
                      KidAvatar(
                        avatarKey: book.authors[i].avatarKey,
                        label: book.authors[i].nickname,
                        size: 40,
                        color: SpColors.forIndex(i),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          book.authors[i].nickname,
                          style: t.titleMedium,
                        ),
                      ),
                      Pill(
                        label:
                            '${wordsByAuthor[book.authors[i].childId] ?? 0} words',
                        color: SpColors.forIndex(i),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                ],
                const Divider(height: 28),
                FilledButton.icon(
                  onPressed: onExportPdf,
                  icon: const Icon(Icons.print_rounded),
                  label: const Text('Save or Print 8×8" Book PDF'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
