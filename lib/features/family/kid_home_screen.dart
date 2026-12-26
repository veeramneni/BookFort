import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/core/feature_flags.dart';
import 'package:bookfort/core/parental_gate_dialog.dart';
import 'package:bookfort/core/pin_dialog.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/ui/book_cover.dart';
import 'package:bookfort/ui/components.dart';
import 'package:bookfort/ui/privacy_policy_screen.dart';

class KidHomeScreen extends ConsumerStatefulWidget {
  const KidHomeScreen({super.key});

  @override
  ConsumerState<KidHomeScreen> createState() => _KidHomeScreenState();
}

class _KidHomeScreenState extends ConsumerState<KidHomeScreen>
    with WidgetsBindingObserver {
  RealtimeChannel? _booksChannel;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (AppEnv.remote) {
      _subscribeToTurnUpdates();
    }
  }

  void _subscribeToTurnUpdates() {
    try {
      final client = ref.read(supabaseClientProvider);
      _booksChannel = client
          .channel('kid-shelf-turn-updates')
          .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: 'books',
            callback: (_) {
              if (mounted) {
                ref.read(libraryProvider.notifier).refresh();
              }
            },
          )
          .subscribe();
    } catch (_) {
      // Realtime optional; manual refresh & lifecycle resume still work.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && AppEnv.remote && mounted) {
      ref.read(libraryProvider.notifier).refresh();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_booksChannel != null) {
      try {
        ref.read(supabaseClientProvider).removeChannel(_booksChannel!);
      } catch (_) {}
    }
    super.dispose();
  }

  Future<void> _exitKidMode(BuildContext context, WidgetRef ref) async {
    if (!kEnableParentalGates) {
      ref.read(activeKidProvider.notifier).exit();
      return;
    }
    final ok = await showParentalGateDialog(
      context,
      reason: 'Ask a parent to solve this to open Parent Studio:',
    );
    if (ok) {
      ref.read(activeKidProvider.notifier).exit();
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = ref.watch(activeKidProvider);
    final kids = ref.watch(childrenProvider);
    final allBooks = ref.watch(libraryProvider);
    if (child == null) return const SizedBox.shrink();

    // Filter the kid's bookshelf to books they author (plus the shared sample book).
    // The full family library remains visible in Parent Studio.
    final books = allBooks
        .where(
          (b) => b.isSample || b.authors.any((a) => a.childId == child.id),
        )
        .toList();

    final featured = books.isNotEmpty ? books.first : null;
    final t = Theme.of(context).textTheme;
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 600;
    final compact = width < 480;
    final ultraCompact = width < 380;
    final isRemote = ref.watch(isRemoteModeProvider);

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 72,
        titleSpacing: compact ? 12 : null,
        title: Row(
          children: [
            KidAvatar.child(child, size: compact ? 38 : 44, ring: true),
            SizedBox(width: compact ? 8 : 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${child.nickname}\'s Bookshelf',
                    style: compact ? t.titleMedium : t.titleLarge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    compact ? 'Story Studio' : 'Young Author Studio',
                    style: t.bodySmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          if (isRemote)
            IconButton(
              tooltip: 'Check for friend updates',
              visualDensity: compact ? VisualDensity.compact : null,
              onPressed: () async {
                await ref.read(libraryProvider.notifier).refresh();
                if (context.mounted) {
                  showSpToast(
                    context,
                    'Bookshelf refreshed!',
                    icon: Icons.sync_rounded,
                  );
                }
              },
              icon: const Icon(Icons.refresh_rounded),
            ),
          if (kids.length > 1)
            PopupMenuButton<ChildProfile>(
              tooltip: 'Switch young author',
              onSelected: (next) async {
                if (kEnableParentalGates &&
                    next.id != child.id &&
                    next.hasPin) {
                  if (!await showPinDialog(context, next)) return;
                }
                ref.read(activeKidProvider.notifier).enter(next);
              },
              itemBuilder: (_) => [
                for (final k in kids)
                  PopupMenuItem(
                    value: k,
                    child: Row(
                      children: [
                        KidAvatar.child(k, size: 28),
                        const SizedBox(width: 10),
                        Text('Switch to ${k.nickname}'),
                      ],
                    ),
                  ),
              ],
              child: compact
                  ? const Padding(
                      padding: EdgeInsets.all(6),
                      child: Icon(
                        Icons.swap_horiz_rounded,
                        color: SpColors.coral,
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 8,
                      ),
                      child: Pill(
                        label: wide ? 'Switch Author' : 'Switch',
                        icon: Icons.swap_horiz_rounded,
                        color: SpColors.coral,
                      ),
                    ),
            ),
          if (ultraCompact)
            IconButton(
              tooltip: 'Parent Mode',
              visualDensity: VisualDensity.compact,
              onPressed: () => _exitKidMode(context, ref),
              icon: const Icon(Icons.tune_rounded),
            )
          else
            TextButton.icon(
              style: compact
                  ? TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 6,
                      ),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: t.labelMedium,
                    )
                  : null,
              onPressed: () => _exitKidMode(context, ref),
              icon: Icon(Icons.tune_rounded, size: compact ? 16 : 18),
              label: Text(wide ? 'Parent Mode' : 'Parent'),
            ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: SpColors.grape,
        foregroundColor: Colors.white,
        onPressed: () => context.push('/kid/new-book'),
        icon: const Icon(Icons.auto_fix_high_rounded),
        label: Text(
          books.isEmpty ? 'Create your first book' : 'Start a New Book',
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 100),
            children: [
              if (ref.watch(syncErrorProvider) != null) ...[
                _SyncBanner(
                  message: ref.watch(syncErrorProvider)!,
                  onRetry: () =>
                      ref.read(libraryProvider.notifier).retryPendingSync(),
                ),
                const SizedBox(height: 12),
              ],
              HootPromptBanner(
                title: 'Ready to write a picture book, ${child.nickname}?',
                subtitle:
                    'You invent the heroes and write the words — I only ask helpful questions and paint your scenes!',
              ),
              const SizedBox(height: 18),
              if (featured != null) ...[
                _FeaturedBanner(book: featured, activeChild: child)
                    .animate()
                    .fadeIn(duration: 320.ms)
                    .slideY(begin: 0.04, curve: Curves.easeOut),
                const SizedBox(height: 28),
              ],
              const SectionTitle(
                'Your Illustrated Books',
                subtitle:
                    '100% written by kids — Hoot only asks questions and paints!',
              ),
              const SizedBox(height: 16),
              LayoutBuilder(
                builder: (context, constraints) {
                  final cols = (constraints.maxWidth / 250).floor().clamp(1, 3);
                  return GridView.builder(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: books.length,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      mainAxisSpacing: 16,
                      crossAxisSpacing: 16,
                      childAspectRatio: 0.76,
                    ),
                    itemBuilder: (context, index) =>
                        _ShelfBookCard(book: books[index]),
                  );
                },
              ),
              Center(
                child: TextButton.icon(
                  onPressed: () => openPrivacyPolicy(context),
                  icon: const Icon(Icons.privacy_tip_outlined, size: 18),
                  label: const Text('Privacy Policy'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SyncBanner extends StatelessWidget {
  const _SyncBanner({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return SpCard(
      color: SpColors.coralSoft,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          const Icon(Icons.cloud_off_rounded, color: SpColors.coral),
          const SizedBox(width: 10),
          Expanded(child: Text(message)),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}

class _FeaturedBanner extends StatelessWidget {
  const _FeaturedBanner({required this.book, required this.activeChild});
  final Book book;
  final ChildProfile activeChild;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final isMyTurn =
        book.turnMode == TurnMode.takeTurns &&
        book.currentTurnChildId == activeChild.id;
    final turnAuthor = book.currentTurnChildId == null
        ? null
        : book.authorById(book.currentTurnChildId!);
    final waitingForFriend =
        book.isCollaborative &&
        book.turnMode == TurnMode.takeTurns &&
        !isMyTurn &&
        turnAuthor != null;

    return SpCard(
      padding: const EdgeInsets.all(22),
      color: Colors.white,
      border: Border.all(color: SpColors.line, width: 1.5),
      child: LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth >= 560;
          final cover = BookCover(book: book, width: wide ? 175 : 138);
          final info = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  Pill(
                    label: book.isSample
                        ? 'Featured Storybook'
                        : (book.isPublished ? 'Published Book' : 'In Progress'),
                    icon: Icons.auto_stories_rounded,
                    color: SpColors.grape,
                  ),
                  Pill(label: book.artStyle.name, color: book.artStyle.color),
                  if (isMyTurn)
                    const Pill(
                      label: 'Your Turn!',
                      icon: Icons.bolt_rounded,
                      color: SpColors.coral,
                    ),
                  if (waitingForFriend)
                    Pill(
                      label: 'Waiting for ${turnAuthor.nickname}',
                      icon: Icons.hourglass_top_rounded,
                      color: SpColors.sky,
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text(book.title, style: t.headlineMedium),
              const SizedBox(height: 4),
              Row(
                children: [
                  AuthorStack(authors: book.authors, size: 28),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Written by ${book.byline} · ${book.pages.length} pages · ${book.totalWords} words',
                      style: t.bodySmall,
                    ),
                  ),
                ],
              ),
              if (book.storyIdea.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  book.storyIdea,
                  style: t.bodyMedium?.copyWith(color: SpColors.inkSoft),
                ),
              ],
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: SpColors.grape,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => context.push('/kid/book/${book.id}/read'),
                    icon: const Icon(Icons.menu_book_rounded),
                    label: const Text('Read Book'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () => context.push('/kid/book/${book.id}/write'),
                    icon: const Icon(Icons.edit_rounded),
                    label: const Text('Write & Illustrate'),
                  ),
                  TextButton.icon(
                    onPressed: () =>
                        context.push('/kid/book/${book.id}/characters'),
                    icon: const Icon(Icons.face_retouching_natural_rounded),
                    label: Text('Characters (${book.characters.length})'),
                  ),
                ],
              ),
            ],
          );

          if (wide) {
            return Row(
              children: [
                cover,
                const SizedBox(width: 24),
                Expanded(child: info),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: cover),
              const SizedBox(height: 16),
              info,
            ],
          );
        },
      ),
    );
  }
}

class _ShelfBookCard extends ConsumerWidget {
  const _ShelfBookCard({required this.book});
  final Book book;

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    if (kEnableParentalGates) {
      final gateOk = await showParentalGateDialog(
        context,
        reason: 'Ask a parent to solve this to delete "${book.title}":',
      );
      if (!gateOk || !context.mounted) return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete "${book.title}"?'),
        content: const Text(
          'This permanently removes the whole book, its pages and characters.',
        ),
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
    if (ok == true) ref.read(libraryProvider.notifier).deleteBook(book.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    return SpCard(
      padding: const EdgeInsets.all(14),
      onTap: () => context.push('/kid/book/${book.id}/read'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Center(
              child: BookCover(book: book, width: 155, showTitle: true),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            book.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: t.titleMedium,
          ),
          const SizedBox(height: 2),
          Text(
            'by ${book.byline} · ${book.pages.length} pages',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.bodySmall,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: FilledButton.tonal(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                  onPressed: () => context.push('/kid/book/${book.id}/write'),
                  child: const Text('Edit'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: SpColors.grape,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                  onPressed: () => context.push('/kid/book/${book.id}/read'),
                  child: const Text('Read'),
                ),
              ),
              if (!book.isSample)
                IconButton(
                  tooltip: 'Delete book',
                  onPressed: () => _confirmDelete(context, ref),
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
