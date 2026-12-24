// F2 auth: native Google / Apple sign-in → backend token exchange → Phoenix session.
//
// Flow: google_sign_in (v7) yields a Google ID token → POST it to the backend's
// `/api/auth/native/google` (RelayWeb.NativeAuthController); on iOS, RE106's
// sign_in_with_apple yields a nonce-bound Apple identity token → POST it with the
// raw nonce to `/api/auth/native/apple`. Either response carries
// `Set-Cookie: _hamaca_key=…`, which dio's cookie jar captures. We then inject that
// cookie into flutter_inappwebview's store so embedded LiveView renders signed-in.
//
// RLY-86: that cookie is also persisted to the Keychain and, on launch, restored
// and verified against `/api/auth/native/me` — so a cold-start push tap lands on
// the card instead of the sign-in screen.
import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as iaw;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../../config.dart';
import '../board/board_prefs.dart';
import '../board/board_stage_memory.dart';
import '../board/last_place.dart';
import '../boards/current_board.dart';
import '../push/push_service.dart';
import '../settings/plan_status.dart';
import 'apple_credential.dart';
import 'auth_errors.dart';
import 'http_providers.dart';
import 'session_store.dart';

/// Phoenix's session cookie (see RelayWeb.Endpoint's `@session_options`).
const hamacaSessionCookie = '_hamaca_key';

/// Where auth is in its lifecycle.
///
/// [restoring] is the one that earns its keep: with `signedIn => user != null`,
/// "not yet restored" was indistinguishable from "signed out", so a cold-start
/// deep link bounced to Welcome before the Keychain read even returned (RLY-86 §4).
enum AuthStatus { restoring, signedOut, signingIn, signedIn }

/// The sign-in providers — the one definition of that set on the client.
enum SignInMethod { google, apple, email }

class AuthState {
  const AuthState({
    this.status = AuthStatus.restoring,
    this.user,
    this.error,
    this.token,
    this.method,
    this.feedbackUrl,
    this.billing,
    this.offline = false,
  });

  final AuthStatus status;
  final Map<String, dynamic>? user;
  final String? error;

  /// The `/api/all/*` bearer (RLY-78). Minted by both native sign-in and the
  /// session verify, and deliberately **not** persisted: it is unrecoverable
  /// once returned, so a restored launch gets a fresh one from /me rather than
  /// storing this. Null means the inbox honestly cannot load — see
  /// MissingTokenException — rather than an empty "all caught up" queue.
  final String? token;

  /// Which provider is in flight while [signingIn], or which one just failed on
  /// a `signedOut` state carrying [error] — so the screen spins the right button
  /// and "Try again" retries the right provider. Null otherwise.
  final SignInMethod? method;

  /// Where "Suggest an idea" in Settings sends people (RE397) — the server's
  /// `feedback_url`, null when the operator left `RELAY_FEEDBACK_URL` unset (or
  /// the server predates it), which hides the row. Like [token] it is **not**
  /// persisted: the server sends it on every sign-in and every /me, so a
  /// restored launch gets it from /me.
  final String? feedbackUrl;

  /// Where the owner's plan stands, for Settings' status-only ACCOUNT › Plan
  /// row (RE466) — the server's `billing`, null when the server predates it.
  /// Set only on the two success paths and, like [feedbackUrl], **not**
  /// persisted: a restored launch gets it from /me.
  final PlanStatus? billing;

  /// RE532: signed in on a stored session the launch could not verify, because
  /// `/api/auth/native/me` was unreachable (no answer at all, not a rejection).
  /// The router treats it as [signedIn], so a cold launch still reaches the
  /// remembered card — which then says `Couldn't load REF` instead of bouncing
  /// to Welcome. There is no [token] yet: [AuthController.reverify] fetches one
  /// once the server is back (card Retry, and any `/api/all` call made without
  /// a token), and signs out if the server then rejects the session.
  final bool offline;

  bool get signedIn => status == AuthStatus.signedIn;
  bool get signingIn => status == AuthStatus.signingIn;
  bool get restoring => status == AuthStatus.restoring;
  String get email => (user?['email'] ?? '') as String;
}

class AuthController extends Notifier<AuthState> {
  final GoogleSignIn _google = GoogleSignIn.instance;
  bool _googleInitialized = false;

  /// The OAuth `clientId` google_sign_in gets on [platform]: the iOS client on
  /// iOS, `null` everywhere else (RE485). Android's Credential Manager matches
  /// the app's OAuth client by package name + signing SHA-1, never by an id we
  /// pass — handing it the iOS client fails sign-in with a developer error. The
  /// token's audience is set by `serverClientId` on every platform. Callers pass
  /// `defaultTargetPlatform` (not `dart:io`'s `Platform`), so tests can name
  /// the platform.
  static String? googleClientIdFor(
    TargetPlatform platform, {
    String iosClientId = AppConfig.googleIosClientId,
  }) => platform == TargetPlatform.iOS ? iosClientId : null;

  @override
  AuthState build() {
    // Notifier.build() is synchronous, so hand back `restoring` and let _restore()
    // land the real state. The router holds any deep link on /splash until it does.
    _restore();
    return const AuthState();
  }

  CookieJar get _jar => ref.read(cookieJarProvider);
  Dio get _dio => ref.read(dioProvider);
  SessionStore get _store => ref.read(sessionStoreProvider);

  /// Launch: restore the persisted cookie, then verify it before claiming to be
  /// signed in (RLY-86 §5). The verify round-trip is what turns a stale credential
  /// into a clean sign-out instead of a mysterious 401 deep inside a webview.
  Future<void> _restore() async {
    final stored = await _store.read();
    if (stored == null) {
      // Nothing to verify — no round-trip.
      state = const AuthState(status: AuthStatus.signedOut);
      return;
    }

    final cookie = _sessionCookie(stored);
    await _jar.saveFromResponse(Uri.parse(AppConfig.baseUrl), [cookie]);
    await _injectSessionIntoWebviews([cookie]);

    await _verify();
  }

  /// The in-flight [reverify], shared so concurrent callers (Retry, the review
  /// bar, a feed load) make one `/me` round-trip between them.
  Future<void>? _reverifying;

  /// RE532: re-run the launch's session verify for an [AuthState.offline]
  /// session — a no-op otherwise. Lands signedIn with a token when `/me` says
  /// yes, signs out when it says no, and stays offline when it still can't be
  /// reached.
  Future<void> reverify() {
    if (!state.offline) return Future<void>.value();
    return _reverifying ??= _verify().whenComplete(() => _reverifying = null);
  }

  /// Whether a verify's answer still applies: launch is still restoring, or
  /// the session is still the unverified one [reverify] asked about.
  bool get _awaitingVerify => state.restoring || state.offline;

  /// Ask `/api/auth/native/me` whether the session in the jar is live.
  Future<void> _verify() async {
    try {
      final resp = await _dio.get('/api/auth/native/me');
      // The user moved on meanwhile (signed out, signed in afresh): the
      // answer is about a session that is no longer the question.
      if (!_awaitingVerify) return;
      final ok =
          resp.statusCode == 200 &&
          (resp.data is Map) &&
          resp.data['success'] == true;

      if (ok) {
        // /me slides the 7-day session window (RLY-127) and answers with a fresh
        // `_hamaca_key`. The jar has it; write it back to the Keychain or the next
        // cold start restores the older cookie and the window never really slides.
        await persistSession();
        state = AuthState(
          status: AuthStatus.signedIn,
          user: Map<String, dynamic>.from(resp.data['user'] as Map),
          token: resp.data['token'] as String?,
          feedbackUrl: resp.data['feedback_url'] as String?,
          billing: PlanStatus.fromJson(resp.data['billing']),
        );
        return;
      }

      // A real answer, and it says no: the credential is dead. Drop it.
      await _clearSession();
      state = const AuthState(status: AuthStatus.signedOut);
      // RE376: _clearSession already wiped the Keychain copy; drop the in-memory
      // board too, so the next sign-in starts from "nothing remembered".
      ref.invalidate(currentBoardProvider);
    } catch (e) {
      // We couldn't ask. Keep the cookie — a flaky network must not sign the user
      // out — and stay signed in, unverified (RE532): the launch still reaches
      // the remembered card, which says it couldn't load rather than showing
      // Welcome. reverify() asks again once the server is back.
      debugPrint('[auth] session verify failed: $e');
      if (!_awaitingVerify) return;
      state = const AuthState(status: AuthStatus.signedIn, offline: true);
    }
  }

  Future<void> signInWithGoogle() async {
    const method = SignInMethod.google;
    state = const AuthState(status: AuthStatus.signingIn, method: method);
    try {
      if (!_googleInitialized) {
        await _google.initialize(
          clientId: googleClientIdFor(defaultTargetPlatform),
          serverClientId: AppConfig.googleServerClientId,
        );
        _googleInitialized = true;
      }

      // v7: authenticate() triggers the flow; the signed-in user arrives on the
      // authenticationEvents stream.
      final eventFuture = _google.authenticationEvents.first;
      await _google.authenticate();
      final event = await eventFuture;
      if (event is! GoogleSignInAuthenticationEventSignIn) {
        state = const AuthState(status: AuthStatus.signedOut); // cancelled
        return;
      }

      final idToken = event.user.authentication.idToken;
      if (idToken == null) {
        throw Exception('Google returned no ID token');
      }

      final resp = await _dio.post(
        '/api/auth/native/google',
        data: {'id_token': idToken},
      );
      await _completeSignIn(resp, method);
    } catch (e) {
      _failSignIn(e, method);
    }
  }

  /// RE106: Sign in with Apple (iOS). Apple embeds sha256(raw nonce) in the
  /// identity token; Hamaca gets the raw nonce and checks the two agree.
  Future<void> signInWithApple() async {
    const method = SignInMethod.apple;
    state = const AuthState(status: AuthStatus.signingIn, method: method);
    try {
      final rawNonce = generateRawNonce();
      final credential = await ref.read(appleCredentialRequestProvider)(
        sha256Hex(rawNonce),
      );

      final identityToken = credential.identityToken;
      if (identityToken == null) {
        throw Exception('Apple returned no identity token');
      }

      // Apple sends the name only on the first authorization (null after);
      // the server uses it only when it creates the account.
      final resp = await _dio.post(
        '/api/auth/native/apple',
        data: {
          'identity_token': identityToken,
          'nonce': rawNonce,
          'given_name': credential.givenName,
          'family_name': credential.familyName,
        },
      );
      await _completeSignIn(resp, method);
    } catch (e) {
      _failSignIn(e, method);
    }
  }

  /// RE511: sign in the one App Review demo account with its email and
  /// password, through `POST /api/auth/native/demo`.
  ///
  /// Returns `null` on success (the state is then signedIn, as after Apple or
  /// Google) or the message the email sheet shows. A failure deliberately lands
  /// on a plain signed-out state — no [AuthState.error], no
  /// [AuthState.method] — because the sheet owns the email error; the screen's
  /// banner (and its provider "Try again") must never show for it.
  Future<String?> signInWithEmail(String email, String password) async {
    const method = SignInMethod.email;
    state = const AuthState(status: AuthStatus.signingIn, method: method);
    try {
      // As typed: the server normalizes the email itself.
      final resp = await _dio.post(
        '/api/auth/native/demo',
        data: {'email': email, 'password': password},
      );
      await _completeSignIn(resp, method);
      return null;
    } catch (e) {
      // The type only: the error must never carry the credentials to a log.
      debugPrint('Email sign-in failed: ${e.runtimeType}');
      state = const AuthState(status: AuthStatus.signedOut);
      return emailSignInErrorMessage(e);
    }
  }

  /// The post-exchange tail every provider shares: check the backend said yes,
  /// then hand the session cookie to the webviews and the Keychain.
  Future<void> _completeSignIn(
    Response<dynamic> resp,
    SignInMethod method,
  ) async {
    final ok =
        resp.statusCode == 200 &&
        (resp.data is Map) &&
        resp.data['success'] == true;
    if (!ok) {
      throw SignInRejected(resp.statusCode, method: method);
    }

    final cookies = await _jar.loadForRequest(Uri.parse(AppConfig.baseUrl));
    await _injectSessionIntoWebviews(cookies);
    await persistSession();
    state = AuthState(
      status: AuthStatus.signedIn,
      user: Map<String, dynamic>.from(resp.data['user'] as Map),
      token: resp.data['token'] as String?,
      feedbackUrl: resp.data['feedback_url'] as String?,
      billing: PlanStatus.fromJson(resp.data['billing']),
    );
  }

  void _failSignIn(Object error, SignInMethod method) {
    // The raw error stays debuggable here and never reaches the UI.
    debugPrint('Sign-in failed: $error');
    final message = signInErrorMessage(error);
    // A cancel (null message) is a clean slate; a failure remembers its provider
    // so "Try again" retries the same one.
    state = AuthState(
      status: AuthStatus.signedOut,
      error: message,
      method: message == null ? null : method,
    );
  }

  /// Persist whatever session cookie the jar currently holds, so the next cold
  /// start can restore it. Public so it can be exercised without driving Google.
  @visibleForTesting
  Future<void> persistSession() async {
    final cookies = await _jar.loadForRequest(Uri.parse(AppConfig.baseUrl));
    for (final c in cookies) {
      if (c.name == hamacaSessionCookie) {
        await _store.write(c.value);
        return;
      }
    }
  }

  Cookie _sessionCookie(String value) {
    final uri = Uri.parse(AppConfig.baseUrl);
    return Cookie(hamacaSessionCookie, value)
      ..domain = uri.host
      ..path = '/'
      ..httpOnly = true
      ..secure = uri.scheme == 'https';
  }

  /// Copy [cookies] into the webview cookie store, so an embedded LiveView (board,
  /// spec, comments) loads authenticated.
  ///
  /// Takes the cookies rather than re-reading the jar, because a restore has the
  /// cookie in hand before the jar is the source of truth. Best-effort, like push:
  /// the webview store is a cache of the session, not the session itself, and
  /// `flutter test` has no webview platform at all.
  Future<void> _injectSessionIntoWebviews(List<Cookie> cookies) async {
    final uri = Uri.parse(AppConfig.baseUrl);
    try {
      final cm = iaw.CookieManager.instance();
      for (final c in cookies) {
        await cm.setCookie(
          url: iaw.WebUri(AppConfig.baseUrl),
          name: c.name,
          value: c.value,
          domain: uri.host,
          path: '/',
          isSecure: uri.scheme == 'https',
          isHttpOnly: true,
        );
      }
    } catch (e) {
      debugPrint('[auth] webview cookie injection failed: $e');
    }
  }

  /// Forget the session everywhere it is held: dio's jar, the webview store, and
  /// the Keychain — plus the remembered current board (RLY-95 / RE376): the next
  /// account must cold-start on the boards list, not someone else's board —
  /// and the remembered place (RE452), launch snapshot included.
  Future<void> _clearSession() async {
    await _jar.deleteAll();
    await _store.clear();
    await ref.read(boardPrefsProvider).clear();
    await ref.read(lastPlaceProvider.notifier).forget();
    await ref.read(boardStageMemoryProvider.notifier).clear();
    try {
      await iaw.CookieManager.instance().deleteAllCookies();
    } catch (e) {
      debugPrint('[auth] webview cookie clear failed: $e');
    }
  }

  Future<void> signOut() async {
    // Unregister *before* clearing the jar — once the session cookie is gone the
    // DELETE would 401 and the device would keep receiving pushes (RLY-81 §11).
    final push = ref.read(pushServiceProvider);
    final token = push.token;
    if (token != null) await push.disable(token);

    await _signOutLocally();
  }

  /// RE509: the local sign-out after `DELETE /api/all/account` succeeded. It is
  /// [signOut] minus the push unregister: the server already deleted this
  /// device's tokens along with the session, so that DELETE would only 401.
  Future<void> signOutDeletedAccount() => _signOutLocally();

  Future<void> _signOutLocally() async {
    try {
      await _google.signOut();
    } catch (_) {}
    await _clearSession();
    state = const AuthState(status: AuthStatus.signedOut);
    // RE376: _clearSession already wiped the Keychain copy; drop the in-memory
    // board too, so the next sign-in starts from "nothing remembered".
    ref.invalidate(currentBoardProvider);
  }
}

final authProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);
