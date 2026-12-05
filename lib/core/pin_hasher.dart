import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Hashes a child's optional 4-digit PIN with the parent's user ID as a salt so
/// plaintext PINs are never stored in the database.
///
/// Note: A child's PIN is a local sibling UI convenience lock on a shared
/// device, not an authentication or security boundary (the parent's session
/// owns all children in the family). `public.children` RLS restricts `SELECT`
/// to `parent_id = auth.uid()` so `pin_hash` is never exposed to other
/// families.
class PinHasher {
  static String hash(String parentId, String pin) {
    final normalized = pin.trim();
    final bytes = utf8.encode('storypals:v1:$parentId:$normalized');
    return sha256.convert(bytes).toString();
  }

  static bool verify(String parentId, String pin, String expectedHash) {
    return hash(parentId, pin) == expectedHash;
  }

  static bool isValidPin(String pin) {
    return RegExp(r'^\d{4}$').hasMatch(pin.trim());
  }
}
