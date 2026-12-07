import 'package:bookfort/core/sharing_guard.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/ui/components.dart';
import 'package:bookfort/ui/voice_button.dart';

class _StorySpark {
  const _StorySpark({
    required this.emoji,
    required this.suggestedTitle,
    required this.idea,
    required this.accent,
  });

  final String emoji;
  final String suggestedTitle;
  final String idea;
  final Color accent;
}

const _ideaSparks = <_StorySpark>[
  _StorySpark(
    emoji: '🐉',
    suggestedTitle: 'The Moon Dragon',
    idea: 'A tiny dragon who is scared of the dark finds a lost baby star.',
    accent: SpColors.grape,
  ),
  _StorySpark(
    emoji: '🤿',
    suggestedTitle: 'Cardboard Submarine',
    idea: 'Two best friends build a submarine out of a cardboard box.',
    accent: SpColors.sky,
  ),
  _StorySpark(
    emoji: '🧁',
    suggestedTitle: 'The Midnight Muffin Cat',
    idea: 'A bakery cat discovers the muffins can grant wishes at midnight.',
    accent: SpColors.coral,
  ),
  _StorySpark(
    emoji: '🛸',
    suggestedTitle: 'Saturday Planet Treehouse',
    idea: 'A treehouse that teleports to a different planet every Saturday.',
    accent: SpColors.mint,
  ),
];

class CreateBookScreen extends ConsumerStatefulWidget {
  const CreateBookScreen({super.key});

  @override
  ConsumerState<CreateBookScreen> createState() => _CreateBookScreenState();
}

class _CreateBookScreenState extends ConsumerState<CreateBookScreen> {
  final _titleController = TextEditingController();
  final _ideaController = TextEditingController();
  String _styleId = artStylePresets.first.id;
  String? _coAuthorId;
  TurnMode _turnMode = TurnMode.takeTurns;
  String? _error;
  bool _creating = false;

  @override
  void dispose() {
    _titleController.dispose();
    _ideaController.dispose();
    super.dispose();
  }

  void _applySpark(_StorySpark spark) {
    setState(() {
      _ideaController.text = spark.idea;
      if (_titleController.text.trim().isEmpty) {
        _titleController.text = spark.suggestedTitle;
      }
      _error = null;
    });
  }

  Future<void> _startBook() async {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _error = 'Give your story a title first!');
      return;
    }
    final active = ref.read(activeKidProvider);
    final allKids = ref.read(childrenProvider);
    if (active == null) return;

    final authors = <ChildProfile>[
      active,
      if (_coAuthorId != null)
        ...allKids.where((c) => c.id == _coAuthorId && c.id != active.id),
    ];

    final notifier = ref.read(libraryProvider.notifier);
    final mode = authors.length > 1 ? _turnMode : TurnMode.solo;
    final Book book;
    if (AppEnv.remote) {
      setState(() {
        _creating = true;
        _error = null;
      });
      try {
        book = await notifier.createBookRemote(
          title: title,
          storyIdea: _ideaController.text,
          artStyleId: _styleId,
          ageBand: active.ageBand,
          authors: authors,
          turnMode: mode,
        );
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _creating = false;
          _error =
              'We could not start your book. Check your connection and try again.';
        });
        return;
      }
      if (!mounted) return;
    } else {
      book = notifier.createBook(
        title: title,
        storyIdea: _ideaController.text,
        artStyleId: _styleId,
        ageBand: active.ageBand,
        authors: authors,
        turnMode: mode,
      );
    }
    if (mounted) {
      FocusManager.instance.primaryFocus?.unfocus();
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
    }
    context.go('/kid/book/${book.id}/characters');
  }

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(activeKidProvider);
    final kids = ref.watch(childrenProvider);
    final friends = kids.where((k) => k.id != active?.id).toList();
    final t = Theme.of(context).textTheme;
    final activeStyle = artStyleById(_styleId);

    var sectionNum = 1;
    final ideaTitle = '${sectionNum++}. Title & Story Idea';
    final friendTitle = friends.isNotEmpty
        ? '${sectionNum++}. Write Solo or With a Friend?'
        : '';
    final styleTitle = '${sectionNum++}. Pick Your Art Style';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Start a New Book'),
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
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 48),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const StudioStepRail(activeStep: 1),
                const SizedBox(height: 14),
                HootPromptBanner(
                  title:
                      'Hi ${active?.nickname ?? "Author"}! What should we write about today?',
                  subtitle:
                      'Tap a Story Spark below to fill in an idea, or speak your own with the microphone!',
                ),
                const SizedBox(height: 18),
                SpCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SectionTitle(
                        ideaTitle,
                        subtitle:
                            'Every word in your book comes from you — Hoot only asks questions and paints.',
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _titleController,
                        style: t.titleMedium,
                        onChanged: (_) {
                          if (_error != null) setState(() => _error = null);
                        },
                        decoration: InputDecoration(
                          labelText: 'Book Title',
                          hintText: 'e.g. The Moon Dragon',
                          prefixIcon: const Icon(
                            Icons.menu_book_rounded,
                            color: SpColors.grape,
                          ),
                          errorText: _error,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _ideaController,
                              maxLines: 3,
                              decoration: const InputDecoration(
                                labelText: 'What is your story about?',
                                hintText:
                                    'Speak or type one or two sentences...',
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          VoiceButton(
                            label: 'Speak',
                            controller: _ideaController,
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          const Icon(
                            Icons.auto_awesome_rounded,
                            size: 18,
                            color: SpColors.grape,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Try a story idea:',
                              style: t.titleSmall?.copyWith(
                                color: SpColors.inkSoft,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      LayoutBuilder(
                        builder: (context, c) {
                          final twoCol = c.maxWidth >= 560;
                          if (twoCol) {
                            return GridView.builder(
                              shrinkWrap: true,
                              physics: const NeverScrollableScrollPhysics(),
                              itemCount: _ideaSparks.length,
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: 2,
                                    mainAxisSpacing: 10,
                                    crossAxisSpacing: 10,
                                    mainAxisExtent: 94,
                                  ),
                              itemBuilder: (_, i) => _SparkCard(
                                spark: _ideaSparks[i],
                                selected:
                                    _ideaController.text.trim() ==
                                    _ideaSparks[i].idea,
                                onTap: () => _applySpark(_ideaSparks[i]),
                              ),
                            );
                          }
                          return Column(
                            children: [
                              for (final spark in _ideaSparks)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: _SparkCard(
                                    spark: spark,
                                    selected:
                                        _ideaController.text.trim() ==
                                        spark.idea,
                                    onTap: () => _applySpark(spark),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                if (friends.isNotEmpty) ...[
                  SpCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SectionTitle(
                          friendTitle,
                          subtitle:
                              'Write together: take turns on pages, or each write your own ending.',
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            _AuthorModeTile(
                              emoji: active?.avatar.emoji ?? '✨',
                              label: 'Just ${active?.nickname ?? "Me"}',
                              subtitle: 'Solo adventure',
                              selected: _coAuthorId == null,
                              color: SpColors.grape,
                              onTap: () =>
                                  setState(() => _coAuthorId = null),
                            ),
                            for (final f in friends)
                              _AuthorModeTile(
                                emoji: f.avatar.emoji,
                                label: 'With ${f.nickname}',
                                subtitle: 'Co-authors!',
                                selected: _coAuthorId == f.id,
                                color: SpColors.coral,
                                onTap: () =>
                                    setState(() => _coAuthorId = f.id),
                              ),
                          ],
                        ),
                        if (_coAuthorId != null) ...[
                          const Text(onlineSafetyMessage),
                          const SizedBox(height: 14),
                          SegmentedButton<TurnMode>(
                            segments: const [
                              ButtonSegment(
                                value: TurnMode.takeTurns,
                                icon: Icon(Icons.swap_horiz_rounded),
                                label: Text('Take Turns on Pages'),
                              ),
                              ButtonSegment(
                                value: TurnMode.alternateEndings,
                                icon: Icon(Icons.call_split_rounded),
                                label: Text('Two Alternate Endings'),
                              ),
                            ],
                            selected: {_turnMode},
                            onSelectionChanged: (next) =>
                                setState(() => _turnMode = next.first),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
                SpCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SectionTitle(
                        styleTitle,
                        subtitle:
                            'Every character and page will be painted in this style.',
                      ),
                      const SizedBox(height: 16),
                      LayoutBuilder(
                        builder: (context, c) {
                          final cols = (c.maxWidth / 220).floor().clamp(2, 3);
                          final ratio = c.maxWidth < 340 ? 0.68 : 0.84;
                          return GridView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            itemCount: artStylePresets.length,
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: cols,
                                  mainAxisSpacing: 14,
                                  crossAxisSpacing: 14,
                                  childAspectRatio: ratio,
                                ),
                            itemBuilder: (_, i) {
                              final style = artStylePresets[i];
                              final selected = style.id == _styleId;
                              return _ArtStyleTile(
                                style: style,
                                selected: selected,
                                onTap: () =>
                                    setState(() => _styleId = style.id),
                              );
                            },
                          );
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                SpCard(
                  padding: const EdgeInsets.all(16),
                  color: Colors.white,
                  border: Border.all(
                    color: activeStyle.color.withValues(alpha: 0.45),
                    width: 2,
                  ),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: activeStyle.color,
                                width: 2,
                              ),
                              image: DecorationImage(
                                image: AssetImage(activeStyle.previewAsset),
                                fit: BoxFit.cover,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Flexible(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Painting in ${activeStyle.name}',
                                  style: t.titleSmall,
                                ),
                                Text(activeStyle.tagline, style: t.bodySmall),
                              ],
                            ),
                          ),
                        ],
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: SpColors.grape,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 22,
                            vertical: 16,
                          ),
                        ),
                        onPressed: _creating ? null : _startBook,
                        icon: _creating
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.arrow_forward_rounded),
                        label: Text(
                          _creating
                              ? 'Starting your book…'
                              : 'Next: Invent Your Characters',
                        ),
                      ),
                    ],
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

class _SparkCard extends StatelessWidget {
  const _SparkCard({
    required this.spark,
    required this.selected,
    required this.onTap,
  });

  final _StorySpark spark;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Pressable(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: selected
              ? spark.accent.withValues(alpha: 0.12)
              : SpColors.paper,
          borderRadius: BorderRadius.circular(SpRadii.md),
          border: Border.all(
            color: selected ? spark.accent : SpColors.line,
            width: selected ? 2.5 : 1.5,
          ),
          boxShadow: [
            BoxShadow(
              color: selected
                  ? spark.accent.withValues(alpha: 0.22)
                  : const Color(0x122B2350),
              offset: const Offset(0, 3),
              blurRadius: 0,
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: spark.accent.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(spark.emoji, style: const TextStyle(fontSize: 22)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                spark.idea,
                style: t.bodyMedium?.copyWith(
                  color: SpColors.ink,
                  height: 1.3,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              selected
                  ? Icons.check_circle_rounded
                  : Icons.add_circle_outline_rounded,
              color: selected ? spark.accent : SpColors.inkSoft,
              size: 22,
            ),
          ],
        ),
      ),
    );
  }
}

class _AuthorModeTile extends StatelessWidget {
  const _AuthorModeTile({
    required this.emoji,
    required this.label,
    required this.subtitle,
    required this.selected,
    required this.color,
    required this.onTap,
  });

  final String emoji;
  final String label;
  final String subtitle;
  final bool selected;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Pressable(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: selected ? color.withValues(alpha: 0.12) : SpColors.paper,
          borderRadius: BorderRadius.circular(SpRadii.md),
          border: Border.all(
            color: selected ? color : SpColors.line,
            width: selected ? 2.5 : 1.5,
          ),
          boxShadow: [
            BoxShadow(
              color: selected
                  ? color.withValues(alpha: 0.25)
                  : const Color(0x122B2350),
              offset: const Offset(0, 3),
              blurRadius: 0,
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 26)),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label, style: t.titleSmall),
                  Text(subtitle, style: t.bodySmall),
                ],
              ),
            ),
            if (selected) ...[
              const SizedBox(width: 10),
              Icon(Icons.check_circle_rounded, color: color, size: 20),
            ],
          ],
        ),
      ),
    );
  }
}

class _ArtStyleTile extends StatelessWidget {
  const _ArtStyleTile({
    required this.style,
    required this.selected,
    required this.onTap,
  });

  final ArtStylePreset style;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Pressable(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(SpRadii.md),
          border: Border.all(
            color: selected ? style.color : SpColors.line,
            width: selected ? 3 : 1.5,
          ),
          color: selected
              ? style.color.withValues(alpha: 0.12)
              : SpColors.paper,
          boxShadow: [
            BoxShadow(
              color: selected
                  ? style.color.withValues(alpha: 0.32)
                  : const Color(0x142B2350),
              offset: const Offset(0, 4),
              blurRadius: selected ? 10 : 0,
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
                    child: ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(SpRadii.sm),
                        bottom: Radius.circular(8),
                      ),
                      child: Image.asset(
                        style.previewAsset,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                  if (selected)
                    Positioned(
                      top: 12,
                      right: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: style.color,
                          borderRadius: BorderRadius.circular(999),
                          boxShadow: SpShadows.soft,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.check_rounded,
                              size: 14,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              'Picked',
                              style: t.labelSmall?.copyWith(
                                color: Colors.white,
                                letterSpacing: 0.2,
                              ),
                            ),
                          ],
                        ),
                      ).animate().scale(
                        duration: 180.ms,
                        curve: Curves.easeOutBack,
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    style.name,
                    style: t.titleSmall?.copyWith(
                      color: selected ? style.color : SpColors.ink,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    style.tagline,
                    style: t.bodySmall?.copyWith(
                      fontSize: 12,
                      color: SpColors.inkSoft,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
