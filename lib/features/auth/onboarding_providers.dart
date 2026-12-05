import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/data/models/child_profile.dart';

/// Local-only storyteller draft collected during onboarding *before* the
/// grown-up signs in, so account creation feels like saving their child's
/// personalized bookshelf (with zero anonymous backend accounts).
class PendingChildDraft {
  const PendingChildDraft({
    required this.nickname,
    required this.avatarKey,
    this.ageBand = AgeBand.defaultBand,
  });

  final String nickname;
  final String avatarKey;
  final AgeBand ageBand;

  Map<String, dynamic> toJson() => {
    'nickname': nickname,
    'avatar_key': avatarKey,
    'age_band': ageBand.code,
  };

  static PendingChildDraft? fromJson(Map<String, dynamic> json) {
    final name = (json['nickname'] as String? ?? '').trim();
    if (name.isEmpty) return null;
    return PendingChildDraft(
      nickname: name,
      avatarKey: json['avatar_key'] as String? ?? kInitialAvatarKey,
      ageBand: AgeBand.fromCode(json['age_band'] as String? ?? '8-10'),
    );
  }
}

class PendingChildDraftNotifier extends Notifier<PendingChildDraft?> {
  static const _prefsKey = 'sp.pending_child_draft.v1';

  SharedPreferences? _tryPrefs() {
    try {
      return ref.read(sharedPrefsProvider);
    } catch (_) {
      return null;
    }
  }

  @override
  PendingChildDraft? build() {
    final prefs = _tryPrefs();
    final raw = prefs?.getString(_prefsKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return PendingChildDraft.fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }

  void save(PendingChildDraft draft) {
    state = draft;
    _tryPrefs()?.setString(_prefsKey, jsonEncode(draft.toJson()));
  }

  void clear() {
    state = null;
    _tryPrefs()?.remove(_prefsKey);
  }
}

final pendingChildDraftProvider =
    NotifierProvider<PendingChildDraftNotifier, PendingChildDraft?>(
      PendingChildDraftNotifier.new,
    );
