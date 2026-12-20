// RE511: the App Review email sign-in, at the controller level — the
// apple_sign_in_test harness minus the Apple credential override.
import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/config.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';
import 'package:relay_mobile/features/auth/http_providers.dart';
import 'package:relay_mobile/features/auth/session_store.dart';
import 'package:relay_mobile/features/board/board_prefs.dart';
import 'package:relay_mobile/features/push/push_service.dart';

import 'support/fake_push_platform.dart';
import 'support/stub_adapter.dart';

const _mismatch = "That email and password don't match.";

/// Holds every request until [gate] completes, then answers like [inner].
class _GatedAdapter implements HttpClientAdapter {
  _GatedAdapter(this.inner);

  final StubAdapter inner;
  final Completer<void> gate = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    await gate.future;
    return inner.fetch(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) {}
}

ProviderContainer containerWith({
  required SessionStore store,
  required HttpClientAdapter adapter,
}) {
  final container = ProviderContainer(
    overrides: [
      sessionStoreProvider.overrideWithValue(store),
      boardPrefsProvider.overrideWithValue(InMemoryBoardPrefs()),
      pushPlatformProvider.overrideWithValue(FakePushPlatform()),
      dioProvider.overrideWith(
        (ref) =>
            Dio(
                BaseOptions(
                  baseUrl: AppConfig.baseUrl,
                  validateStatus: (s) => s != null && s < 500,
                ),
              )
              ..interceptors.add(CookieManager(ref.watch(cookieJarProvider)))
              ..httpClientAdapter = adapter,
      ),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

/// Land the (empty-store) restore first, so it can't race the sign-in.
Future<AuthController> ready(ProviderContainer container) async {
  container.read(authProvider);
  await pumpEventQueue();
  return container.read(authProvider.notifier);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a matching email and password signs in through /api/auth/native/demo '
      'and persists the session', () async {
    final store = InMemorySessionStore();
    final adapter = StubAdapter(
      body: {
        'success': true,
        'user': {'id': 1, 'name': 'App Review', 'email': 'review@example.com'},
        'token': 'relayu_x',
      },
      headers: {
        'set-cookie': ['_hamaca_key=demo-cookie; Path=/'],
      },
    );
    final container = containerWith(store: store, adapter: adapter);

    final message = await (await ready(
      container,
    )).signInWithEmail('review@example.com', 'correct-horse');

    expect(message, isNull);
    final request = adapter.requests.single;
    expect(request.path, '/api/auth/native/demo');
    expect(request.data, {
      'email': 'review@example.com',
      'password': 'correct-horse',
    });

    final state = container.read(authProvider);
    expect(state.status, AuthStatus.signedIn);
    expect(state.email, 'review@example.com');
    expect(state.token, 'relayu_x');
    expect(store.value, 'demo-cookie');
  });

  test('a 401 returns the mismatch copy and leaves a clean signed-out state '
      '(no screen banner) with nothing stored', () async {
    final store = InMemorySessionStore();
    final container = containerWith(
      store: store,
      adapter: StubAdapter(
        statusCode: 401,
        body: {'success': false, 'error': 'Invalid credentials'},
      ),
    );

    final message = await (await ready(
      container,
    )).signInWithEmail('review@example.com', 'wrong');

    expect(message, _mismatch);
    final state = container.read(authProvider);
    expect(state.status, AuthStatus.signedOut);
    expect(state.error, isNull);
    expect(state.method, isNull);
    expect(store.value, isNull);
  });

  for (final status in [404, 400]) {
    test('a $status also reads as a mismatch', () async {
      final container = containerWith(
        store: InMemorySessionStore(),
        adapter: StubAdapter(statusCode: status, body: {'success': false}),
      );

      final message = await (await ready(
        container,
      )).signInWithEmail('review@example.com', 'wrong');

      expect(message, _mismatch);
    });
  }

  test('a connection error reads as unreachable and signs out', () async {
    final container = containerWith(
      store: InMemorySessionStore(),
      adapter: StubAdapter(
        failure: DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.connectionError,
        ),
      ),
    );

    final message = await (await ready(
      container,
    )).signInWithEmail('review@example.com', 'correct-horse');

    expect(message, "Couldn't reach Hamaca. Check your connection.");
    expect(container.read(authProvider).status, AuthStatus.signedOut);
  });

  test('a 200 that says success: false is the generic copy', () async {
    final container = containerWith(
      store: InMemorySessionStore(),
      adapter: StubAdapter(body: {'success': false}),
    );

    final message = await (await ready(
      container,
    )).signInWithEmail('review@example.com', 'correct-horse');

    expect(message, 'Something went wrong signing you in. Please try again.');
  });

  test(
    'while the request is in flight the state is signingIn via email',
    () async {
      final adapter = _GatedAdapter(
        StubAdapter(statusCode: 401, body: {'success': false}),
      );
      final container = containerWith(
        store: InMemorySessionStore(),
        adapter: adapter,
      );

      final pending = (await ready(
        container,
      )).signInWithEmail('review@example.com', 'wrong');
      await pumpEventQueue();

      final state = container.read(authProvider);
      expect(state.status, AuthStatus.signingIn);
      expect(state.method, SignInMethod.email);

      adapter.gate.complete();
      await pending;
    },
  );
}
