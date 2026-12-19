import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:relay_mobile/api/api_client.dart';
import 'package:relay_mobile/app/messenger.dart';
import 'package:relay_mobile/app/router.dart';
import 'package:relay_mobile/app/theme.dart';
import 'package:relay_mobile/features/boards/boards_repository.dart';
import 'package:relay_mobile/features/card/card_screen.dart';
import 'package:relay_mobile/features/decisions/decision_api.dart';
import 'package:relay_mobile/features/needs_you/feed_repository.dart';
import 'package:relay_mobile/features/needs_you/models/feed_row.dart';
import 'package:relay_mobile/features/needs_you/needs_you_screen.dart';

import 'needs_you_screen_test.dart' show FakeFeedRepository, makeRow;
import 'review_queue_test.dart' show FakeDecisionApi, okTo, refsOf;
import 'support/fake_boards.dart';

Future<void> pumpShell(
  WidgetTester tester,
  FakeFeedRepository repo, {
  List<RouteBase> extraRoutes = const [],
  DecisionApi? decisionApi,
}) async {
  final messenger = GlobalKey<ScaffoldMessengerState>();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        scaffoldMessengerKeyProvider.overrideWithValue(messenger),
        boardsRepositoryProvider.overrideWithValue(FakeBoardsRepository()),
        feedRepositoryProvider.overrideWithValue(repo),
        authTokenProvider.overrideWithValue('relayu_test'),
        decisionApiProvider.overrideWithValue(decisionApi ?? FakeDecisionApi()),
      ],
      child: MaterialApp.router(
        theme: RelayTheme.light,
        scaffoldMessengerKey: messenger,
        routerConfig: buildRouter(
          extraRoutes: extraRoutes,
          // The tap now lands on the real card host, whose webview has no host-platform
          // implementation under `flutter test` (RLY-81).
          cardBodyBuilder: (_) =>
              const SizedBox.shrink(key: Key('stub_card_body')),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'tapping a REVIEW row routes to /cards/:ref carrying ref, board and kind',
    (tester) async {
      final repo = FakeFeedRepository(
        page: FeedPage(
          rows: [makeRow(ref: 'RLY-1', kind: 'in_review')],
          meta: const FeedMeta(count: 1),
        ),
      );
      await pumpShell(tester, repo);

      await tester.tap(find.byKey(const Key('inbox_row_RLY-1')));
      await tester.pumpAndSettle();

      final screen = tester.widget<CardScreen>(find.byType(CardScreen));
      expect(screen.cardRef, 'RLY-1');
      expect(screen.boardSlug, 'rly');
      expect(screen.kind, 'in_review');
    },
  );

  testWidgets('a REVIEW row lands on the persistent approve/reject bar', (
    tester,
  ) async {
    final repo = FakeFeedRepository(
      page: FeedPage(
        rows: [makeRow(ref: 'RLY-1', kind: 'in_review')],
        meta: const FeedMeta(count: 1),
      ),
    );
    await pumpShell(tester, repo);

    await tester.tap(find.byKey(const Key('inbox_row_RLY-1')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('card_approve')), findsOneWidget);
    expect(find.byKey(const Key('card_reject')), findsOneWidget);
  });

  testWidgets(
    'tapping a NEEDS INPUT row lands on the same card host a REVIEW row does (RLY-156)',
    (tester) async {
      final repo = FakeFeedRepository(
        page: FeedPage(
          rows: [makeRow(ref: 'RLY-2', kind: 'needs_input')],
          meta: const FeedMeta(count: 1),
        ),
      );
      await pumpShell(tester, repo);

      await tester.tap(find.byKey(const Key('inbox_row_RLY-2')));
      await tester.pumpAndSettle();

      final screen = tester.widget<CardScreen>(find.byType(CardScreen));
      expect(screen.cardRef, 'RLY-2');
      expect(screen.boardSlug, 'rly');
      expect(screen.kind, 'needs_input');

      // The host renders no native action bar for a needs_input card — answering
      // happens in the web stepper inside the webview body.
      expect(find.byKey(const Key('card_approve')), findsNothing);
      expect(find.byKey(const Key('card_reject')), findsNothing);
    },
  );

  testWidgets(
    'returning from a card inside the 15s guard does not refetch — the focus '
    'listener is throttled (RLY-128 D1)',
    (tester) async {
      final repo = FakeFeedRepository(
        page: FeedPage(
          rows: [makeRow(ref: 'RLY-1')],
          meta: const FeedMeta(count: 1),
        ),
      );
      await pumpShell(tester, repo);
      expect(repo.calls, 1);

      await tester.tap(find.byKey(const Key('inbox_row_RLY-1')));
      await tester.pumpAndSettle();

      // Pop back to the inbox via the web nav bar's back (relayNavBack).
      CardScreen.navBack(GoRouter.of(tester.element(find.byType(CardScreen))));
      await tester.pumpAndSettle();

      expect(repo.calls, 1, reason: 'fetched moments ago — the guard skips');
    },
  );

  group('RE532: the inbox walk', () {
    FakeFeedRepository threeRows() => FakeFeedRepository(
      page: FeedPage(
        rows: [
          makeRow(ref: 'R1', kind: 'in_review'),
          makeRow(ref: 'R2', kind: 'needs_input'),
          makeRow(ref: 'R3', kind: 'in_review'),
        ],
        meta: const FeedMeta(count: 3),
      ),
    );

    testWidgets('a row tap pushes the card with the inbox as its walk', (
      tester,
    ) async {
      await pumpShell(tester, threeRows());

      await tester.tap(find.byKey(const Key('inbox_row_R1')));
      await tester.pumpAndSettle();

      final screen = tester.widget<CardScreen>(find.byType(CardScreen));
      expect(screen.backLabel, 'Needs you');
      expect(refsOf(screen.navContext), ['R1', 'R2', 'R3']);
      expect(screen.navContext!.index, 0);
    });

    testWidgets('approving walks onto a needs_input row', (tester) async {
      await pumpShell(tester, threeRows());
      await tester.tap(find.byKey(const Key('inbox_row_R1')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('card_approve')));
      await tester.pumpAndSettle();

      expect(tester.widget<CardScreen>(find.byType(CardScreen)).cardRef, 'R2');
    });

    testWidgets('approving the only row returns to Needs you with the toast', (
      tester,
    ) async {
      final repo = FakeFeedRepository(
        page: FeedPage(
          rows: [makeRow(ref: 'R1', kind: 'in_review')],
          meta: const FeedMeta(count: 1),
        ),
      );
      await pumpShell(tester, repo, decisionApi: FakeDecisionApi(okTo('Plan')));
      await tester.tap(find.byKey(const Key('inbox_row_R1')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('card_approve')));
      await tester.pumpAndSettle();

      expect(find.byType(CardScreen), findsNothing);
      expect(find.byType(NeedsYouScreen), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text(
            'Approved · R1 → Plan · Nothing left to review here',
          ),
        ),
        findsOneWidget,
      );
    });
  });
}
