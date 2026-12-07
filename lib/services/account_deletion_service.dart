import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/core/env.dart';
import 'package:bookfort/features/family/family_providers.dart';

enum AccountDeletionStatus {
  deleted,
  canceled,
  appleManualFallbackAvailable,
  failed,
}

class AccountDeletionResult {
  const AccountDeletionResult({
    required this.status,
    this.message,
    this.appleManualRevokeRequired = false,
  });

  final AccountDeletionStatus status;
  final String? message;
  final bool appleManualRevokeRequired;
}

/// Invokes the `delete-account` Supabase Edge Function to permanently delete
/// the signed-in parent account, child profiles, owned books, and stored media.
///
/// For Sign in with Apple accounts (TN3194):
/// - On iOS, requests a fresh Apple `authorizationCode` so the server can
///   verify the linked Apple identity and revoke the Apple token.
/// - When a usable Apple credential cannot be obtained or automatic revocation
///   cannot complete, returns [AccountDeletionStatus.appleManualFallbackAvailable]
///   so the UI can display Apple's manual revocation steps and allow the user
///   to finish deletion with `allowManualAppleRevoke: true`.
class AccountDeletionService {
  AccountDeletionService(
    this._client, {
    Future<String?> Function()? requestAppleAuthorizationCode,
    this.platformOverride,
  }) : _requestAppleAuthorizationCode =
           requestAppleAuthorizationCode ?? _defaultRequestAppleAuthCode;

  final SupabaseClient Function() _client;
  final Future<String?> Function() _requestAppleAuthorizationCode;
  final TargetPlatform? platformOverride;

  static const _manualFallbackCodes = <String>{
    'apple_identity_mismatch',
    'apple_reauth_required',
    'apple_revoke_unavailable',
    'apple_token_exchange_failed',
    'apple_token_invalid',
    'apple_token_expired',
    'apple_jwks_unavailable',
    'apple_revoke_failed',
  };

  static Future<String?> _defaultRequestAppleAuthCode() async {
    final credential = await SignInWithApple.getAppleIDCredential(
      scopes: const [],
    );
    return credential.authorizationCode;
  }

  static bool isAppleUser(User user) {
    if (user.appMetadata['provider'] == 'apple') return true;
    final identities = user.identities;
    if (identities != null &&
        identities.any((identity) => identity.provider == 'apple')) {
      return true;
    }
    return false;
  }

  bool get _canRequestNativeAppleCredential {
    if (kIsWeb) return false;
    final platform = platformOverride ?? defaultTargetPlatform;
    return platform == TargetPlatform.iOS;
  }

  /// Permanently deletes the currently authenticated account on the server.
  Future<AccountDeletionResult> deleteAccount({
    bool allowManualAppleRevoke = false,
  }) async {
    if (!AppEnv.remote) {
      return const AccountDeletionResult(
        status: AccountDeletionStatus.failed,
        message: 'Account deletion is only available when signed in to a BookFort account.',
      );
    }

    try {
      final client = _client();
      final user = client.auth.currentUser;
      if (user == null) {
        return const AccountDeletionResult(
          status: AccountDeletionStatus.failed,
          message: 'You are not currently signed in.',
        );
      }

      String? appleAuthorizationCode;
      if (isAppleUser(user) && !allowManualAppleRevoke) {
        if (!_canRequestNativeAppleCredential) {
          return const AccountDeletionResult(
            status: AccountDeletionStatus.appleManualFallbackAvailable,
            message: 'Sign in with Apple can only be disconnected automatically on iOS.',
          );
        }

        try {
          appleAuthorizationCode = await _requestAppleAuthorizationCode();
        } on SignInWithAppleAuthorizationException catch (e) {
          if (e.code == AuthorizationErrorCode.canceled) {
            return const AccountDeletionResult(
              status: AccountDeletionStatus.canceled,
            );
          }
          debugPrint('BookFort Apple re-auth error (${e.code}): ${e.message}');
          return const AccountDeletionResult(
            status: AccountDeletionStatus.appleManualFallbackAvailable,
            message: 'We could not get a Sign in with Apple credential on this device.',
          );
        } catch (e) {
          debugPrint('BookFort Apple re-auth error: $e');
          return const AccountDeletionResult(
            status: AccountDeletionStatus.appleManualFallbackAvailable,
            message: 'We could not get a Sign in with Apple credential on this device.',
          );
        }

        if (appleAuthorizationCode == null ||
            appleAuthorizationCode.trim().isEmpty) {
          return const AccountDeletionResult(
            status: AccountDeletionStatus.appleManualFallbackAvailable,
            message: 'We could not get a Sign in with Apple credential on this device.',
          );
        }
      }

      final response = await client.functions.invoke(
        'delete-account',
        method: HttpMethod.post,
        body: {
          if (appleAuthorizationCode != null &&
              appleAuthorizationCode.trim().isNotEmpty)
            'apple_authorization_code': appleAuthorizationCode.trim(),
          if (allowManualAppleRevoke) 'allow_manual_apple_revoke': true,
        },
      );

      final data = response.data;
      if (response.status >= 200 && response.status < 300) {
        final manualRequired =
            data is Map && data['apple_manual_revoke_required'] == true;
        return AccountDeletionResult(
          status: AccountDeletionStatus.deleted,
          appleManualRevokeRequired: manualRequired,
        );
      }

      return _mapServerError(
        statusCode: response.status,
        payload: data,
        allowManualAppleRevoke: allowManualAppleRevoke,
      );
    } on FunctionException catch (e) {
      debugPrint(
        'BookFort delete-account FunctionException (${e.status}): ${e.details}',
      );
      return _mapServerError(
        statusCode: e.status,
        payload: e.details,
        allowManualAppleRevoke: allowManualAppleRevoke,
      );
    } catch (e) {
      debugPrint('BookFort delete-account error: $e');
      return const AccountDeletionResult(
        status: AccountDeletionStatus.failed,
        message: 'Could not delete your account. Check your connection and try again.',
      );
    }
  }

  static AccountDeletionResult _mapServerError({
    required int statusCode,
    required Object? payload,
    required bool allowManualAppleRevoke,
  }) {
    final code = payload is Map && payload['code'] is String
        ? payload['code'] as String
        : null;
    final serverMessage = payload is Map && payload['error'] is String
        ? payload['error'] as String
        : null;

    if (!allowManualAppleRevoke &&
        code != null &&
        _manualFallbackCodes.contains(code)) {
      return AccountDeletionResult(
        status: AccountDeletionStatus.appleManualFallbackAvailable,
        message:
            serverMessage ??
            'Automatic Sign in with Apple revocation could not be completed.',
      );
    }

    if (statusCode == 401) {
      return const AccountDeletionResult(
        status: AccountDeletionStatus.failed,
        message: 'Your session has expired. Please sign in again and retry.',
      );
    }

    return AccountDeletionResult(
      status: AccountDeletionStatus.failed,
      message:
          serverMessage ??
          'Could not delete your account right now. Please try again shortly.',
    );
  }
}

final accountDeletionServiceProvider = Provider<AccountDeletionService>(
  (ref) => AccountDeletionService(() => ref.read(supabaseClientProvider)),
);
