import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/api/api_client.dart';
import 'package:relay_mobile/app/launch_restorer.dart';
import 'package:relay_mobile/app/messenger.dart';
import 'package:relay_mobile/app/router.dart';
import 'package:relay_mobile/app/tabs.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';
import 'package:relay_mobile/features/board/board_prefs.dart';
import 'package:relay_mobile/features/board/board_screen.dart';
import 'package:relay_mobile/features/board/board_stage_memory.dart';
import 'package:relay_mobile/features/board/last_place.dart';
import 'package:relay_mobile/features/boards/boards_repository.dart';
import 'package:relay_mobile/features/boards/current_board.dart';
import 'package:relay_mobile/features/boards/icon_badge.dart';
import 'package:relay_mobile/features/card/card_screen.dart';
import 'package:relay_mobile/features/needs_you/feed_repository.dart';
import 'package:relay_mobile/features/needs_you/models/feed_row.dart';
import 'package:relay_mobile/features/needs_you/needs_you_screen.dart';
import 'package:relay_mobile/features/push/push_prefs.dart';
import 'package:relay_mobile/features/push/push_service.dart';
import 'package:relay_mobile/main.dart';

import 'needs_you_screen_test.dart' show FakeFeedRepository, makeRow;
import 'support/fake_auth.dart';
import 'support/fake_boards.dart';
import 'support/fake_icon_badge.dart';
import 'support/fake_push_platform.dart';
import 'support/fake_push_prefs.dart';
import 'support/hanging_adapter.dart';
import 'support/stub_adapter.dart';

const _signedIn = AuthState(
  status: AuthStatus.signedIn,
  user: {'email': 'd@acme.co'},
  token: 'relayu_t',
);

/// The remembered Board-tab card most scenarios restore.
const _specCard = LastPlace(tab: AppTab.board, cardRef: 'RE440');

/// The relay board's remembered stage (RE534).
const _relayOnSpec = {'relay': (stageId: 20, stageName: 'Spec')};

Map<String, dynamic> _cardBody({
  bool archived = false,
  int stageId = 20,
  String status = 'in_review',
  List<Map<String, dynamic>>? column,
}) => {
  'data': {
    'ref': 'RE440',
    'archived': archived,
    'stage_id': stageId,
    'status': status,
    'column': ?column,
  },
};

/// One gated launch (RE452): the real `RelayApp` + routerProvider redirect, with
/// auth scripted, the webview bodies stubbed and the card API behind [adapter].
class _Launch {
  _Launch(this.auth, this.platform, this.container, this.store);

  final ScriptedAuthController auth;
  final FakePushPlatform platform;
  final ProviderContainer container;
  final InMemoryLastPlaceStore store;

  /// The stage the Board tab's current body was opened on.
  int? openedStageId(WidgetTester tester) =>
      tester.state<BoardScreenState>(find.byType(BoardScreen)).openedStageId;

  Uri get location =>
      container.read(routerProvider).routerDelegate.currentConfiguration.uri;
}

Future<_Launch> _pumpLaunch(
  WidgetTester tester, {
  LastPlace? place,
  InMemoryBoardPrefs? prefs,
  HttpClientAdapter? adapter,
  Map<String, dynamic>? coldNotification,
  FakeBoardsRepository? boards,
  FakeIconBadge? iconBadge,
  Map<String, BoardStageEntry>? stages,
  BoardStageStore? stageStore,
}) async {
  final auth = ScriptedAuthController();
  final platform = FakePushPlatform()..initial = coldNotification;
  final store = InMemoryLastPlaceStore(place);
  final dio = Dio(
    BaseOptions(
      baseUrl: 'http://localhost:4003',
      validateStatus: (s) => s != null && s < 500,
    ),
  )..httpClientAdapter = adapter ?? StubAdapter(statusCode: 404);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authProvider.overrideWith(() => auth),
        pushPlatformProvider.overrideWithValue(platform),
        pushPrefsProvider.overrideWithValue(FakePushPrefs()),
        boardPrefsProvider.overrideWithValue(
          prefs ?? InMemoryBoardPrefs('relay'),
        ),
        lastPlaceStoreProvider.overrideWithValue(store),
        boardStageStoreProvider.overrideWithValue(
          stageStore ?? InMemoryBoardStageStore(stages),
        ),
        boardsRepositoryProvider.overrideWithValue(
          boards ??
              FakeBoardsRepository(
                boards: [
                  makeBoard('relay', name: 'Relay'),
                  makeBoard('mkt', name: 'Marketing site'),
                ],
              ),
        ),
        iconBadgeProvider.overrideWithValue(iconBadge ?? FakeIconBadge()),
        feedRepositoryProvider.overrideWithValue(
          FakeFeedRepository(
            page: FeedPage(
              rows: [makeRow(ref: 'RE1', boardKey: 'RE')],
              meta: const FeedMeta(count: 1),
            ),
          ),
        ),
        apiClientProvider.overrideWithValue(
          ApiClient(tokenReader: () => 'relayu_t', dio: dio),
        ),
        cardBodyBuilderProvider.overrideWithValue(
          (_) => const SizedBox.shrink(key: Key('stub_card_body')),
        ),
        boardBodyBuilderProvider.overrideWithValue(
          (_) => const SizedBox.shrink(key: Key('stub_board_body')),
        ),
      ],
      child: const RelayApp(),
    ),
  );
  // pump(), not pumpAndSettle(): the splash's progress indicator never settles.
  await tester.pump();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(RelayApp)),
  );
  return _Launch(auth, platform, container, store);
}

Finder _cardFor(String ref) =>
    find.byWidgetPredicate((w) => w is CardScreen && w.cardRef == ref);

bool _sawCard(List<RequestOptions> requests, String ref) => requests.any(
  (r) =>
      r.uri.path == '/api/all/cards/$ref' &&
      r.uri.queryParameters['board'] == 'relay',
);

/// The board screen's element doubles as the WidgetRef its JS handlers get.
WidgetRef _boardRef(WidgetTester tester) =>
    tester.element(find.byType(BoardScreen)) as WidgetRef;

/// The board's pager reporting `relayStageMissing {stage_id}` — through the
/// board's own arm, as its JS handler does.
void _stageMissing(WidgetTester tester, int stageId) =>
    BoardScreen.onStageMissing(
      _boardRef(tester),
      tester.state<BoardScreenState>(find.byType(BoardScreen)).stageMissingArm,
      {'stage_id': stageId},
    );

/// Holds the stage memory's launch read until the test releases it.
class _HeldStageStore extends InMemoryBoardStageStore {
  final gate = Completer<Map<String, BoardStageEntry>>();

  @override
  Future<Map<String, BoardStageEntry>> read() => gate.future;
}

void _dismissToasts(_Launch launch) => launch.container
    .read(scaffoldMessengerKeyProvider)
    .currentState!
    .removeCurrentSnackBar();

void main() {
  testWidgets('1 · nothing remembered lands on Needs you', (tester) async {
    final launch = await _pumpLaunch(tester);

    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    expect(launch.location.toString(), '/needs-you');
  });

  testWidgets('2 · a remembered Settings tab reopens Settings, never showing '
      'Needs you first', (tester) async {
    final launch = await _pumpLaunch(
      tester,
      place: const LastPlace(tab: AppTab.settings),
    );

    launch.auth.resolve(_signedIn);
    for (var i = 0; i < 30 && launch.location.path != '/settings'; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        find.byType(NeedsYouScreen),
        findsNothing,
        reason: 'the splash holds until the place is read — no inbox flash',
      );
    }
    await tester.pumpAndSettle();

    expect(launch.location.toString(), '/settings');
    expect(find.byType(NeedsYouScreen), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('3 · the Board tab reopens on the board\'s remembered stage '
      '(20)', (tester) async {
    final launch = await _pumpLaunch(
      tester,
      place: const LastPlace(tab: AppTab.board),
      stages: _relayOnSpec,
    );

    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    expect(launch.location.toString(), '/board');
    expect(launch.openedStageId(tester), 20);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('4 · a live Board-tab card reopens silently over its stage', (
    tester,
  ) async {
    final adapter = StubAdapter(body: _cardBody());
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      adapter: adapter,
    );

    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    final card = tester.widget<CardScreen>(find.byType(CardScreen));
    expect(card.cardRef, 'RE440');
    expect(card.kind, 'in_review');
    expect(card.backLabel, 'Board');
    expect(find.byType(SnackBar), findsNothing);
    expect(_sawCard(adapter.requests, 'RE440'), isTrue);

    CardScreen.navBack(launch.container.read(routerProvider));
    await tester.pumpAndSettle();

    expect(launch.location.toString(), '/board?stage=20');
  });

  testWidgets('4 · a live card reopens with its stage column as the ‹ › '
      'context (RE532)', (tester) async {
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      adapter: StubAdapter(
        body: _cardBody(
          column: [
            {'ref': 'RE439', 'kind': null},
            {'ref': 'RE440', 'kind': 'in_review'},
            {'ref': 'RE441', 'kind': 'in_review'},
          ],
        ),
      ),
    );

    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    final card = tester.widget<CardScreen>(find.byType(CardScreen));
    expect(card.cardRef, 'RE440');
    expect(card.kind, 'in_review');
    expect(card.backLabel, 'Board');
    final nav = card.navContext;
    expect(nav, isNotNull);
    expect(nav!.items.map((i) => i.ref), ['RE439', 'RE440', 'RE441']);
    expect(nav.items.map((i) => i.kind), [null, 'in_review', 'in_review']);
    expect(nav.index, 1);
    expect(nav.items.map((i) => i.boardSlug), everyElement('relay'));
  });

  testWidgets('4 · a live card from an older server (no column) still opens, '
      'with no ‹ › context', (tester) async {
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      adapter: StubAdapter(body: _cardBody()),
    );

    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    final card = tester.widget<CardScreen>(find.byType(CardScreen));
    expect(card.cardRef, 'RE440');
    expect(card.kind, 'in_review');
    expect(card.navContext, isNull);
  });

  testWidgets('5 · a card that moved reopens silently, and ‹ Board goes to its '
      'current stage', (tester) async {
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      adapter: StubAdapter(body: _cardBody(stageId: 30)),
    );

    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    expect(tester.widget<CardScreen>(find.byType(CardScreen)).cardRef, 'RE440');
    expect(find.byType(SnackBar), findsNothing);

    CardScreen.navBack(launch.container.read(routerProvider));
    await tester.pumpAndSettle();

    expect(launch.location.toString(), '/board?stage=30');
  });

  testWidgets('6 · an archived card falls back to its stage with a toast', (
    tester,
  ) async {
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      adapter: StubAdapter(body: _cardBody(archived: true)),
    );

    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    expect(launch.location.toString(), '/board?stage=20');
    expect(find.byType(CardScreen), findsNothing);
    expect(find.byKey(LaunchRestorer.toastKey), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(LaunchRestorer.toastKey),
        matching: find.text('RE440 was archived'),
      ),
      findsOneWidget,
    );
    expect(launch.store.place?.cardRef, isNull);
  });

  testWidgets('7 · a deleted card falls back to the board\'s remembered stage '
      '(21) with a toast', (tester) async {
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      stages: _relayOnSpec,
      adapter: StubAdapter(statusCode: 404),
    );

    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    expect(launch.location.toString(), '/board');
    expect(launch.openedStageId(tester), 20);
    expect(find.byType(CardScreen), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(LaunchRestorer.toastKey),
        matching: find.text('RE440 was deleted'),
      ),
      findsOneWidget,
    );
    expect(launch.store.place?.cardRef, isNull);
  });

  testWidgets('8 · offline: after the verify timeout the card opens over the '
      'remembered stage with no kind and no toast', (tester) async {
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      stages: _relayOnSpec,
      adapter: HangingAdapter(),
    );

    launch.auth.resolve(_signedIn);
    await tester.pump();
    await tester.pump();
    expect(find.byType(CardScreen), findsNothing);

    await tester.pump(LaunchRestorer.verifyTimeout);
    await tester.pumpAndSettle();

    final card = tester.widget<CardScreen>(find.byType(CardScreen));
    expect(card.cardRef, 'RE440');
    expect(card.kind, isNull);
    expect(card.navContext, isNull);
    expect(find.byType(SnackBar), findsNothing);

    CardScreen.navBack(launch.container.read(routerProvider));
    await tester.pumpAndSettle();
    expect(launch.location.toString(), '/board');
    expect(launch.openedStageId(tester), 20);
  });

  testWidgets('8 · a body it cannot read opens the card unverified, like '
      'offline', (tester) async {
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      adapter: StubAdapter(body: const {'data': 'nope'}),
    );

    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    final card = tester.widget<CardScreen>(find.byType(CardScreen));
    expect(card.cardRef, 'RE440');
    expect(card.kind, isNull);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('8 · a session the launch could not verify (server unreachable) '
      'still reopens the remembered card, never Welcome (RE532)', (
    tester,
  ) async {
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      adapter: StubAdapter(failure: const SocketException('offline')),
    );

    launch.auth.resolve(
      const AuthState(status: AuthStatus.signedIn, offline: true),
    );
    await tester.pumpAndSettle();

    expect(launch.location.path, isNot(startsWith('/welcome')));
    final card = tester.widget<CardScreen>(find.byType(CardScreen));
    expect(card.cardRef, 'RE440');
    expect(card.kind, isNull);
  });

  testWidgets('9 · a cold push tap beats the remembered card', (tester) async {
    final adapter = StubAdapter(body: _cardBody());
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      adapter: adapter,
      coldNotification: const {
        'card_ref': 'RE7',
        'board_slug': 'relay',
        'kind': 'needs_input',
      },
    );
    await tester.pump();

    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    expect(tester.widget<CardScreen>(find.byType(CardScreen)).cardRef, 'RE7');
    expect(_sawCard(adapter.requests, 'RE440'), isFalse);
  });

  testWidgets(
    '10 · a warm push tap mid-verify wins, and the restore abandons',
    (tester) async {
      final launch = await _pumpLaunch(
        tester,
        place: _specCard,
        adapter: HangingAdapter(),
      );

      launch.auth.resolve(_signedIn);
      await tester.pump();
      await tester.pump();
      expect(launch.container.read(launchRestorerProvider).resolving, isTrue);

      launch.platform.tapHandler!(const {
        'card_ref': 'RE7',
        'board_slug': 'relay',
        'kind': 'needs_input',
      });
      await tester.pumpAndSettle();
      await tester.pump(LaunchRestorer.verifyTimeout);
      await tester.pumpAndSettle();

      expect(tester.widget<CardScreen>(find.byType(CardScreen)).cardRef, 'RE7');
      expect(_cardFor('RE440'), findsNothing);
      expect(launch.location.path, '/cards/RE7');
    },
  );

  testWidgets('11 · an interactive sign-in primes push permission, never the '
      'remembered card', (tester) async {
    final adapter = StubAdapter(body: _cardBody());
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      adapter: adapter,
    );

    launch.auth.resolve(const AuthState(status: AuthStatus.signedOut));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('welcome_screen')), findsOneWidget);

    await launch.auth.signInWithGoogle();
    await tester.pumpAndSettle();

    expect(launch.location.toString(), '/push-permission');
    expect(_cardFor('RE440'), findsNothing);
    expect(_sawCard(adapter.requests, 'RE440'), isFalse);
  });

  testWidgets('12 · no board: Choose a board, whatever was remembered', (
    tester,
  ) async {
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      prefs: InMemoryBoardPrefs(),
      adapter: StubAdapter(body: _cardBody()),
    );

    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    expect(launch.location.toString(), '/choose-board');
  });

  testWidgets('13 · a missing remembered stage toasts once (22)', (
    tester,
  ) async {
    final launch = await _pumpLaunch(
      tester,
      place: const LastPlace(tab: AppTab.board),
      stages: _relayOnSpec,
    );
    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();
    expect(launch.location.toString(), '/board');

    _stageMissing(tester, 20);
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(LaunchRestorer.toastKey),
        matching: find.text('The Spec stage no longer exists'),
      ),
      findsOneWidget,
    );

    _dismissToasts(launch);
    await tester.pumpAndSettle();
    _stageMissing(tester, 20);
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('14 · card and stage both gone: only the card\'s toast (22)', (
    tester,
  ) async {
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      stages: _relayOnSpec,
      adapter: StubAdapter(statusCode: 404),
    );
    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();
    expect(find.text('RE440 was deleted'), findsOneWidget);
    expect(launch.container.read(launchRestorerProvider).cardToasted, isTrue);

    _dismissToasts(launch);
    await tester.pumpAndSettle();
    _stageMissing(tester, 20);
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
    expect(find.text('The Spec stage no longer exists'), findsNothing);
  });

  testWidgets('14 · an archived card and its gone stage: only the card\'s '
      'toast', (tester) async {
    final launch = await _pumpLaunch(
      tester,
      place: _specCard,
      stages: _relayOnSpec,
      adapter: StubAdapter(body: _cardBody(archived: true)),
    );
    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();
    expect(find.text('RE440 was archived'), findsOneWidget);

    _dismissToasts(launch);
    await tester.pumpAndSettle();
    _stageMissing(tester, 20);
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('15 · an in-session ?stage= never toasts', (tester) async {
    final launch = await _pumpLaunch(tester);
    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    launch.container.read(routerProvider).go('/board?stage=20');
    await tester.pumpAndSettle();
    _stageMissing(tester, 20);
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('15 · a stage-missing for another stage than the remembered one '
      'never toasts', (tester) async {
    final launch = await _pumpLaunch(
      tester,
      place: const LastPlace(tab: AppTab.board),
      stages: _relayOnSpec,
    );
    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();

    _stageMissing(tester, 99);
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('15 · a board switch to a board with no remembered stage never '
      'toasts about the old one (23)', (tester) async {
    final launch = await _pumpLaunch(
      tester,
      place: const LastPlace(tab: AppTab.board),
      stages: _relayOnSpec,
    );
    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();
    expect(launch.openedStageId(tester), 20);

    // The Board tab's switcher: switchTo only, no navigation of its own.
    await launch.container.read(currentBoardProvider.notifier).switchTo('mkt');
    await tester.pumpAndSettle();

    expect(launch.location.toString(), '/board');
    expect(launch.openedStageId(tester), isNull);

    // Even if the new board's pager reports the old id missing, no toast.
    _stageMissing(tester, 20);
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('24 · the splash holds until the stage memory is read', (
    tester,
  ) async {
    final stageStore = _HeldStageStore();
    final launch = await _pumpLaunch(
      tester,
      place: const LastPlace(tab: AppTab.settings),
      stageStore: stageStore,
    );

    launch.auth.resolve(_signedIn);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(launch.location.toString(), '/splash');

    stageStore.gate.complete(const {});
    await tester.pumpAndSettle();

    expect(launch.location.toString(), '/settings');
  });

  testWidgets('16 · the push board-switch toast still shows through the shared '
      'helper', (tester) async {
    final launch = await _pumpLaunch(tester);
    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();
    expect(launch.location.toString(), '/needs-you');

    launch.platform.tapHandler!(const {
      'card_ref': 'MKT-1',
      'board_slug': 'mkt',
      'kind': 'in_review',
    });
    await tester.pumpAndSettle();

    final toast = tester.widget<SnackBar>(
      find.byKey(const Key('board_switched_toast')),
    );
    expect((toast.content as Text).data, 'Switched to Marketing site');
    expect(toast.duration, toastDuration);
  });

  test('boardLocation names the stage page, or the first one', () {
    expect(LaunchRestorer.boardLocation(null), '/board');
    expect(LaunchRestorer.boardLocation(30), '/board?stage=30');
  });

  testWidgets('a resume refetches the boards once and resets the icon badge '
      '(RE496)', (tester) async {
    final repo = FakeBoardsRepository(
      boards: [
        makeBoard('relay', needsYou: 3),
        makeBoard('mkt', needsYou: 4, muted: true),
      ],
    );
    final badge = FakeIconBadge();
    final launch = await _pumpLaunch(tester, boards: repo, iconBadge: badge);
    launch.auth.resolve(_signedIn);
    await tester.pumpAndSettle();
    expect(badge.calls, contains(3));
    final before = repo.calls;

    repo.boards = [
      makeBoard('relay', needsYou: 1),
      makeBoard('mkt', needsYou: 4, muted: true),
    ];
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(repo.calls, before + 1);
    expect(badge.calls.last, 1);
  });
}
