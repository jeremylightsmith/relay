// RE534: the card screen around its page's load — a grey outline under a native
// ‹ Back while it loads, one swap when the page says it is ready, and a
// can't-load screen. The real webview can't build under `flutter test`, so a
// stub body stands in and the test drives the load controller.
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:relay_mobile/api/api_client.dart';
import 'package:relay_mobile/app/embedded_load_failure.dart';
import 'package:relay_mobile/app/embedded_page_host.dart';
import 'package:relay_mobile/app/theme.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';
import 'package:relay_mobile/features/board/board_prefs.dart';
import 'package:relay_mobile/features/card/card_screen.dart';
import 'package:relay_mobile/features/decisions/decision_api.dart';
import 'package:relay_mobile/features/needs_you/feed_repository.dart';

import 'review_queue_test.dart' show FakeDecisionApi, FakeFeedRepository;
import 'support/fake_auth.dart';
import 'support/fake_embedded_page.dart';
import 'support/stub_adapter.dart';

const _bar = Key('card_loading_bar');
const _back = Key('card_loading_back');
const _ref = Key('card_loading_ref');
const _skeleton = Key('card_skeleton');
const _failure = Key('embedded_load_failure');
const _title = Key('embedded_load_failure_title');
const _message = Key('embedded_load_failure_message');
const _retry = Key('embedded_load_retry');
const _approve = Key('card_approve');
const _reject = Key('card_reject');
const _prChip = Key('card_pr_chip');
const _stubBody = Key('stub_card_body');
const _parent = Key('parent_stub');

const _offline = EmbeddedPageLoad.failed(EmbeddedPageFailure.offline);
const _server = EmbeddedPageLoad.failed(EmbeddedPageFailure.server);
const _gone = EmbeddedPageLoad.failed(EmbeddedPageFailure.gone);

/// One pumped card screen, with every load controller its State asked for.
class _Harness {
  _Harness({
    required this.router,
    required this.auth,
    required this.controllers,
  });

  final GoRouter router;
  final FakeAuthController auth;
  final List<EmbeddedPageLoadController> controllers;

  EmbeddedPageLoadController get load => controllers.last;
}

/// Pushes RE440's card, in review, over a parent route. [initial] is where its
/// page's load stands; null leaves out the factory, as the app does.
Future<_Harness> _pumpCard(
  WidgetTester tester, {
  EmbeddedPageLoad? initial = const EmbeddedPageLoad.loading(),
  String? backLabel = 'Board',
  ThemeData? theme,
  FakeNetworkStatus? network,
  AuthState auth = const AuthState(
    status: AuthStatus.signedIn,
    token: 'relayu_t',
  ),
}) async {
  final controllers = <EmbeddedPageLoadController>[];
  final fakeAuth = FakeAuthController(auth);
  EmbeddedPageLoadController newLoad() {
    final load = EmbeddedPageLoadController(
      network: network ?? FakeNetworkStatus(),
      initial: initial!,
    );
    controllers.add(load);
    return load;
  }

  final dio = Dio(
    BaseOptions(
      baseUrl: 'http://localhost:4003',
      validateStatus: (s) => s != null && s < 500,
    ),
  );
  final client = ApiClient(tokenReader: () => 'relayu_t', dio: dio);
  client.dio.httpClientAdapter = StubAdapter(
    body: {
      'data': {
        'ref': 'RE440',
        'pr_url': 'https://github.com/acme/relay/pull/42',
      },
    },
  );

  final router = GoRouter(
    initialLocation: '/board',
    routes: [
      GoRoute(
        path: '/board',
        builder: (c, s) => const Scaffold(body: Text('parent', key: _parent)),
      ),
      GoRoute(
        path: '/cards/:ref',
        builder: (c, s) => CardScreen(
          cardRef: s.pathParameters['ref']!,
          boardSlug: 'relay',
          kind: 'in_review',
          backLabel: backLabel,
          bodyBuilder: (_) =>
              const SizedBox.expand(child: Text('card body', key: _stubBody)),
          pageLoadFactory: initial == null ? null : newLoad,
        ),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(client),
        decisionApiProvider.overrideWithValue(FakeDecisionApi()),
        boardPrefsProvider.overrideWithValue(InMemoryBoardPrefs()),
        feedRepositoryProvider.overrideWithValue(FakeFeedRepository()),
        authProvider.overrideWith(() => fakeAuth),
      ],
      child: MaterialApp.router(
        theme: theme ?? RelayTheme.light,
        routerConfig: router,
      ),
    ),
  );
  router.push('/cards/RE440');
  // Settles: nothing in the load states may animate for ever.
  await tester.pumpAndSettle();
  return _Harness(router: router, auth: fakeAuth, controllers: controllers);
}

Finder _in(Key ancestor, Finder matching) =>
    find.descendant(of: find.byKey(ancestor), matching: matching);

String? _text(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).data;

VoidCallback? _onPressed(WidgetTester tester, Key key) =>
    tester.widget<ButtonStyleButton>(find.byKey(key)).onPressed;

/// The opaque cover over the page.
Finder get _cover =>
    find.ancestor(of: find.byKey(_bar), matching: find.byType(Material)).first;

/// Whether taps reach the page.
bool _bodyIgnoresTaps(WidgetTester tester) => tester
    .widget<IgnorePointer>(
      find
          .ancestor(
            of: find.byKey(_stubBody),
            matching: find.byType(IgnorePointer),
          )
          .first,
    )
    .ignoring;

/// Sends the app to the background and brings it back, through every state the
/// engine reports on the way.
Future<void> _backgroundAndResume(WidgetTester tester) async {
  for (final state in const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
  }
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('13 · loading shows the outline under a native ‹ Back and the '
      'ref, with Approve and Reject waiting', (tester) async {
    await _pumpCard(tester);

    expect(_in(_bar, find.byKey(_back)), findsOneWidget);
    expect(_in(_back, find.text('Board')), findsOneWidget);
    expect(_text(tester, _ref), 'RE440');
    expect(find.byKey(_skeleton), findsOneWidget);
    expect(find.byKey(_failure), findsNothing);
    expect(_onPressed(tester, _approve), isNull);
    expect(_onPressed(tester, _reject), isNull);
  });

  testWidgets('13 · the PR chip waits too', (tester) async {
    await _pumpCard(tester);

    final chip = _in(_prChip, find.byType(InkWell));
    expect(tester.widget<InkWell>(chip).onTap, isNull);
  });

  testWidgets('13 · the page under the cover is painted at its final size, so '
      'it runs while it waits and never resizes', (tester) async {
    final card = await _pumpCard(tester);
    final loadingRect = tester.getRect(find.byKey(_stubBody));

    // Unpainted (`Opacity(0)`, `Offstage`), iOS takes the webview off screen:
    // the page goes `hidden`, 0 px wide, and its animation frames — which
    // `relayPageReady` waits for — never run.
    expect(
      find.ancestor(
        of: find.byKey(_stubBody),
        matching: find.byWidgetPredicate(
          (w) =>
              (w is Opacity && w.opacity == 0) || (w is Offstage && w.offstage),
        ),
      ),
      findsNothing,
    );
    expect(
      tester.getRect(_cover),
      tester.getRect(find.byType(EmbeddedPageHost)),
    );
    expect(tester.widget<Material>(_cover).color!.a, 1);
    expect(_bodyIgnoresTaps(tester), isTrue);

    card.load.markReady();
    await tester.pump();
    expect(tester.getRect(find.byKey(_stubBody)), loadingRect);
  });

  testWidgets('14 · ready swaps the outline for the page in one frame', (
    tester,
  ) async {
    final card = await _pumpCard(tester);

    card.load.markReady();
    await tester.pump();

    expect(find.byKey(_bar), findsNothing);
    expect(find.byKey(_skeleton), findsNothing);
    expect(find.byKey(_stubBody).hitTestable(), findsOneWidget);
    expect(_bodyIgnoresTaps(tester), isFalse);
    expect(_onPressed(tester, _approve), isNotNull);
    expect(_onPressed(tester, _reject), isNotNull);
    final chip = _in(_prChip, find.byType(InkWell));
    expect(tester.widget<InkWell>(chip).onTap, isNotNull);
  });

  testWidgets('15 · the native ‹ Back pops while the page loads', (
    tester,
  ) async {
    await _pumpCard(tester);

    await tester.tap(find.byKey(_back));
    await tester.pumpAndSettle();

    expect(find.byKey(_parent), findsOneWidget);
    expect(find.byType(CardScreen), findsNothing);
  });

  testWidgets('16 · offline says so, with Retry and Back and no decisions', (
    tester,
  ) async {
    final card = await _pumpCard(tester);

    card.load.onMainFrameError(WebResourceErrorType.NOT_CONNECTED_TO_INTERNET);
    await tester.pump();

    expect(card.load.value, _offline);
    expect(_text(tester, _title), "Couldn't load RE440");
    expect(
      _text(tester, _message),
      "You're offline. This will load by itself when you're connected again.",
    );
    expect(_in(_retry, find.text('Retry')), findsOneWidget);
    expect(find.byKey(_skeleton), findsNothing);
    expect(find.byKey(_approve), findsNothing);
    expect(find.byKey(_reject), findsNothing);
    expect(find.byKey(_prChip), findsNothing);

    await tester.tap(find.byKey(_back));
    await tester.pumpAndSettle();
    expect(find.byKey(_parent), findsOneWidget);
  });

  testWidgets('17 · a silent server says so, and Retry loads again', (
    tester,
  ) async {
    final card = await _pumpCard(tester);
    card.load.onMainFrameHttpStatus(502);
    await tester.pump();
    expect(card.load.value, _server);
    expect(
      _text(tester, _message),
      "Hamaca isn't responding. Try again in a moment.",
    );

    await tester.tap(find.byKey(_retry));
    await tester.pumpAndSettle();

    expect(card.load.value, const EmbeddedPageLoad.loading());
    expect(find.byKey(_skeleton), findsOneWidget);
    expect(find.byKey(_failure), findsNothing);
    // The PR link is asked for again too: offline, the first ask failed.
    expect(find.byKey(_prChip), findsOneWidget);
  });

  testWidgets('a deleted or inaccessible card says so at once, with Back and '
      'no Retry or decisions', (tester) async {
    final card = await _pumpCard(tester);

    CardScreen.onHttpError(card.load, mainFrame: true, status: 404);
    await tester.pump();

    expect(card.load.value, _gone);
    expect(_text(tester, _title), "Couldn't load RE440");
    expect(
      _text(tester, _message),
      'This card was deleted, or you no longer have access to it.',
    );
    expect(find.byKey(_retry), findsNothing);
    expect(find.byKey(_skeleton), findsNothing);
    expect(find.byKey(_approve), findsNothing);
    expect(find.byKey(_reject), findsNothing);
    expect(find.byKey(_prChip), findsNothing);

    await tester.tap(find.byKey(_back));
    await tester.pumpAndSettle();
    expect(find.byKey(_parent), findsOneWidget);
  });

  group("the card page's HTTP error", () {
    for (final (mainFrame, status, expected) in [
      (true, 400, _gone),
      (true, 403, _gone),
      (true, 499, _gone),
      (true, 500, _server),
      (true, 399, const EmbeddedPageLoad.loading()),
      (false, 404, const EmbeddedPageLoad.loading()),
      (false, 502, const EmbeddedPageLoad.loading()),
    ]) {
      test('$status (main frame: $mainFrame) gives $expected', () {
        final load = EmbeddedPageLoadController(network: FakeNetworkStatus());
        addTearDown(load.dispose);

        CardScreen.onHttpError(load, mainFrame: mainFrame, status: status);

        expect(load.value, expected);
      });
    }
  });

  group('a session launched offline (RE532) is re-verified', () {
    const unverified = AuthState(status: AuthStatus.signedIn, offline: true);

    testWidgets('by a Retry tap, once', (tester) async {
      final card = await _pumpCard(tester, auth: unverified);
      card.load.onMainFrameHttpStatus(502);
      await tester.pump();
      final before = card.auth.reverifyCalls;

      await tester.tap(find.byKey(_retry));
      await tester.pumpAndSettle();

      expect(card.auth.reverifyCalls, before + 1);
    });

    testWidgets('by the retry when the connection returns, once', (
      tester,
    ) async {
      final network = FakeNetworkStatus();
      final card = await _pumpCard(tester, auth: unverified, network: network);
      card.load.onMainFrameError(
        WebResourceErrorType.NOT_CONNECTED_TO_INTERNET,
      );
      await tester.pump();
      final before = card.auth.reverifyCalls;

      network.emit(true);
      await tester.pumpAndSettle();

      expect(card.load.value, const EmbeddedPageLoad.loading());
      expect(card.auth.reverifyCalls, before + 1);
    });

    testWidgets('but not by a reload of a killed page', (tester) async {
      final card = await _pumpCard(tester, auth: unverified);
      card.load.markReady();
      await tester.pump();
      final before = card.auth.reverifyCalls;

      card.load.onProcessTerminated();
      await tester.pump();

      expect(card.auth.reverifyCalls, before);
    });
  });

  for (final label in [null, '', '  ']) {
    testWidgets('18 · with back label "$label" the control reads Back', (
      tester,
    ) async {
      await _pumpCard(tester, backLabel: label);

      expect(_in(_back, find.text('Back')), findsOneWidget);
    });
  }

  for (final (name, theme) in [
    ('light', RelayTheme.light),
    ('dark', RelayTheme.dark),
  ]) {
    testWidgets('19 · the outline follows the $name theme', (tester) async {
      await _pumpCard(tester, theme: theme);

      expect(
        tester.widget<Material>(_cover).color,
        theme.colorScheme.surfaceBright,
      );
      final bar = tester.widget<DecoratedBox>(
        _in(_skeleton, find.byType(DecoratedBox)).first,
      );
      expect(
        (bar.decoration as BoxDecoration).color,
        theme.colorScheme.surfaceContainerHighest,
      );
    });
  }

  testWidgets('20 · a stub body with no factory is ready from the start', (
    tester,
  ) async {
    await _pumpCard(tester, initial: null);

    expect(find.byKey(_bar), findsNothing);
    expect(find.byKey(_skeleton), findsNothing);
    expect(_onPressed(tester, _approve), isNotNull);
  });

  group('21 · coming back to the app', () {
    testWidgets('reloads a page iOS threw away, on the same card', (
      tester,
    ) async {
      final card = await _pumpCard(tester);
      final driver = FakePageDriver(probe: () async => 0);
      card.load
        ..attach(driver)
        ..markReady();
      await tester.pump();

      await _backgroundAndResume(tester);

      expect(find.byKey(_skeleton), findsOneWidget);
      expect(_text(tester, _ref), 'RE440');
      expect(driver.reloads, 1);
    });

    testWidgets('shows a page still in memory at once', (tester) async {
      final card = await _pumpCard(tester);
      final driver = FakePageDriver(probe: () async => 5);
      card.load
        ..attach(driver)
        ..markReady();
      await tester.pump();

      await _backgroundAndResume(tester);

      expect(driver.probes, 1);
      expect(find.byKey(_skeleton), findsNothing);
      expect(driver.reloads, 0);
    });
  });

  testWidgets('moving to another card starts its own load and drops the old '
      'one', (tester) async {
    final card = await _pumpCard(tester);
    card.load.markReady();
    await tester.pump();
    final state = tester.state(find.byType(CardScreen));

    // `replace` keeps the page key, so go_router reuses this State.
    card.router.replace('/cards/RE441');
    await tester.pumpAndSettle();

    expect(tester.state(find.byType(CardScreen)), same(state));
    expect(card.controllers, hasLength(2));
    expect(_text(tester, _ref), 'RE441');
    expect(find.byKey(_skeleton), findsOneWidget);
    expect(() => card.controllers.first.addListener(() {}), throwsFlutterError);

    card.load.markReady();
    await tester.pump();
    expect(find.byKey(_skeleton), findsNothing);
  });

  group('22 · the bridge', () {
    test('name matches the card drawer hook', () {
      // `flutter test` runs in flutter/, so the web side is one level up.
      final web = File(
        '../lib/hamaca_web/components/core_components.ex',
      ).readAsStringSync();

      expect(CardScreen.pageReadyHandler, 'relayPageReady');
      expect(web, contains('callHandler("${CardScreen.pageReadyHandler}")'));
    });

    test('a card reload remounts the webview, never reusing a dead one '
        '(RE517)', () async {
      final webView = _FakeWebView();
      var remounts = 0;
      final driver = CardPageDriver(webView, remount: () => remounts++);

      await driver.reload();
      expect(remounts, 1);
      expect(webView.scripts, isEmpty);

      expect(await driver.probeBody(), 2);
      expect(webView.scripts, [InAppWebViewPageDriver.probeScript]);
    });
  });

  group('matches the mockup', () {
    testWidgets('the loading bar', (tester) async {
      await _pumpCard(tester);
      final scheme = RelayTheme.light.colorScheme;

      expect(tester.getSize(find.byKey(_bar)).height, 44);
      final bar =
          tester
                  .widget<DecoratedBox>(
                    _in(_bar, find.byType(DecoratedBox)).first,
                  )
                  .decoration
              as BoxDecoration;
      expect(bar.color, scheme.surfaceBright);
      expect(
        (bar.border! as Border).bottom,
        BorderSide(color: scheme.surfaceContainerHighest),
      );

      final chevron = tester.widget<Icon>(_in(_back, find.byType(Icon)));
      expect(chevron.icon, Icons.chevron_left);
      expect(chevron.size, 22);
      expect(chevron.color, scheme.primary);
      final label = tester.widget<Text>(_in(_back, find.text('Board'))).style!;
      expect(label.fontSize, 17);
      expect(label.color, scheme.primary);

      final ref = tester.widget<Text>(find.byKey(_ref));
      expect(ref.style!.fontSize, 17);
      expect(ref.style!.fontWeight, FontWeight.w600);
      expect(ref.style!.color, scheme.onSurface);
      final width = tester.getSize(find.byKey(_bar)).width;
      expect(tester.getRect(find.byKey(_ref)).center.dx, width / 2);
      expect(
        find.ancestor(
          of: find.byKey(_ref),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Padding &&
                w.padding == const EdgeInsets.symmetric(horizontal: 96),
          ),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the outline bars', (tester) async {
      await _pumpCard(tester);
      final origin = tester.getTopLeft(find.byKey(_skeleton));
      final width = tester.getSize(find.byKey(_skeleton)).width;

      final bars = _in(_skeleton, find.byType(DecoratedBox));
      final rects = [
        for (var i = 0; i < bars.evaluate().length; i++)
          tester.getRect(bars.at(i)).shift(-origin),
      ];
      final body = width - 40;
      expect(rects, [
        const Rect.fromLTWH(20, 20, 80, 32),
        Rect.fromLTWH(20, 64, body, 20),
        Rect.fromLTWH(20, 92, body / 2, 20),
        Rect.fromLTWH(16, 128, width - 32, 40),
        const Rect.fromLTWH(20, 188, 112, 12),
        Rect.fromLTWH(20, 212, body, 16),
        Rect.fromLTWH(20, 240, body * 0.75, 16),
        Rect.fromLTWH(20, 276, body, 16),
        Rect.fromLTWH(20, 304, body * 0.92, 16),
        Rect.fromLTWH(20, 332, body * 0.66, 16),
      ]);

      BorderRadiusGeometry? radius(int i) =>
          (tester.widget<DecoratedBox>(bars.at(i)).decoration as BoxDecoration)
              .borderRadius;
      expect(radius(0), BorderRadius.circular(8));
      expect(radius(3), BorderRadius.circular(12));
    });

    testWidgets('the can\'t-load screen', (tester) async {
      final card = await _pumpCard(tester);
      card.load.onMainFrameHttpStatus(500);
      await tester.pump();
      final scheme = RelayTheme.light.colorScheme;

      final icon = _in(_failure, find.byType(Icon));
      expect(tester.widget<Icon>(icon).icon, Icons.error_outline);
      expect(tester.widget<Icon>(icon).size, 44);
      expect(tester.widget<Icon>(icon).color, scheme.onSurfaceVariant);

      final title = tester.widget<Text>(find.byKey(_title)).style!;
      expect(title.fontSize, 20);
      expect(title.fontWeight, FontWeight.w600);
      final message = tester.widget<Text>(find.byKey(_message)).style!;
      expect(message.fontSize, 15);
      expect(message.height, 1.625);
      expect(message.color, scheme.onSurfaceVariant);

      final retry = tester.widget<FilledButton>(find.byKey(_retry));
      expect(retry.style!.backgroundColor!.resolve({}), scheme.primary);
      expect(
        retry.style!.shape!.resolve({}),
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      );
      final label = tester
          .renderObject<RenderParagraph>(_in(_retry, find.text('Retry')))
          .text
          .style!;
      expect(label.fontSize, 17);
      expect(label.fontWeight, FontWeight.w600);

      final retryRect = tester.getRect(find.byKey(_retry));
      final titleRect = tester.getRect(find.byKey(_title));
      final messageRect = tester.getRect(find.byKey(_message));
      expect(retryRect.size, const Size(160, 50));
      expect(titleRect.top - tester.getRect(icon).bottom, 16);
      expect(messageRect.top - titleRect.bottom, 8);
      expect(retryRect.top - messageRect.bottom, 24);
    });

    testWidgets('the offline icon', (tester) async {
      final card = await _pumpCard(tester);
      card.load.onMainFrameError(
        WebResourceErrorType.NOT_CONNECTED_TO_INTERNET,
      );
      await tester.pump();

      expect(_in(_failure, find.byIcon(Icons.wifi_off)), findsOneWidget);
    });

    test('the failure titles', () {
      expect(EmbeddedLoadFailure.cardTitle('RE440'), "Couldn't load RE440");
      expect(EmbeddedLoadFailure.boardTitle, "Couldn't load this board");
    });
  });
}

/// The one [InAppWebViewController] call the card's driver makes.
class _FakeWebView extends Fake implements InAppWebViewController {
  final scripts = <String>[];

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    scripts.add(source);
    return 2;
  }
}
