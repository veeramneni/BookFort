import 'package:storypals/app/age_band_config.dart';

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

ChildAvatar avatarForKey(String key) => childAvatars.firstWhere(
  (a) => a.key == key,
  orElse: () => childAvatars.first,
);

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
