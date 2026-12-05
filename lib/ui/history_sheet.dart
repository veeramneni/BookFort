import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/ui/components.dart';

/// Human-friendly relative timestamp ("Just now", "5m ago", "2h ago", "3d ago").
String formatRelativeTime(DateTime dt, {DateTime? now}) {
  final diff = (now ?? DateTime.now()).difference(dt);
  if (diff.inSeconds < 45) return 'Just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${months[dt.month - 1]} ${dt.day}';
}

(IconData, Color) _eventBadge(BookEventType type) => switch (type) {
  BookEventType.bookCreated => (Icons.auto_stories_rounded, SpColors.grape),
  BookEventType.bookUpdated => (Icons.edit_rounded, SpColors.sky),
  BookEventType.characterAdded => (
    Icons.face_retouching_natural_rounded,
    SpColors.coral,
  ),
  BookEventType.characterUpdated => (
    Icons.add_reaction_rounded,
    SpColors.coral,
  ),
  BookEventType.pageAdded => (Icons.note_add_rounded, SpColors.sky),
  BookEventType.pagePainted => (Icons.brush_rounded, SpColors.mint),
  BookEventType.pageRestored => (Icons.restore_rounded, SpColors.grape),
  BookEventType.turnPassed => (Icons.swap_horiz_rounded, SpColors.sunshine),
  BookEventType.bookPublished => (Icons.celebration_rounded, SpColors.mint),
  BookEventType.coauthorJoined => (Icons.group_add_rounded, SpColors.coral),
  BookEventType.coauthorRemoved => (
    Icons.person_remove_rounded,
    SpColors.coral,
  ),
};

/// Opens a playful bottom sheet displaying the book's Story Log (change history
/// + 1-tap restore for previous painted page snapshots).
Future<void> showBookHistorySheet(
  BuildContext context,
  WidgetRef ref,
  String bookId, {
  void Function(String pageId)? onRestoredPage,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.65,
      minChildSize: 0.4,
      maxChildSize: 0.9,
      builder: (context, scrollController) => _BookHistorySheetBody(
        bookId: bookId,
        scrollController: scrollController,
        onRestoredPage: onRestoredPage,
      ),
    ),
  );
}

class _BookHistorySheetBody extends ConsumerStatefulWidget {
  const _BookHistorySheetBody({
    required this.bookId,
    required this.scrollController,
    this.onRestoredPage,
  });

  final String bookId;
  final ScrollController scrollController;
  final void Function(String pageId)? onRestoredPage;

  @override
  ConsumerState<_BookHistorySheetBody> createState() =>
      _BookHistorySheetBodyState();
}

class _BookHistorySheetBodyState extends ConsumerState<_BookHistorySheetBody> {
  String? _restoringEventId;

  Future<void> _restore(Book book, BookActivityEvent ev) async {
    setState(() => _restoringEventId = ev.id);
    final err = await ref
        .read(libraryProvider.notifier)
        .restorePageFromEvent(book.id, ev);
    if (!mounted) return;
    setState(() => _restoringEventId = null);
    if (err != null) {
      showSpToast(context, err, icon: Icons.info_outline_rounded);
      return;
    }
    Navigator.of(context).pop();
    widget.onRestoredPage?.call(ev.snapshotPageId!);
    showSpToast(
      context,
      'Restored that version of the page!',
      icon: Icons.restore_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    final book = ref.watch(bookProvider(widget.bookId));
    final t = Theme.of(context).textTheme;
    if (book == null) return const SizedBox.shrink();
    // Collapse consecutive duplicate publish events (from rapid taps) while
    // keeping every distinct paint snapshot available to restore.
    final events = <BookActivityEvent>[];
    for (final ev in book.activity) {
      if (ev.eventType == BookEventType.bookPublished &&
          events.isNotEmpty &&
          events.last.eventType == BookEventType.bookPublished &&
          events.last.summary == ev.summary) {
        continue;
      }
      events.add(ev);
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: SpColors.grapeSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.history_rounded,
                  color: SpColors.grape,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Story Log', style: t.headlineSmall),
                    Text(
                      'See every step you and your co-author made on "${book.title}"',
                      style: t.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: events.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('📖', style: TextStyle(fontSize: 40)),
                          const SizedBox(height: 8),
                          Text(
                            'Your Story Log starts here!',
                            style: t.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Every character you invent, page you paint, and turn you pass will show up here with timestamps.',
                            textAlign: TextAlign.center,
                            style: t.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.separated(
                    controller: widget.scrollController,
                    itemCount: events.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (context, i) {
                      final ev = events[i];
                      final (icon, color) = _eventBadge(ev.eventType);
                      final author = ev.actorChildId == null
                          ? null
                          : book.authorById(ev.actorChildId!);
                      final activeKid = ref.watch(activeKidProvider);
                      final targetPage = ev.snapshotPageId == null
                          ? null
                          : book.pages
                                .where((p) => p.id == ev.snapshotPageId)
                                .firstOrNull;
                      final canRestore =
                          ev.canRestorePage &&
                          !book.isPublished &&
                          targetPage != null &&
                          (activeKid == null ||
                              targetPage.authorChildId == activeKid.id);

                      return SpCard(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (author != null)
                                  KidAvatar(
                                    avatarKey: author.avatarKey,
                                    label: author.nickname,
                                    size: 36,
                                    color: SpColors.forIndex(
                                      book.authorIndex(author.childId),
                                    ),
                                  )
                                else
                                  Container(
                                    width: 36,
                                    height: 36,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: color.withValues(alpha: 0.14),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(icon, size: 18, color: color),
                                  ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(ev.summary, style: t.titleSmall),
                                      const SizedBox(height: 3),
                                      Row(
                                        children: [
                                          Icon(icon, size: 13, color: color),
                                          const SizedBox(width: 4),
                                          Text(
                                            '${ev.eventType.label} · ${formatRelativeTime(ev.createdAt)}',
                                            style: t.bodySmall,
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            if (ev.snapshotText != null &&
                                ev.snapshotText!.trim().isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: SpColors.paper,
                                  borderRadius: BorderRadius.circular(
                                    SpRadii.sm,
                                  ),
                                  border: Border.all(color: SpColors.line),
                                ),
                                child: Text(
                                  '"${ev.snapshotText!.trim()}"',
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: t.bodySmall?.copyWith(
                                    color: SpColors.ink,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ),
                            ],
                            if (canRestore) ...[
                              const SizedBox(height: 8),
                              Align(
                                alignment: Alignment.centerRight,
                                child: OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
                                    ),
                                  ),
                                  onPressed: _restoringEventId != null
                                      ? null
                                      : () => _restore(book, ev),
                                  icon: _restoringEventId == ev.id
                                      ? const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.restore_rounded,
                                          size: 16,
                                        ),
                                  label: Text(
                                    _restoringEventId == ev.id
                                        ? 'Restoring…'
                                        : 'Restore this version',
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
