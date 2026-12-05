import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Overridden in `main()` with the real instance (see ProviderScope).
final sharedPrefsProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('sharedPrefsProvider must be overridden'),
);

/// Tiny JSON-in-SharedPreferences store for the on-device (dev/beta) mode.
/// Phase 3 swaps this for Supabase tables with the same models.
class LocalStore {
  LocalStore(this._prefs);
  final SharedPreferences _prefs;

  static const _booksKey = 'sp.books.v2';
  static const _childrenKey = 'sp.children.v2';
  static const _pendingDraftsPrefix = 'sp.pending_page_drafts.v1.';

  List<Map<String, dynamic>> readList(String key) {
    final raw = _prefs.getString(key);
    if (raw == null || raw.isEmpty) return const [];
    try {
      return (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    } catch (_) {
      return const [];
    }
  }

  Future<void> writeList(String key, List<Map<String, dynamic>> value) =>
      _prefs.setString(key, jsonEncode(value));

  List<Map<String, dynamic>> readBooks() => readList(_booksKey);
  Future<void> writeBooks(List<Map<String, dynamic>> v) =>
      writeList(_booksKey, v);

  List<Map<String, dynamic>> readChildren() => readList(_childrenKey);
  Future<void> writeChildren(List<Map<String, dynamic>> v) =>
      writeList(_childrenKey, v);

  /// Durable outbox of unacknowledged cloud page edits, scoped per parent ID.
  List<Map<String, dynamic>> readPendingPageDrafts(String scope) =>
      readList('$_pendingDraftsPrefix$scope');

  Future<void> writePendingPageDrafts(
    String scope,
    List<Map<String, dynamic>> drafts,
  ) {
    final key = '$_pendingDraftsPrefix$scope';
    if (drafts.isEmpty) return _prefs.remove(key);
    return writeList(key, drafts);
  }

  bool get hasChildren => _prefs.containsKey(_childrenKey);
}

final localStoreProvider = Provider<LocalStore>(
  (ref) => LocalStore(ref.watch(sharedPrefsProvider)),
);
