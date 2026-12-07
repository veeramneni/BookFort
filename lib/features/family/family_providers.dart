import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/core/feature_flags.dart';
import 'package:bookfort/core/local_store.dart';
import 'package:bookfort/core/pin_hasher.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/data/models/parent_profile.dart';
import 'package:bookfort/data/repositories/family_repository.dart';
import 'package:bookfort/features/auth/onboarding_providers.dart';
import 'package:bookfort/services/app_info_service.dart';

const devParentId = 'dev-parent';

const _devParent = ParentProfile(
  id: devParentId,
  displayName: 'Grown-up',
  consentStatus: ConsentStatus.verified,
);

/// Two starter profiles so pass-the-device co-authoring works on first launch.
final _seedChildren = [
  ChildProfile(
    id: 'kid-maya',
    parentId: devParentId,
    nickname: 'Maya',
    avatarKey: 'dragon',
    ageBand: AgeBand.ages8to10,
    pinHash: PinHasher.hash(devParentId, '1234'),
  ),
  ChildProfile(
    id: 'kid-leo',
    parentId: devParentId,
    nickname: 'Leo',
    avatarKey: 'fox',
    ageBand: AgeBand.ages8to10,
    pinHash: PinHasher.hash(devParentId, '1234'),
  ),
];

final supabaseClientProvider = Provider<SupabaseClient>(
  (ref) => Supabase.instance.client,
);

final familyRepositoryProvider = Provider<FamilyRepository>(
  (ref) => FamilyRepository(ref.watch(supabaseClientProvider)),
);

final authStateProvider = StreamProvider<AuthState>(
  (ref) => ref.watch(supabaseClientProvider).auth.onAuthStateChange,
);

class ParentNotifier extends AsyncNotifier<ParentProfile?> {
  String? _checkedInParentId;

  @override
  Future<ParentProfile?> build() async {
    if (kBypassAuthAndConsent) return _devParent;
    ref.watch(authStateProvider);
    final user = ref.watch(supabaseClientProvider).auth.currentUser;
    if (user == null) {
      _checkedInParentId = null;
      return null;
    }
    final profile = await ref.read(familyRepositoryProvider).fetchOrCreateParent(
      user,
    );
    if (_checkedInParentId != profile.id) {
      _checkedInParentId = profile.id;
      unawaited(_recordAppCheckIn(profile.id));
    }
    return profile;
  }

  Future<void> _recordAppCheckIn(String parentId) async {
    try {
      final info = await ref.read(appVersionProvider.future);
      await ref
          .read(familyRepositoryProvider)
          .recordAppCheckIn(
            parentId: parentId,
            appVersion: info.compactVersion,
            platform: info.platform,
            osMajor: info.osMajor,
          );
    } catch (_) {}
  }

  Future<void> refreshConsentStatus() async {
    final current = state.asData?.value;
    if (current == null || kBypassAuthAndConsent) return;
    state = await AsyncValue.guard(
      () => ref.read(familyRepositoryProvider).refreshParentConsent(current.id),
    );
  }

  /// Records parental consent on the server.
  Future<void> grantParentConsent({required bool friendCollab}) async {
    final profile = await ref
        .read(familyRepositoryProvider)
        .grantParentConsent(friendCollab: friendCollab);
    state = AsyncData(profile);
  }

  /// Revokes parental consent on the server via `revoke_my_consent`.
  Future<void> revokeParentConsent() async {
    if (kBypassAuthAndConsent) {
      final current = state.asData?.value;
      if (current != null) {
        state = AsyncData(
          ParentProfile(
            id: current.id,
            displayName: current.displayName,
            consentStatus: ConsentStatus.revoked,
          ),
        );
      }
      return;
    }
    final profile = await ref.read(familyRepositoryProvider).revokeConsent();
    state = AsyncData(profile);
  }
}

final parentProfileProvider =
    AsyncNotifierProvider<ParentNotifier, ParentProfile?>(ParentNotifier.new);

class ChildrenNotifier extends Notifier<List<ChildProfile>> {
  LocalStore get _store => ref.read(localStoreProvider);
  bool _applyingDraft = false;

  @override
  List<ChildProfile> build() {
    if (AppEnv.remote) {
      final parent = ref.watch(parentProfileProvider).asData?.value;
      if (parent == null || !parent.hasVerifiedConsent) return const [];
      Future.microtask(refresh);
      return const [];
    }
    final store = ref.watch(localStoreProvider);
    if (!store.hasChildren) {
      store.writeChildren(_seedChildren.map((c) => c.toJson()).toList());
      return _seedChildren;
    }
    return store.readChildren().map(ChildProfile.fromJson).toList();
  }

  void _save() {
    if (!AppEnv.remote) {
      _store.writeChildren(state.map((c) => c.toJson()).toList());
    }
  }

  Future<void> refresh() async {
    if (!AppEnv.remote) return;
    final parent = ref.read(parentProfileProvider).asData?.value;
    if (parent == null) return;
    try {
      final kids = await ref
          .read(familyRepositoryProvider)
          .listChildren(parent.id);
      if (!ref.mounted) return;
      state = kids;

      final draft = ref.read(pendingChildDraftProvider);
      if (draft != null) {
        if (kids.isEmpty && !_applyingDraft) {
          _applyingDraft = true;
          try {
            final created = await ref
                .read(familyRepositoryProvider)
                .createChild(
                  parentId: parent.id,
                  nickname: draft.nickname,
                  avatarKey: draft.avatarKey,
                  ageBand: draft.ageBand,
                );
            if (!ref.mounted) return;
            state = [created];
            ref.read(pendingChildDraftProvider.notifier).clear();
            ref.read(activeKidProvider.notifier).enter(created);
          } catch (_) {
            // Leave FamilyHubScreen ready to let the parent finish setup if
            // the network call failed.
            if (ref.mounted) {
              ref.read(pendingChildDraftProvider.notifier).clear();
            }
          } finally {
            _applyingDraft = false;
          }
        } else if (kids.isNotEmpty) {
          // Returning family already has profiles; drop the onboarding draft.
          ref.read(pendingChildDraftProvider.notifier).clear();
        }
      }
    } catch (_) {}
  }

  /// Returns a kid-safe/parent-readable error message, or null on success.
  Future<String?> addChild({
    required String nickname,
    required String avatarKey,
    required AgeBand ageBand,
    String pin = '',
  }) async {
    final trimmedPin = pin.trim();
    if (AppEnv.remote) {
      final parent = ref.read(parentProfileProvider).asData?.value;
      if (parent == null) return 'Please sign in again.';
      try {
        final child = await ref
            .read(familyRepositoryProvider)
            .createChild(
              parentId: parent.id,
              nickname: nickname,
              avatarKey: avatarKey,
              ageBand: ageBand,
              pin: trimmedPin,
            );
        state = [...state, child];
        return null;
      } catch (e) {
        return 'Could not add the profile: $e';
      }
    }
    final child = ChildProfile(
      id: 'kid-${DateTime.now().microsecondsSinceEpoch}',
      parentId: devParentId,
      nickname: nickname.trim(),
      avatarKey: avatarKey,
      ageBand: ageBand,
      pinHash: trimmedPin.isEmpty ? '' : PinHasher.hash(devParentId, trimmedPin),
    );
    state = [...state, child];
    _save();
    return null;
  }

  void update(ChildProfile updated) {
    state = [for (final c in state) c.id == updated.id ? updated : c];
    _save();
    if (AppEnv.remote) {
      ref
          .read(familyRepositoryProvider)
          .updateChildAgeBand(updated.id, updated.ageBand)
          .catchError((_) {});
    }
    final active = ref.read(activeKidProvider);
    if (active?.id == updated.id) {
      ref.read(activeKidProvider.notifier).enter(updated);
    }
  }

  ChildProfile? byId(String id) {
    for (final c in state) {
      if (c.id == id) return c;
    }
    return null;
  }
}

final childrenProvider = NotifierProvider<ChildrenNotifier, List<ChildProfile>>(
  ChildrenNotifier.new,
);

/// The child currently holding the device ("Kid Mode"). Null = grown-up mode.
class ActiveKidNotifier extends Notifier<ChildProfile?> {
  @override
  ChildProfile? build() {
    if (!kBypassAuthAndConsent) return null;
    final kids = ref.read(childrenProvider);
    return kids.isEmpty ? null : kids.first;
  }

  void enter(ChildProfile child) => state = child;
  void exit() => state = null;
}

final activeKidProvider = NotifierProvider<ActiveKidNotifier, ChildProfile?>(
  ActiveKidNotifier.new,
);
