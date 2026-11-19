import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:storypals/app/theme.dart';
import 'package:storypals/data/models/book_models.dart';
import 'package:storypals/features/book/library_providers.dart';
import 'package:storypals/services/ai_service.dart';
import 'package:storypals/services/narration_service.dart';
import 'package:storypals/services/pdf_service.dart';
import 'package:storypals/ui/coach_bubble.dart';
import 'package:storypals/ui/components.dart';
import 'package:storypals/ui/illustration_frame.dart';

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

  Future<void> _exportPdf(Book book) async {
    final notifier = ref.read(libraryProvider.notifier);
    final safetyErr = await notifier.verifyBookForSharing(book.id);
    if (safetyErr != null) {
      if (mounted) {
        showSpToast(context, safetyErr, icon: Icons.info_outline_rounded);
      }
      return;
    }
    final refreshed = await notifier.refreshBookArtwork(book.id) ?? book;
    final err = await PdfService.shareOrPrint(
      refreshed,
      aiService: ref.read(aiServiceProvider),
    );
    if (err != null && mounted) {
      showSpToast(context, err, icon: Icons.info_outline_rounded);
    }
  }

  Future<void> _publishBook(Book book) async {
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
      'Published! "${book.title}" is now on your bookshelf.',
      icon: Icons.celebration_rounded,
    );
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

    return Scaffold(
      appBar: AppBar(
        title: Text(book.title, overflow: TextOverflow.ellipsis),
        actions: [
          if (_slide >= 1 && _slide <= book.pages.length)
            IconButton(
              tooltip: 'Read This Page Aloud (Gemini Voice)',
              onPressed: _narrating
                  ? null
                  : () => _speak(book, book.pages[_slide - 1]),
              icon: _narrating
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.volume_up_rounded),
            ),
          IconButton(
            tooltip: 'Edit Story',
            onPressed: () => context.go('/kid/book/${book.id}/write'),
            icon: const Icon(Icons.edit_note_rounded),
          ),
          IconButton(
            tooltip: 'Back to Bookshelf',
            onPressed: () => context.go('/kid'),
            icon: const Icon(Icons.home_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          decoration: const BoxDecoration(
            color: SpColors.card,
            border: Border(top: BorderSide(color: SpColors.line)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: OutlinedButton.icon(
                  onPressed: () => _exportPdf(book),
                  icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                  label: const Text('8×8" PDF'),
                ),
              ),
              const SizedBox(width: 10),
              if (!book.isPublished)
                Flexible(
                  child: FilledButton.icon(
                    onPressed: () => _publishBook(book),
                    icon: const Icon(Icons.celebration_rounded, size: 18),
                    label: const Text('Publish Book'),
                  ),
                )
              else
                Flexible(
                  child: FilledButton.tonalIcon(
                    onPressed: () => context.go('/kid'),
                    icon: const Icon(Icons.home_rounded, size: 18),
                    label: const Text('Bookshelf'),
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
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SpCard(
            padding: const EdgeInsets.all(26),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                IllustrationFrame(
                  style: book.artStyle,
                  imageRef: book.coverImageRef,
                  imagePath: book.coverImagePath,
                  bookId: book.id,
                  characters: book.characters,
                  emptyHint: book.storyIdea,
                ),
                const SizedBox(height: 20),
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
                        style: t.titleMedium?.copyWith(color: SpColors.inkSoft),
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

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: SpCard(
            padding: const EdgeInsets.all(24),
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
                IllustrationFrame(
                  style: book.artStyle,
                  imageRef: page.imageRef,
                  imagePath: page.imagePath,
                  bookId: book.id,
                  characters: chars.isEmpty ? book.characters : chars,
                  emptyHint: page.text,
                ),
                const SizedBox(height: 20),
                Text(
                  page.text.isEmpty ? '(No words on this page yet)' : page.text,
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
