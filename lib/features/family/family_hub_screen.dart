import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:storypals/app/age_band_config.dart';
import 'package:storypals/app/theme.dart';
import 'package:storypals/core/env.dart';
import 'package:storypals/data/models/book_models.dart';
import 'package:storypals/data/models/child_profile.dart';
import 'package:storypals/features/book/library_providers.dart';
import 'package:storypals/features/family/family_providers.dart';
import 'package:storypals/services/ai_service.dart';
import 'package:storypals/services/pdf_service.dart';
import 'package:storypals/ui/components.dart';

class FamilyHubScreen extends ConsumerWidget {
  const FamilyHubScreen({super.key});

  Future<void> _openAddChildDialog(BuildContext context, WidgetRef ref) async {
    await showDialog<void>(
      context: context,
      builder: (_) => _AddChildDialog(ref: ref),
    );
  }

  Future<void> _exportBookPdf(
    BuildContext context,
    WidgetRef ref,
    Book book,
  ) async {
    final notifier = ref.read(libraryProvider.notifier);
    final safetyErr = await notifier.verifyBookForSharing(book.id);
    if (safetyErr != null) {
      if (context.mounted) {
        showSpToast(context, safetyErr, icon: Icons.info_outline_rounded);
      }
      return;
    }
    final refreshed = await notifier.refreshBookArtwork(book.id) ?? book;
    final err = await PdfService.shareOrPrint(
      refreshed,
      aiService: ref.read(aiServiceProvider),
    );
    if (err != null && context.mounted) {
      showSpToast(context, err, icon: Icons.info_outline_rounded);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final children = ref.watch(childrenProvider);
    final books = ref.watch(libraryProvider);
    final t = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(
        leading: children.isEmpty
            ? null
            : IconButton(
                tooltip: 'Back to Bookshelf',
                onPressed: () =>
                    ref.read(activeKidProvider.notifier).enter(children.first),
                icon: const Icon(Icons.home_rounded),
              ),
        title: const Text('Parent Studio'),
        actions: [
          if (AppEnv.remote)
            IconButton(
              tooltip: 'Sign out',
              onPressed: () async {
                ref.read(activeKidProvider.notifier).exit();
                await ref.read(supabaseClientProvider).auth.signOut();
              },
              icon: const Icon(Icons.logout_rounded),
            ),
          FilledButton.tonalIcon(
            onPressed: () => _openAddChildDialog(context, ref),
            icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
            label: const Text('Add Child'),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860),
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              if (children.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(bottom: 16),
                  child: SpCard(
                    child: Text(
                      'Welcome! Tap "Add Child" to create your first young author, '
                      'then hand them the device.',
                    ),
                  ),
                ),
              const SectionTitle(
                'Young Authors',
                subtitle:
                    'Tap a profile to hand the device to that child, or switch their age band.',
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
                        final ageSelector = SegmentedButton<AgeBand>(
                          showSelectedIcon: false,
                          segments: [
                            for (final b in AgeBand.values)
                              ButtonSegment(
                                value: b,
                                label: Text(
                                  b.code,
                                  softWrap: false,
                                  overflow: TextOverflow.visible,
                                ),
                              ),
                          ],
                          selected: {child.ageBand},
                          onSelectionChanged: (next) => ref
                              .read(childrenProvider.notifier)
                              .update(child.copyWith(ageBand: next.first)),
                        );

                        final openBtn = FilledButton.icon(
                          onPressed: () =>
                              ref.read(activeKidProvider.notifier).enter(child),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: const Text('Open Bookshelf'),
                        );

                        if (constraints.maxWidth >= 540) {
                          return Row(
                            children: [
                              KidAvatar.child(child, size: 54, ring: true),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(child.nickname, style: t.titleLarge),
                                    const SizedBox(height: 6),
                                    ageSelector,
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              openBtn,
                            ],
                          );
                        }

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                KidAvatar.child(child, size: 50, ring: true),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(child.nickname, style: t.titleLarge),
                                      Text(
                                        'Age band: ${child.ageBand.code}',
                                        style: t.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                                FilledButton.icon(
                                  onPressed: () => ref
                                      .read(activeKidProvider.notifier)
                                      .enter(child),
                                  icon: const Icon(Icons.play_arrow_rounded),
                                  label: const Text('Bookshelf'),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            ageSelector,
                          ],
                        );
                      },
                    ),
                  ),
                ),
              const SizedBox(height: 24),
              const SectionTitle(
                'Family Books & Authorship Meter',
                subtitle:
                    'Review every co-authored story and export 8×8" print-ready PDFs.',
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
                        final exportBtn = OutlinedButton.icon(
                          onPressed: () => _exportBookPdf(context, ref, book),
                          icon: const Icon(
                            Icons.picture_as_pdf_rounded,
                            size: 18,
                          ),
                          label: const Text('Export 8×8" PDF'),
                        );
                        if (constraints.maxWidth >= 500) {
                          return Row(
                            children: [
                              Expanded(child: details),
                              const SizedBox(width: 12),
                              exportBtn,
                            ],
                          );
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            details,
                            const SizedBox(height: 10),
                            exportBtn,
                          ],
                        );
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AddChildDialog extends StatefulWidget {
  const _AddChildDialog({required this.ref});
  final WidgetRef ref;

  @override
  State<_AddChildDialog> createState() => _AddChildDialogState();
}

class _AddChildDialogState extends State<_AddChildDialog> {
  final _nicknameController = TextEditingController();
  final _pinController = TextEditingController();
  bool _saving = false;
  String _avatarKey = childAvatars.first.key;
  AgeBand _ageBand = AgeBand.ages8to10;
  String? _error;

  @override
  void dispose() {
    _nicknameController.dispose();
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nicknameController.text.trim();
    if (name.isEmpty || name.length > 24) {
      setState(() => _error = 'Enter a nickname (1–24 characters).');
      return;
    }
    if (!RegExp(r'^\d{4}$').hasMatch(_pinController.text)) {
      setState(() => _error = 'Pick a 4-digit PIN for your child.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final err = await widget.ref.read(childrenProvider.notifier).addChild(
      nickname: name,
      avatarKey: _avatarKey,
      ageBand: _ageBand,
      pin: _pinController.text,
    );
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
    return AlertDialog(
      title: const Text('Add Young Author'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _nicknameController,
              decoration: InputDecoration(
                labelText: 'Nickname or First Name',
                errorText: _error,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _pinController,
              keyboardType: TextInputType.number,
              maxLength: 4,
              decoration: const InputDecoration(
                labelText: 'Kid PIN (4 digits)',
                helperText: 'Used when switching between young authors.',
              ),
            ),
            const SizedBox(height: 6),
            const Text('Choose an avatar:'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final a in childAvatars)
                  ChoiceChip(
                    label: Text('${a.emoji} ${a.label}'),
                    selected: _avatarKey == a.key,
                    onSelected: (_) => setState(() => _avatarKey = a.key),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            const Text('Age Group:'),
            const SizedBox(height: 8),
            SegmentedButton<AgeBand>(
              segments: [
                for (final b in AgeBand.values)
                  ButtonSegment(value: b, label: Text(b.code)),
              ],
              selected: {_ageBand},
              onSelectionChanged: (next) =>
                  setState(() => _ageBand = next.first),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: SpColors.grape),
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Adding…' : 'Add Author'),
        ),
      ],
    );
  }
}
