import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';
import 'package:relay_mobile/features/auth/auth_errors.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';

DioException _dioError(DioExceptionType type) => DioException(
  requestOptions: RequestOptions(path: '/api/auth/native/google'),
  type: type,
);

void main() {
  test('a cancelled Google sheet stays silent', () {
    expect(
      signInErrorMessage(
        const GoogleSignInException(code: GoogleSignInExceptionCode.canceled),
      ),
      isNull,
    );
  });

  test('connection-ish Dio failures read as a connectivity problem', () {
    for (final type in [
      DioExceptionType.connectionError,
      DioExceptionType.connectionTimeout,
      DioExceptionType.receiveTimeout,
      DioExceptionType.sendTimeout,
    ]) {
      expect(
        signInErrorMessage(_dioError(type)),
        "Couldn't reach Hamaca. Check your connection and try again.",
        reason: '$type should read as a connectivity problem',
      );
    }
  });

  test('a backend rejection names the account, not the status code', () {
    expect(
      signInErrorMessage(const SignInRejected(403)),
      "Hamaca couldn't sign you in with that Google account.",
    );
  });

  test('an unknown error falls back and never leaks the raw text', () {
    final message = signInErrorMessage(Exception('boom: secret internals'));
    expect(message, 'Something went wrong signing you in. Please try again.');
    expect(message, isNot(contains('secret internals')));
    expect(message, isNot(contains('boom')));
  });

  test('a non-cancel Google failure falls back rather than staying silent', () {
    expect(
      signInErrorMessage(
        const GoogleSignInException(
          code: GoogleSignInExceptionCode.unknownError,
        ),
      ),
      'Something went wrong signing you in. Please try again.',
    );
  });

  test(
    'a bad-response Dio failure is not mistaken for a connectivity problem',
    () {
      expect(
        signInErrorMessage(_dioError(DioExceptionType.badResponse)),
        'Something went wrong signing you in. Please try again.',
      );
    },
  );

  test('a cancelled Apple sheet stays silent', () {
    expect(
      signInErrorMessage(
        const SignInWithAppleAuthorizationException(
          code: AuthorizationErrorCode.canceled,
          message: 'x',
        ),
      ),
      isNull,
    );
  });

  test('a non-cancel Apple failure falls back rather than staying silent', () {
    expect(
      signInErrorMessage(
        const SignInWithAppleAuthorizationException(
          code: AuthorizationErrorCode.failed,
          message: 'x',
        ),
      ),
      'Something went wrong signing you in. Please try again.',
    );
  });

  test('an Apple rejection names the Apple ID', () {
    expect(
      signInErrorMessage(const SignInRejected(401, method: SignInMethod.apple)),
      "Hamaca couldn't sign you in with that Apple ID.",
    );
  });

  test('a rejection defaults to the Google wording', () {
    expect(
      signInErrorMessage(const SignInRejected(403)),
      "Hamaca couldn't sign you in with that Google account.",
    );
  });

  group('RE511 email sign-in', () {
    const mismatch = "That email and password don't match.";
    const unreachable = "Couldn't reach Hamaca. Check your connection.";
    const generic = 'Something went wrong signing you in. Please try again.';

    test('the copy constants say exactly what the card specifies', () {
      expect(emailMismatchMessage, mismatch);
      expect(emailUnreachableMessage, unreachable);
      expect(genericSignInMessage, generic);
    });

    test('a 400, 401 or 404 rejection reads as a mismatch', () {
      for (final status in [400, 401, 404]) {
        expect(
          emailSignInErrorMessage(
            SignInRejected(status, method: SignInMethod.email),
          ),
          mismatch,
          reason: '$status should read as a mismatch',
        );
      }
    });

    test('a 500 rejection falls back to the generic copy', () {
      expect(
        emailSignInErrorMessage(
          const SignInRejected(500, method: SignInMethod.email),
        ),
        generic,
      );
    });

    test('a connection timeout reads as unreachable', () {
      expect(
        emailSignInErrorMessage(_dioError(DioExceptionType.connectionTimeout)),
        unreachable,
      );
    });

    test('an unknown error is generic and never leaks the raw text', () {
      final message = emailSignInErrorMessage(Exception('boom'));
      expect(message, generic);
      expect(message, isNot(contains('boom')));
    });

    test(
      'signInErrorMessage maps an email rejection through the email copy',
      () {
        expect(
          signInErrorMessage(
            const SignInRejected(401, method: SignInMethod.email),
          ),
          mismatch,
        );
      },
    );
  });
}
