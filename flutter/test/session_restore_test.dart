import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/config.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';
import 'package:relay_mobile/features/auth/http_providers.dart';
import 'package:relay_mobile/features/auth/session_store.dart';
import 'package:relay_mobile/app/tabs.dart';
import 'package:relay_mobile/features/board/board_prefs.dart';
import 'package:relay_mobile/features/board/board_stage_memory.dart';
import 'package:relay_mobile/features/board/last_place.dart';
import 'package:relay_mobile/features/boards/current_board.dart';
import 'package:relay_mobile/features/push/push_platform.dart';
import 'package:relay_mobile/features/push/push_service.dart';

import 'support/fake_push_platform.dart';
import 'support/stub_adapter.dart';
import 'support/switchable_adapter.dart';

const _user = {'id': 1, 'name': 'Dana', 'email': 'dana@acme.co'};

ProviderContainer containerWith({
  required SessionStore store,
  required HttpClientAdapter adapter,
  BoardPrefs? boardPrefs,
  LastPlaceStore? lastPlace,
  BoardStageStore? stages,
  PushPlatform? pushPlatform,
}) {
  final container = ProviderContainer(
    overrides: [
      sessionStoreProvider.overrideWithValue(store),
      boardPrefsProvider.overrideWithValue(boardPrefs ?? InMemoryBoardPrefs()),
      lastPlaceStoreProvider.overrideWithValue(
        lastPlace ?? InMemoryLastPlaceStore(),
      ),
      boardStageStoreProvider.overrideWithValue(
        stages ?? InMemoryBoardStageStore(),
      ),
      pushPlatformProvider.overrideWithValue(
        pushPlatform ?? FakePushPlatform(),
      ),
      // The real dio, minus the socket: same jar + interceptor, stubbed adapter.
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

/// Reading authProvider kicks off _restore(); let it land.
Future<AuthState> restore(ProviderContainer container) async {
  container.read(authProvider);
  await pumpEventQueue();
  return container.read(authProvider);
}

void main() {
  // signOut() touches GoogleSignIn's platform channel (swallowed) — it still
  // needs a binding to swallow against.
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a stored cookie that /me accepts restores a signed-in session',
    () async {
      final store = InMemorySessionStore('cookie-value');
      final adapter = StubAdapter(body: {'success': true, 'user': _user});
      final container = containerWith(store: store, adapter: adapter);

      final state = await restore(container);

      expect(state.status, AuthStatus.signedIn);
      expect(state.email, 'dana@acme.co');
      expect(adapter.requests.single.path, '/api/auth/native/me');

      // The restored cookie was seeded, so it rides the next request too.
      final cookies = await container
          .read(cookieJarProvider)
          .loadForRequest(Uri.parse(AppConfig.baseUrl));
      expect(cookies.map((c) => c.name), contains('_hamaca_key'));
    },
  );

  test('a cookie refreshed by /me is persisted for the next launch', () async {
    final store = InMemorySessionStore('old-cookie');
    final adapter = StubAdapter(
      body: {'success': true, 'user': _user},
      headers: {
        'set-cookie': ['_hamaca_key=refreshed-cookie; Path=/; Max-Age=604800'],
      },
    );
    final container = containerWith(store: store, adapter: adapter);

    final state = await restore(container);

    expect(state.status, AuthStatus.signedIn);
    expect(
      store.value,
      'refreshed-cookie',
      reason:
          'the server slid the 7-day window (RLY-127); dropping the refreshed '
          'cookie would let the Keychain copy age out anyway',
    );
  });

  test('a stored cookie that /me rejects is cleared, and signs out', () async {
    final store = InMemorySessionStore('stale-cookie');
    final adapter = StubAdapter(
      statusCode: 401,
      body: {'success': false, 'error': 'Not signed in'},
    );
    final container = containerWith(store: store, adapter: adapter);

    final state = await restore(container);

    expect(state.status, AuthStatus.signedOut);
    expect(
      store.value,
      isNull,
      reason: 'a credential the server rejected must not survive the launch',
    );
  });

  test(
    'a network error keeps the cookie and stays signed in, unverified (RE532)',
    () async {
      final store = InMemorySessionStore('good-cookie');
      final adapter = StubAdapter(failure: const SocketException('offline'));
      final container = containerWith(store: store, adapter: adapter);

      final state = await restore(container);

      expect(
        state.status,
        AuthStatus.signedIn,
        reason: 'the launch must still reach the remembered card, not Welcome',
      );
      expect(state.offline, isTrue);
      expect(state.token, isNull);
      expect(
        store.value,
        'good-cookie',
        reason: 'a flaky network must not sign the user out for good',
      );
    },
  );

  group('reverify after an offline restore (RE532)', () {
    test('the server back and saying yes: signed in, with a token', () async {
      final store = InMemorySessionStore('good-cookie');
      final adapter = SwitchableAdapter()
        ..failure = const SocketException('offline');
      final container = containerWith(store: store, adapter: adapter);
      await restore(container);

      adapter
        ..failure = null
        ..body = {'success': true, 'user': _user, 'token': 'relayu_fresh'};
      await Future.wait([
        container.read(authProvider.notifier).reverify(),
        container.read(authProvider.notifier).reverify(),
      ]);

      final state = container.read(authProvider);
      expect(state.status, AuthStatus.signedIn);
      expect(state.offline, isFalse);
      expect(state.token, 'relayu_fresh');
      expect(state.email, 'dana@acme.co');
      expect(
        adapter.requests.length,
        2,
        reason: 'concurrent reverifies share one /me round-trip',
      );
    });

    test(
      'the server back and rejecting it: signed out, cookie cleared',
      () async {
        final store = InMemorySessionStore('stale-cookie');
        final adapter = SwitchableAdapter()
          ..failure = const SocketException('offline');
        final container = containerWith(store: store, adapter: adapter);
        await restore(container);

        adapter
          ..failure = null
          ..statusCode = 401
          ..body = {'success': false, 'error': 'Not signed in'};
        await container.read(authProvider.notifier).reverify();

        final state = container.read(authProvider);
        expect(state.status, AuthStatus.signedOut);
        expect(state.offline, isFalse);
        expect(store.value, isNull);
      },
    );

    test('still unreachable: stays signed in, unverified', () async {
      final store = InMemorySessionStore('good-cookie');
      final adapter = SwitchableAdapter()
        ..failure = const SocketException('offline');
      final container = containerWith(store: store, adapter: adapter);
      await restore(container);

      await container.read(authProvider.notifier).reverify();

      final state = container.read(authProvider);
      expect(state.status, AuthStatus.signedIn);
      expect(state.offline, isTrue);
      expect(store.value, 'good-cookie');
    });

    test('a verified session never re-asks', () async {
      final store = InMemorySessionStore('good-cookie');
      final adapter = SwitchableAdapter()
        ..body = {'success': true, 'user': _user, 'token': 't'};
      final container = containerWith(store: store, adapter: adapter);
      await restore(container);

      await container.read(authProvider.notifier).reverify();

      expect(adapter.requests.length, 1);
    });
  });

  test('an empty store signs out without calling /me', () async {
    final store = InMemorySessionStore();
    final adapter = StubAdapter();
    final container = containerWith(store: store, adapter: adapter);

    final state = await restore(container);

    expect(state.status, AuthStatus.signedOut);
    expect(
      adapter.requests,
      isEmpty,
      reason: 'nothing to verify — no round-trip',
    );
  });

  test('persistSession stores the jar session cookie', () async {
    final store = InMemorySessionStore();
    final container = containerWith(store: store, adapter: StubAdapter());
    await restore(container);

    final uri = Uri.parse(AppConfig.baseUrl);
    await container.read(cookieJarProvider).saveFromResponse(uri, [
      Cookie('_hamaca_key', 'fresh-from-sign-in')
        ..domain = uri.host
        ..path = '/',
    ]);

    await container.read(authProvider.notifier).persistSession();

    expect(store.value, 'fresh-from-sign-in');
  });

  test('signing out clears the persisted cookie', () async {
    final store = InMemorySessionStore('cookie-value');
    final adapter = StubAdapter(body: {'success': true, 'user': _user});
    final container = containerWith(store: store, adapter: adapter);
    await restore(container);

    await container.read(authProvider.notifier).signOut();

    expect(store.value, isNull);
    expect(container.read(authProvider).status, AuthStatus.signedOut);
  });

  test('signing out forgets the last-viewed board (RLY-95)', () async {
    final store = InMemorySessionStore('cookie-value');
    final boardPrefs = InMemoryBoardPrefs('marketing-site');
    final adapter = StubAdapter(body: {'success': true, 'user': _user});
    final container = containerWith(
      store: store,
      adapter: adapter,
      boardPrefs: boardPrefs,
    );
    await restore(container);

    await container.read(authProvider.notifier).signOut();

    expect(boardPrefs.slug, isNull);
    expect(container.read(authProvider).status, AuthStatus.signedOut);
  });

  test('signing out also resets the in-memory current board (RE376)', () async {
    final store = InMemorySessionStore('cookie-value');
    final boardPrefs = InMemoryBoardPrefs('marketing-site');
    final adapter = StubAdapter(body: {'success': true, 'user': _user});
    final container = containerWith(
      store: store,
      adapter: adapter,
      boardPrefs: boardPrefs,
    );
    await restore(container);
    await container.read(currentBoardProvider.notifier).ready;
    expect(container.read(currentBoardProvider).slug, 'marketing-site');

    await container.read(authProvider.notifier).signOut();
    await container.read(currentBoardProvider.notifier).ready;

    expect(container.read(currentBoardProvider).needsChoice, isTrue);
  });

  group('signOutDeletedAccount (RE509)', () {
    test(
      'clears the session like signOut, but never unregisters push',
      () async {
        final store = InMemorySessionStore('cookie-value');
        final boardPrefs = InMemoryBoardPrefs('marketing-site');
        final adapter = StubAdapter(body: {'success': true, 'user': _user});
        final container = containerWith(
          store: store,
          adapter: adapter,
          boardPrefs: boardPrefs,
          pushPlatform: FakePushPlatform(tokenToReturn: 'apns-1'),
        );
        await restore(container);
        await container.read(currentBoardProvider.notifier).ready;
        expect(await container.read(pushServiceProvider).enable(), isTrue);
        adapter.requests.clear();

        await container.read(authProvider.notifier).signOutDeletedAccount();
        await container.read(currentBoardProvider.notifier).ready;

        expect(
          adapter.requests,
          isEmpty,
          reason:
              'the server already deleted the device tokens and the session; '
              'DELETE /api/all/devices/:token would only 401',
        );
        expect(store.value, isNull);
        expect(boardPrefs.slug, isNull);
        expect(container.read(authProvider).status, AuthStatus.signedOut);
        expect(container.read(currentBoardProvider).needsChoice, isTrue);
      },
    );
  });

  group('the last place (RE452)', () {
    const place = LastPlace(tab: AppTab.board, cardRef: 'RE1');

    test('signing out forgets it, launch place included', () async {
      final lastPlace = InMemoryLastPlaceStore(place);
      final container = containerWith(
        store: InMemorySessionStore('cookie-value'),
        adapter: StubAdapter(body: {'success': true, 'user': _user}),
        lastPlace: lastPlace,
      );
      await restore(container);

      await container.read(authProvider.notifier).signOut();

      expect(lastPlace.place, isNull);
      expect(
        container.read(lastPlaceProvider.notifier).takeLaunchPlace(),
        isNull,
      );
    });

    test('a stored cookie that /me rejects forgets it too', () async {
      final lastPlace = InMemoryLastPlaceStore(place);
      final container = containerWith(
        store: InMemorySessionStore('stale-cookie'),
        adapter: StubAdapter(
          statusCode: 401,
          body: {'success': false, 'error': 'Not signed in'},
        ),
        lastPlace: lastPlace,
      );

      final state = await restore(container);

      expect(state.status, AuthStatus.signedOut);
      expect(lastPlace.place, isNull);
      expect(
        container.read(lastPlaceProvider.notifier).takeLaunchPlace(),
        isNull,
      );
    });
  });

  group('every board\'s remembered stage (RE534)', () {
    InMemoryBoardStageStore twoBoards() => InMemoryBoardStageStore({
      'relay': (stageId: 20, stageName: 'Spec'),
      'mkt': (stageId: 7, stageName: 'Doing'),
    });

    test('25 · signing out clears every board\'s stage', () async {
      final stages = twoBoards();
      final container = containerWith(
        store: InMemorySessionStore('cookie-value'),
        adapter: StubAdapter(body: {'success': true, 'user': _user}),
        stages: stages,
      );
      await restore(container);
      await container.read(boardStageMemoryProvider.notifier).ready;

      await container.read(authProvider.notifier).signOut();

      expect(stages.stages, isEmpty);
      expect(container.read(boardStageMemoryProvider).stages, isEmpty);
    });

    test('25 · a stored cookie that /me rejects clears them too', () async {
      final stages = twoBoards();
      final container = containerWith(
        store: InMemorySessionStore('stale-cookie'),
        adapter: StubAdapter(
          statusCode: 401,
          body: {'success': false, 'error': 'Not signed in'},
        ),
        stages: stages,
      );

      final state = await restore(container);

      expect(state.status, AuthStatus.signedOut);
      expect(stages.stages, isEmpty);
      expect(container.read(boardStageMemoryProvider).stages, isEmpty);
    });
  });
}
