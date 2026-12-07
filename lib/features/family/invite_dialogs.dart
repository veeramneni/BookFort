import 'package:bookfort/core/sharing_guard.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/features/book/library_providers.dart';
import 'package:bookfort/features/family/family_providers.dart';
import 'package:bookfort/ui/components.dart';

/// Parent A: creates/shows a 72-hour expiring invite code for a book.
Future<void> showInviteFriendDialog(
  BuildContext context,
  WidgetRef ref, {
  required Book book,
  required String inviterChildId,
}) async {
  if (!await confirmParentSharing(context, ref, 'invite another family') ||
      !context.mounted) {
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) => _InviteFriendDialog(
      ref: ref,
      book: book,
      inviterChildId: inviterChildId,
    ),
  );
}

class _InviteFriendDialog extends StatefulWidget {
  const _InviteFriendDialog({
    required this.ref,
    required this.book,
    required this.inviterChildId,
  });

  final WidgetRef ref;
  final Book book;
  final String inviterChildId;

  @override
  State<_InviteFriendDialog> createState() => _InviteFriendDialogState();
}

class _InviteFriendDialogState extends State<_InviteFriendDialog> {
  String? _code;
  String? _error;
  bool _needsCollabConsent = false;
  bool _loading = true;
  bool _revoking = false;

  @override
  void initState() {
    super.initState();
    _generate();
  }

  Future<void> _generate() async {
    setState(() {
      _loading = true;
      _error = null;
      _needsCollabConsent = false;
    });
    try {
      final inv = await widget.ref
          .read(libraryProvider.notifier)
          .createBookInvite(
            bookId: widget.book.id,
            inviterChildId: widget.inviterChildId,
          );
      if (mounted) {
        setState(() {
          _code = inv['code'] as String?;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        final msg = e.toString();
        setState(() {
          _needsCollabConsent = msg.contains('FRIEND_COLLAB_CONSENT_REQUIRED');
          _error = _needsCollabConsent
              ? 'You opted out of Friend Collaboration during initial consent. Enable it below to invite another family.'
              : msg.replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  Future<void> _enableCollabConsent() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.ref
          .read(familyRepositoryProvider)
          .enableFriendCollabConsent();
      await _generate();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  Future<void> _revokeCode() async {
    if (_revoking) return;
    setState(() {
      _revoking = true;
      _error = null;
    });
    try {
      await widget.ref
          .read(libraryProvider.notifier)
          .revokeBookInvites(widget.book.id);
      if (mounted) {
        Navigator.of(context).pop();
        showSpToast(
          context,
          'Invite code revoked. It can no longer be used.',
          icon: Icons.block_rounded,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _revoking = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AlertDialog(
      title: const Text('Invite a Friend to Co-Author'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Share this private code with your friend\'s parent (by text or email). '
              'They enter it in their Parent Studio to join "${widget.book.title}".',
              style: t.bodyMedium,
            ),
            const SizedBox(height: 16),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null) ...[
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              if (_needsCollabConsent) ...[
                const SizedBox(height: 12),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: SpColors.grape,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _enableCollabConsent,
                  icon: const Icon(Icons.verified_user_rounded, size: 18),
                  label: const Text('Enable Friend Collaboration Consent'),
                ),
              ],
            ] else if (_code != null) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 18,
                ),
                decoration: BoxDecoration(
                  color: SpColors.grapeSoft,
                  borderRadius: BorderRadius.circular(SpRadii.md),
                  border: Border.all(color: SpColors.grape, width: 2),
                ),
                child: Column(
                  children: [
                    SelectableText(
                      _code!,
                      textAlign: TextAlign.center,
                      style: t.headlineMedium?.copyWith(
                        color: SpColors.grape,
                        letterSpacing: 2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Valid for 72 hours · Max 2 co-authors',
                      style: t.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: SpColors.grape,
                  foregroundColor: Colors.white,
                ),
                onPressed: _revoking
                    ? null
                    : () {
                        Clipboard.setData(ClipboardData(text: _code!));
                        showSpToast(
                          context,
                          'Copied invite code $_code!',
                          icon: Icons.copy_rounded,
                        );
                      },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Copy Invite Code'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                ),
                onPressed: _revoking ? null : _revokeCode,
                icon: const Icon(Icons.block_rounded, size: 18),
                label: Text(_revoking ? 'Revoking…' : 'Revoke Invite Code'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _revoking ? null : () => Navigator.of(context).pop(),
          child: const Text('Done'),
        ),
      ],
    );
  }
}

/// Confirms removing a co-author (for the book owner's parent) or leaving a
/// shared book (for the invited co-author's parent).
Future<void> showRemoveCoauthorDialog(
  BuildContext context,
  WidgetRef ref, {
  required Book book,
  required BookAuthor coauthor,
  required bool leavingSharedBook,
  required bool isSameFamilyCoauthor,
}) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _RemoveCoauthorDialog(
      ref: ref,
      book: book,
      coauthor: coauthor,
      leavingSharedBook: leavingSharedBook,
      isSameFamilyCoauthor: isSameFamilyCoauthor,
    ),
  );
}

class _RemoveCoauthorDialog extends StatefulWidget {
  const _RemoveCoauthorDialog({
    required this.ref,
    required this.book,
    required this.coauthor,
    required this.leavingSharedBook,
    required this.isSameFamilyCoauthor,
  });

  final WidgetRef ref;
  final Book book;
  final BookAuthor coauthor;
  final bool leavingSharedBook;
  final bool isSameFamilyCoauthor;

  @override
  State<_RemoveCoauthorDialog> createState() => _RemoveCoauthorDialogState();
}

class _RemoveCoauthorDialogState extends State<_RemoveCoauthorDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _confirm() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.ref
          .read(libraryProvider.notifier)
          .removeBookCoauthor(
            bookId: widget.book.id,
            coauthorChildId: widget.coauthor.childId,
            leavingSharedBook: widget.leavingSharedBook,
          );
      if (mounted) {
        Navigator.of(context).pop();
        showSpToast(
          context,
          widget.leavingSharedBook
              ? 'Left "${widget.book.title}".'
              : 'Removed ${widget.coauthor.nickname} from "${widget.book.title}".',
          icon: Icons.person_remove_rounded,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final errorColor = Theme.of(context).colorScheme.error;
    final ownerName = widget.book.ownerAuthor?.nickname ?? 'the book owner';

    final title = widget.leavingSharedBook
        ? 'Leave "${widget.book.title}"?'
        : 'Remove ${widget.coauthor.nickname} as co-author?';

    final description = widget.leavingSharedBook
        ? '${widget.coauthor.nickname} will be removed as a co-author and this shared book will disappear from your family\'s library. $ownerName will keep the story.'
        : widget.isSameFamilyCoauthor
        ? '${widget.coauthor.nickname} will be removed from "${widget.book.title}", and the book will return to solo mode for $ownerName.'
        : '${widget.coauthor.nickname}\'s family will immediately lose access to "${widget.book.title}". The story and artwork stay in your library in solo mode, and any open invite codes for this book will be revoked.';

    return AlertDialog(
      title: Text(title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(description, style: t.bodyMedium),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: errorColor)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: errorColor,
            foregroundColor: Colors.white,
          ),
          onPressed: _busy ? null : _confirm,
          icon: const Icon(Icons.person_remove_rounded, size: 18),
          label: Text(
            _busy
                ? (widget.leavingSharedBook ? 'Leaving…' : 'Removing…')
                : (widget.leavingSharedBook
                      ? 'Leave Book'
                      : 'Remove Co-Author'),
          ),
        ),
      ],
    );
  }
}

/// Parent B: enters a friend's invite code, previews the book, picks their child, and approves.
Future<void> showJoinFriendBookDialog(
  BuildContext context,
  WidgetRef ref, {
  required List<ChildProfile> children,
}) async {
  if (!await confirmParentSharing(context, ref, 'join a shared book') ||
      !context.mounted) {
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) => _JoinFriendBookDialog(ref: ref, children: children),
  );
}

class _JoinFriendBookDialog extends StatefulWidget {
  const _JoinFriendBookDialog({required this.ref, required this.children});

  final WidgetRef ref;
  final List<ChildProfile> children;

  @override
  State<_JoinFriendBookDialog> createState() => _JoinFriendBookDialogState();
}

class _JoinFriendBookDialogState extends State<_JoinFriendBookDialog> {
  final _codeController = TextEditingController();
  late String _selectedChildId = widget.children.first.id;
  Map<String, dynamic>? _preview;
  bool _busy = false;
  bool _needsCollabConsent = false;
  String? _error;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _lookup() async {
    final code = _codeController.text.trim();
    if (code.isEmpty) {
      setState(() => _error = 'Enter the code from your friend\'s parent.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final data = await widget.ref
          .read(libraryProvider.notifier)
          .lookupBookInvite(code);
      if (mounted) {
        setState(() {
          _preview = data;
          _busy = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _busy = false;
        });
      }
    }
  }

  Future<void> _approveAndJoin() async {
    setState(() {
      _busy = true;
      _error = null;
      _needsCollabConsent = false;
    });
    try {
      await widget.ref
          .read(libraryProvider.notifier)
          .acceptBookInvite(
            code: _codeController.text.trim(),
            acceptingChildId: _selectedChildId,
          );
      if (mounted) {
        Navigator.of(context).pop();
        showSpToast(
          context,
          'Joined "${_preview?['book_title'] ?? "the book"}"! It is now on your bookshelf.',
          icon: Icons.celebration_rounded,
        );
      }
    } catch (e) {
      if (mounted) {
        final msg = e.toString();
        setState(() {
          _needsCollabConsent = msg.contains('FRIEND_COLLAB_CONSENT_REQUIRED');
          _error = _needsCollabConsent
              ? 'You opted out of Friend Collaboration during initial consent. Enable it below to join this book.'
              : msg.replaceFirst('Exception: ', '');
          _busy = false;
        });
      }
    }
  }

  Future<void> _enableCollabConsentAndJoin() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.ref
          .read(familyRepositoryProvider)
          .enableFriendCollabConsent();
      await _approveAndJoin();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AlertDialog(
      title: const Text('Join a Friend\'s Book'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _codeController,
                enabled: !_busy && _preview == null,
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  labelText: 'Invite Code (e.g. DRAGON-482)',
                  prefixIcon: const Icon(
                    Icons.vpn_key_rounded,
                    color: SpColors.grape,
                  ),
                  errorText: _error,
                ),
                onSubmitted: (_) => _preview == null ? _lookup() : null,
              ),
              if (_preview != null) ...[
                const SizedBox(height: 16),
                SpCard(
                  color: SpColors.sunshineSoft,
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${_preview!['inviter_nickname']} invited you to co-author:',
                        style: t.bodySmall,
                      ),
                      const SizedBox(height: 4),
                      Text('${_preview!['book_title']}', style: t.titleLarge),
                      const SizedBox(height: 6),
                      Pill(
                        label: artStyleById(
                          '${_preview!['art_style'] ?? 'watercolor'}',
                        ).name,
                        color: artStyleById(
                          '${_preview!['art_style'] ?? 'watercolor'}',
                        ).color,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Text('Which child is joining?', style: t.titleSmall),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in widget.children)
                      ChoiceChip(
                        label: Text('${c.avatar.emoji} ${c.nickname}'),
                        selected: _selectedChildId == c.id,
                        onSelected: (_) =>
                            setState(() => _selectedChildId = c.id),
                      ),
                  ],
                ),
                if (_needsCollabConsent) ...[
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: SpColors.grape,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _busy ? null : _enableCollabConsentAndJoin,
                    icon: const Icon(Icons.verified_user_rounded, size: 18),
                    label: const Text('Enable Collaboration Consent & Join'),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        if (_preview == null)
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: SpColors.grape,
              foregroundColor: Colors.white,
            ),
            onPressed: _busy ? null : _lookup,
            child: Text(_busy ? 'Checking…' : 'Find Book'),
          )
        else
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: SpColors.mint,
              foregroundColor: Colors.white,
            ),
            onPressed: _busy ? null : _approveAndJoin,
            icon: const Icon(Icons.verified_user_rounded, size: 18),
            label: Text(_busy ? 'Joining…' : 'Approve & Join'),
          ),
      ],
    );
  }
}
