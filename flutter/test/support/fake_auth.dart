import 'package:relay_mobile/features/auth/auth_controller.dart';

/// [AuthController] with the network cut out: seeds a fixed [AuthState] and
/// records sign-in taps. No Dio, no Google, no cookies.
///
/// The default seed is `signedOut`, not the real controller's `restoring`: a fake
/// never restores, so `restoring` would park the router on the splash forever.
class FakeAuthController extends AuthController {
  FakeAuthController([
    this.initial = const AuthState(status: AuthStatus.signedOut),
  ]);

  final AuthState initial;

  /// Google taps (kept under its original name).
  int signInCalls = 0;
  int appleSignInCalls = 0;
  int signOutCalls = 0;

  /// RE509: the post-deletion sign-out, counted apart from [signOutCalls].
  int deletedSignOutCalls = 0;

  /// RE532: re-verify requests (card Retry, a tokenless API call).
  int reverifyCalls = 0;

  /// RE511: email sign-ins, as typed.
  final List<({String email, String password})> emailSignInCalls = [];

  /// What the next email sign-in answers (null = success); unset succeeds.
  /// The fake leaves [state] alone: the sheet's in-flight state is local.
  Future<String?> Function()? emailSignInReply;

  @override
  AuthState build() => initial;

  @override
  Future<void> reverify() async {
    reverifyCalls++;
  }

  @override
  Future<void> signInWithGoogle() async {
    signInCalls++;
  }

  @override
  Future<void> signInWithApple() async {
    appleSignInCalls++;
  }

  @override
  Future<String?> signInWithEmail(String email, String password) {
    emailSignInCalls.add((email: email, password: password));
    return emailSignInReply?.call() ?? Future.value(null);
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
    state = const AuthState(status: AuthStatus.signedOut);
  }

  @override
  Future<void> signOutDeletedAccount() async {
    deletedSignOutCalls++;
    state = const AuthState(status: AuthStatus.signedOut);
  }
}

/// An [AuthController] whose lifecycle the test drives by hand: it starts
/// `restoring` — like the real one — and lands wherever [resolve] says.
class ScriptedAuthController extends AuthController {
  @override
  AuthState build() => const AuthState();

  void resolve(AuthState next) => state = next;

  @override
  Future<void> signInWithGoogle() async {
    // Two steps, like the real flow: `signingIn` is what tells main.dart this was
    // an *interactive* sign-in and not a restore.
    state = const AuthState(status: AuthStatus.signingIn);
    state = const AuthState(
      status: AuthStatus.signedIn,
      user: {'email': 'dana@acme.co'},
    );
  }
}
