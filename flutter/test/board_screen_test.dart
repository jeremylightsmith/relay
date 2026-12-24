import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:relay_mobile/api/api_client.dart';
import 'package:relay_mobile/app/launch_restorer.dart';
import 'package:relay_mobile/app/messenger.dart';
import 'package:relay_mobile/app/router.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';
import 'package:relay_mobile/features/board/board_prefs.dart';
import 'package:relay_mobile/features/board/board_screen.dart';
import 'package:relay_mobile/features/board/board_stage_memory.dart';
import 'package:relay_mobile/features/board/last_place.dart';
import 'package:relay_mobile/features/boards/boards_repository.dart';
import 'package:relay_mobile/features/boards/current_board.dart';
import 'package:relay_mobile/features/card/card_screen.dart';
import 'package:relay_mobile/features/needs_you/feed_repository.dart';

import 'needs_you_screen_test.dart' show FakeFeedRepository;
import 'support/fake_auth.dart';
import 'support/fake_boards.dart';

void main() {
  group('boardUrl', () {
    test('is the current board, embedded', () {
      expect(
        BoardScreen.boardUrl(
          baseUrl: 'https://relay.example',
          slug: 'marketing-site',
        ),
        'https://relay.example/board/marketing-site?embed=1',
      );
    });

    test('appends the requested stage page (RE452)', () {
      expect(
        BoardScreen.boardUrl(
          baseUrl: 'https://r.test',
          slug: 'relay',
          stageId: 12,
        ),
        'https://r.test/board/relay?embed=1&stage=12',
      );
      expect(
        BoardScreen.boardUrl(
          baseUrl: 'https://r.test',
          slug: 'relay',
          stageId: null,
        ),
        'https://r.test/board/relay?embed=1',
      );
    });
  });

  test('the switcher bridge name matches the BoardPager hook (RE376)', () {
    // `flutter test` runs in flutter/, so the hook is one level up. This pins
    // the cross-language contract: rename one side and this fails.
    final js = File('../assets/js/hooks/board_pager.js').readAsStringSync();
    expect(js, contains('callHandler("${BoardScreen.openSwitcherHandler}"'));
  });

  test('the stage bridge names match the BoardPager hook (RE452)', () {
    expect(BoardScreen.stageChangedHandler, 'relayStageChanged');
    expect(BoardScreen.stageMissingHandler, 'relayStageMissing');
    final js = File('../assets/js/hooks/board_pager.js').readAsStringSync();
    expect(js, contains('callHandler("${BoardScreen.stageChangedHandler}"'));
    expect(js, contains('callHandler("${BoardScreen.stageMissingHandler}"'));
  });

  test('9 · the ready bridge name matches the BoardPager hook (RE534)', () {
    expect(BoardScreen.boardReadyHandler, 'relayBoardReady');
    final js = File('../assets/js/hooks/board_pager.js').readAsStringSync();
    expect(js, contains('callHandler("${BoardScreen.boardReadyHandler}"'));
  });

  test('9a · only a 4xx on the board page itself means the board is gone', () {
    bool dead(bool mainFrame, int status, String path) =>
        BoardScreen.isDeadBoard(
          mainFrame: mainFrame,
          status: status,
          path: path,
        );

    expect(dead(true, 404, '/board/relay'), isTrue);
    expect(dead(true, 403, '/board/relay'), isTrue);
    // A server hiccup must not forget the user's board.
    expect(dead(true, 502, '/board/relay'), isFalse);
    expect(dead(false, 404, '/board/relay'), isFalse);
    expect(dead(true, 404, '/cards/RE1'), isFalse);
  });

  group('BoardPageDriver (RE534)', () {
    test('loads the board where it is now, in the same webview', () async {
      final webView = _FakeWebView();
      var stage = 20;
      var remounts = 0;
      final driver = BoardPageDriver(
        webView,
        reloadUrl: () => 'https://r.test/board/relay?embed=1&stage=$stage',
        remount: () => remounts++,
      );

      stage = 30;
      await driver.reload();

      expect(webView.loaded, ['https://r.test/board/relay?embed=1&stage=30']);
      expect(remounts, 0);
    });

    // Android: a webview whose renderer is gone can't be used again (RE517).
    test('replaces a webview whose renderer is gone', () async {
      final webView = _FakeWebView();
      var remounts = 0;
      final driver = BoardPageDriver(
        webView,
        reloadUrl: () => 'https://r.test/board/relay?embed=1',
        remount: () => remounts++,
      )..rendererGone = true;

      await driver.reload();

      expect(remounts, 1);
      expect(webView.loaded, isEmpty);
    });
  });

  group('onStageChanged (RE534)', () {
    late WidgetRef ref;
    late ProviderContainer container;

    Future<void> pumpRef(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            boardPrefsProvider.overrideWithValue(InMemoryBoardPrefs('relay')),
            lastPlaceStoreProvider.overrideWithValue(InMemoryLastPlaceStore()),
            boardStageStoreProvider.overrideWithValue(
              InMemoryBoardStageStore(),
            ),
          ],
          child: Consumer(
            builder: (context, r, _) {
              ref = r;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      container = ProviderScope.containerOf(
        tester.element(find.byType(Consumer)),
      );
      await container.read(currentBoardProvider.notifier).ready;
      await container.read(boardStageMemoryProvider.notifier).ready;
    }

    BoardStageEntry? remembered(String slug) =>
        container.read(boardStageMemoryProvider).forBoard(slug);

    testWidgets('16 · records the current board\'s stage page into its '
        'memory', (tester) async {
      await pumpRef(tester);

      BoardScreen.onStageChanged(ref, {
        'board': 'relay',
        'stage_id': 20,
        'stage_name': 'Spec',
      });

      expect(remembered('relay'), (stageId: 20, stageName: 'Spec'));
    });

    testWidgets('16 · ignores another board, a missing name, a missing id and '
        'a non-numeric id', (tester) async {
      await pumpRef(tester);

      for (final payload in <Map<dynamic, dynamic>>[
        {'board': 'mkt', 'stage_id': 20, 'stage_name': 'Spec'},
        {'board': 'relay', 'stage_id': 20},
        {'board': 'relay', 'stage_name': 'Code'},
        {'board': 'relay', 'stage_id': 'x', 'stage_name': 'Code'},
      ]) {
        BoardScreen.onStageChanged(ref, payload);
        expect(
          container.read(boardStageMemoryProvider).stages,
          isEmpty,
          reason: '$payload',
        );
      }
    });

    testWidgets('16 · accepts a numeric-string stage id', (tester) async {
      await pumpRef(tester);

      BoardScreen.onStageChanged(ref, {
        'board': 'relay',
        'stage_id': '20',
        'stage_name': 'Spec',
      });

      expect(remembered('relay'), (stageId: 20, stageName: 'Spec'));
    });
  });

  group('initialStageId (RE534)', () {
    test('13 · an explicit stage wins, else the remembered one, else none', () {
      const spec = (stageId: 20, stageName: 'Spec');
      expect(BoardScreen.initialStageId(explicit: 12, remembered: spec), 12);
      expect(BoardScreen.initialStageId(remembered: spec), 20);
      expect(BoardScreen.initialStageId(), isNull);
    });
  });

  group('StageMissingArm (RE534)', () {
    const spec = (stageId: 20, stageName: 'Spec');

    test('14 · toasts the remembered stage once', () {
      final arm = StageMissingArm.forOpen(remembered: spec);
      expect(
        arm.take(20, suppressed: false),
        'The Spec stage no longer exists',
      );
      expect(arm.take(20, suppressed: false), isNull);
    });

    test('14 · another stage disarms it without a toast', () {
      final arm = StageMissingArm.forOpen(remembered: spec);
      expect(arm.take(21, suppressed: false), isNull);
      expect(arm.take(20, suppressed: false), isNull);
    });

    test('14 · a card toast suppresses it', () {
      final arm = StageMissingArm.forOpen(remembered: spec);
      expect(arm.take(20, suppressed: true), isNull);
    });

    test('15 · an explicit stage other than the remembered one has no name to '
        'toast', () {
      final arm = StageMissingArm.forOpen(explicit: 12, remembered: spec);
      expect(arm.take(12, suppressed: false), isNull);
    });

    test('15 · an explicit stage that is the remembered one toasts', () {
      final arm = StageMissingArm.forOpen(explicit: 20, remembered: spec);
      expect(
        arm.take(20, suppressed: false),
        'The Spec stage no longer exists',
      );
    });
  });

  group('the /board route (RE452)', () {
    Future<GoRouter> pumpRouter(
      WidgetTester tester, {
      WidgetBuilder? boardBody,
      AuthController Function()? auth,
      Map<String, BoardStageEntry>? stages,
    }) async {
      final messenger = GlobalKey<ScaffoldMessengerState>();
      final router = buildRouter(
        boardBodyBuilder:
            boardBody ??
            (_) => const Text('board body', key: Key('stub_board_body')),
        cardBodyBuilder: (_) =>
            const Text('card body', key: Key('stub_card_body')),
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            boardsRepositoryProvider.overrideWithValue(
              FakeBoardsRepository(
                boards: [
                  makeBoard('relay'),
                  makeBoard('mkt'),
                  makeBoard('new'),
                ],
              ),
            ),
            boardPrefsProvider.overrideWithValue(InMemoryBoardPrefs('relay')),
            feedRepositoryProvider.overrideWithValue(FakeFeedRepository()),
            lastPlaceStoreProvider.overrideWithValue(InMemoryLastPlaceStore()),
            boardStageStoreProvider.overrideWithValue(
              InMemoryBoardStageStore(stages),
            ),
            scaffoldMessengerKeyProvider.overrideWithValue(messenger),
            authTokenProvider.overrideWithValue('relayu_test'),
            authProvider.overrideWith(
              auth ??
                  () => FakeAuthController(
                    const AuthState(status: AuthStatus.signedIn),
                  ),
            ),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            scaffoldMessengerKey: messenger,
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The app's gated redirect holds the splash until the memory is read;
      // this bare router does not, so wait for it here.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
      );
      await container.read(boardStageMemoryProvider.notifier).ready;
      return router;
    }

    ProviderContainer containerOf(WidgetTester tester) =>
        ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));

    int? stageIdAt(WidgetTester tester) =>
        tester.widget<BoardScreen>(find.byType(BoardScreen)).stageId;

    testWidgets('passes ?stage= through as the stage id', (tester) async {
      final router = await pumpRouter(tester);
      router.go('/board?stage=12');
      await tester.pumpAndSettle();
      expect(stageIdAt(tester), 12);
    });

    BoardScreenState boardState(WidgetTester tester) =>
        tester.state<BoardScreenState>(find.byType(BoardScreen));

    // The smoke repro: a card restore loads the board UNDER the pushed card,
    // where its stage scroll and reports run with no real layout.
    testWidgets(
      'a board under a pushed card drops stage reports, and re-shows its stage on pop',
      (tester) async {
        final router = await pumpRouter(tester);
        router.go('/board?stage=12');
        await tester.pumpAndSettle();
        final state = boardState(tester);
        expect(state.stageGate.visible, isTrue);

        unawaited(
          router.push(
            BoardScreen.cardPathForTap({'ref': 'MA3', 'board': 'relay'})!,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('stub_card_body')), findsOneWidget);
        expect(state.stageGate.visible, isFalse);
        expect(
          state.stageGate.accept(30),
          isFalse,
          reason: 'a hidden page report is not what the user sees',
        );
        expect(state.shownStages, isEmpty);

        router.pop();
        await tester.pumpAndSettle();

        expect(state.stageGate.visible, isTrue);
        expect(state.shownStages, [12]);
      },
    );

    testWidgets('a pop re-shows the page last seen, not the requested one', (
      tester,
    ) async {
      final router = await pumpRouter(tester);
      router.go('/board?stage=12');
      await tester.pumpAndSettle();
      final state = boardState(tester);
      expect(state.stageGate.accept(20), isTrue);

      unawaited(
        router.push(
          BoardScreen.cardPathForTap({'ref': 'MA3', 'board': 'relay'})!,
        ),
      );
      await tester.pumpAndSettle();
      router.pop();
      await tester.pumpAndSettle();

      expect(state.shownStages, [20]);
    });

    testWidgets(
      'pushCardTap pushes the tapped card with the Board back label',
      (tester) async {
        final router = await pumpRouter(
          tester,
          boardBody: (ctx) => TextButton(
            key: const Key('board_tap'),
            onPressed: () => BoardScreen.pushCardTap(ctx, [
              {'ref': 'MA3', 'board': 'relay'},
            ]),
            child: const Text('tap'),
          ),
        );
        router.go('/board');
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('board_tap')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('stub_card_body')), findsOneWidget);
        final card = tester.widget<CardScreen>(find.byType(CardScreen));
        expect(card.cardRef, 'MA3');
        expect(card.boardSlug, 'relay');
        expect(card.backLabel, 'Board');
      },
    );

    testWidgets('17 · each board opens on its own remembered stage, a board '
        'never opened on its first', (tester) async {
      final router = await pumpRouter(
        tester,
        stages: {
          'relay': (stageId: 20, stageName: 'Spec'),
          'mkt': (stageId: 7, stageName: 'Doing'),
        },
      );
      final boards = containerOf(tester).read(currentBoardProvider.notifier);

      router.go('/board');
      await tester.pumpAndSettle();
      expect(boardState(tester).openedStageId, 20);

      await boards.switchTo('mkt');
      await tester.pumpAndSettle();
      expect(boardState(tester).openedStageId, 7);

      await boards.switchTo('new');
      await tester.pumpAndSettle();
      expect(boardState(tester).openedStageId, isNull);

      await boards.switchTo('relay');
      await tester.pumpAndSettle();
      expect(boardState(tester).openedStageId, 20);
    });

    testWidgets(
      '18 · an explicit ?stage= wins, and belongs only to the board it '
      'was opened on',
      (tester) async {
        final router = await pumpRouter(
          tester,
          stages: {'relay': (stageId: 20, stageName: 'Spec')},
        );

        router.go('/board?stage=12');
        await tester.pumpAndSettle();
        expect(boardState(tester).openedStageId, 12);

        await containerOf(
          tester,
        ).read(currentBoardProvider.notifier).switchTo('mkt');
        await tester.pumpAndSettle();

        expect(
          router.routerDelegate.currentConfiguration.uri.toString(),
          '/board',
        );
        expect(boardState(tester).openedStageId, isNull);
      },
    );

    testWidgets('19 · a missing remembered stage toasts once', (tester) async {
      final router = await pumpRouter(
        tester,
        stages: {'relay': (stageId: 20, stageName: 'Spec')},
      );
      router.go('/board');
      await tester.pumpAndSettle();
      final ref = tester.element(find.byType(BoardScreen)) as WidgetRef;
      final arm = boardState(tester).stageMissingArm;

      BoardScreen.onStageMissing(ref, arm, {'stage_id': 20});
      BoardScreen.onStageMissing(ref, arm, {'stage_id': 20});
      await tester.pump();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(LaunchRestorer.toastKey),
          matching: find.text('The Spec stage no longer exists'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('a non-integer or missing stage is null', (tester) async {
      final router = await pumpRouter(tester);
      router.go('/board?stage=abc');
      await tester.pumpAndSettle();
      expect(stageIdAt(tester), isNull);

      router.go('/board');
      await tester.pumpAndSettle();
      expect(stageIdAt(tester), isNull);
    });
  });

  group('BoardStageGate (RE452)', () {
    test(
      'keeps reports while visible and re-shows nothing without a reveal',
      () {
        final gate = BoardStageGate(requestedStageId: 12);
        expect(gate.accept(12), isTrue);
        expect(gate.setVisible(true), isNull);
      },
    );

    test(
      'drops reports while hidden; a reveal re-shows the requested stage',
      () {
        final gate = BoardStageGate(requestedStageId: 12);
        expect(gate.setVisible(false), isNull);
        expect(gate.accept(30), isFalse);
        expect(gate.setVisible(true), 12);
      },
    );

    test('a reveal re-shows the last page seen on screen', () {
      final gate = BoardStageGate(requestedStageId: 12);
      gate.accept(20);
      gate.setVisible(false);
      gate.accept(30);
      expect(gate.setVisible(true), 20);
    });

    test('no stage requested or seen: a reveal re-shows nothing', () {
      final gate = BoardStageGate(requestedStageId: null);
      gate.setVisible(false);
      expect(gate.setVisible(true), isNull);
    });
  });

  test(
    'showStageScript dispatches the event the BoardPager hook listens for',
    () {
      expect(
        BoardScreen.showStageScript(12),
        contains(
          'new CustomEvent("relay:show-stage", {detail: {stage_id: 12}})',
        ),
      );
      final js = File('../assets/js/hooks/board_pager.js').readAsStringSync();
      expect(js, contains('"${BoardScreen.showStageEvent}"'));
    },
  );

  group('slugFromPath', () {
    test('captures the slug from a visited board path', () {
      expect(
        BoardScreen.slugFromPath('/board/marketing-site'),
        'marketing-site',
      );
    });

    test('ignores everything that is not exactly /board/<slug>', () {
      // Only an exact board path is a board (the dead-board check).
      expect(BoardScreen.slugFromPath('/boards'), isNull);
      expect(BoardScreen.slugFromPath('/board'), isNull);
      expect(
        BoardScreen.slugFromPath('/board/marketing-site/settings'),
        isNull,
      );
      expect(BoardScreen.slugFromPath('/cards/RLY-7'), isNull);
    });
  });

  group('cardPathForTap', () {
    test('routes ref + board + kind to the native card host', () {
      expect(
        BoardScreen.cardPathForTap({
          'ref': 'RLY-7',
          'board': 'demo',
          'kind': 'in_review',
        }),
        '/cards/RLY-7?board=demo&kind=in_review&back=Board',
      );
    });

    test('omits kind when the card is not at a gate', () {
      expect(
        BoardScreen.cardPathForTap({
          'ref': 'RLY-7',
          'board': 'demo',
          'kind': null,
        }),
        '/cards/RLY-7?board=demo&back=Board',
      );
    });

    test('a card tap carries the originating card as the back label', () {
      expect(
        BoardScreen.cardPathForTap({
          'ref': 'RLY-7',
          'board': 'demo',
          'kind': 'in_review',
        }, backLabel: 'RE1'),
        '/cards/RLY-7?board=demo&kind=in_review&back=RE1',
      );
    });

    test('is null without a ref — nothing to route to', () {
      expect(BoardScreen.cardPathForTap(const {}), isNull);
      expect(BoardScreen.cardPathForTap({'ref': '', 'board': 'demo'}), isNull);
    });
  });

  group('navContextForTap', () {
    test(
      'parses the column into an ordered context seeked to the tapped ref',
      () {
        final ctx = BoardScreen.navContextForTap({
          'ref': 'RLY-2',
          'board': 'demo',
          'kind': 'in_review',
          'cards': [
            {'ref': 'RLY-1', 'kind': null},
            {'ref': 'RLY-2', 'kind': 'in_review'},
            {'ref': 'RLY-3', 'kind': null},
          ],
        });
        expect(ctx, isNotNull);
        expect(ctx!.index, 1);
        expect(ctx.prev?.ref, 'RLY-1');
        expect(ctx.next?.ref, 'RLY-3');
        expect(ctx.next?.boardSlug, 'demo');
        expect(ctx.next?.kind, isNull);
      },
    );

    test('is null without a cards list — a plain tap carries no column', () {
      expect(
        BoardScreen.navContextForTap({'ref': 'RLY-2', 'board': 'demo'}),
        isNull,
      );
    });
  });

  testWidgets(
    'the Board tab hosts the webview body chromeless (no native AppBar)',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            boardPrefsProvider.overrideWithValue(InMemoryBoardPrefs()),
          ],
          child: MaterialApp(
            home: BoardScreen(
              bodyBuilder: (_) =>
                  const Text('board body', key: Key('stub_board_body')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('stub_board_body')), findsOneWidget);
      expect(find.byType(AppBar), findsNothing);
    },
  );

  testWidgets(
    'a board switch remounts the body — the webview reloads onto the new board (RE376)',
    (tester) async {
      var mounts = 0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            boardPrefsProvider.overrideWithValue(InMemoryBoardPrefs('mkt')),
          ],
          child: MaterialApp(
            home: BoardScreen(
              bodyBuilder: (_) => _MountCounter(onMount: () => mounts++),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('board_body_mkt')), findsOneWidget);
      final before = mounts;

      final container = ProviderScope.containerOf(
        tester.element(find.byType(BoardScreen)),
      );
      await container.read(currentBoardProvider.notifier).switchTo('dat');
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('board_body_dat')), findsOneWidget);
      expect(mounts, before + 1);
    },
  );

  testWidgets(
    'a stage param does not remount the body — the webview key is slug-only (RE452)',
    (tester) async {
      var mounts = 0;
      Widget screen(int stageId) => ProviderScope(
        overrides: [
          boardPrefsProvider.overrideWithValue(InMemoryBoardPrefs('relay')),
        ],
        child: MaterialApp(
          home: BoardScreen(
            stageId: stageId,
            bodyBuilder: (_) => _MountCounter(onMount: () => mounts++),
          ),
        ),
      );

      await tester.pumpWidget(screen(12));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('board_body_relay')), findsOneWidget);
      final before = mounts;

      await tester.pumpWidget(screen(20));
      await tester.pumpAndSettle();

      expect(mounts, before);
      expect(find.byKey(const ValueKey('board_body_relay')), findsOneWidget);
    },
  );
}

class _MountCounter extends StatefulWidget {
  const _MountCounter({required this.onMount});

  final VoidCallback onMount;

  @override
  State<_MountCounter> createState() => _MountCounterState();
}

class _MountCounterState extends State<_MountCounter> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) =>
      const Text('board body', key: Key('stub_board_body'));
}

/// Records what the board's driver loads.
class _FakeWebView extends Fake implements InAppWebViewController {
  final loaded = <String>[];

  @override
  Future<void> loadUrl({
    required URLRequest urlRequest,
    @Deprecated('Use `allowingReadAccessTo` instead')
    Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async => loaded.add('${urlRequest.url}');
}
