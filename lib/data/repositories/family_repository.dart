import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/app/age_band_config.dart';
import 'package:bookfort/core/pin_hasher.dart';
import 'package:bookfort/data/models/book_models.dart';
import 'package:bookfort/data/models/child_profile.dart';
import 'package:bookfort/data/models/parent_profile.dart';

class FamilyRepository {
  FamilyRepository(this._client);

  final SupabaseClient _client;

  Future<ParentProfile> fetchOrCreateParent(User user) async {
    final existing = await _client
        .from('parents')
        .select()
        .eq('id', user.id)
        .maybeSingle();
    if (existing != null) {
      return ParentProfile.fromJson(existing);
    }

    final metaName = (user.userMetadata?['full_name'] as String? ?? '').trim();
    final email = (user.email ?? '').trim();
    final isPrivateRelay = email.toLowerCase().endsWith(
      '@privaterelay.appleid.com',
    );
    final fallbackName = metaName.isNotEmpty
        ? metaName
        : (!isPrivateRelay && email.contains('@')
              ? email.split('@').first
              : 'Grown-up');
    final inserted = await _client
        .from('parents')
        .insert({'id': user.id, 'display_name': fallbackName})
        .select()
        .single();
    return ParentProfile.fromJson(inserted);
  }

  /// Best-effort update of coarse operational app metadata on `public.parents`.
  /// Never stores device IDs, device names, or hardware fingerprints.
  Future<void> recordAppCheckIn({
    required String parentId,
    required String appVersion,
    required String platform,
    required String osMajor,
  }) async {
    try {
      await _client
          .from('parents')
          .update({
            'last_app_version': appVersion,
            'last_platform': platform,
            'last_os_major': osMajor,
            'last_seen_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', parentId);
    } catch (_) {
      // Non-critical telemetry; ignore offline or pre-migration errors.
    }
  }

  /// Refreshes parental consent status from server-owned records.
  /// Clients cannot set `consent_status = 'verified'` directly; verification
  /// is derived on the server from verified `consent_records`.
  Future<ParentProfile> refreshParentConsent(String parentId) async {
    final row = await _client
        .from('parents')
        .select()
        .eq('id', parentId)
        .single();
    return ParentProfile.fromJson(row);
  }

  /// Records parental consent server-side.
  /// The server derives `consent_status` from the resulting consent record.
  Future<ParentProfile> grantParentConsent({required bool friendCollab}) async {
    final params = {
      'p_scopes': [
        'ai_processing',
        if (friendCollab) 'friend_collab',
      ],
    };
    try {
      final row = await _client.rpc<Map<String, dynamic>>(
        'grant_parent_consent',
        params: params,
      );
      return ParentProfile.fromJson(row);
    } on PostgrestException catch (e) {
      // Fallback for databases that have not yet applied the rename migration.
      if (e.code == 'PGRST202' || e.message.contains('grant_parent_consent')) {
        final row = await _client.rpc<Map<String, dynamic>>(
          'grant_beta_consent',
          params: params,
        );
        return ParentProfile.fromJson(row);
      }
      rethrow;
    }
  }

  /// Lets an already-verified parent enable `friend_collab` consent later.
  Future<ParentProfile> enableFriendCollabConsent() async {
    final row = await _client.rpc<Map<String, dynamic>>(
      'enable_friend_collab_consent',
    );
    return ParentProfile.fromJson(row);
  }

  Future<void> updateChildAgeBand(String childId, AgeBand band) async {
    await _client
        .from('children')
        .update({'age_band': band.code})
        .eq('id', childId);
  }

  /// Allows a parent to revoke consent at any time via the server-owned RPC.
  Future<ParentProfile> revokeConsent() async {
    final row = await _client.rpc<Map<String, dynamic>>('revoke_my_consent');
    return ParentProfile.fromJson(row);
  }

  /// Creates a book and its initial owner membership in one server transaction.
  Future<Map<String, dynamic>> createBookWithOwner({
    required String title,
    required String storyIdea,
    required String artStyleId,
    required AgeBand ageBand,
    required TurnMode turnMode,
    required String ownerChildId,
    String? coauthorChildId,
  }) async {
    final collabMode =
        coauthorChildId != null && coauthorChildId != ownerChildId
        ? 'async'
        : 'solo';
    final dbTurnMode = switch (turnMode) {
      TurnMode.alternateEndings => 'alternate_ending',
      TurnMode.takeTurns || TurnMode.solo => 'page',
    };
    return await _client.rpc<Map<String, dynamic>>(
      'create_book_with_owner',
      params: {
        'p_title': title.trim().isEmpty ? 'My Story' : title.trim(),
        'p_story_idea': storyIdea.trim(),
        'p_art_style': artStyleId,
        'p_age_band': ageBand.code,
        'p_collab_mode': collabMode,
        'p_turn_mode': dbTurnMode,
        'p_owner_child_id': ownerChildId,
        'p_coauthor_child_id': coauthorChildId,
      },
    );
  }

  /// Adds a co-author to a book strictly through an approved invite.
  Future<Map<String, dynamic>> approveBookInvite({
    required String inviteId,
    required String acceptingChildId,
  }) async {
    return await _client.rpc<Map<String, dynamic>>(
      'approve_book_invite',
      params: {
        'p_invite_id': inviteId,
        'p_accepting_child_id': acceptingChildId,
      },
    );
  }

  Future<List<ChildProfile>> listChildren(String parentId) async {
    final rows = await _client
        .from('children')
        .select()
        .eq('parent_id', parentId)
        .isFilter('deleted_at', null)
        .order('created_at', ascending: true);
    return rows.map(ChildProfile.fromJson).toList();
  }

  Future<ChildProfile> createChild({
    required String parentId,
    required String nickname,
    required String avatarKey,
    required AgeBand ageBand,
    String pin = '',
  }) async {
    final trimmedPin = pin.trim();
    final row = await _client
        .from('children')
        .insert({
          'parent_id': parentId,
          'nickname': nickname.trim(),
          'avatar_key': avatarKey,
          'age_band': ageBand.code,
          'pin_hash': trimmedPin.isEmpty
              ? ''
              : PinHasher.hash(parentId, trimmedPin),
        })
        .select()
        .single();
    return ChildProfile.fromJson(row);
  }

  Future<void> softDeleteChild(String childId) async {
    await _client
        .from('children')
        .update({'deleted_at': DateTime.now().toUtc().toIso8601String()})
        .eq('id', childId);
  }
}
