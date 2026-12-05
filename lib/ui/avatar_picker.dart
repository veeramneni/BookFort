import 'package:flutter/material.dart';
import 'package:bookfort/app/theme.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/ui/components.dart';

const _extraCustomEmojis = <String>[
  '🦖',
  '🦋',
  '🐱',
  '🦁',
  '🐼',
  '🦕',
  '⚽',
  '🎨',
  '🎸',
  '🌈',
  '🌟',
  '🤖',
  '🧚',
  '🧜',
  '🐳',
  '🍕',
];

/// Reusable profile avatar picker used in onboarding and Parent Studio.
///
/// Offers the child's initial letter (default / optional), a row of quick
/// presets, and a "+ Custom" picker for any emoji from the keyboard.
class ProfileAvatarPicker extends StatelessWidget {
  const ProfileAvatarPicker({
    super.key,
    required this.selectedKey,
    required this.nickname,
    required this.onChanged,
    this.enabled = true,
  });

  final String selectedKey;
  final String nickname;
  final ValueChanged<String> onChanged;
  final bool enabled;

  Future<void> _openCustomPicker(BuildContext context) async {
    final initialEmoji = isCustomEmojiAvatar(selectedKey)
        ? avatarEmojiForKey(selectedKey) ?? ''
        : '';
    final picked = await showDialog<String>(
      context: context,
      builder: (_) => _CustomEmojiDialog(
        initialEmoji: initialEmoji,
        nickname: nickname,
      ),
    );
    if (picked != null && picked.isNotEmpty) {
      onChanged(customEmojiAvatarKey(picked));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final trimmedName = nickname.trim();
    final initialChar = trimmedName.isEmpty
        ? '✨'
        : trimmedName.characters.first.toUpperCase();
    final customEmoji = isCustomEmojiAvatar(selectedKey)
        ? avatarEmojiForKey(selectedKey)
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Pick a profile avatar (optional)', style: t.titleSmall),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: Text('$initialChar Initial'),
              selected: selectedKey == kInitialAvatarKey || selectedKey.isEmpty,
              onSelected: enabled
                  ? (_) => onChanged(kInitialAvatarKey)
                  : null,
            ),
            for (final a in childAvatars)
              ChoiceChip(
                label: Text('${a.emoji} ${a.label}'),
                selected: selectedKey == a.key,
                onSelected: enabled ? (_) => onChanged(a.key) : null,
              ),
            ChoiceChip(
              label: Text(
                customEmoji != null ? '$customEmoji Custom' : '+ Custom',
              ),
              selected: customEmoji != null,
              onSelected: enabled ? (_) => _openCustomPicker(context) : null,
            ),
          ],
        ),
      ],
    );
  }
}

class _CustomEmojiDialog extends StatefulWidget {
  const _CustomEmojiDialog({
    required this.initialEmoji,
    required this.nickname,
  });

  final String initialEmoji;
  final String nickname;

  @override
  State<_CustomEmojiDialog> createState() => _CustomEmojiDialogState();
}

class _CustomEmojiDialogState extends State<_CustomEmojiDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialEmoji,
  );
  late String _emoji = widget.initialEmoji;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _setEmoji(String raw) {
    final trimmed = raw.trim();
    final next = trimmed.isEmpty ? '' : trimmed.characters.last;
    if (_controller.text != next) {
      _controller.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
    }
    setState(() => _emoji = next);
  }

  @override
  Widget build(BuildContext context) {
    final previewKey = _emoji.isEmpty
        ? kInitialAvatarKey
        : customEmojiAvatarKey(_emoji);

    return AlertDialog(
      title: const Text('Pick any avatar emoji'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              KidAvatar(
                avatarKey: previewKey,
                label: widget.nickname,
                size: 64,
                ring: true,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _controller,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 28),
                onChanged: _setEmoji,
                onSubmitted: (_) {
                  if (_emoji.isNotEmpty) Navigator.of(context).pop(_emoji);
                },
                decoration: const InputDecoration(
                  labelText: 'Type or paste any emoji',
                  hintText: '🦖',
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                alignment: WrapAlignment.center,
                children: [
                  for (final emoji in _extraCustomEmojis)
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _setEmoji(emoji),
                      child: Container(
                        width: 42,
                        height: 42,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: _emoji == emoji
                              ? SpColors.grapeSoft
                              : Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: _emoji == emoji
                                ? SpColors.grape
                                : SpColors.line,
                            width: _emoji == emoji ? 2 : 1.5,
                          ),
                        ),
                        child: Text(
                          emoji,
                          style: const TextStyle(fontSize: 22),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: SpColors.grape,
            foregroundColor: Colors.white,
          ),
          onPressed: _emoji.isEmpty
              ? null
              : () => Navigator.of(context).pop(_emoji),
          child: const Text('Use avatar'),
        ),
      ],
    );
  }
}
