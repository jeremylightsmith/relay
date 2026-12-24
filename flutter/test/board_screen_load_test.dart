// RE534: the board tab around its page's load — a grey outline of one stage under
// the board's name while it loads, one swap when the pager says the board is on
// its stage, and a can't-load screen. The real webview can't build under
// `flutter test`, so a stub body stands in and the test drives the load
// controller.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:relay_mobile/api/api_client.dart';
import 'package:relay_mobile/app/embedded_page_host.dart';
import 'package:relay_mobile/app/theme.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';
import 'package:relay_mobile/features/board/board_prefs.dart';
import 'package:relay_mobile/features/board/board_screen.dart';
import 'package:relay_mobile/features/board/board_stage_memory.dart';
import 'package:relay_mobile/features/board/last_place.dart';
import 'package:relay_mobile/features/boards/board_switcher.dart';
import 'package:relay_mobile/features/boards/boards_repository.dart';
import 'package:relay_mobile/features/boards/current_board.dart';
import 'package:relay_mobile/features/needs_you/feed_repository.dart';
import 'package:relay_mobile/widgets/main_scaffold.dart';

import 'needs_you_screen_test.dart' show FakeFeedRepository;
import 'support/fake_auth.dart';
import 'support/fake_boards.dart';
import 'support/fake_embedded_page.dart';

const _header = Key('board_loading_header');
const _name = Key('board_switcher_name');
const _caret = Key('board_switcher_caret');
const _switcher = Key('board_switcher_button');
const _skeleton = Key('board_skeleton');
const _failure = Key('embedded_load_failure');
const _title = Key('embedded_load_failure_title');
const _message = Key('embedded_load_failure_message');
const _retry = Key('embedded_load_retry');
const _stubBody = Key('stub_board_body');

const _loading = EmbeddedPageLoad.loading();
const _offline = EmbeddedPageLoad.failed(EmbeddedPageFailure.offline);

/// One pumped Board tab, with every load controller its State asked for.
class _Harness {
  _Harness({
    required this.router,
    required this.auth,
    required this.controllers,
  });

  final GoRouter router;
  final AuthController auth;
  final List<EmbeddedPageLoadController> controllers;

  EmbeddedPageLoadController get load => controllers.last;
}

/// Opens [location] on the board `relay`, in the app's tab shell, with its page
/// loading. [factory] false leaves out the load factory, as the app does.
Future<_Harness> _pumpBoard(
  WidgetTester tester, {
  String location = '/board',
  bool factory = true,
  ThemeData? theme,
  AuthController? auth,
  Map<String, BoardStageEntry>? stages,
}) async {
  final controllers = <EmbeddedPageLoadController>[];
  final fakeAuth =
      auth ??
      FakeAuthController(
        const AuthState(status: AuthStatus.signedIn, token: 'relayu_t'),
      );
  EmbeddedPageLoadController newLoad() {
    final load = EmbeddedPageLoadController(network: FakeNetworkStatus());
    controllers.add(load);
    return load;
  }

  final router = GoRouter(
    initialLocation: '/needs-you',
    routes: [
      ShellRoute(
        builder: (c, s, child) => MainScaffold(child: child),
        routes: [
          GoRoute(path: '/needs-you', builder: (c, s) => const Text('inbox')),
          GoRoute(
            path: '/board',
            builder: (c, s) => BoardScreen(
              stageId: int.tryParse(s.uri.queryParameters['stage'] ?? ''),
              bodyBuilder: (_) => const SizedBox.expand(
                child: Text('board body', key: _stubBody),
              ),
              pageLoadFactory: factory ? newLoad : null,
            ),
          ),
        ],
      ),
      GoRoute(
        path: '/cards/:ref',
        builder: (c, s) => const Scaffold(body: Text('card')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        boardsRepositoryProvider.overrideWithValue(
          FakeBoardsRepository(
            boards: [
              makeBoard('relay', name: 'Relay'),
              makeBoard('mkt', name: 'Marketing'),
            ],
          ),
        ),
        boardPrefsProvider.overrideWithValue(InMemoryBoardPrefs('relay')),
        lastPlaceStoreProvider.overrideWithValue(InMemoryLastPlaceStore()),
        boardStageStoreProvider.overrideWithValue(
          InMemoryBoardStageStore(stages),
        ),
        feedRepositoryProvider.overrideWithValue(FakeFeedRepository()),
        authTokenProvider.overrideWithValue('relayu_test'),
        authProvider.overrideWith(() => fakeAuth),
      ],
      child: MaterialApp.router(
        theme: theme ?? RelayTheme.light,
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
  // The app's splash holds until the stages are read; this bare router doesn't.
  await _container(tester).read(boardStageMemoryProvider.notifier).ready;
  router.go(location);
  // Settles: nothing in the load states may animate for ever.
  await tester.pumpAndSettle();
  return _Harness(router: router, auth: fakeAuth, controllers: controllers);
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

BoardScreenState _state(WidgetTester tester) =>
    tester.state<BoardScreenState>(find.byType(BoardScreen));

Finder _in(Key ancestor, Finder matching) =>
    find.descendant(of: find.byKey(ancestor), matching: matching);

String? _text(WidgetTester tester, Key key) =>
    tester.widget<Text>(find.byKey(key)).data;

/// The opaque cover over the page.
Finder get _cover => find
    .ancestor(of: find.byKey(_header), matching: find.byType(Material))
    .first;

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

BoxDecoration _decoration(WidgetTester tester, Finder box) =>
    tester.widget<DecoratedBox>(box).decoration as BoxDecoration;

/// Opens a card over the board.
Future<void> _pushCard(WidgetTester tester, GoRouter router) async {
  unawaited(router.push('/cards/RE1'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('1 · loading shows the board name over a grey stage outline, '
      'with no Back', (tester) async {
    await _pumpBoard(tester);

    expect(_in(_header, find.byKey(_name)), findsOneWidget);
    expect(_text(tester, _name), 'Relay');
    expect(_in(_header, find.byKey(_caret)), findsOneWidget);
    expect(find.byKey(_skeleton), findsOneWidget);
    expect(find.byKey(_failure), findsNothing);
    expect(find.byIcon(Icons.chevron_left), findsNothing);
    expect(find.byKey(const Key('card_loading_back')), findsNothing);
  });

  testWidgets('1 · the page under the cover is painted at its final size, so '
      'the pager can scroll to its stage', (tester) async {
    final board = await _pumpBoard(tester);
    final loadingRect = tester.getRect(find.byKey(_stubBody));

    // Unpainted (`Opacity(0)`, `Offstage`), iOS takes the webview off screen,
    // 0 px wide, and `relayBoardReady` would never come.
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

    board.load.markReady();
    await tester.pump();
    expect(tester.getRect(find.byKey(_stubBody)), loadingRect);
  });

  testWidgets('2 · the board name opens the switcher while the page loads', (
    tester,
  ) async {
    await _pumpBoard(tester);

    await tester.tap(find.byKey(_switcher));
    await tester.pumpAndSettle();

    expect(find.byType(BoardSwitcherSheet), findsOneWidget);
  });

  testWidgets('3 · ready swaps the outline for the page in one frame', (
    tester,
  ) async {
    final board = await _pumpBoard(tester);

    board.load.markReady();
    await tester.pump();

    expect(find.byKey(_header), findsNothing);
    expect(find.byKey(_skeleton), findsNothing);
    expect(find.byKey(_stubBody).hitTestable(), findsOneWidget);
    expect(_bodyIgnoresTaps(tester), isFalse);
  });

  testWidgets('4 · offline says so under the board name, and Retry loads '
      'again', (tester) async {
    final board = await _pumpBoard(tester);

    board.load.onMainFrameError(WebResourceErrorType.NOT_CONNECTED_TO_INTERNET);
    await tester.pump();

    expect(board.load.value, _offline);
    expect(find.byKey(_header), findsOneWidget);
    expect(find.byKey(_skeleton), findsNothing);
    expect(find.byIcon(Icons.chevron_left), findsNothing);
    expect(_text(tester, _title), "Couldn't load this board");
    expect(
      _text(tester, _message),
      "You're offline. This will load by itself when you're connected again.",
    );

    await tester.tap(find.byKey(_retry));
    await tester.pumpAndSettle();

    expect(board.load.value, _loading);
    expect(find.byKey(_skeleton), findsOneWidget);
    expect(find.byKey(_failure), findsNothing);
  });

  testWidgets('5 · the tab bar works while the page loads', (tester) async {
    final board = await _pumpBoard(tester);

    await tester.tap(find.byKey(const Key('nav_needs_you')));
    await tester.pumpAndSettle();

    expect(
      board.router.routerDelegate.currentConfiguration.uri.path,
      '/needs-you',
    );
  });

  testWidgets('6 · each board gets its own load, and the old one is dropped', (
    tester,
  ) async {
    final board = await _pumpBoard(tester);
    board.load.markReady();
    await tester.pump();

    await _container(
      tester,
    ).read(currentBoardProvider.notifier).switchTo('mkt');
    await tester.pumpAndSettle();

    expect(board.controllers, hasLength(2));
    expect(find.byKey(_skeleton), findsOneWidget);
    expect(_text(tester, _name), 'Marketing');
    expect(
      () => board.controllers.first.addListener(() {}),
      throwsFlutterError,
    );

    board.load.markReady();
    await tester.pump();
    expect(find.byKey(_skeleton), findsNothing);
  });

  testWidgets('6 · leaving the tab drops its load', (tester) async {
    final board = await _pumpBoard(tester);

    board.router.go('/needs-you');
    await tester.pumpAndSettle();

    expect(() => board.load.addListener(() {}), throwsFlutterError);
  });

  testWidgets('7 · a stub body with no factory is ready from the start', (
    tester,
  ) async {
    await _pumpBoard(tester, factory: false);

    expect(find.byKey(_header), findsNothing);
    expect(find.byKey(_skeleton), findsNothing);
    expect(find.byKey(_stubBody).hitTestable(), findsOneWidget);
  });

  for (final (name, theme) in [
    ('light', RelayTheme.light),
    ('dark', RelayTheme.dark),
  ]) {
    testWidgets('8 · the outline follows the $name theme', (tester) async {
      await _pumpBoard(tester, theme: theme);
      final scheme = theme.colorScheme;
      final boxes = _in(_skeleton, find.byType(DecoratedBox));

      expect(tester.widget<Material>(_cover).color, scheme.surfaceBright);
      expect(
        _decoration(tester, boxes.at(0)).color,
        scheme.surfaceContainerHighest,
      );
      expect(
        (_decoration(tester, _cardRows.first).border! as Border).top.color,
        scheme.surfaceContainerHighest,
      );
    });
  }

  group('a board that failed to load (RE532)', () {
    testWidgets('under a card loads again when revealed, not before', (
      tester,
    ) async {
      final board = await _pumpBoard(tester);
      final driver = FakePageDriver();
      board.load.attach(driver);
      await _pushCard(tester, board.router);

      board.load.onMainFrameHttpStatus(502);
      await tester.pumpAndSettle();
      expect(driver.reloads, 0, reason: 'not while a card covers it');

      board.router.pop();
      await tester.pumpAndSettle();

      expect(driver.reloads, 1);
      expect(board.load.value, _loading);
      expect(_state(tester).shownStages, isEmpty);
    });

    testWidgets('re-verifies an offline session on Retry, once', (
      tester,
    ) async {
      final auth = FakeAuthController(
        const AuthState(status: AuthStatus.signedIn, offline: true),
      );
      final board = await _pumpBoard(tester, auth: auth);
      board.load.onMainFrameHttpStatus(502);
      await tester.pump();
      final before = auth.reverifyCalls;

      await tester.tap(find.byKey(_retry));
      await tester.pumpAndSettle();

      expect(auth.reverifyCalls, before + 1);
    });

    testWidgets('loads again when an offline session re-verifies', (
      tester,
    ) async {
      final auth = ScriptedAuthController();
      final board = await _pumpBoard(tester, auth: auth);
      final driver = FakePageDriver();
      board.load.attach(driver);
      auth.resolve(const AuthState(status: AuthStatus.signedIn, offline: true));
      await tester.pump();
      board.load.onMainFrameHttpStatus(502);
      await tester.pump();
      expect(driver.reloads, 0);

      auth.resolve(const AuthState(status: AuthStatus.signedIn));
      await tester.pump();

      expect(driver.reloads, 1);
      expect(board.load.value, _loading);
    });
  });

  testWidgets('a healthy board is not reloaded when revealed (RE532)', (
    tester,
  ) async {
    final board = await _pumpBoard(tester);
    final driver = FakePageDriver();
    board.load
      ..attach(driver)
      ..markReady();
    await _pushCard(tester, board.router);

    board.router.pop();
    await tester.pumpAndSettle();

    expect(driver.reloads, 0);
    expect(board.load.value, const EmbeddedPageLoad.ready());
  });

  group('a reload opens', () {
    String url(WidgetTester tester) => _state(tester).pageUrl('relay');
    void showStage(WidgetTester tester, int id, String name) => _state(
      tester,
    ).stageChanged({'board': 'relay', 'stage_id': id, 'stage_name': name});

    testWidgets('the latest stage, not the one the board first opened on', (
      tester,
    ) async {
      await _pumpBoard(
        tester,
        stages: {'relay': (stageId: 20, stageName: 'Spec')},
      );
      expect(url(tester), endsWith('/board/relay?embed=1&stage=20'));

      showStage(tester, 30, 'Code');

      expect(url(tester), endsWith('/board/relay?embed=1&stage=30'));
    });

    // A restored card's ‹ Board goes to that card's stage (RE452), also when
    // the board's first load failed under the card.
    testWidgets('an explicit ?stage= nobody has seen yet', (tester) async {
      await _pumpBoard(
        tester,
        location: '/board?stage=12',
        stages: {'relay': (stageId: 20, stageName: 'Spec')},
      );

      expect(url(tester), endsWith('/board/relay?embed=1&stage=12'));
    });
  });

  group('relayBoardReady', () {
    testWidgets('uncovers the board it names', (tester) async {
      final board = await _pumpBoard(tester);

      _state(tester).boardReady([
        {'board': 'relay', 'stage_id': 20},
      ]);
      await tester.pump();

      expect(board.load.value, const EmbeddedPageLoad.ready());
      expect(find.byKey(_skeleton), findsNothing);
    });

    testWidgets('from the board just switched away from is ignored', (
      tester,
    ) async {
      final board = await _pumpBoard(tester);

      _state(tester).boardReady([
        {'board': 'mkt', 'stage_id': 7},
      ]);

      expect(board.load.value, _loading);
    });

    testWidgets('with no board named still counts', (tester) async {
      for (final args in <List<dynamic>>[
        [],
        [
          {'board': null, 'stage_id': null},
        ],
      ]) {
        final board = await _pumpBoard(tester);
        _state(tester).boardReady(args);
        expect(
          board.load.value,
          const EmbeddedPageLoad.ready(),
          reason: '$args',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });
  });

  group('matches the mockup', () {
    testWidgets('the header', (tester) async {
      await _pumpBoard(tester);

      expect(
        find.ancestor(
          of: find.byKey(_switcher),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Padding &&
                w.padding == const EdgeInsets.fromLTRB(16, 12, 16, 4),
          ),
        ),
        findsOneWidget,
      );
      expect(tester.widget<Text>(find.byKey(_name)).style!.fontSize, 34);
      // The web header's 44 px row, so nothing moves when the page takes over.
      expect(tester.getSize(find.byKey(_header)).height, 60);
      expect(_in(_header, find.byType(Icon)), findsNothing);
    });

    testWidgets('the outline', (tester) async {
      // Wide enough that the chip strip isn't cut off at the edge.
      await _pumpBoard(tester);
      final origin = tester.getTopLeft(find.byKey(_skeleton));
      final width = tester.getSize(find.byKey(_skeleton)).width;
      final bars = _in(
        _skeleton,
        find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              (w.decoration as BoxDecoration).color != null,
        ),
      );
      final rects = [
        for (var i = 0; i < bars.evaluate().length; i++)
          tester.getRect(bars.at(i)).shift(-origin),
      ];

      // The chip strip, then the stage header.
      expect(rects.take(5), [
        const Rect.fromLTWH(16, 0, 96, 36),
        const Rect.fromLTWH(120, 0, 80, 36),
        const Rect.fromLTWH(208, 0, 80, 36),
        const Rect.fromLTWH(296, 0, 96, 36),
        Rect.fromLTWH(
          16,
          tester.getRect(_stageHeader).top - origin.dy + 18,
          96,
          20,
        ),
      ]);
      expect(
        _decoration(tester, bars.first).borderRadius,
        BorderRadius.circular(18),
      );
      expect(tester.getSize(_stageHeader), Size(width, 56));
      expect(
        (_decoration(tester, _stageHeader).border! as Border).bottom,
        BorderSide(color: RelayTheme.light.colorScheme.surfaceContainerHighest),
      );

      // Three card rows, 12 px in from the edges and 8 px apart.
      expect(_cardRows, findsNWidgets(3));
      expect(rects, hasLength(5 + 3 * 3));
      var top = tester.getRect(_stageHeader).bottom - origin.dy + 12;
      for (final (i, fraction) in [0.92, 0.75, 0.83].indexed) {
        final row = tester.getRect(_cardRows.at(i)).shift(-origin);
        expect(row.topLeft, Offset(12, top));
        expect(row.width, width - 24);
        expect(
          _decoration(tester, _cardRows.at(i)).borderRadius,
          BorderRadius.circular(12),
        );

        // Border 1 + padding 12.
        final inner = row.deflate(13);
        final [ref, pill, title] = rects.sublist(5 + i * 3, 8 + i * 3);
        expect(ref.size, const Size(56, 14));
        expect(ref.left, inner.left);
        expect(pill.size, const Size(36, 20));
        expect(pill.right, inner.right);
        expect(pill.top, inner.top);
        expect(ref.center.dy, pill.center.dy);
        expect(title.topLeft, Offset(inner.left, pill.bottom + 12));
        expect(title.height, 16);
        expect(title.width, moreOrLessEquals(inner.width * fraction));
        expect(title.bottom, inner.bottom);
        top = row.bottom + 8;
      }
    });

    testWidgets('and fits a narrow, short phone', (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(320, 300);
      addTearDown(tester.view.reset);

      await _pumpBoard(tester);

      expect(find.byKey(_skeleton), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

/// The outline's bordered card rows: the only fully bordered boxes in it.
Finder get _cardRows => _in(
  _skeleton,
  find.byWidgetPredicate(
    (w) =>
        w is DecoratedBox &&
        (w.decoration as BoxDecoration).border is Border &&
        ((w.decoration as BoxDecoration).border! as Border).isUniform,
  ),
);

/// The outline's stage-header row: a bottom border only.
Finder get _stageHeader => _in(
  _skeleton,
  find.byWidgetPredicate(
    (w) =>
        w is DecoratedBox &&
        (w.decoration as BoxDecoration).border is Border &&
        !((w.decoration as BoxDecoration).border! as Border).isUniform,
  ),
);
