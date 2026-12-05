import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/services/narration_service.dart';
import 'package:bookfort/ui/coach_bubble.dart';
import 'package:bookfort/ui/components.dart';
import 'package:bookfort/ui/history_sheet.dart';
import 'package:bookfort/ui/illustration_frame.dart';

class BookReaderScreen extends ConsumerStatefulWidget {
  const BookReaderScreen({super.key, required this.bookId});
  final String bookId;

  @override
  ConsumerState<BookReaderScreen> createState() => _BookReaderScreenState();
}

class _BookReaderScreenState extends ConsumerState<BookReaderScreen> {
  final _controller = PageController();
  late final NarrationService _narration;
  int _slide = 0;
  bool _celebrate = false;
  bool _narrating = false;
  bool _publishing = false;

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
    _narration.stop();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _speak(Book book, StoryPage page) async {
    if (page.text.trim().isEmpty) return;
    setState(() => _narrating = true);
    try {
      final err = await ref
          .read(narrationServiceProvider)
          .speakPage(
            bookId: book.id,
            pageId: page.id,
            text: page.text,
            ageBand: book.ageBand,
            nicknames: book.authors.map((a) => a.nickname).toList(),
            moderationToken: page.hasVerifiedModeration
                ? page.moderationToken
                : null,
          );
      if (err != null && mounted) {
        showSpToast(context, err, icon: Icons.info_outline_rounded);
      }
    } finally {
      if (mounted) setState(() => _narrating = false);
    }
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
    final compactBar = MediaQuery.sizeOf(context).width < 440;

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
          if (_slide >= 1 && _slide <= book.pages.length)
            ValueListenableBuilder<bool>(
              valueListenable: _narration.isPlaying,
              builder: (context, isPlaying, _) => IconButton(
                tooltip: isPlaying
                    ? 'Stop Reading Aloud'
                    : 'Read This Page Aloud',
                visualDensity: compactBar ? VisualDensity.compact : null,
                onPressed: _narrating
                    ? null
                    : isPlaying
                    ? () => _narration.stop()
                    : () => _speak(book, book.pages[_slide - 1]),
                icon: _narrating
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        isPlaying
                            ? Icons.stop_circle_rounded
                            : Icons.volume_up_rounded,
                        color: isPlaying ? SpColors.grape : null,
                      ),
              ),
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
                child: PageView.builder(
                  controller: _controller,
                  itemCount: totalSlides,
                  onPageChanged: (i) {
                    ref.read(narrationServiceProvider).stop();
                    setState(() => _slide = i);
                  },
                  itemBuilder: (context, index) {
                    if (index == 0) return _CoverSlide(book: book);
                    if (index == totalSlides - 1) {
                      return _AuthorshipSlide(
                        book: book,
                        onExportPdf: () => _exportPdf(book),
                      );
                    }
                    return _StoryPageSlide(
                      book: book,
                      page: book.pages[index - 1],
                      pageNumber: index,
                    );
                  },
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
                          onPressed: _slide > 0
                              ? () => _controller.previousPage(
                                  duration: const Duration(milliseconds: 260),
                                  curve: Curves.easeOut,
                                )
                              : null,
                          icon: const Icon(Icons.chevron_left_rounded, size: 18),
                          label: Text(compact ? 'Prev' : 'Previous'),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _slide == 0
                                ? 'Front Cover'
                                : (_slide == totalSlides - 1
                                      ? 'About the Authors'
                                      : 'Page $_slide of ${book.pages.length}'),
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
                          onPressed: _slide < totalSlides - 1
                              ? () => _controller.nextPage(
                                  duration: const Duration(milliseconds: 260),
                                  curve: Curves.easeOut,
                                )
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

class _CoverSlide extends StatelessWidget {
  const _CoverSlide({required this.book});
  final Book book;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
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
          final innerWidth = math.max(200.0, maxCardWidth - cardPad * 2);
          final innerHeight = math.max(120.0, maxCardHeight - cardPad * 2);
          const gap = 28.0;
          final imageSize = math.min(
            460.0,
            math.min(innerHeight, (innerWidth - gap) * 0.50),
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
                child: SpCard(
                  padding: EdgeInsets.all(cardPad),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox.square(
                        dimension: imageSize,
                        child: IllustrationFrame(
                          style: book.artStyle,
                          imageRef: book.coverImageRef,
                          imagePath: book.coverImagePath,
                          bookId: book.id,
                          characters: book.characters,
                          emptyHint: book.storyIdea,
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
              child: SpCard(
                padding: const EdgeInsets.all(22),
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
                        imageRef: book.coverImageRef,
                        imagePath: book.coverImagePath,
                        bookId: book.id,
                        characters: book.characters,
                        emptyHint: book.storyIdea,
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
  });

  final Book book;
  final StoryPage page;
  final int pageNumber;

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
          final innerWidth = math.max(200.0, maxCardWidth - cardPad * 2);
          final innerHeight = math.max(120.0, maxCardHeight - cardPad * 2);
          const gap = 28.0;
          final imageSize = math.min(
            460.0,
            math.min(innerHeight, (innerWidth - gap) * 0.52),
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
                child: SpCard(
                  padding: EdgeInsets.all(cardPad),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox.square(
                        dimension: imageSize,
                        child: IllustrationFrame(
                          style: book.artStyle,
                          imageRef: page.imageRef,
                          imagePath: page.imagePath,
                          bookId: book.id,
                          characters: chars.isEmpty ? book.characters : chars,
                          emptyHint: page.text,
                        ),
                      ),
                      const SizedBox(width: gap),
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

        final portraitMaxImage = (constraints.maxHeight * 0.56).clamp(
          180.0,
          440.0,
        );
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: SpCard(
                padding: const EdgeInsets.all(22),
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
  const _AuthorshipSlide({required this.book, required this.onExportPdf});
  final Book book;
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
          child: SpCard(
            padding: const EdgeInsets.all(28),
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
