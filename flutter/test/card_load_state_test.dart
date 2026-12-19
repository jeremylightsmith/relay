// RE532: the card screen never shows a blank page — `Opening REF…` while the
// main frame loads, `Couldn't open REF` (Retry / Back to board) when it fails.
// The real webview can't build under `flutter test`, so a stub body stands in
// and the load state is driven through an injected [CardLoadController].
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:relay_mobile/app/messenger.dart';
import 'package:relay_mobile/app/tabs.dart';
import 'package:relay_mobile/app/theme.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';
import 'package:relay_mobile/features/board/board_prefs.dart';
import 'package:relay_mobile/features/card/card_load_controller.dart';
import 'package:relay_mobile/features/card/card_nav_context.dart';
import 'package:relay_mobile/features/card/card_screen.dart';
import 'package:relay_mobile/features/decisions/decision_api.dart';
import 'package:relay_mobile/features/needs_you/feed_repository.dart';

import 'review_queue_test.dart' show FakeDecisionApi, FakeFeedRepository;
import 'support/fake_auth.dart';

const _loading = Key('card_loading');
const _error = Key('card_load_error');
const _retry = Key('card_load_retry');
const _back = Key('card_load_back');
const _header = Key('card_load_header');
const _stubBody = Key('stub_card_body');

GoRouter _router(CardLoadController? ctrl, {required String initial}) =>
    GoRouter(
      initialLocation: initial,
      routes: [
        GoRoute(
          path: '/board',
          builder: (c, s) =>
              const Scaffold(body: Text('board', key: Key('board_stub'))),
        ),
        GoRoute(
          path: '/needs-you',
          builder: (c, s) =>
              const Scaffold(body: Text('inbox', key: Key('inbox_stub'))),
        ),
        GoRoute(
          path: '/cards/:ref',
          builder: (c, s) => CardScreen(
            cardRef: s.pathParameters['ref']!,
            boardSlug: s.uri.queryParameters['board'] ?? '',
            kind: s.uri.queryParameters['kind'],
            backLabel: s.uri.queryParameters['back'],
            navContext: s.extra as CardNavContext?,
            bodyBuilder: (_) => const Text('card body', key: _stubBody),
            loadController: ctrl,
          ),
        ),
      ],
    );

/// Mounts a card screen at [at] — pushed over `/board`, or as the [root] route
/// (nothing to pop). `pump`, never `pumpAndSettle`: the spinner never settles.
Future<GoRouter> _pumpCard(
  WidgetTester tester, {
  CardLoadController? ctrl,
  FakeAuthController? auth,
  String at = '/cards/RE533?board=b&back=Board',
  bool root = false,
}) async {
  final container = ProviderContainer(
    overrides: [
      decisionApiProvider.overrideWithValue(FakeDecisionApi()),
      boardPrefsProvider.overrideWithValue(InMemoryBoardPrefs()),
      feedRepositoryProvider.overrideWithValue(FakeFeedRepository()),
      authProvider.overrideWith(
        () =>
            auth ??
            FakeAuthController(
              const AuthState(status: AuthStatus.signedIn, token: 'relayu_t'),
            ),
      ),
    ],
  );
  addTearDown(container.dispose);
  final router = _router(ctrl, initial: root ? at : AppTab.board.path);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: RelayTheme.light,
        scaffoldMessengerKey: container.read(scaffoldMessengerKeyProvider),
        routerConfig: router,
      ),
    ),
  );
  await tester.pump();
  if (!root) {
    router.push(at);
    await _settleRoute(tester);
  }
  return router;
}

/// Lets a route transition finish without waiting on the spinner.
Future<void> _settleRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Finder _inHeader(Finder matching) =>
    find.descendant(of: find.byKey(_header), matching: matching);

Finder _inError(Finder matching) =>
    find.descendant(of: find.byKey(_error), matching: matching);

/// The controllers a test made: disposed at the end of its body, because a
/// started one holds a timer and flutter_test fails a test whose timers are
/// still pending when its body ends (before any `addTearDown` runs).
final _controllers = <CardLoadController>[];

CardLoadController _track(CardLoadController ctrl) {
  _controllers.add(ctrl);
  return ctrl;
}

/// A controller that is already loading, as the real webview's mount leaves it.
CardLoadController _started() =>
    _track(CardLoadController(timeout: CardScreen.loadTimeout)..start());

/// A `testWidgets` that disposes the test's controllers when its body ends.
void _testLoad(String description, WidgetTesterCallback body) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      for (final ctrl in _controllers) {
        ctrl.dispose();
      }
      _controllers.clear();
    }
  });
}

void main() {
  test('the load timeout is 15 s, independent of the restore verify', () {
    expect(CardScreen.loadTimeout, const Duration(seconds: 15));
  });

  _testLoad('5 · loading shows the spinner, `Opening REF…` and the native '
      'header, with no error', (tester) async {
    await _pumpCard(tester, ctrl: _started());

    expect(find.byKey(_loading), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(_loading),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(find.text('Opening RE533\u2026'), findsOneWidget);
    expect(_inHeader(find.text('RE533')), findsOneWidget);
    expect(_inHeader(find.text('Board')), findsOneWidget);
    expect(find.byKey(_error), findsNothing);
  });

  _testLoad('5 · the header matches the mockup: 44 px, hairline, 17 px back '
      'label in primary, 17 px semibold ref', (tester) async {
    await _pumpCard(tester, ctrl: _started());
    final scheme = RelayTheme.light.colorScheme;

    expect(tester.getSize(find.byKey(_header)).height, 44);
    final decoration =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byKey(_header),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    expect((decoration.border! as Border).bottom.color, scheme.outlineVariant);

    final back = tester.widget<Text>(_inHeader(find.text('Board')));
    expect(back.style?.fontSize, 17);
    expect(back.style?.color, scheme.primary);
    final title = tester.widget<Text>(_inHeader(find.text('RE533')));
    expect(title.style?.fontSize, 17);
    expect(title.style?.fontWeight, FontWeight.w600);

    final spinner = tester.widget<CircularProgressIndicator>(
      find.byType(CircularProgressIndicator),
    );
    expect(spinner.color, scheme.primary);
    final opening = tester.widget<Text>(find.text('Opening RE533\u2026'));
    expect(opening.style?.fontSize, 14);
    expect(opening.style?.color, scheme.onSurface.withValues(alpha: 0.65));
  });

  _testLoad('5 · the header back control goes back like the web nav bar', (
    tester,
  ) async {
    await _pumpCard(tester, ctrl: _started());

    await tester.tap(_inHeader(find.text('Board')));
    await _settleRoute(tester);

    expect(find.byKey(const Key('board_stub')), findsOneWidget);
    expect(find.byType(CardScreen), findsNothing);
  });

  _testLoad('6 · a load-stop removes the spinner and header, showing the '
      'body', (tester) async {
    final ctrl = _started();
    await _pumpCard(tester, ctrl: ctrl);

    ctrl.loadStopped();
    await tester.pump();

    expect(find.byKey(_loading), findsNothing);
    expect(find.byKey(_header), findsNothing);
    expect(find.byKey(_stubBody), findsOneWidget);
  });

  _testLoad('7 · a main-frame error shows `Couldn\'t open REF` with Retry and '
      'Back to board', (tester) async {
    final ctrl = _started();
    await _pumpCard(tester, ctrl: ctrl);

    ctrl.mainFrameError();
    await tester.pump();

    expect(find.byKey(_error), findsOneWidget);
    expect(_inError(find.byIcon(Icons.warning_amber_rounded)), findsOneWidget);
    expect(_inError(find.text("Couldn't open RE533")), findsOneWidget);
    expect(
      _inError(find.text('Check your connection and try again.')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byKey(_retry), matching: find.text('Retry')),
      findsOneWidget,
    );
    expect(tester.widget(find.byKey(_retry)), isA<FilledButton>());
    expect(
      find.descendant(
        of: find.byKey(_back),
        matching: find.text('Back to board'),
      ),
      findsOneWidget,
    );
    expect(tester.widget(find.byKey(_back)), isA<TextButton>());
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(_loading), findsNothing);
    expect(find.byKey(_header), findsOneWidget);
  });

  _testLoad('7 · the error state matches the mockup: amber icon, 17 px '
      'semibold title, 65 % subline, opaque surface', (tester) async {
    final ctrl = _started();
    await _pumpCard(tester, ctrl: ctrl);
    ctrl.mainFrameError();
    await tester.pump();
    final scheme = RelayTheme.light.colorScheme;

    final icon = tester.widget<Icon>(find.byIcon(Icons.warning_amber_rounded));
    expect(icon.color, RelayTheme.relayBlocked);
    final title = tester.widget<Text>(find.text("Couldn't open RE533"));
    expect(title.style?.fontSize, 17);
    expect(title.style?.fontWeight, FontWeight.w600);
    final sub = tester.widget<Text>(
      find.text('Check your connection and try again.'),
    );
    expect(sub.style?.fontSize, 14);
    expect(sub.style?.color, scheme.onSurface.withValues(alpha: 0.65));
    expect(
      find.ancestor(
        of: find.byKey(_error),
        matching: find.byWidgetPredicate(
          (w) => w is ColoredBox && w.color == scheme.surface,
        ),
      ),
      findsWidgets,
    );
    // The two buttons sit 8 px apart.
    final gap =
        tester.getTopLeft(find.byKey(_back)).dx -
        tester.getTopRight(find.byKey(_retry)).dx;
    expect(gap, 8);
  });

  _testLoad('8 · Retry starts the load again and shows the spinner', (
    tester,
  ) async {
    final ctrl = _started();
    await _pumpCard(tester, ctrl: ctrl);
    ctrl.mainFrameError();
    await tester.pump();

    await tester.tap(find.byKey(_retry));
    await tester.pump();

    expect(ctrl.value, CardLoadPhase.loading);
    expect(find.byKey(_loading), findsOneWidget);
    expect(find.byKey(_error), findsNothing);
  });

  _testLoad('8 · Retry re-verifies a session the launch could not reach the '
      'server for (RE532)', (tester) async {
    final ctrl = _started();
    final auth = FakeAuthController(
      const AuthState(status: AuthStatus.signedIn, offline: true),
    );
    await _pumpCard(tester, ctrl: ctrl, auth: auth);
    ctrl.mainFrameError();
    await tester.pump();
    // The card's own tokenless /api/all fetches may already have asked.
    final before = auth.reverifyCalls;

    await tester.tap(find.byKey(_retry));
    await tester.pump();

    expect(auth.reverifyCalls, before + 1);
    expect(ctrl.value, CardLoadPhase.loading);
  });

  _testLoad('9 · Back to board pops to the board the card was pushed over', (
    tester,
  ) async {
    final ctrl = _started();
    await _pumpCard(tester, ctrl: ctrl);
    ctrl.mainFrameError();
    await tester.pump();

    await tester.tap(find.byKey(_back));
    await _settleRoute(tester);

    expect(find.byKey(const Key('board_stub')), findsOneWidget);
    expect(find.byType(CardScreen), findsNothing);
  });

  _testLoad('9 · Back to board from a root card goes to the Board tab', (
    tester,
  ) async {
    final ctrl = _started();
    final router = await _pumpCard(tester, ctrl: ctrl, root: true);
    ctrl.mainFrameError();
    await tester.pump();

    await tester.tap(find.byKey(_back));
    await _settleRoute(tester);

    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      AppTab.board.path,
    );
    expect(find.byKey(const Key('board_stub')), findsOneWidget);
  });

  _testLoad('10 · the review bar still renders while the page loads', (
    tester,
  ) async {
    await _pumpCard(
      tester,
      ctrl: _started(),
      at: '/cards/A?board=b&kind=in_review&back=Board',
    );

    expect(find.byKey(_loading), findsOneWidget);
    expect(find.byKey(const Key('card_approve')), findsOneWidget);
  });

  _testLoad('11 · a stub body with no injected controller never shows the '
      'load states', (tester) async {
    await _pumpCard(tester);

    for (var s = 0; s < 20; s++) {
      expect(find.byKey(_loading), findsNothing);
      expect(find.byKey(_error), findsNothing);
      expect(find.byKey(_header), findsNothing);
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.byKey(_loading), findsNothing);
    expect(find.byKey(_error), findsNothing);
    expect(find.byKey(_stubBody), findsOneWidget);
  });

  _testLoad('12 · replacing the route with another card restarts the load', (
    tester,
  ) async {
    final ctrl = _track(
      CardLoadController(
        timeout: CardScreen.loadTimeout,
        initial: CardLoadPhase.loaded,
      ),
    );
    final router = await _pumpCard(
      tester,
      ctrl: ctrl,
      at: '/cards/A?board=b&back=Board',
    );
    expect(find.byKey(_loading), findsNothing);
    final state = tester.state(find.byType(CardScreen));

    // `replace` keeps the page key, so go_router reuses this State.
    router.replace('/cards/B?board=b&back=Board');
    await _settleRoute(tester);

    expect(
      tester.state(find.byType(CardScreen)),
      same(state),
      reason: 'the didUpdateWidget path: the same State is reused',
    );
    expect(ctrl.value, CardLoadPhase.loading);
    expect(find.text('Opening B\u2026'), findsOneWidget);
  });

  group('which webview errors fail the load', () {
    test('a main-frame error fails it; a cancelled navigation does not', () {
      expect(
        CardScreen.failsLoad(
          isForMainFrame: true,
          type: WebResourceErrorType.CANNOT_CONNECT_TO_HOST,
        ),
        isTrue,
      );
      expect(
        CardScreen.failsLoad(
          isForMainFrame: true,
          type: WebResourceErrorType.CANCELLED,
        ),
        isFalse,
      );
      expect(
        CardScreen.failsLoad(
          isForMainFrame: false,
          type: WebResourceErrorType.TIMEOUT,
        ),
        isFalse,
      );
      expect(
        CardScreen.failsLoad(
          isForMainFrame: null,
          type: WebResourceErrorType.TIMEOUT,
        ),
        isFalse,
      );
    });

    test('a main-frame HTTP status ≥ 400 fails it', () {
      expect(
        CardScreen.httpFailsLoad(isForMainFrame: true, status: 500),
        isTrue,
      );
      expect(
        CardScreen.httpFailsLoad(isForMainFrame: true, status: 404),
        isTrue,
      );
      expect(
        CardScreen.httpFailsLoad(isForMainFrame: true, status: 302),
        isFalse,
      );
      expect(
        CardScreen.httpFailsLoad(isForMainFrame: false, status: 500),
        isFalse,
      );
      expect(
        CardScreen.httpFailsLoad(isForMainFrame: true, status: null),
        isFalse,
      );
    });
  });
}
