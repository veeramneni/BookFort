import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:bookfort/features/family/family_providers.dart';

enum AppleSignInOutcome { signedIn, canceled }

/// Encapsulates parent authentication (native Sign in with Apple + passwordless
/// email OTP) so UI screens remain clean and easy to test.
class AuthService {
  AuthService(this._client);

  static const _reviewEmail = 'demo@bookfort.app';

  static bool isReviewEmail(String email) =>
      email.trim().toLowerCase() == _reviewEmail;

  final SupabaseClient Function() _client;

  /// Native Sign in with Apple is offered only in the iOS app.
  bool get isAppleSignInSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  Future<void> sendEmailOtp(String email) async {
    await _client().auth.signInWithOtp(email: email);
  }

  Future<void> signInWithReviewPassword({
    required String email,
    required String password,
  }) async {
    if (!isReviewEmail(email)) {
      throw const AuthException('Use an email code to sign in.');
    }
    try {
      await _client().auth.signInWithPassword(
        email: _reviewEmail,
        password: password,
      );
    } on AuthException catch (error) {
      if (error.code == 'invalid_credentials') {
        throw const AuthException(
          'That email and password didn’t match. Try again.',
        );
      }
      rethrow;
    }
  }

  Future<void> verifyEmailOtp({
    required String email,
    required String token,
  }) async {
    await _client().auth.verifyOTP(
      email: email,
      token: token,
      type: OtpType.email,
    );
  }

  /// Performs native Sign in with Apple with a SHA-256 nonce and exchanges the
  /// Apple identity token for a Supabase session.
  Future<AppleSignInOutcome> signInWithApple() async {
    if (!isAppleSignInSupported) {
      throw const AuthException('Sign in with Apple is available only on iOS.');
    }

    final supabase = _client();
    final rawNonce = supabase.auth.generateRawNonce();
    final hashedNonce = sha256.convert(utf8.encode(rawNonce)).toString();

    final AuthorizationCredentialAppleID credential;
    try {
      credential = await SignInWithApple.getAppleIDCredential(
        scopes: [
          AppleIDAuthorizationScopes.email,
          AppleIDAuthorizationScopes.fullName,
        ],
        nonce: hashedNonce,
      );
    } on SignInWithAppleAuthorizationException catch (e) {
      if (e.code == AuthorizationErrorCode.canceled) {
        return AppleSignInOutcome.canceled;
      }
      debugPrint('BookFort Apple Sign-In error (${e.code}): ${e.message}');
      throw AuthException(friendlyError(e, isApple: true));
    } on SignInWithAppleException catch (e) {
      debugPrint('BookFort Apple Sign-In exception: $e');
      throw AuthException(friendlyError(e, isApple: true));
    }

    final idToken = credential.identityToken;
    if (idToken == null || idToken.isEmpty) {
      throw const AuthException(
        'Apple Sign-In didn’t finish. Please try again, or continue with your email below.',
      );
    }

    await supabase.auth.signInWithIdToken(
      provider: OAuthProvider.apple,
      idToken: idToken,
      nonce: rawNonce,
    );

    // Apple only provides givenName/familyName on the very first sign-in.
    // Persist it to user metadata so we don't fall back to a private-relay ID.
    final fullName = [
      credential.givenName?.trim() ?? '',
      credential.familyName?.trim() ?? '',
    ].where((part) => part.isNotEmpty).join(' ');
    if (fullName.isNotEmpty) {
      try {
        await supabase.auth.updateUser(
          UserAttributes(data: {'full_name': fullName}),
        );
      } catch (_) {
        // Non-fatal: the session is already established.
      }
    }

    return AppleSignInOutcome.signedIn;
  }

  /// Maps raw native Apple / Supabase / network errors into calm, plain-English
  /// copy for parents so internal codes (like `AuthorizationError error 1000`)
  /// never leak into the UI.
  static String friendlyError(Object error, {bool isApple = false}) {
    if (error is SignInWithAppleAuthorizationException) {
      return switch (error.code) {
        AuthorizationErrorCode.unknown ||
        AuthorizationErrorCode.notInteractive => 'Sign in with Apple isn’t available on this device right now. Make sure you’re signed into an Apple Account in Settings, or continue with your email below.',
        AuthorizationErrorCode.failed ||
        AuthorizationErrorCode.invalidResponse ||
        AuthorizationErrorCode.notHandled => 'We couldn’t reach Apple right now. Please try again, or continue with your email below.',
        _ => 'Sign in with Apple couldn’t be completed. Please try again, or continue with your email below.',
      };
    }

    if (error is SignInWithAppleNotSupportedException ||
        error is SignInWithAppleException) {
      return 'Sign in with Apple isn’t available on this device. Please continue with your email below.';
    }

    final raw = error is AuthException ? error.message : error.toString();
    final lower = raw.toLowerCase();

    if (lower.contains('authorizationerror') ||
        lower.contains('authenticationservices') ||
        lower.contains('unacceptable audience') ||
        lower.contains('provider is not enabled')) {
      return 'Sign in with Apple isn’t available right now. Please continue with your email below.';
    }
    if (lower.contains('socketexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('clientexception') ||
        lower.contains('network') ||
        lower.contains('timed out')) {
      return 'Couldn’t connect right now. Check your internet connection and try again.';
    }
    if (lower.contains('rate limit') ||
        lower.contains('over_email_send_rate_limit') ||
        lower.contains('too many requests') ||
        lower.contains('429')) {
      return 'Too many sign-in attempts. Please wait a minute and try again.';
    }
    if (lower.contains('otp_expired') ||
        lower.contains('token has expired') ||
        lower.contains('invalid otp') ||
        lower.contains('token is invalid')) {
      return 'That code didn’t work or has expired. Check your email or tap Resend code.';
    }
    if (lower.contains('invalid email') ||
        lower.contains('unable to validate')) {
      return 'Please check that your email address is spelled correctly.';
    }

    if (isApple) {
      return 'Sign in with Apple couldn’t be completed right now. Please try again, or continue with your email below.';
    }
    if (error is AuthException &&
        raw.isNotEmpty &&
        !raw.contains('Exception:') &&
        raw.length < 160) {
      return raw;
    }
    return 'Something went wrong while signing in. Please try again.';
  }
}

final authServiceProvider = Provider<AuthService>(
  (ref) => AuthService(() => ref.read(supabaseClientProvider)),
);
