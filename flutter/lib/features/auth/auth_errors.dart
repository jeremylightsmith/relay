import 'package:dio/dio.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

import 'auth_controller.dart';

/// Thrown when the backend refuses a provider token we successfully obtained —
/// a Google ID token or an Apple identity token, per [method].
/// Carries only the status code: the response body is never rendered, and
/// keeping it off the exception keeps it out of `toString()` by construction.
class SignInRejected implements Exception {
  const SignInRejected(this.statusCode, {this.method = SignInMethod.google});

  final int? statusCode;
  final SignInMethod method;

  @override
  String toString() =>
      'SignInRejected(statusCode: $statusCode, method: ${method.name})';
}

/// Dio failure types that all mean "we never reached Hamaca".
const _connectivityFailures = {
  DioExceptionType.connectionError,
  DioExceptionType.connectionTimeout,
  DioExceptionType.receiveTimeout,
  DioExceptionType.sendTimeout,
};

/// The fallback for any sign-in failure we can't name more precisely.
const genericSignInMessage =
    'Something went wrong signing you in. Please try again.';

/// RE511: the email sheet's one refusal message. It never says which of the
/// two fields was wrong.
const emailMismatchMessage = "That email and password don't match.";

/// RE511: the email sheet's no-network message.
const emailUnreachableMessage = "Couldn't reach Hamaca. Check your connection.";

/// The statuses `POST /api/auth/native/demo` answers when the credentials
/// don't sign anyone in: 400 (missing field), 401 (mismatch) and 404 (the
/// demo account isn't configured) — deliberately indistinguishable here.
const _emailMismatchStatuses = {400, 401, 404};

/// Maps a caught sign-in error to what the user should read.
///
/// Returns `null` for user cancellation — there is nothing to apologise for, so
/// the caller resets to a clean [AuthState] and shows no error at all.
String? signInErrorMessage(Object error) {
  if (error is GoogleSignInException &&
      error.code == GoogleSignInExceptionCode.canceled) {
    return null;
  }
  if (error is SignInWithAppleAuthorizationException &&
      error.code == AuthorizationErrorCode.canceled) {
    return null;
  }
  if (error is DioException && _connectivityFailures.contains(error.type)) {
    return "Couldn't reach Hamaca. Check your connection and try again.";
  }
  if (error is SignInRejected) {
    return switch (error.method) {
      SignInMethod.google =>
        "Hamaca couldn't sign you in with that Google account.",
      SignInMethod.apple => "Hamaca couldn't sign you in with that Apple ID.",
      SignInMethod.email => emailSignInErrorMessage(error),
    };
  }
  return genericSignInMessage;
}

/// RE511: what the email sheet shows for a failed email sign-in. Never null —
/// there is no cancel to stay silent about — and never the raw error.
String emailSignInErrorMessage(Object error) {
  if (error is SignInRejected &&
      _emailMismatchStatuses.contains(error.statusCode)) {
    return emailMismatchMessage;
  }
  if (error is DioException && _connectivityFailures.contains(error.type)) {
    return emailUnreachableMessage;
  }
  return genericSignInMessage;
}
