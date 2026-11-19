import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:storypals/app/age_band_config.dart';
import 'package:storypals/app/theme.dart';
import 'package:storypals/data/models/book_models.dart';
import 'package:storypals/features/book/library_providers.dart';
import 'package:storypals/features/family/family_providers.dart';
import 'package:storypals/services/ai_service.dart';
import 'package:storypals/ui/coach_bubble.dart';
import 'package:storypals/ui/components.dart';
import 'package:storypals/ui/illustration_frame.dart';
import 'package:storypals/ui/voice_button.dart';

class PageEditorScreen extends ConsumerStatefulWidget {
  const PageEditorScreen({super.key, required this.bookId});
  final String bookId;

  @override
  ConsumerState<PageEditorScreen> createState() => _PageEditorScreenState();
}

class _PageEditorScreenState extends ConsumerState<PageEditorScreen> {
  int _index = 0;
  final _textController = TextEditingController();
  String? _loadedPageId;
  HelperSuggestion? _coachSuggestion;
  bool _coachOpen = false;
  bool _coachLoading = false;

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  void _syncPage(StoryPage page) {
    if (_loadedPageId != page.id) {
      _loadedPageId = page.id;
      _textController.text = page.text;
      _coachOpen = false;
      _coachSuggestion = null;
    }
  }

  Future<void> _askHoot(Book book, StoryPage page) async {
    setState(() {
      _coachOpen = true;
      _coachLoading = true;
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

  void _insertWord(String bookId, String pageId, String word) {
    final cur = _textController.text;
    final sep = cur.isEmpty || cur.endsWith(' ') ? '' : ' ';
    final next = '$cur$sep$word ';
    _textController.text = next;
    _textController.selection = TextSelection.collapsed(offset: next.length);
    ref.read(libraryProvider.notifier).updatePageText(bookId, pageId, next);
  }

  Future<void> _paintPage(Book book, StoryPage page) async {
    final err = await ref
        .read(libraryProvider.notifier)
        .illustratePage(book.id, page.id);
    if (err != null && mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
      showSpToast(context, err, icon: Icons.info_outline_rounded);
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
    ref.read(libraryProvider.notifier).deletePage(book.id, page.id);
    setState(() => _index = (_index - 1).clamp(0, book.pages.length - 2));
  }

  void _passTurn(Book book, String currentAuthorId) {
    final nextId = ref
        .read(libraryProvider.notifier)
        .passTurn(book.id, currentAuthorId);
    if (nextId == null) return;
    final nextKid = ref.read(childrenProvider.notifier).byId(nextId);
    if (nextKid != null) {
      ref.read(activeKidProvider.notifier).enter(nextKid);
      showSpToast(
        context,
        'Turn passed! Hand the device to ${nextKid.nickname} ${nextKid.avatar.emoji}',
        icon: Icons.celebration_rounded,
      );
    }
    final updated = ref.read(bookProvider(book.id));
    if (updated != null) {
      setState(() => _index = updated.pages.length - 1);
    }
  }

  @override
  Widget build(BuildContext context) {
    final book = ref.watch(bookProvider(widget.bookId));
    final activeKid = ref.watch(activeKidProvider);
    if (book == null || book.pages.isEmpty) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('Book not found')),
      );
    }

    final safeIndex = _index.clamp(0, book.pages.length - 1);
    final page = book.pages[safeIndex];
    _syncPage(page);

    final config = AgeBandConfig.forBand(activeKid?.ageBand ?? book.ageBand);
    final author = book.authorById(page.authorChildId);
    final presentChars = book.characters
        .where((c) => page.characterIds.contains(c.id))
        .toList();
    final t = Theme.of(context).textTheme;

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
                    onSelected: (_) => ref
                        .read(libraryProvider.notifier)
                        .toggleCharacter(book.id, page.id, ch.id),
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
              Pill(
                label:
                    'Goal: ${config.minWordsPerPage}–${config.maxWordsPerPage}w',
                color: SpColors.grape,
              ),
              if (book.pages.length > 1)
                IconButton(
                  tooltip: 'Delete this page',
                  onPressed: () => _deletePage(book, page),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: _textController,
                  maxLines: 6,
                  style: t.bodyLarge?.copyWith(fontSize: 18, height: 1.55),
                  onChanged: (val) => ref
                      .read(libraryProvider.notifier)
                      .updatePageText(book.id, page.id, val),
                  decoration: InputDecoration(
                    hintText:
                        'Write or speak what happens here in your own words...',
                    errorText: page.note,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              VoiceButton(
                label: 'Speak',
                onText: (words) {
                  final cur = _textController.text.trim();
                  final next = cur.isEmpty ? words : '$cur $words';
                  _textController.text = next;
                  ref
                      .read(libraryProvider.notifier)
                      .updatePageText(book.id, page.id, next);
                },
              ),
            ],
          ),
          const SizedBox(height: 12),
          WordGoalMeter(words: page.wordCount, config: config),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: SpColors.grape,
                  foregroundColor: Colors.white,
                ),
                onPressed: page.status == GenStatus.working
                    ? null
                    : () => _paintPage(book, page),
                icon: const Icon(Icons.brush_rounded),
                label: Text(
                  page.hasImage ? 'Repaint Scene' : 'Paint This Page',
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  backgroundColor: SpColors.sunshineSoft,
                  side: const BorderSide(color: SpColors.sunshine, width: 2),
                ),
                onPressed: _coachLoading ? null : () => _askHoot(book, page),
                icon: const Text('🦉', style: TextStyle(fontSize: 18)),
                label: const Text("I'm Stuck · Ask Hoot"),
              ),
              if (book.isCollaborative && book.turnMode == TurnMode.takeTurns)
                FilledButton.tonalIcon(
                  onPressed: () =>
                      _passTurn(book, activeKid?.id ?? page.authorChildId),
                  icon: const Icon(Icons.swap_horiz_rounded),
                  label: const Text('Pass Turn to Friend'),
                ),
            ],
          ),
          if (_coachOpen) ...[
            const SizedBox(height: 16),
            CoachBubble(
              suggestion: _coachSuggestion,
              loading: _coachLoading,
              onWord: (w) => _insertWord(book.id, page.id, w),
              onMore: () => _askHoot(book, page),
              onClose: () => setState(() => _coachOpen = false),
            ),
          ],
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(book.title, overflow: TextOverflow.ellipsis),
        actions: [
          if (!book.isSample)
            IconButton(
              tooltip: 'Edit Title & Story Idea',
              onPressed: () => showEditBookMetaDialog(context, ref, book),
              icon: const Icon(Icons.edit_outlined),
            ),
          IconButton(
            tooltip: 'Back to Bookshelf',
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
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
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
                  onPressed: () =>
                      context.push('/kid/book/${book.id}/characters'),
                  icon: const Icon(
                    Icons.face_retouching_natural_rounded,
                    size: 18,
                  ),
                  label: Text('Characters (${book.characters.length})'),
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: SpColors.grape,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => context.push('/kid/book/${book.id}/read'),
                  icon: const Icon(Icons.menu_book_rounded, size: 18),
                  label: const Text('Read & Export'),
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
                      if (book.mainPages.length < config.targetPagesPerBook)
                        ActionChip(
                          avatar: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Add Page'),
                          onPressed: () {
                            ref
                                .read(libraryProvider.notifier)
                                .addPage(
                                  book.id,
                                  activeKid?.id ?? page.authorChildId,
                                );
                            setState(() => _index = book.pages.length);
                          },
                        ),
                      if (book.turnMode == TurnMode.alternateEndings) ...[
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
