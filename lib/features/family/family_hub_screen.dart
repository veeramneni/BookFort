import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/core/keyboard_utils.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/features/auth/onboarding_providers.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/features/family/invite_dialogs.dart';
import 'package:bookfort/services/review_service.dart';
import 'package:bookfort/services/subscription_service.dart';
import 'package:bookfort/ui/avatar_picker.dart';
import 'package:bookfort/ui/components.dart';
import 'package:bookfort/ui/history_sheet.dart';

class FamilyHubScreen extends ConsumerStatefulWidget {
  const FamilyHubScreen({super.key});

  @override
  ConsumerState<FamilyHubScreen> createState() => _FamilyHubScreenState();
}

class _FamilyHubScreenState extends ConsumerState<FamilyHubScreen> {
  bool _engagementReviewChecked = false;
  bool _engagementReviewScheduled = false;

  @override
  void initState() {
    super.initState();
    _scheduleEngagementReviewCheck();
  }

  void _scheduleEngagementReviewCheck() {
    if (_engagementReviewChecked || _engagementReviewScheduled) return;
    _engagementReviewScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _engagementReviewScheduled = false;
      if (!mounted || _engagementReviewChecked) return;
      if (ModalRoute.of(context)?.isCurrent != true) return;
      final children = ref.read(childrenProvider);
      final books = ref.read(libraryProvider);
      if (children.isEmpty || !ReviewService.hasEnoughEngagement(books)) {
        return;
      }
      _engagementReviewChecked = true;
      ref
          .read(reviewServiceProvider)
          .maybeRequestReviewForParentStudio(
            books: books,
            hasChildren: children.isNotEmpty,
          );
    });
  }

  Future<void> _openAddChildDialog(BuildContext context, WidgetRef ref) async {
    final firstAuthor = ref.read(childrenProvider).isEmpty;
    await showDialog<void>(
      barrierDismissible: false,
      context: context,
      builder: (_) => _AddChildDialog(ref: ref, firstAuthor: firstAuthor),
    );
  }

  Future<void> _exportBookPdf(
    BuildContext context,
    WidgetRef ref,
    Book book,
  ) async {
    final exported = await exportBookPdfWithRecovery(context, ref, book);
    if (exported && mounted) {
      await ref
          .read(reviewServiceProvider)
          .maybeRequestReviewAfterPdfExport(book: book);
    }
  }

  @override
  Widget build(BuildContext context) {
    final children = ref.watch(childrenProvider);
    final books = ref.watch(libraryProvider);
    final pendingDraft = ref.watch(pendingChildDraftProvider);
    final isRemote = ref.watch(isRemoteModeProvider);
    // Pre-warm subscription state so opening Settings renders immediately
    // without a visible loading jump.
    ref.listen(subscriptionProvider, (_, _) {});
    ref.listen<List<Book>>(libraryProvider, (_, next) {
      if (!_engagementReviewChecked &&
          ref.read(childrenProvider).isNotEmpty &&
          ReviewService.hasEnoughEngagement(next)) {
        _scheduleEngagementReviewCheck();
      }
    });
    ref.listen<List<ChildProfile>>(childrenProvider, (_, next) {
      if (!_engagementReviewChecked &&
          next.isNotEmpty &&
          ReviewService.hasEnoughEngagement(ref.read(libraryProvider))) {
        _scheduleEngagementReviewCheck();
      }
    });
    final t = Theme.of(context).textTheme;
    final width = MediaQuery.sizeOf(context).width;
    final compactAppBar = width < 520;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: compactAppBar ? 4 : null,
        leading: children.isEmpty
            ? null
            : IconButton(
                tooltip: 'Back to Bookshelf',
                onPressed: () =>
                    ref.read(activeKidProvider.notifier).enter(children.first),
                icon: const Icon(Icons.home_rounded),
              ),
        title: const Text(
          'Parent Studio',
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: 'Settings',
            visualDensity: compactAppBar ? VisualDensity.compact : null,
            onPressed: () => context.push('/family/settings'),
            icon: const Icon(Icons.settings_outlined),
          ),
          if (isRemote && !compactAppBar)
            IconButton(
              tooltip: 'Sign out',
              onPressed: () async {
                ref.read(pendingChildDraftProvider.notifier).clear();
                ref.read(activeKidProvider.notifier).exit();
                await ref.read(subscriptionServiceProvider).logOut();
                await ref.read(supabaseClientProvider).auth.signOut();
              },
              icon: const Icon(Icons.logout_rounded),
            ),
          if (children.isNotEmpty && !compactAppBar)
            FilledButton.tonalIcon(
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
              ),
              onPressed: () => _openAddChildDialog(context, ref),
              icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
              label: const Text('Add Child'),
            ),
          SizedBox(width: compactAppBar ? 4 : 12),
        ],
      ),
      body: children.isEmpty
          ? (pendingDraft != null && isRemote
                ? _SettingUpBookshelf(draft: pendingDraft)
                : _FirstAuthorWelcome(
                    onStart: () => _openAddChildDialog(context, ref),
                  ))
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 860),
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    SectionTitle(
                      'Young Authors',
                      subtitle:
                          'Choose who’s holding the device. Their stories are waiting.',
                      trailing: compactAppBar
                          ? FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                              ),
                              onPressed: () =>
                                  _openAddChildDialog(context, ref),
                              icon: const Icon(
                                Icons.person_add_alt_1_rounded,
                                size: 18,
                              ),
                              label: const Text('Add Child'),
                            )
                          : null,
                    ),
                    const SizedBox(height: 12),
                    for (final child in children)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: SpCard(
                          padding: const EdgeInsets.all(16),
                          onTap: () =>
                              ref.read(activeKidProvider.notifier).enter(child),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final wide = constraints.maxWidth >= 420;
                              return Row(
                                children: [
                                  KidAvatar.child(
                                    child,
                                    size: wide ? 54 : 46,
                                    ring: true,
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          child.nickname,
                                          style: t.titleLarge,
                                        ),
                                        Text(
                                          'Young Author',
                                          style: t.bodySmall,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  if (constraints.maxWidth < 340)
                                    IconButton.filled(
                                      tooltip: 'Open Bookshelf',
                                      onPressed: () => ref
                                          .read(activeKidProvider.notifier)
                                          .enter(child),
                                      icon: const Icon(
                                        Icons.play_arrow_rounded,
                                      ),
                                    )
                                  else
                                    FilledButton.icon(
                                      onPressed: () => ref
                                          .read(activeKidProvider.notifier)
                                          .enter(child),
                                      icon: const Icon(
                                        Icons.play_arrow_rounded,
                                      ),
                                      label: Text(
                                        wide ? 'Open Bookshelf' : 'Bookshelf',
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                    const SizedBox(height: 24),
                    SectionTitle(
                      'Family Books & Authorship Meter',
                      subtitle:
                          'Review every co-authored story, invite a friend\'s family, or export 8×8" PDFs.',
                      trailing: isRemote && children.isNotEmpty
                          ? FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                              ),
                              onPressed: () => showJoinFriendBookDialog(
                                context,
                                ref,
                                children: children,
                              ),
                              icon: const Icon(Icons.vpn_key_rounded, size: 18),
                              label: const Text('Join with Code'),
                            )
                          : null,
                    ),
                    const SizedBox(height: 12),
                    for (final book in books)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: SpCard(
                          padding: const EdgeInsets.all(16),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final details = Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(book.title, style: t.titleMedium),
                                  const SizedBox(height: 4),
                                  Text(
                                    'By ${book.byline} · ${book.pages.length} pages · ${book.totalWords} words (100% kid-written)',
                                    style: t.bodySmall,
                                  ),
                                ],
                              );
                              final myChildIds = {
                                for (final c in children) c.id,
                              };
                              final ownerAuthor = book.ownerAuthor;
                              final isOwnedByMyFamily =
                                  ownerAuthor != null &&
                                  myChildIds.contains(ownerAuthor.childId);
                              final removableCoauthor = isOwnedByMyFamily
                                  ? book.coauthors.firstOrNull
                                  : null;
                              final myCoauthor = !isOwnedByMyFamily
                                  ? book.coauthors
                                        .where(
                                          (a) => myChildIds.contains(a.childId),
                                        )
                                        .firstOrNull
                                  : null;
                              final canInvite =
                                  isRemote &&
                                  !book.isSample &&
                                  book.authors.length < 2 &&
                                  isOwnedByMyFamily;
                              final canRemoveCoauthor =
                                  !book.isSample && removableCoauthor != null;
                              final canLeaveBook =
                                  !book.isSample && myCoauthor != null;
                              final actions = Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  if (canInvite)
                                    FilledButton.tonalIcon(
                                      onPressed: () => showInviteFriendDialog(
                                        context,
                                        ref,
                                        book: book,
                                        inviterChildId: ownerAuthor.childId,
                                      ),
                                      icon: const Icon(
                                        Icons.group_add_rounded,
                                        size: 18,
                                      ),
                                      label: const Text('Invite Friend'),
                                    ),
                                  if (canRemoveCoauthor)
                                    OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: Theme.of(
                                          context,
                                        ).colorScheme.error,
                                      ),
                                      onPressed: () => showRemoveCoauthorDialog(
                                        context,
                                        ref,
                                        book: book,
                                        coauthor: removableCoauthor,
                                        leavingSharedBook: false,
                                        isSameFamilyCoauthor: myChildIds
                                            .contains(
                                              removableCoauthor.childId,
                                            ),
                                      ),
                                      icon: const Icon(
                                        Icons.person_remove_rounded,
                                        size: 18,
                                      ),
                                      label: const Text('Remove Co-Author'),
                                    ),
                                  if (canLeaveBook)
                                    OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: Theme.of(
                                          context,
                                        ).colorScheme.error,
                                      ),
                                      onPressed: () => showRemoveCoauthorDialog(
                                        context,
                                        ref,
                                        book: book,
                                        coauthor: myCoauthor,
                                        leavingSharedBook: true,
                                        isSameFamilyCoauthor: false,
                                      ),
                                      icon: const Icon(
                                        Icons.logout_rounded,
                                        size: 18,
                                      ),
                                      label: const Text('Leave Shared Book'),
                                    ),
                                  OutlinedButton.icon(
                                    onPressed: () =>
                                        _exportBookPdf(context, ref, book),
                                    icon: const Icon(
                                      Icons.picture_as_pdf_rounded,
                                      size: 18,
                                    ),
                                    label: const Text('Export 8×8" PDF'),
                                  ),
                                ],
                              );
                              if (constraints.maxWidth >= 560) {
                                return Row(
                                  children: [
                                    Expanded(child: details),
                                    const SizedBox(width: 12),
                                    actions,
                                  ],
                                );
                              }
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  details,
                                  const SizedBox(height: 10),
                                  actions,
                                ],
                              );
                            },
                          ),
                        ),
                      ),
                    const SizedBox(height: 24),
                    const SectionTitle(
                      'Recent Activity',
                      subtitle: 'Latest pages painted, characters invented, and turns passed across your family\'s books.',
                    ),
                    const SizedBox(height: 12),
                    _ParentActivityFeed(books: books),
                  ],
                ),
              ),
            ),
    );
  }
}

class _ParentActivityFeed extends ConsumerWidget {
  const _ParentActivityFeed({required this.books});
  final List<Book> books;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final sorted = <(Book, BookActivityEvent)>[
      for (final b in books)
        for (final ev in b.activity) (b, ev),
    ]..sort((a, b) => b.$2.createdAt.compareTo(a.$2.createdAt));

    // Collapse consecutive duplicate entries (e.g. accidental rapid taps or
    // back-to-back repaints of the same page) so the feed stays readable.
    final items = <(Book, BookActivityEvent, int)>[];
    for (final (book, ev) in sorted) {
      if (items.isNotEmpty) {
        final (prevBook, prevEv, prevCount) = items.last;
        final sameEntry =
            prevBook.id == book.id &&
            prevEv.eventType == ev.eventType &&
            prevEv.actorChildId == ev.actorChildId &&
            prevEv.summary == ev.summary;
        if (sameEntry) {
          items[items.length - 1] = (prevBook, prevEv, prevCount + 1);
          continue;
        }
      }
      items.add((book, ev, 1));
    }

    if (items.isEmpty) {
      return const SpCard(
        child: Text(
          'No story activity recorded yet. As your young authors create characters, paint pages, and pass turns, every milestone will appear here.',
        ),
      );
    }

    return SpCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        children: [
          for (var i = 0; i < items.length.clamp(0, 12); i++) ...[
            if (i > 0) const Divider(height: 16),
            Builder(
              builder: (context) {
                final (book, ev, repeatCount) = items[i];
                final author = ev.actorChildId == null
                    ? null
                    : book.authorById(ev.actorChildId!);
                final subtitle =
                    repeatCount > 1 &&
                        ev.eventType != BookEventType.bookPublished
                    ? '${book.title} · $repeatCount× · ${formatRelativeTime(ev.createdAt)}'
                    : '${book.title} · ${formatRelativeTime(ev.createdAt)}';
                return InkWell(
                  borderRadius: BorderRadius.circular(SpRadii.sm),
                  onTap: () => showBookHistorySheet(context, ref, book.id),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        if (author != null)
                          KidAvatar(
                            avatarKey: author.avatarKey,
                            label: author.nickname,
                            size: 34,
                            color: SpColors.forIndex(
                              book.authorIndex(author.childId),
                            ),
                          )
                        else
                          Container(
                            width: 34,
                            height: 34,
                            alignment: Alignment.center,
                            decoration: const BoxDecoration(
                              color: SpColors.grapeSoft,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.history_rounded,
                              size: 18,
                              color: SpColors.grape,
                            ),
                          ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(ev.summary, style: t.titleSmall),
                              Text(subtitle, style: t.bodySmall),
                            ],
                          ),
                        ),
                        const Icon(
                          Icons.chevron_right_rounded,
                          color: SpColors.inkSoft,
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _AddChildDialog extends StatefulWidget {
  const _AddChildDialog({required this.ref, this.firstAuthor = false});
  final bool firstAuthor;
  final WidgetRef ref;

  @override
  State<_AddChildDialog> createState() => _AddChildDialogState();
}

class _AddChildDialogState extends State<_AddChildDialog> {
  final _nicknameController = TextEditingController();
  final _pinController = TextEditingController();
  bool _saving = false;
  String _avatarKey = kInitialAvatarKey;
  String? _error;
  ChildProfile? _createdChild;

  @override
  void dispose() {
    _nicknameController.dispose();
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _nicknameController.text.trim();
    if (name.isEmpty || name.length > 24) {
      setState(() => _error = 'Enter a nickname (1–24 characters).');
      return;
    }
    final pin = widget.firstAuthor ? '' : _pinController.text.trim();
    if (pin.isNotEmpty && !RegExp(r'^\d{4}$').hasMatch(pin)) {
      setState(() => _error = 'PIN must be 4 digits (or leave it blank).');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final err = await widget.ref
        .read(childrenProvider.notifier)
        .addChild(
          nickname: name,
          avatarKey: _avatarKey,
          ageBand: AgeBand.defaultBand,
          pin: pin,
        );
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _saving = false;
        _error = err;
      });
      return;
    }
    if (widget.firstAuthor) {
      setState(() {
        _createdChild = widget.ref.read(childrenProvider).last;
        _saving = false;
      });
    } else {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = _createdChild;
    if (child != null) {
      return AlertDialog(
        title: Text('Your turn, ${child.nickname}!'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            KidAvatar.child(child, size: 88, ring: true),
            const SizedBox(height: 20),
            const Text(
              'Grown-up, hand over the device.\nA new storyteller is ready to begin!',
              textAlign: TextAlign.center,
            ),
          ],
        ),
        actions: [
          FilledButton.icon(
            onPressed: () {
              final router = GoRouter.of(context);
              Navigator.of(context).pop();
              widget.ref.read(activeKidProvider.notifier).enter(child);
              router.go('/kid/new-book');
            },
            icon: const Icon(Icons.auto_stories_rounded),
            label: const Text('Start my story'),
          ),
        ],
      );
    }
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: Text(
          widget.firstAuthor ? 'Meet your storyteller' : 'Add Young Author',
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _nicknameController,
                enabled: !_saving,
                maxLength: 24,
                textCapitalization: TextCapitalization.words,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'What should we call you?',
                  helperText: 'Just a nickname. Make it fun!',
                  errorText: _error,
                ),
              ),
              if (!widget.firstAuthor) ...[
                const SizedBox(height: 14),
                TextField(
                  controller: _pinController,
                  enabled: !_saving,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  keyboardType: digitKeyboardType(context),
                  textInputAction: TextInputAction.done,
                  maxLength: 4,
                  decoration: const InputDecoration(
                    labelText: '4-number story PIN (optional)',
                    helperText:
                        'Helpful when siblings share a device. Leave blank to skip.',
                    helperMaxLines: 2,
                  ),
                ),
                const SizedBox(height: 6),
              ] else
                const SizedBox(height: 14),
              ProfileAvatarPicker(
                selectedKey: _avatarKey,
                nickname: _nicknameController.text,
                enabled: !_saving,
                onChanged: (key) => setState(() => _avatarKey = key),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SpColors.grape),
            onPressed: _saving ? null : _save,
            child: Text(
              _saving
                  ? 'Getting ready…'
                  : widget.firstAuthor
                  ? 'Ready for adventure'
                  : 'Add Author',
            ),
          ),
        ],
      ),
    );
  }
}

class _FirstAuthorWelcome extends StatelessWidget {
  const _FirstAuthorWelcome({required this.onStart});
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SpCard(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: BookFortLogo(size: 68)),
                const SizedBox(height: 20),
                Text(
                  'Meet your storyteller',
                  textAlign: TextAlign.center,
                  style: t.headlineSmall,
                ),
                const SizedBox(height: 12),
                const Text(
                  'Just a nickname (and an optional avatar). Then hand over the device and let the adventure begin!',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: onStart,
                  icon: const Icon(Icons.auto_awesome_rounded),
                  label: const Text('Let’s get ready'),
                ),
                const SizedBox(height: 12),
                Text(
                  'You can add more storytellers later in Parent Studio.',
                  textAlign: TextAlign.center,
                  style: t.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingUpBookshelf extends StatelessWidget {
  const _SettingUpBookshelf({required this.draft});

  final PendingChildDraft draft;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SpCard(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                KidAvatar(
                  avatarKey: draft.avatarKey,
                  label: draft.nickname,
                  size: 76,
                  ring: true,
                ),
                const SizedBox(height: 16),
                Text(
                  'Setting up ${draft.nickname}’s bookshelf…',
                  textAlign: TextAlign.center,
                  style: t.headlineSmall,
                ),
                const SizedBox(height: 16),
                const CircularProgressIndicator(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
