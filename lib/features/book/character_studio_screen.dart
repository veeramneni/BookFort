import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/features/book/illustration_quota.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/services/content_report_service.dart';
import 'package:bookfort/ui/components.dart';
import 'package:bookfort/ui/history_sheet.dart';
import 'package:bookfort/ui/illustration_frame.dart';
import 'package:bookfort/ui/report_content_sheet.dart';
import 'package:bookfort/ui/voice_button.dart';

class _CharacterIdea {
  const _CharacterIdea({
    required this.emoji,
    required this.name,
    required this.species,
    required this.desc,
  });

  final String emoji;
  final String name;
  final String species;
  final String desc;
}

const _characterIdeas = <_CharacterIdea>[
  _CharacterIdea(
    emoji: '🐉',
    name: 'Pip',
    species: 'Purple Dragon',
    desc: 'Tiny wings, cozy yellow knitted scarf, friendly big eyes',
  ),
  _CharacterIdea(
    emoji: '🐶',
    name: 'Biscuit',
    species: 'Rocket Corgi',
    desc: 'Chubby orange corgi wearing brass goggles and a red jetpack',
  ),
  _CharacterIdea(
    emoji: '🦉',
    name: 'Captain Ollie',
    species: 'Starlight Owl',
    desc: 'Silver feathers, round gold glasses, navy captain hat',
  ),
];

class CharacterStudioScreen extends ConsumerStatefulWidget {
  const CharacterStudioScreen({super.key, required this.bookId});
  final String bookId;

  @override
  ConsumerState<CharacterStudioScreen> createState() =>
      _CharacterStudioScreenState();
}

class _CharacterStudioScreenState extends ConsumerState<CharacterStudioScreen> {
  final _nameController = TextEditingController();
  final _speciesController = TextEditingController();
  final _descController = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _nameController.dispose();
    _speciesController.dispose();
    _descController.dispose();
    super.dispose();
  }

  void _fillCharacterIdea(_CharacterIdea idea) {
    if (_saving) return;
    setState(() {
      _nameController.text = idea.name;
      _speciesController.text = idea.species;
      _descController.text = idea.desc;
      _error = null;
    });
  }

  bool _painting = false;
  String? _paintingCharacterId;

  bool get _current => mounted && (ModalRoute.of(context)?.isCurrent ?? true);

  Future<void> _paint(
    Future<String?> Function() action, {
    String? characterId,
  }) async {
    if (_painting) return;
    final bookId = widget.bookId;
    setState(() {
      _painting = true;
      _paintingCharacterId = characterId;
    });
    try {
      await runIllustration(
        context: context,
        ref: ref,
        isCurrent: () => widget.bookId == bookId,
        action: action,
        onLimit: () {
          setState(() {
            _saving = false;
            _paintingCharacterId = null;
          });
        },
      );
    } finally {
      if (mounted) {
        setState(() {
          _painting = false;
          _paintingCharacterId = null;
        });
      }
    }
  }

  Future<void> _addCharacter(String authorId) async {
    if (_saving) return;
    final submittedName = _nameController.text;
    final submittedSpecies = _speciesController.text;
    final submittedDesc = _descController.text;
    final name = submittedName.trim();
    final species = submittedSpecies.trim();
    final desc = submittedDesc.trim();
    if (name.isEmpty || desc.isEmpty) {
      setState(() => _error = 'Give your character a name and description!');
      return;
    }
    setState(() {
      _error = null;
      _saving = true;
    });

    try {
      await _paint(
        () => ref
            .read(libraryProvider.notifier)
            .addCharacter(
              bookId: widget.bookId,
              name: name,
              species: species.isEmpty ? 'Adventurer' : species,
              description: desc,
              createdBy: authorId,
              onSaved: () {
                if (!mounted) return;
                // Only clear each field if it still holds the submitted value, so
                // newer input can never be erased by an earlier slow save.
                if (_nameController.text == submittedName) {
                  _nameController.clear();
                }
                if (_speciesController.text == submittedSpecies) {
                  _speciesController.clear();
                }
                if (_descController.text == submittedDesc) {
                  _descController.clear();
                }
                setState(() => _saving = false);
              },
            ),
      );
    } finally {
      if (mounted && _saving) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _promptCoAuthorDetail(
    BuildContext context,
    Book book,
    BookCharacter character,
  ) async {
    final kidId = ref.read(activeKidProvider)?.id;
    final detail = await showDialog<String>(
      context: context,
      builder: (_) => _AddCharacterDetailDialog(characterName: character.name),
    );
    if (!_current ||
        widget.bookId != book.id ||
        ref.read(activeKidProvider)?.id != kidId ||
        detail == null ||
        detail.isEmpty) {
      return;
    }
    final notifier = ref.read(libraryProvider.notifier);
    if (notifier.byId(book.id)?.characterById(character.id) == null) return;
    // Adding text is independent of the family's remaining image allowance.
    notifier.addCharacterDetail(book.id, character.id, detail);
    await _paint(
      () => notifier.paintCharacter(book.id, character.id),
      characterId: character.id,
    );
  }

  @override
  Widget build(BuildContext context) {
    final book = ref.watch(bookProvider(widget.bookId));
    final activeKid = ref.watch(activeKidProvider);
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

    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 600;
    final compact = width < 440;
    final t = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: compact ? 4 : null,
        title: Text(
          wide
              ? '${book.title} · Character Workshop'
              : (compact ? 'Characters' : 'Characters · ${book.title}'),
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (!book.isSample)
            IconButton(
              tooltip: 'Story Log & History',
              visualDensity: compact ? VisualDensity.compact : null,
              onPressed: () => showBookHistorySheet(context, ref, book.id),
              icon: const Icon(Icons.history_rounded),
            ),
          if (!book.isSample)
            IconButton(
              tooltip: 'Edit Title & Story Idea',
              visualDensity: compact ? VisualDensity.compact : null,
              onPressed: () => showEditBookMetaDialog(context, ref, book),
              icon: const Icon(Icons.edit_outlined),
            ),
          IconButton(
            tooltip: 'Back to Bookshelf',
            visualDensity: compact ? VisualDensity.compact : null,
            onPressed: () => context.go('/kid'),
            icon: const Icon(Icons.home_rounded),
          ),
          const SizedBox(width: 4),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Container(
          padding: EdgeInsets.fromLTRB(
            compact ? 14 : 20,
            12,
            compact ? 14 : 20,
            14,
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
                  style: compact
                      ? OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                        )
                      : null,
                  onPressed: () => context.go('/kid'),
                  icon: const Icon(Icons.auto_stories_rounded, size: 18),
                  label: const Text(
                    'Bookshelf',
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
                    padding: compact
                        ? const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          )
                        : null,
                  ),
                  onPressed: () => context.go('/kid/book/${book.id}/write'),
                  icon: const Icon(Icons.edit_note_rounded, size: 18),
                  label: const Text(
                    'Write Story Pages',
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
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 48),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const StudioStepRail(activeStep: 2),
                const SizedBox(height: 14),
                HootPromptBanner(
                  title: 'Who stars in "${book.title}"?',
                  subtitle:
                      'Describe your hero once and Hoot locks their look in ${book.artStyle.name} so they match on every page!',
                ),
                const SizedBox(height: 18),
                SpCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SectionTitle(
                        'Invent a Character',
                        subtitle:
                            'Locked in ${book.artStyle.name} so they look identical on every page.',
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            'Quick starter:',
                            style: t.labelMedium?.copyWith(
                              color: SpColors.inkSoft,
                            ),
                          ),
                          for (final idea in _characterIdeas)
                            Pressable(
                              onTap: _saving
                                  ? null
                                  : () => _fillCharacterIdea(idea),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  color: SpColors.paper,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: SpColors.line,
                                    width: 1.5,
                                  ),
                                ),
                                child: Text(
                                  '${idea.emoji} ${idea.name} (${idea.species})',
                                  style: t.labelMedium,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (wide)
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _nameController,
                                enabled: !_saving,
                                decoration: const InputDecoration(
                                  labelText: 'Character Name (e.g. Pip)',
                                  prefixIcon: Icon(
                                    Icons.badge_rounded,
                                    color: SpColors.grape,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: TextField(
                                controller: _speciesController,
                                enabled: !_saving,
                                decoration: const InputDecoration(
                                  labelText:
                                      'Who are they? (e.g. Purple Dragon)',
                                  prefixIcon: Icon(
                                    Icons.pets_rounded,
                                    color: SpColors.coral,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        )
                      else ...[
                        TextField(
                          controller: _nameController,
                          enabled: !_saving,
                          decoration: const InputDecoration(
                            labelText: 'Character Name (e.g. Pip)',
                            prefixIcon: Icon(
                              Icons.badge_rounded,
                              color: SpColors.grape,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _speciesController,
                          enabled: !_saving,
                          decoration: const InputDecoration(
                            labelText: 'Who are they? (e.g. Purple Dragon)',
                            prefixIcon: Icon(
                              Icons.pets_rounded,
                              color: SpColors.coral,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _descController,
                              enabled: !_saving,
                              maxLines: 2,
                              decoration: InputDecoration(
                                labelText: 'What do they wear or look like? (Speak or type)',
                                hintText: 'Tiny wings, yellow knitted scarf, friendly eyes...',
                                errorText: _error,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          VoiceButton(
                            label: 'Speak',
                            controller: _descController,
                            enabled: !_saving,
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: SpColors.grape,
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _saving || _painting
                            ? null
                            : () => _addCharacter(activeKid?.id ?? 'kid-maya'),
                        icon: _saving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.auto_awesome_rounded),
                        label: Text(
                          _saving
                              ? 'Saving Character…'
                              : 'Lock & Paint Character Sheet',
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                SectionTitle(
                  'Cast of Characters (${book.characters.length})',
                  subtitle: book.isCollaborative
                      ? 'Co-authors can tap "+ Detail" on each other\'s characters!'
                      : 'These reference sheets keep your characters consistent across all pages.',
                ),
                const SizedBox(height: 14),
                if (book.characters.isEmpty)
                  SpCard(
                    color: SpColors.paperDeep.withValues(alpha: 0.65),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 20,
                        horizontal: 16,
                      ),
                      child: Column(
                        children: [
                          const Text('🎭', style: TextStyle(fontSize: 36)),
                          const SizedBox(height: 8),
                          Text(
                            'Your stage is ready!',
                            style: t.titleMedium,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Invent 1 to 3 characters above so Hoot can paint them consistently, or tap "Write Story Pages" below to start writing right away.',
                            textAlign: TextAlign.center,
                            style: t.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  LayoutBuilder(
                    builder: (context, c) {
                      final cols = (c.maxWidth / 260).floor().clamp(1, 3);
                      return GridView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: book.characters.length,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          mainAxisSpacing: 16,
                          crossAxisSpacing: 16,
                          childAspectRatio: 0.68,
                        ),
                        itemBuilder: (context, i) {
                          final ch = book.characters[i];
                          return SpCard(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(
                                  child: IllustrationFrame(
                                    style: book.artStyle,
                                    imageRef: ch.imageRef,
                                    imagePath: ch.imagePath,
                                    bookId: book.id,
                                    painting: ch.status == GenStatus.working,
                                    characters: [ch],
                                    emptyHint: ch.fullDescription,
                                    onReport: () => showReportContentSheet(
                                      context,
                                      contentType:
                                          ReportedContentType.characterPortrait,
                                      bookId: book.id,
                                      targetId: ch.id,
                                      outputExcerpt:
                                          ch.imagePath ??
                                          ch.imageRef ??
                                          ch.name,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        ch.name,
                                        style: t.titleMedium,
                                      ),
                                    ),
                                    Pill(
                                      label: ch.species,
                                      color: book.artStyle.color,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  ch.fullDescription,
                                  maxLines: 3,
                                  style: t.bodySmall,
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        style: OutlinedButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(
                                            vertical: 8,
                                            horizontal: 10,
                                          ),
                                        ),
                                        onPressed:
                                            _painting ||
                                                ch.status == GenStatus.working
                                            ? null
                                            : () => _promptCoAuthorDetail(
                                                context,
                                                book,
                                                ch,
                                              ),
                                        icon: const Icon(
                                          Icons.add_reaction_outlined,
                                          size: 16,
                                        ),
                                        label: const Text('+ Detail'),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'Remove character',
                                      onPressed: () => ref
                                          .read(libraryProvider.notifier)
                                          .removeCharacter(book.id, ch.id),
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        size: 20,
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: 'Repaint',
                                      onPressed:
                                          _painting ||
                                              ch.status == GenStatus.working
                                          ? null
                                          : () => _paint(
                                              () => ref
                                                  .read(
                                                    libraryProvider.notifier,
                                                  )
                                                  .paintCharacter(
                                                    book.id,
                                                    ch.id,
                                                  ),
                                              characterId: ch.id,
                                            ),
                                      icon: _paintingCharacterId == ch.id
                                          ? illustrationProgress
                                          : const Icon(
                                              Icons.refresh_rounded,
                                              color: SpColors.grape,
                                            ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          );
                        },
                      );
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AddCharacterDetailDialog extends StatefulWidget {
  const _AddCharacterDetailDialog({required this.characterName});
  final String characterName;

  @override
  State<_AddCharacterDetailDialog> createState() =>
      _AddCharacterDetailDialogState();
}

class _AddCharacterDetailDialogState extends State<_AddCharacterDetailDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() => Navigator.of(context).pop(_controller.text.trim());

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Add a Detail to ${widget.characterName}'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(
          labelText: 'One fun detail (e.g. wears red boots)',
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Add & Repaint')),
      ],
    );
  }
}
