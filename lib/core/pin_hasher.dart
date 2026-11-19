import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Hashes a child's 4-digit PIN with the parent's user ID as a salt so
/// plaintext PINs are never stored in the database.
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
