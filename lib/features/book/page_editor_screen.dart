import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/features/book/illustration_quota.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/services/ai_service.dart';
import 'package:bookfort/services/app_config_service.dart';
import 'package:bookfort/services/content_report_service.dart';
import 'package:bookfort/ui/coach_bubble.dart';
import 'package:bookfort/ui/components.dart';
import 'package:bookfort/ui/history_sheet.dart';
import 'package:bookfort/ui/illustration_frame.dart';
import 'package:bookfort/ui/report_content_sheet.dart';
import 'package:bookfort/ui/voice_button.dart';

class PageEditorScreen extends ConsumerStatefulWidget {
  const PageEditorScreen({super.key, required this.bookId});
  final String bookId;

  @override
  ConsumerState<PageEditorScreen> createState() => _PageEditorScreenState();
}

class _PageEditorScreenState extends ConsumerState<PageEditorScreen> {
  int _index = 0;
  final _textController = TextEditingController();
  final _artNoteController = TextEditingController();
  String? _loadedPageId;
  final _pendingPaints = <String>{};
  HelperSuggestion? _coachSuggestion;
  bool _coachOpen = false;
  bool _coachLoading = false;
  List<TextFixSuggestion> _polishFixes = const [];
  String? _polishError;
  bool _polishOpen = false;
  bool _polishLoading = false;
  bool _artDirectorOpen = false;
  String? _referencePageId;
  // Preserve unfinished Picture Direction and reference selection per page so
  // flipping back to check an earlier illustration never wipes the child's note.
  final Map<String, String> _artNotesByPage = {};
  final Map<String, String?> _refPageByPage = {};
  bool _passingTurn = false;
  bool _reopening = false;
  bool _addingPage = false;

  @override
  void dispose() {
    _textController.dispose();
    _artNoteController.dispose();
    super.dispose();
  }

  void _syncPage(StoryPage page) {
    if (_loadedPageId != page.id) {
      if (_loadedPageId != null) {
        _artNotesByPage[_loadedPageId!] = _artNoteController.text;
        _refPageByPage[_loadedPageId!] = _referencePageId;
      }
      _loadedPageId = page.id;
      _textController.text = page.text;
      final savedNote = _artNotesByPage[page.id] ?? '';
      final savedRef = _refPageByPage[page.id];
      _artNoteController.text = savedNote;
      _referencePageId = savedRef;
      _artDirectorOpen = savedNote.trim().isNotEmpty || savedRef != null;
      _coachOpen = false;
      _coachSuggestion = null;
      _polishOpen = false;
      _polishFixes = const [];
      _polishError = null;
    }
  }

  Future<void> _askHoot(Book book, StoryPage page) async {
    setState(() {
      _coachOpen = true;
      _coachLoading = true;
      _polishOpen = false;
    });
    final index = book.pages.indexOf(page);
    final prev = index > 0 ? book.pages[index - 1].text : '';
    try {
      final res = await ref.read(aiServiceProvider).coach(
        ageBand: book.ageBand,
        storyIdea: book.storyIdea,
        pageText: page.text,
        previousText: prev,
        bookId: book.id,
        nicknames: book.authors.map((a) => a.nickname).toList(),
      );
      if (mounted) setState(() => _coachSuggestion = res);
    } finally {
      if (mounted) setState(() => _coachLoading = false);
    }
  }

  Future<void> _polishWords(Book book, StoryPage page) async {
    if (!page.hasText) {
      showSpToast(
        context,
        'Write a sentence first, then Hoot can check your spelling!',
        icon: Icons.auto_fix_high_rounded,
      );
      return;
    }
    setState(() {
      _polishOpen = true;
      _polishLoading = true;
      _polishError = null;
      _polishFixes = const [];
      _coachOpen = false;
    });
    try {
      final res = await ref.read(aiServiceProvider).polishPage(
        ageBand: book.ageBand,
        pageText: page.text,
        bookId: book.id,
        nicknames: book.authors.map((a) => a.nickname).toList(),
        characterNames: book.characters.map((c) => c.name).toList(),
      );
      if (mounted) {
        setState(() {
          _polishFixes = res.fixes;
          _polishError = res.error;
        });
      }
    } finally {
      if (mounted) setState(() => _polishLoading = false);
    }
  }

  void _acceptFix(String bookId, String pageId, TextFixSuggestion fix) {
    final cur = _textController.text;
    final applied = fix.applyTo(cur);
    if (applied != null) {
      final (next, replacedStart, delta) = applied;
      _textController.text = next;
      _textController.selection = TextSelection.collapsed(
        offset: (replacedStart + fix.replacement.length).clamp(0, next.length),
      );
      ref.read(libraryProvider.notifier).updatePageText(bookId, pageId, next);
      setState(() {
        _polishFixes = [
          for (final f in _polishFixes)
            if (f != fix)
              (f.start != null && f.start! > replacedStart)
                  ? f.shifted(delta)
                  : f,
        ];
      });
    } else {
      setState(() {
        _polishFixes = _polishFixes.where((f) => f != fix).toList();
      });
    }
  }

  void _dismissFix(TextFixSuggestion fix) {
    setState(() {
      _polishFixes = _polishFixes.where((f) => f != fix).toList();
    });
  }

  void _insertWord(String bookId, String pageId, String word) {
    final cur = _textController.text;
    final sep = cur.isEmpty || cur.endsWith(' ') ? '' : ' ';
    final next = '$cur$sep$word ';
    _textController.text = next;
    _textController.selection = TextSelection.collapsed(offset: next.length);
    ref.read(libraryProvider.notifier).updatePageText(bookId, pageId, next);
  }

  Future<void> _paintPage(Book book, StoryPage page) async {
    if (_pendingPaints.contains(page.id) || page.status == GenStatus.working) {
      return;
    }
    if (!page.hasText) {
      showSpToast(context, 'Write a few words first, then we can paint it!',
          icon: Icons.info_outline_rounded);
      return;
    }
    final note = _artNoteController.text.trim();
    final reference = book.pages
        .where((p) => p.id == _referencePageId)
        .firstOrNull;
    setState(() => _pendingPaints.add(page.id));
    try {
      await runIllustration(
        context: context,
        ref: ref,
        isCurrent: () {
          if (widget.bookId != book.id) {
            return false;
          }
          final latest = ref.read(bookProvider(book.id));
          return latest != null &&
              !latest.isPublished &&
              latest.pages.elementAtOrNull(_index)?.id == page.id;
        },
        onLimit: () => setState(() => _pendingPaints.remove(page.id)),
        action: () => ref.read(libraryProvider.notifier).illustratePage(
          book.id,
          page.id,
          artNote: note,
          referencePageImagePath: reference?.imagePath,
        ),
      );
    } finally {
      if (mounted) setState(() => _pendingPaints.remove(page.id));
    }
  }

  Future<void> _deletePage(Book book, StoryPage page) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this page?'),
        content: const Text('Its words and picture will be removed.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep it'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final err = await ref
        .read(libraryProvider.notifier)
        .deletePage(book.id, page.id);
    if (!mounted) return;
    if (err != null) {
      showSpToast(context, err, icon: Icons.info_outline_rounded);
      return;
    }
    setState(() => _index = (_index - 1).clamp(0, book.pages.length - 2));
  }

  Future<void> _reopenBook(Book book) async {
    if (_reopening) return;
    setState(() => _reopening = true);
    try {
      final err = await ref.read(libraryProvider.notifier).reopen(book.id);
      if (!mounted) return;
      if (err != null) {
        showSpToast(context, err, icon: Icons.info_outline_rounded);
      } else {
        showSpToast(
          context,
          'Book reopened! You can edit and add pages again.',
          icon: Icons.edit_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _reopening = false);
    }
  }

  Future<void> _passTurn(Book book, String currentAuthorId) async {
    if (_passingTurn) return;
    setState(() => _passingTurn = true);
    try {
      final (nextId, err) = await ref
          .read(libraryProvider.notifier)
          .passTurn(book.id, currentAuthorId);
      if (!mounted) return;
      if (nextId == null) {
        if (err != null) {
          showSpToast(context, err, icon: Icons.info_outline_rounded);
        }
        return;
      }
      final nextKid = ref.read(childrenProvider.notifier).byId(nextId);
      if (nextKid != null) {
        ref.read(activeKidProvider.notifier).enter(nextKid);
        showSpToast(
          context,
          err != null
              ? 'Turn passed to ${nextKid.nickname}! $err'
              : 'Turn passed! Hand the device to ${nextKid.nickname} ${nextKid.avatar.emoji}',
          icon: err != null
              ? Icons.info_outline_rounded
              : Icons.celebration_rounded,
        );
        final updated = ref.read(bookProvider(book.id));
        if (updated != null && updated.pages.isNotEmpty) {
          setState(() => _index = updated.pages.length - 1);
        }
      } else {
        final friendName = book.authorById(nextId)?.nickname ?? 'your friend';
        showSpToast(
          context,
          'Turn handed to $friendName! They can write their page now.',
          icon: Icons.send_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _passingTurn = false);
    }
  }

  Future<void> _addMainPage(Book book, String authorId) async {
    if (_addingPage) return;
    setState(() => _addingPage = true);
    try {
      final (newPage, err) = await ref
          .read(libraryProvider.notifier)
          .insertPageAt(book.id, authorId);
      if (!mounted) return;
      if (err != null) {
        showSpToast(context, err, icon: Icons.info_outline_rounded);
        return;
      }
      if (newPage != null) {
        final updated = ref.read(bookProvider(book.id));
        final idx =
            updated?.pages.indexWhere((p) => p.id == newPage.id) ?? -1;
        setState(() {
          if (idx >= 0) {
            _index = idx;
          } else if (updated != null && updated.pages.isNotEmpty) {
            _index = updated.pages.length - 1;
          }
          _loadedPageId = null;
        });
      }
    } finally {
      if (mounted) setState(() => _addingPage = false);
    }
  }

  Future<void> _openArrangeSheet(
    Book book,
    String currentPageId,
    String authorId,
    bool canAddPage,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: SpColors.paper,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _ArrangePagesSheet(
        book: book,
        currentPageId: currentPageId,
        canInsert: canAddPage,
        onInsertAt: (position) async {
          final (newPage, err) = await ref
              .read(libraryProvider.notifier)
              .insertPageAt(book.id, authorId, position: position);
          if (!mounted) return err;
          if (err != null) return err;
          if (newPage != null) {
            final updated = ref.read(bookProvider(book.id));
            final idx =
                updated?.pages.indexWhere((p) => p.id == newPage.id) ?? -1;
            setState(() {
              if (idx >= 0) _index = idx;
              _loadedPageId = null;
            });
            showSpToast(
              context,
              'Inserted Page ${idx >= 0 ? idx + 1 : position}!',
              icon: Icons.post_add_rounded,
            );
          }
          return null;
        },
        onSaveOrder: (orderedIds) async {
          final err = await ref
              .read(libraryProvider.notifier)
              .reorderMainPages(book.id, orderedIds);
          if (!mounted) return err;
          if (err != null) return err;
          final updated = ref.read(bookProvider(book.id));
          final idx =
              updated?.pages.indexWhere((p) => p.id == currentPageId) ?? -1;
          setState(() {
            if (idx >= 0) _index = idx;
            _loadedPageId = null;
          });
          showSpToast(
            context,
            'Page order updated!',
            icon: Icons.swap_vert_rounded,
          );
          return null;
        },
      ),
    );
  }

  Widget _buildArtDirectorPanel(Book book, StoryPage currentPage, TextTheme t) {
    final paintedOtherPages = <(int, StoryPage)>[
      for (var i = 0; i < book.pages.length; i++)
        if (book.pages[i].id != currentPage.id &&
            book.pages[i].imagePath != null &&
            book.pages[i].imagePath!.isNotEmpty)
          (i + 1, book.pages[i]),
    ];
    final hasActiveDirection =
        _artNoteController.text.trim().isNotEmpty || _referencePageId != null;

    return Container(
      decoration: BoxDecoration(
        color: _artDirectorOpen ? SpColors.grapeSoft.withValues(alpha: 0.45) : SpColors.paper,
        borderRadius: BorderRadius.circular(SpRadii.md),
        border: Border.all(
          color: hasActiveDirection ? SpColors.grape : SpColors.line,
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(SpRadii.md),
            onTap: () => setState(() => _artDirectorOpen = !_artDirectorOpen),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  const Icon(
                    Icons.palette_outlined,
                    size: 18,
                    color: SpColors.grape,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      hasActiveDirection
                          ? 'Picture Direction (active!)'
                          : 'Tell the Painter (optional)',
                      style: t.titleSmall?.copyWith(color: SpColors.grape),
                    ),
                  ),
                  if (MediaQuery.sizeOf(context).width >= 420) ...[
                    const SizedBox(width: 8),
                    Text(
                      _artDirectorOpen ? 'Hide' : 'Customize picture',
                      style: t.bodySmall,
                    ),
                  ],
                  const SizedBox(width: 4),
                  Icon(
                    _artDirectorOpen
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: SpColors.inkSoft,
                  ),
                ],
              ),
            ),
          ),
          if (_artDirectorOpen)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Ask for extra details, camera angle, or a side animal from an earlier page (doesn\'t change your story words):',
                    style: t.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _artNoteController,
                          maxLines: 2,
                          maxLength: 240,
                          onChanged: (val) {
                            _artNotesByPage[currentPage.id] = val;
                            setState(() {});
                          },
                          decoration: const InputDecoration(
                            hintText:
                                'e.g. Include the green turtle from Page 2 peeking behind a rock...',
                            counterText: '',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      VoiceButton(
                        key: ValueKey('voice-art-${currentPage.id}'),
                        size: 44,
                        label: 'Speak',
                        controller: _artNoteController,
                        onChanged: (val) {
                          _artNotesByPage[currentPage.id] = val;
                          setState(() {});
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final tip in const [
                        'Close-up view',
                        'Wide zoomed-out view',
                        'Starry night sky',
                        'Sunny & bright',
                      ])
                        ActionChip(
                          label: Text(tip, style: t.labelSmall),
                          onPressed: () {
                            final cur = _artNoteController.text.trim();
                            _artNoteController.text =
                                cur.isEmpty ? tip : '$cur, $tip';
                            _artNotesByPage[currentPage.id] =
                                _artNoteController.text;
                            setState(() {});
                          },
                        ),
                    ],
                  ),
                  if (paintedOtherPages.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      'Keep an animal or detail looking the same as:',
                      style: t.labelMedium?.copyWith(color: SpColors.inkSoft),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        ChoiceChip(
                          label: const Text('None'),
                          selected: _referencePageId == null,
                          onSelected: (_) {
                            _refPageByPage[currentPage.id] = null;
                            setState(() => _referencePageId = null);
                          },
                        ),
                        for (final (num, p) in paintedOtherPages)
                          ChoiceChip(
                            label: Text('Page $num'),
                            selected: _referencePageId == p.id,
                            onSelected: (_) {
                              _refPageByPage[currentPage.id] = p.id;
                              setState(() => _referencePageId = p.id);
                            },
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final book = ref.watch(bookProvider(widget.bookId));
    final activeKid = ref.watch(activeKidProvider);
    if (book == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('Book not found')),
      );
    }

    final t = Theme.of(context).textTheme;
    final isMyTurn =
        !book.isCollaborative ||
        book.turnMode != TurnMode.takeTurns ||
        book.currentTurnChildId == null ||
        book.currentTurnChildId == activeKid?.id;
    final turnHolder = book.currentTurnChildId == null
        ? null
        : book.authorById(book.currentTurnChildId!);

    // Separate "no visible pages yet" (e.g. friend's turn arrived while earlier
    // pages are still being reviewed) from a missing book.
    if (book.pages.isEmpty) {
      return Scaffold(
        appBar: AppBar(
          title: Text(book.title, overflow: TextOverflow.ellipsis),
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
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: SpCard(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('📖', style: TextStyle(fontSize: 44)),
                    const SizedBox(height: 12),
                    Text(
                      isMyTurn
                          ? 'It\'s your turn to write!'
                          : 'Waiting for ${turnHolder?.nickname ?? "your friend"}\'s first page',
                      style: t.headlineSmall,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      isMyTurn
                          ? 'No earlier pages are visible yet, so tap below to start your page!'
                          : 'Your friend\'s page will appear here once they finish and pass the turn.',
                      style: t.bodyMedium?.copyWith(color: SpColors.inkSoft),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 18),
                    if (isMyTurn && !book.isPublished)
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: SpColors.grape,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _addingPage
                            ? null
                            : () {
                                final authorId =
                                    activeKid?.id ??
                                    (book.authors.isNotEmpty
                                        ? book.authors.first.childId
                                        : '');
                                if (authorId.isEmpty) return;
                                _addMainPage(book, authorId);
                              },
                        icon: const Icon(Icons.edit_rounded),
                        label: const Text('Write Your Page'),
                      )
                    else
                      OutlinedButton.icon(
                        onPressed: () =>
                            ref.read(libraryProvider.notifier).refresh(),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Refresh'),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final safeIndex = _index.clamp(0, book.pages.length - 1);
    final page = book.pages[safeIndex];
    _syncPage(page);

    final author = book.authorById(page.authorChildId);
    final presentChars = book.characters
        .where((c) => page.characterIds.contains(c.id))
        .toList();
    // Strict authorship + published check: a child can only edit/delete/paint
    // their own pages while the book is still in draft.
    final appConfig = ref.watch(currentAppConfigProvider);
    final maxMainPages = book.effectiveMaxMainPages(
      appConfig.maxMainPagesPerBook,
    );
    final atPageLimit =
        maxMainPages != null && book.mainPages.length >= maxMainPages;
    final canEditPage =
        !book.isPublished &&
        (activeKid == null || page.authorChildId == activeKid.id);
    final canAddPage = !book.isPublished && isMyTurn && !atPageLimit;
    final wordCountLabel =
        '${page.wordCount} ${page.wordCount == 1 ? 'word' : 'words'}';

    final illustrationPane = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IllustrationFrame(
          style: book.artStyle,
          imageRef: page.imageRef,
          imagePath: page.imagePath,
          bookId: book.id,
          painting: page.status == GenStatus.working,
          characters: presentChars.isEmpty ? book.characters : presentChars,
          emptyHint: page.hasText
              ? 'Tap "Paint This Page" to bring your words to life!'
              : 'Write or speak what happens on Page ${safeIndex + 1}',
          onReport: () => showReportContentSheet(
            context,
            contentType: ReportedContentType.pageIllustration,
            bookId: book.id,
            targetId: page.id,
            outputExcerpt: page.imagePath ?? page.imageRef,
          ),
        ),
        const SizedBox(height: 12),
        if (book.characters.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(SpRadii.md),
              border: Border.all(color: SpColors.line, width: 1.5),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Who is in this scene?',
                  style: t.labelMedium?.copyWith(color: SpColors.inkSoft),
                ),
                for (final ch in book.characters)
                  FilterChip(
                    label: Text(ch.name),
                    selected: page.characterIds.contains(ch.id),
                    onSelected: canEditPage
                        ? (_) => ref
                              .read(libraryProvider.notifier)
                              .toggleCharacter(book.id, page.id, ch.id)
                        : null,
                  ),
              ],
            ),
          ),
      ],
    );

    final writingPane = SpCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (author != null) ...[
                KidAvatar(
                  avatarKey: author.avatarKey,
                  label: author.nickname,
                  size: 36,
                  color: SpColors.forIndex(book.authorIndex(author.childId)),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      page.isAlternateEnding
                          ? 'Alternate Ending by ${author?.nickname ?? "Author"}'
                          : 'Page ${safeIndex + 1} of ${book.pages.length}',
                      style: t.titleLarge,
                    ),
                    Text(
                      'Written by ${author?.nickname ?? "You"} · ${book.artStyle.name} style',
                      style: t.bodySmall,
                    ),
                  ],
                ),
              ),
              if (MediaQuery.sizeOf(context).width >= 440)
                Pill(
                  label: wordCountLabel,
                  color: SpColors.grape,
                ),
              if (canEditPage && book.pages.length > 1)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Delete this page',
                  onPressed: () => _deletePage(book, page),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
            ],
          ),
          if (MediaQuery.sizeOf(context).width < 440) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: Pill(
                label: wordCountLabel,
                color: SpColors.grape,
              ),
            ),
          ],
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: _textController,
                  readOnly: !canEditPage,
                  maxLines: 6,
                  style: t.bodyLarge?.copyWith(fontSize: 18, height: 1.55),
                  onChanged: (val) => ref
                      .read(libraryProvider.notifier)
                      .updatePageText(book.id, page.id, val),
                  decoration: InputDecoration(
                    hintText: canEditPage
                        ? 'Write or speak what happens here in your own words...'
                        : 'Written by ${author?.nickname ?? "your friend"} (read-only)',
                    enabledBorder: page.note != null
                        ? OutlineInputBorder(
                            borderRadius: BorderRadius.circular(SpRadii.md),
                            borderSide: const BorderSide(
                              color: SpColors.coral,
                              width: 2,
                            ),
                          )
                        : null,
                  ),
                ),
              ),
              if (canEditPage) ...[
                const SizedBox(width: 12),
                VoiceButton(
                  key: ValueKey('voice-story-${page.id}'),
                  label: 'Speak',
                  controller: _textController,
                  onChanged: (val) => ref
                      .read(libraryProvider.notifier)
                      .updatePageText(book.id, page.id, val),
                ),
              ],
            ],
          ),
          if (page.note != null && page.note!.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: SpColors.coralSoft,
                borderRadius: BorderRadius.circular(SpRadii.md),
                border: Border.all(
                  color: SpColors.coral.withValues(alpha: 0.45),
                  width: 1.5,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: SpColors.coral,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      page.note!,
                      softWrap: true,
                      style: t.bodyMedium?.copyWith(
                        color: SpColors.ink,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (canEditPage) ...[
            const SizedBox(height: 14),
            _buildArtDirectorPanel(book, page, t),
          ],
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              if (canEditPage)
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: SpColors.grape,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: page.status == GenStatus.working ||
                          _pendingPaints.contains(page.id)
                      ? null
                      : () => _paintPage(book, page),
                  icon: _pendingPaints.contains(page.id)
                      ? illustrationProgress
                      : const Icon(Icons.brush_rounded),
                  label: Text(
                    page.hasImage ? 'Repaint Scene' : 'Paint This Page',
                  ),
                ),
              if (canEditPage)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: SpColors.sunshineSoft,
                    side: const BorderSide(color: SpColors.sunshine, width: 2),
                  ),
                  onPressed: _coachLoading ? null : () => _askHoot(book, page),
                  icon: const Text('🦉', style: TextStyle(fontSize: 18)),
                  label: const Text("I'm Stuck · Ask Hoot"),
                ),
              if (canEditPage && page.hasText)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: SpColors.mintSoft,
                    side: const BorderSide(color: SpColors.mint, width: 2),
                  ),
                  onPressed:
                      _polishLoading ? null : () => _polishWords(book, page),
                  icon: const Icon(
                    Icons.auto_fix_high_rounded,
                    size: 18,
                    color: SpColors.mint,
                  ),
                  label: const Text('Check Spelling & Grammar'),
                ),
              if (book.isCollaborative &&
                  book.turnMode == TurnMode.takeTurns &&
                  isMyTurn &&
                  !book.isPublished)
                FilledButton.tonalIcon(
                  onPressed: _passingTurn
                      ? null
                      : () => _passTurn(
                          book,
                          activeKid?.id ?? page.authorChildId,
                        ),
                  icon: _passingTurn
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.swap_horiz_rounded),
                  label: Text(
                    _passingTurn ? 'Passing Turn…' : 'Pass Turn to Friend',
                  ),
                ),
            ],
          ),
          if (_coachOpen && canEditPage) ...[
            const SizedBox(height: 16),
            CoachBubble(
              suggestion: _coachSuggestion,
              loading: _coachLoading,
              onWord: (w) => _insertWord(book.id, page.id, w),
              onMore: () => _askHoot(book, page),
              onReport: () {
                final s = _coachSuggestion;
                final excerpt = s == null
                    ? null
                    : [
                        ...s.questions,
                        if (s.wordIdeas.isNotEmpty)
                          'Words: ${s.wordIdeas.join(', ')}',
                      ].join(' | ');
                showReportContentSheet(
                  context,
                  contentType: ReportedContentType.hootResponse,
                  bookId: book.id,
                  targetId: page.id,
                  outputExcerpt: excerpt,
                );
              },
              onClose: () => setState(() => _coachOpen = false),
            ),
          ],
          if (_polishOpen && canEditPage) ...[
            const SizedBox(height: 16),
            PolishBubble(
              fixes: _polishFixes,
              loading: _polishLoading,
              error: _polishError,
              onAccept: (fix) => _acceptFix(book.id, page.id, fix),
              onDismiss: _dismissFix,
              onReport: () {
                final excerpt = _polishFixes
                    .map((f) => '${f.original} -> ${f.replacement} (${f.reason})')
                    .join(' | ');
                showReportContentSheet(
                  context,
                  contentType: ReportedContentType.hootPolish,
                  bookId: book.id,
                  targetId: page.id,
                  outputExcerpt: excerpt,
                );
              },
              onClose: () => setState(() => _polishOpen = false),
            ),
          ],
        ],
      ),
    );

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
          if (!book.isSample)
            IconButton(
              tooltip: 'Story Log & History',
              visualDensity: compactBar ? VisualDensity.compact : null,
              onPressed: () => showBookHistorySheet(
                context,
                ref,
                book.id,
                onRestoredPage: (restoredPageId) {
                  final updated = ref.read(bookProvider(book.id));
                  if (updated == null) return;
                  final idx = updated.pages.indexWhere(
                    (p) => p.id == restoredPageId,
                  );
                  if (idx >= 0) {
                    setState(() {
                      _index = idx;
                      _loadedPageId = null;
                    });
                  }
                },
              ),
              icon: const Icon(Icons.history_rounded),
            ),
          if (!book.isSample)
            IconButton(
              tooltip: 'Edit Title & Story Idea',
              visualDensity: compactBar ? VisualDensity.compact : null,
              onPressed: () => showEditBookMetaDialog(context, ref, book),
              icon: const Icon(Icons.edit_outlined),
            ),
          IconButton(
            tooltip: 'Back to Bookshelf',
            visualDensity: compactBar ? VisualDensity.compact : null,
            onPressed: () {
              FocusManager.instance.primaryFocus?.unfocus();
              context.go('/kid');
            },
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
            border: Border(top: BorderSide(color: SpColors.line, width: 1.5)),
            boxShadow: [
              BoxShadow(
                color: Color(0x122B2350),
                blurRadius: 18,
                offset: Offset(0, -6),
              ),
            ],
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: OutlinedButton.icon(
                  style: compactBar
                      ? OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                        )
                      : null,
                  onPressed: () =>
                      context.push('/kid/book/${book.id}/characters'),
                  icon: const Icon(
                    Icons.face_retouching_natural_rounded,
                    size: 18,
                  ),
                  label: Text(
                    'Characters (${book.characters.length})',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: SpColors.grape,
                    foregroundColor: Colors.white,
                    padding: compactBar
                        ? const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          )
                        : null,
                  ),
                  onPressed: () => context.push('/kid/book/${book.id}/read'),
                  icon: const Icon(Icons.menu_book_rounded, size: 18),
                  label: const Text(
                    'Read & Export',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 40),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1040),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const StudioStepRail(activeStep: 3),
                const SizedBox(height: 14),
                if (book.isPublished && !book.isSample) ...[
                  HootPromptBanner(
                    title: 'This book is finished!',
                    subtitle:
                        'Finished books are locked so nobody changes them by mistake. Want to add more pages or edit?',
                    trailing: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: SpColors.grape,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: _reopening ? null : () => _reopenBook(book),
                      icon: _reopening
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.lock_open_rounded, size: 18),
                      label: Text(_reopening ? 'Reopening…' : 'Reopen to Edit'),
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                if (book.isCollaborative &&
                    book.turnMode == TurnMode.takeTurns &&
                    !isMyTurn &&
                    turnHolder != null) ...[
                  HootPromptBanner(
                    title: 'Waiting for ${turnHolder.nickname}\'s turn!',
                    subtitle:
                        '${turnHolder.nickname} is writing the next part on their device. Tap Refresh to check if they passed the turn back.',
                    trailing: OutlinedButton.icon(
                      onPressed: () =>
                          ref.read(libraryProvider.notifier).refresh(),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Refresh'),
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < book.pages.length; i++) ...[
                        _PageTabPill(
                          label: book.pages[i].isAlternateEnding
                              ? 'Ending (${book.authorById(book.pages[i].authorChildId)?.nickname ?? ""})'
                              : 'Page ${i + 1}',
                          selected: i == safeIndex,
                          hasImage: book.pages[i].hasImage,
                          hasText: book.pages[i].hasText,
                          onTap: () => setState(() => _index = i),
                        ),
                        const SizedBox(width: 8),
                      ],
                      if (canAddPage)
                        ActionChip(
                          avatar: _addingPage
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Add Page'),
                          onPressed: _addingPage
                              ? null
                              : () => _addMainPage(
                                  book,
                                  activeKid?.id ?? page.authorChildId,
                                ),
                        )
                      else if (!book.isPublished && isMyTurn && atPageLimit)
                        Pill(
                          label: 'Page limit ($maxMainPages)',
                          icon: Icons.auto_stories_rounded,
                          color: SpColors.inkSoft,
                        ),
                      if (!book.isPublished &&
                          isMyTurn &&
                          book.mainPages.length >= 2) ...[
                        const SizedBox(width: 8),
                        ActionChip(
                          avatar: const Icon(
                            Icons.swap_vert_rounded,
                            size: 18,
                          ),
                          label: const Text('Arrange'),
                          onPressed: () => _openArrangeSheet(
                            book,
                            page.id,
                            activeKid?.id ?? page.authorChildId,
                            canAddPage,
                          ),
                        ),
                      ],
                      if (!book.isPublished &&
                          book.turnMode == TurnMode.alternateEndings) ...[
                        const SizedBox(width: 8),
                        ActionChip(
                          avatar: const Icon(
                            Icons.call_split_rounded,
                            size: 18,
                          ),
                          label: Text(
                            '+ ${activeKid?.nickname ?? "My"} Ending',
                          ),
                          onPressed: () {
                            ref
                                .read(libraryProvider.notifier)
                                .addPage(
                                  book.id,
                                  activeKid?.id ?? page.authorChildId,
                                  ending: true,
                                );
                            setState(() => _index = book.pages.length);
                          },
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                if (isWide(context))
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 5, child: illustrationPane),
                      const SizedBox(width: 24),
                      Expanded(flex: 6, child: writingPane),
                    ],
                  )
                else
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 360),
                          child: illustrationPane,
                        ),
                      ),
                      const SizedBox(height: 16),
                      writingPane,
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

class _PageTabPill extends StatelessWidget {
  const _PageTabPill({
    required this.label,
    required this.selected,
    required this.hasImage,
    required this.hasText,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool hasImage;
  final bool hasText;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Pressable(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? SpColors.grape : Colors.white,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? SpColors.grape : SpColors.line,
            width: 1.5,
          ),
          boxShadow: [
            BoxShadow(
              color: selected
                  ? SpColors.grape.withValues(alpha: 0.3)
                  : const Color(0x102B2350),
              offset: const Offset(0, 2),
              blurRadius: 0,
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasImage) ...[
              Icon(
                Icons.image_rounded,
                size: 15,
                color: selected ? Colors.white : SpColors.mint,
              ),
              const SizedBox(width: 5),
            ] else if (hasText) ...[
              Icon(
                Icons.edit_rounded,
                size: 14,
                color: selected ? Colors.white : SpColors.sky,
              ),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: t.labelMedium?.copyWith(
                color: selected ? Colors.white : SpColors.ink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ArrangePagesSheet extends StatefulWidget {
  const _ArrangePagesSheet({
    required this.book,
    required this.currentPageId,
    required this.canInsert,
    required this.onInsertAt,
    required this.onSaveOrder,
  });

  final Book book;
  final String currentPageId;
  final bool canInsert;
  final Future<String?> Function(int position) onInsertAt;
  final Future<String?> Function(List<String> orderedIds) onSaveOrder;

  @override
  State<_ArrangePagesSheet> createState() => _ArrangePagesSheetState();
}

class _ArrangePagesSheetState extends State<_ArrangePagesSheet> {
  late List<StoryPage> _pages;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _pages = [...widget.book.mainPages];
  }

  bool get _hasChanges {
    final orig = widget.book.mainPages;
    if (_pages.length != orig.length) return true;
    for (var i = 0; i < _pages.length; i++) {
      if (_pages[i].id != orig[i].id) return true;
    }
    return false;
  }

  void _moveTo(int oldIndex, int newIndex) {
    setState(() {
      final item = _pages.removeAt(oldIndex);
      _pages.insert(newIndex, item);
      _error = null;
    });
  }

  Future<void> _saveOrder() async {
    if (_saving) return;
    if (!_hasChanges) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final err = await widget.onSaveOrder([for (final p in _pages) p.id]);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _saving = false;
        _error = err;
      });
      return;
    }
    Navigator.of(context).pop();
  }

  Future<void> _insertAt(int position) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    // Persist any unsaved reorder first so the inserted page lands where the
    // child expects it in their rearranged sequence.
    if (_hasChanges) {
      final orderErr = await widget.onSaveOrder([for (final p in _pages) p.id]);
      if (!mounted) return;
      if (orderErr != null) {
        setState(() {
          _saving = false;
          _error = orderErr;
        });
        return;
      }
    }
    final err = await widget.onInsertAt(position);
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _saving = false;
        _error = err;
      });
      return;
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.78;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight, maxWidth: 620),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.swap_vert_rounded, color: SpColors.grape),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Arrange Pages', style: t.titleLarge),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              Text(
                'Drag pages or tap the arrows to change their order, or insert a new page in between.',
                style: t.bodySmall,
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: SpColors.coralSoft,
                    borderRadius: BorderRadius.circular(SpRadii.sm),
                  ),
                  child: Text(
                    _error!,
                    style: t.bodySmall?.copyWith(
                      color: SpColors.ink,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              if (widget.canInsert) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _saving ? null : () => _insertAt(1),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Insert at Start'),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Flexible(
                child: ReorderableListView.builder(
                  shrinkWrap: true,
                  buildDefaultDragHandles: false,
                  itemCount: _pages.length,
                  onReorderItem: _saving ? (_, _) {} : _moveTo,
                  itemBuilder: (context, index) {
                    final p = _pages[index];
                    final isCurrent = p.id == widget.currentPageId;
                    final preview = p.text.trim().isEmpty
                        ? '(Blank page)'
                        : p.text.trim();
                    return Padding(
                      key: ValueKey(p.id),
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Material(
                        color: isCurrent
                            ? SpColors.grapeSoft.withValues(alpha: 0.45)
                            : Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(SpRadii.md),
                          side: BorderSide(
                            color: isCurrent ? SpColors.grape : SpColors.line,
                            width: 1.5,
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              ReorderableDragStartListener(
                                index: index,
                                enabled: !_saving,
                                child: const Padding(
                                  padding: EdgeInsets.all(4),
                                  child: Icon(
                                    Icons.drag_handle_rounded,
                                    size: 20,
                                    color: SpColors.inkSoft,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Container(
                                width: 28,
                                height: 28,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: SpColors.grape,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '${index + 1}',
                                  style: t.labelMedium?.copyWith(
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      preview,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: t.bodyMedium?.copyWith(
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    Text(
                                      p.hasImage
                                          ? 'Illustrated · ${p.wordCount}w'
                                          : '${p.wordCount} words',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: t.bodySmall,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 4),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(
                                  width: 30,
                                  height: 30,
                                ),
                                tooltip: 'Move up',
                                onPressed: _saving || index == 0
                                    ? null
                                    : () => _moveTo(index, index - 1),
                                icon: const Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 18,
                                ),
                              ),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(
                                  width: 30,
                                  height: 30,
                                ),
                                tooltip: 'Move down',
                                onPressed:
                                    _saving || index == _pages.length - 1
                                    ? null
                                    : () => _moveTo(index, index + 1),
                                icon: const Icon(
                                  Icons.arrow_downward_rounded,
                                  size: 18,
                                ),
                              ),
                              if (widget.canInsert)
                                IconButton(
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                    width: 30,
                                    height: 30,
                                  ),
                                  tooltip:
                                      'Insert new page after Page ${index + 1}',
                                  onPressed: _saving
                                      ? null
                                      : () => _insertAt(index + 2),
                                  icon: const Icon(
                                    Icons.post_add_rounded,
                                    size: 18,
                                    color: SpColors.grape,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: SpColors.grape,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _saving ? null : _saveOrder,
                    icon: _saving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check_rounded, size: 18),
                    label: Text(_saving ? 'Saving…' : 'Save Order'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
