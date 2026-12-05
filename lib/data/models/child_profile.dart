import 'package:bookfort/app/age_band_config.dart';

class ChildAvatar {
  const ChildAvatar(this.key, this.label, this.emoji);
  final String key;
  final String label;
  final String emoji;
}

const childAvatars = <ChildAvatar>[
  ChildAvatar('dragon', 'Dragon', '🐉'),
  ChildAvatar('corgi', 'Pup', '🐶'),
  ChildAvatar('owl', 'Owl', '🦉'),
  ChildAvatar('fox', 'Fox', '🦊'),
  ChildAvatar('bunny', 'Bunny', '🐰'),
  ChildAvatar('astronaut', 'Rocket', '🚀'),
  ChildAvatar('unicorn', 'Unicorn', '🦄'),
  ChildAvatar('octopus', 'Octopus', '🐙'),
];

/// Stored in `children.avatar_key` when a child prefers their initial letter
/// instead of an emoji icon (zero DB migration required).
const String kInitialAvatarKey = 'initial';

/// Prefix for user-picked custom emoji avatars stored in `children.avatar_key`.
const String kCustomEmojiPrefix = 'emoji:';

String customEmojiAvatarKey(String emoji) => '$kCustomEmojiPrefix$emoji';

bool isCustomEmojiAvatar(String key) =>
    key.startsWith(kCustomEmojiPrefix) &&
    key.length > kCustomEmojiPrefix.length;

/// Returns the emoji to render for [key], or `null` when [key] represents an
/// initial-letter avatar.
String? avatarEmojiForKey(String key) {
  final trimmed = key.trim();
  if (trimmed.isEmpty || trimmed == kInitialAvatarKey) return null;
  if (isCustomEmojiAvatar(trimmed)) {
    return trimmed.substring(kCustomEmojiPrefix.length);
  }
  for (final a in childAvatars) {
    if (a.key == trimmed) return a.emoji;
  }
  // Support raw emoji values if ever stored directly.
  if (trimmed.runes.any((r) => r > 0x7F)) return trimmed;
  return null;
}

ChildAvatar avatarForKey(String key) {
  final trimmed = key.trim();
  if (trimmed.isEmpty || trimmed == kInitialAvatarKey) {
    return const ChildAvatar(kInitialAvatarKey, 'Initial', '✨');
  }
  if (isCustomEmojiAvatar(trimmed)) {
    return ChildAvatar(
      trimmed,
      'Custom',
      trimmed.substring(kCustomEmojiPrefix.length),
    );
  }
  return childAvatars.firstWhere(
    (a) => a.key == trimmed,
    orElse: () => trimmed.runes.any((r) => r > 0x7F)
        ? ChildAvatar(trimmed, 'Custom', trimmed)
        : const ChildAvatar(kInitialAvatarKey, 'Initial', '✨'),
  );
}

class ChildProfile {
  const ChildProfile({
    required this.id,
    required this.parentId,
    required this.nickname,
    required this.avatarKey,
    required this.ageBand,
    required this.pinHash,
  });

  final String id;
  final String parentId;
  final String nickname;
  final String avatarKey;
  final AgeBand ageBand;
  final String pinHash;

  bool get hasPin => pinHash.isNotEmpty;

  ChildAvatar get avatar => avatarForKey(avatarKey);

  ChildProfile copyWith({
    String? nickname,
    String? avatarKey,
    AgeBand? ageBand,
  }) => ChildProfile(
    id: id,
    parentId: parentId,
    nickname: nickname ?? this.nickname,
    avatarKey: avatarKey ?? this.avatarKey,
    ageBand: ageBand ?? this.ageBand,
    pinHash: pinHash,
  );

  factory ChildProfile.fromJson(Map<String, dynamic> json) => ChildProfile(
    id: json['id'] as String,
    parentId: json['parent_id'] as String,
    nickname: json['nickname'] as String,
    avatarKey: json['avatar_key'] as String? ?? 'dragon',
    ageBand: AgeBand.fromCode(json['age_band'] as String? ?? '8-10'),
    pinHash: json['pin_hash'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'parent_id': parentId,
    'nickname': nickname,
    'avatar_key': avatarKey,
    'age_band': ageBand.code,
    'pin_hash': pinHash,
  };
}
