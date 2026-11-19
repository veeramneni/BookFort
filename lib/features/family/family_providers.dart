import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:storypals/app/age_band_config.dart';
import 'package:storypals/core/env.dart';
import 'package:storypals/core/feature_flags.dart';
import 'package:storypals/core/local_store.dart';
import 'package:storypals/core/pin_hasher.dart';
import 'package:storypals/data/models/child_profile.dart';
import 'package:storypals/data/models/parent_profile.dart';
import 'package:storypals/data/repositories/family_repository.dart';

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
  @override
  Future<ParentProfile?> build() async {
    if (kBypassAuthAndConsent) return _devParent;
    ref.watch(authStateProvider);
    final user = ref.watch(supabaseClientProvider).auth.currentUser;
    if (user == null) return null;
    return ref.read(familyRepositoryProvider).fetchOrCreateParent(user);
  }

  Future<void> refreshConsentStatus() async {
    final current = state.asData?.value;
    if (current == null || kBypassAuthAndConsent) return;
    state = await AsyncValue.guard(
      () => ref.read(familyRepositoryProvider).refreshParentConsent(current.id),
    );
  }

  /// Family-beta consent (allow-list gated on the server).
  Future<void> grantBetaConsent({required bool friendCollab}) async {
    final profile = await ref
        .read(familyRepositoryProvider)
        .grantBetaConsent(friendCollab: friendCollab);
    state = AsyncData(profile);
  }
}

final parentProfileProvider =
    AsyncNotifierProvider<ParentNotifier, ParentProfile?>(ParentNotifier.new);

class ChildrenNotifier extends Notifier<List<ChildProfile>> {
  LocalStore get _store => ref.read(localStoreProvider);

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
      if (ref.mounted) state = kids;
    } catch (_) {}
  }

  /// Returns a kid-safe/parent-readable error message, or null on success.
  Future<String?> addChild({
    required String nickname,
    required String avatarKey,
    required AgeBand ageBand,
    required String pin,
  }) async {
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
              pin: pin,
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
      pinHash: PinHasher.hash(devParentId, pin),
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
