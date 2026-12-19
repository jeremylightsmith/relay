import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/api/api_client.dart';
import 'package:relay_mobile/api/plan_paused.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';
import 'package:relay_mobile/features/card/card_nav_context.dart';
import 'package:relay_mobile/features/board/board_prefs.dart';
import 'package:relay_mobile/features/decisions/decision_api.dart';
import 'package:relay_mobile/features/decisions/review_queue.dart';
import 'package:relay_mobile/features/needs_you/feed_controller.dart';
import 'package:relay_mobile/features/needs_you/feed_repository.dart';
import 'package:relay_mobile/features/needs_you/models/feed_row.dart';

import 'support/fake_auth.dart';

FeedRow row(
  String ref, {
  String kind = 'in_review',
  String slug = 'relay',
  String boardName = 'Relay',
  String stage = 'Code',
  String reason = 'Review',
  List<FeedQuestion>? questions,
}) => FeedRow(
  ref: ref,
  title: 'Card $ref',
  board: FeedBoard(name: boardName, key: 'RLY', slug: slug),
  status: kind,
  kind: kind,
  stage: stage,
  reason: reason,
  blockedAt: DateTime.utc(2026, 7, 15),
  questions: questions,
);

FeedPage page(List<FeedRow> rows) => FeedPage(
  rows: rows,
  meta: FeedMeta(count: rows.length),
);

class FakeDecisionApi implements DecisionApi {
  FakeDecisionApi([this.result = const DecisionOk({})]);

  DecisionResult result;
  final List<String> approved = [];
  final List<String> rejected = [];

  /// Parallel to [rejected] — the note and board slug that ref actually carried,
  /// so callers can catch plumbing bugs (a dropped controller read, a typo'd
  /// query param) that a bare ref list would miss.
  final List<String> rejectedNotes = [];
  final List<String> rejectedBoards = [];

  @override
  Future<DecisionResult> approve({
    required String ref,
    required String boardSlug,
  }) async {
    approved.add(ref);
    return result;
  }

  @override
  Future<DecisionResult> reject({
    required String ref,
    required String boardSlug,
    required String note,
  }) async {
    rejected.add(ref);
    rejectedNotes.add(note);
    rejectedBoards.add(boardSlug);
    return result;
  }
}

/// Never answers until the test says so — the only way to observe an in-flight decision.
class BlockedDecisionApi implements DecisionApi {
  final completer = Completer<DecisionResult>();
  int calls = 0;

  @override
  Future<DecisionResult> approve({
    required String ref,
    required String boardSlug,
  }) {
    calls++;
    return completer.future;
  }

  @override
  Future<DecisionResult> reject({
    required String ref,
    required String boardSlug,
    required String note,
  }) {
    calls++;
    return completer.future;
  }
}

class FakeFeedRepository implements FeedRepository {
  FakeFeedRepository([this.pages = const []]);

  final List<FeedPage> pages;
  int calls = 0;

  @override
  Future<FeedPage> fetchFeed() async {
    calls++;
    return pages.length >= calls ? pages[calls - 1] : page(const []);
  }
}

/// First page answers immediately (the inbox's seed); every later call hangs
/// on [pending] — the only way to observe the optimistic removal before the
/// background reconcile lands.
class StagedFeedRepository implements FeedRepository {
  StagedFeedRepository(this.first);

  final FeedPage first;
  final pending = Completer<FeedPage>();
  int calls = 0;

  @override
  Future<FeedPage> fetchFeed() {
    calls++;
    return calls == 1 ? Future.value(first) : pending.future;
  }
}

({ProviderContainer container, FakeAuthController auth}) harness({
  required DecisionApi api,
  FeedRepository? feed,
  BoardPrefs? boardPrefs,
}) {
  final auth = FakeAuthController(
    const AuthState(status: AuthStatus.signedIn, token: 'relayu_t'),
  );
  final container = ProviderContainer(
    overrides: [
      decisionApiProvider.overrideWithValue(api),
      feedRepositoryProvider.overrideWithValue(feed ?? FakeFeedRepository()),
      authProvider.overrideWith(() => auth),
      boardPrefsProvider.overrideWithValue(boardPrefs ?? InMemoryBoardPrefs()),
    ],
  );
  addTearDown(container.dispose);
  return (container: container, auth: auth);
}

/// A walk item on board `b` (the RE532 scenarios' notation); `kind: null` is a
/// card that needs nobody (the scenarios' `–`).
CardNavItem item(String ref, {String? kind = 'in_review', String slug = 'b'}) =>
    CardNavItem(ref: ref, boardSlug: slug, kind: kind);

CardNavContext walk(List<CardNavItem> items, [int index = 0]) =>
    CardNavContext(items: items, index: index);

List<String> refsOf(CardNavContext? ctx) => [
  for (final i in ctx?.items ?? const <CardNavItem>[]) i.ref,
];

DecisionOk okTo(String stage) => DecisionOk({
  'data': {'stage_name': stage},
});

void main() {
  group('RE532: the walk follows the origin list', () {
    test('approve lands on the next card needing review, skipping a '
        'non-review row, with the shrunken list as ‹ › context', () async {
      final h = harness(api: FakeDecisionApi(okTo('Plan')));
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(
        navContext: walk([item('A'), item('B', kind: null), item('C')]),
        backLabel: 'Board',
      );

      final dest = await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');

      expect(dest, isA<ToCard>());
      final to = dest! as ToCard;
      expect(to.item.ref, 'C');
      expect(refsOf(to.navContext), ['B', 'C']);
      expect(to.navContext.index, 1);
      expect(to.path, '/cards/C?board=b&kind=in_review&back=Board');
      final state = h.container.read(reviewQueueProvider);
      expect(state.banner, 'Approved · A → Plan');
      expect(state.current!.ref, 'C');
    });

    test('nothing left to review pops back to the origin with the suffixed '
        'banner and leaves no banner for a next card screen', () async {
      final h = harness(api: FakeDecisionApi(okTo('Plan')));
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(
        navContext: walk([item('A'), item('B', kind: null)]),
        backLabel: 'Board',
      );

      final dest = await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');

      expect(dest, isA<BackToOrigin>());
      expect(
        (dest! as BackToOrigin).banner,
        'Approved · A → Plan · Nothing left to review here',
      );
      expect(h.container.read(reviewQueueProvider).banner, isNull);
    });

    test('the walk never fetches the feed, even when the feed holds other '
        'rows for the board', () async {
      final feed = FakeFeedRepository([
        page([row('D', slug: 'b'), row('E', slug: 'b')]),
      ]);
      final h = harness(api: FakeDecisionApi(okTo('Plan')), feed: feed);
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(
        navContext: walk([item('A'), item('B', kind: null)]),
        backLabel: 'Board',
      );

      final dest = await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');

      expect(dest, isA<BackToOrigin>());
      expect(feed.calls, 0, reason: 'snapshot semantics (D3) — no refetch');
    });

    test(
      'reject lands on the next card with "Sent back · REF → Stage"',
      () async {
        final api = FakeDecisionApi(okTo('Spec'));
        final h = harness(api: api);
        final queue = h.container.read(reviewQueueProvider.notifier);
        queue.enter(
          navContext: walk([item('A'), item('C')]),
          backLabel: 'Board',
        );

        final dest = await queue.rejectCurrent(
          cardRef: 'A',
          boardSlug: 'b',
          note: 'x',
        );

        expect(dest, isA<ToCard>());
        expect((dest! as ToCard).item.ref, 'C');
        expect(
          h.container.read(reviewQueueProvider).banner,
          'Sent back · A → Spec',
        );
        expect(api.rejectedNotes, ['x']);
        expect(api.rejectedBoards, ['b']);
      },
    );

    test('rejecting the only card pops back to the origin', () async {
      final h = harness(api: FakeDecisionApi(okTo('Spec')));
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A')]), backLabel: 'Board');

      final dest = await queue.rejectCurrent(
        cardRef: 'A',
        boardSlug: 'b',
        note: 'x',
      );

      expect(dest, isA<BackToOrigin>());
      expect(
        (dest! as BackToOrigin).banner,
        'Sent back · A → Spec · Nothing left to review here',
      );
    });

    test(
      'not_in_review advances by the same rule with "Already handled"',
      () async {
        final h = harness(
          api: FakeDecisionApi(
            const DecisionFailed(
              'not_in_review',
              'This card is not in a review stage',
            ),
          ),
        );
        final queue = h.container.read(reviewQueueProvider.notifier);
        queue.enter(
          navContext: walk([item('A'), item('C')]),
          backLabel: 'Board',
        );

        final dest = await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');

        expect(dest, isA<ToCard>());
        expect((dest! as ToCard).item.ref, 'C');
        final state = h.container.read(reviewQueueProvider);
        expect(state.banner, 'Already handled · A');
        expect(state.error, isNull);
      },
    );

    test(
      'not_in_review with nothing left is bare "Already handled", no suffix',
      () async {
        final h = harness(
          api: FakeDecisionApi(
            const DecisionFailed(
              'not_in_review',
              'This card is not in a review stage',
            ),
          ),
        );
        final queue = h.container.read(reviewQueueProvider.notifier);
        queue.enter(navContext: walk([item('A')]), backLabel: 'Board');

        final dest = await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');

        expect(dest, isA<BackToOrigin>());
        expect((dest! as BackToOrigin).banner, 'Already handled · A');
      },
    );

    test('rejecting into not_in_review is "Already handled" too', () async {
      final h = harness(
        api: FakeDecisionApi(
          const DecisionFailed(
            'not_in_review',
            'This card is not in a review stage',
          ),
        ),
      );
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('C')]), backLabel: 'Board');

      final dest = await queue.rejectCurrent(
        cardRef: 'A',
        boardSlug: 'b',
        note: 'Please revise',
      );

      expect((dest! as ToCard).item.ref, 'C');
      expect(
        h.container.read(reviewQueueProvider).banner,
        'Already handled · A',
      );
    });

    test('a response with no stage drops the "→ Stage" part', () async {
      final h = harness(api: FakeDecisionApi());
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('C')]), backLabel: 'Board');

      await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');

      expect(h.container.read(reviewQueueProvider).banner, 'Approved · A');
    });

    test('a Needs-you origin walks onto a needs_input card', () async {
      final h = harness(api: FakeDecisionApi(okTo('Plan')));
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(
        navContext: walk([item('A'), item('B', kind: 'needs_input')]),
        backLabel: 'Needs you',
      );

      final dest = await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');

      expect(dest, isA<ToCard>());
      final to = dest! as ToCard;
      expect(to.item.ref, 'B');
      expect(to.path, '/cards/B?board=b&kind=needs_input&back=Needs+you');
      expect(h.container.read(reviewQueueProvider).needsYouOrigin, isTrue);
    });

    test('advanceAfter is synchronous and needs no decision', () {
      final h = harness(api: FakeDecisionApi());
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('C')]), backLabel: 'Board');

      final QueueDestination dest = queue.advanceAfter(
        banner: 'Approved · A',
        decidedRef: 'A',
      );

      expect((dest as ToCard).item.ref, 'C');
    });
  });

  group('routeFor — the one card-route rule', () {
    test('no kind, no back label → just ref and board', () {
      expect(
        routeFor(const CardNavItem(ref: 'X', boardSlug: 'b'), backLabel: null),
        '/cards/X?board=b',
      );
    });

    test('kind and an encoded back label ride along', () {
      expect(
        routeFor(
          const CardNavItem(ref: 'X', boardSlug: 'b', kind: 'failed'),
          backLabel: 'Needs you',
        ),
        '/cards/X?board=b&kind=failed&back=Needs+you',
      );
    });

    test('an empty back label adds no back param', () {
      expect(
        routeFor(
          const CardNavItem(ref: 'X', boardSlug: 'b'),
          backLabel: '',
        ),
        '/cards/X?board=b',
      );
    });
  });

  group('enter', () {
    test('sits on the context\'s current card with its back label', () {
      final h = harness(api: FakeDecisionApi());
      final queue = h.container.read(reviewQueueProvider.notifier);
      final ctx = walk([item('A'), item('B'), item('C')], 1);

      queue.enter(navContext: ctx, backLabel: 'Needs you');

      final state = h.container.read(reviewQueueProvider);
      expect(state.navContext, same(ctx));
      expect(state.current!.ref, 'B');
      expect(state.backLabel, 'Needs you');
      expect(state.needsYouOrigin, isTrue);
    });

    test('a Board origin is not a Needs-you origin', () {
      final h = harness(api: FakeDecisionApi());
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A')]), backLabel: 'Board');

      expect(h.container.read(reviewQueueProvider).needsYouOrigin, isFalse);
    });

    test('clears a lingering banner, error and planPaused', () async {
      final api = FakeDecisionApi();
      final h = harness(api: api);
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('C')]), backLabel: 'Board');
      await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');
      expect(h.container.read(reviewQueueProvider).banner, isNotNull);
      api.result = const DecisionFailed(planPausedCode, 'paused');
      await queue.approveCurrent(cardRef: 'C', boardSlug: 'b');
      await queue.approveCurrent(cardRef: 'Z', boardSlug: 'b'); // error
      final dirty = h.container.read(reviewQueueProvider);
      expect(dirty.planPaused, isTrue);
      expect(dirty.error, isNotNull);

      queue.enter(navContext: walk([item('X')]), backLabel: 'Board');

      final state = h.container.read(reviewQueueProvider);
      expect(state.banner, isNull);
      expect(state.error, isNull);
      expect(state.planPaused, isFalse);
      expect(state.current!.ref, 'X');
    });
  });

  test('takeBanner hands the banner over exactly once', () async {
    final h = harness(api: FakeDecisionApi());
    final queue = h.container.read(reviewQueueProvider.notifier);
    queue.enter(navContext: walk([item('A'), item('B')]), backLabel: 'Board');
    await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');

    expect(queue.takeBanner(), 'Approved · A');
    expect(
      queue.takeBanner(),
      isNull,
      reason: 'the next screen must not re-show it',
    );
  });

  group('guards', () {
    test('approving with a ref the queue is not sitting on errors instead of '
        'approving whatever the cursor points at', () async {
      final api = FakeDecisionApi();
      final h = harness(api: api);
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('B')]), backLabel: 'Board');

      final dest = await queue.approveCurrent(cardRef: 'B', boardSlug: 'b');

      expect(dest, isNull);
      expect(
        api.approved,
        isEmpty,
        reason: 'approve is irreversible — never fire it at the wrong card',
      );
      expect(h.container.read(reviewQueueProvider).error, isNotNull);
      expect(h.container.read(reviewQueueProvider).current!.ref, 'A');
    });

    test('approving a board slug the queue disagrees with errors the same '
        'way (refs are only unique within a board)', () async {
      final api = FakeDecisionApi();
      final h = harness(api: api);
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A')]), backLabel: 'Board');

      final dest = await queue.approveCurrent(
        cardRef: 'A',
        boardSlug: 'other-board',
      );

      expect(dest, isNull);
      expect(api.approved, isEmpty);
      expect(h.container.read(reviewQueueProvider).error, isNotNull);
    });

    test('approving against an empty queue errors instead of returning null '
        'with no signal', () async {
      final h = harness(api: FakeDecisionApi());
      final queue = h.container.read(reviewQueueProvider.notifier);
      // No enter() — a genuine cold deep link before anything seeded.

      final dest = await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');

      expect(dest, isNull);
      expect(h.container.read(reviewQueueProvider).error, isNotNull);
    });

    test('rejecting with a ref the queue is not sitting on errors instead of '
        'silently no-opping', () async {
      final api = FakeDecisionApi();
      final h = harness(api: api);
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('B')]), backLabel: 'Board');

      final dest = await queue.rejectCurrent(
        cardRef: 'B',
        boardSlug: 'b',
        note: 'Wrong card',
      );

      expect(dest, isNull);
      expect(api.rejected, isEmpty);
      expect(h.container.read(reviewQueueProvider).error, isNotNull);
      expect(h.container.read(reviewQueueProvider).current!.ref, 'A');
    });

    test('rejecting a board slug the queue disagrees with errors the same '
        'way', () async {
      final h = harness(api: FakeDecisionApi());
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A')]), backLabel: 'Board');

      final dest = await queue.rejectCurrent(
        cardRef: 'A',
        boardSlug: 'other-board',
        note: 'Wrong board',
      );

      expect(dest, isNull);
      expect(h.container.read(reviewQueueProvider).error, isNotNull);
    });

    test('rejecting against an empty queue (a genuine cold deep link) errors '
        'instead of returning null with no signal', () async {
      final h = harness(api: FakeDecisionApi());
      final queue = h.container.read(reviewQueueProvider.notifier);

      final dest = await queue.rejectCurrent(
        cardRef: 'A',
        boardSlug: 'b',
        note: 'Needs error handling',
      );

      expect(dest, isNull);
      expect(h.container.read(reviewQueueProvider).error, isNotNull);
    });

    test('a second approve during an in-flight decision issues no second '
        'POST', () async {
      final api = BlockedDecisionApi();
      final h = harness(api: api);
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('B')]), backLabel: 'Board');

      final first = queue.approveCurrent(cardRef: 'A', boardSlug: 'b');
      final second = await queue.approveCurrent(
        cardRef: 'A',
        boardSlug: 'b',
      ); // the double-tap

      expect(api.calls, 1);
      expect(second, isNull, reason: 'the second tap must not navigate either');

      api.completer.complete(const DecisionOk({}));
      expect(((await first)! as ToCard).item.ref, 'B');
      expect(h.container.read(reviewQueueProvider).inFlight, isFalse);
    });

    test('a second reject during an in-flight decision issues no second '
        'POST', () async {
      final api = BlockedDecisionApi();
      final h = harness(api: api);
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('B')]), backLabel: 'Board');

      final first = queue.rejectCurrent(
        cardRef: 'A',
        boardSlug: 'b',
        note: 'first',
      );
      final second = await queue.rejectCurrent(
        cardRef: 'A',
        boardSlug: 'b',
        note: 'second',
      );

      expect(api.calls, 1);
      expect(second, isNull);

      api.completer.complete(const DecisionOk({}));
      expect(((await first)! as ToCard).item.ref, 'B');
      expect(h.container.read(reviewQueueProvider).inFlight, isFalse);
    });

    test('a 401 signs out — the router does the rest', () async {
      final h = harness(
        api: FakeDecisionApi(
          const DecisionFailed('unauthorized', 'Invalid or missing user token'),
        ),
      );
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A')]), backLabel: 'Board');

      expect(await queue.approveCurrent(cardRef: 'A', boardSlug: 'b'), isNull);
      expect(h.auth.signOutCalls, 1);
    });

    test('rejecting on a 401 signs out — the router does the rest', () async {
      final h = harness(
        api: FakeDecisionApi(
          const DecisionFailed('unauthorized', 'Invalid or missing user token'),
        ),
      );
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A')]), backLabel: 'Board');

      expect(
        await queue.rejectCurrent(
          cardRef: 'A',
          boardSlug: 'b',
          note: 'Please revise',
        ),
        isNull,
      );
      expect(h.auth.signOutCalls, 1);
    });

    test('a network failure stays put and surfaces the message', () async {
      final h = harness(
        api: FakeDecisionApi(
          const DecisionFailed(
            'network',
            'Network error — could not reach Hamaca.',
          ),
        ),
      );
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('B')]), backLabel: 'Board');

      final dest = await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');

      expect(
        dest,
        isNull,
        reason: 'a failed decision must never advance the queue',
      );
      final state = h.container.read(reviewQueueProvider);
      expect(state.current!.ref, 'A');
      expect(state.error, 'Network error — could not reach Hamaca.');
      expect(state.banner, isNull);
    });

    test('an ambiguous_ref surfaces the server message verbatim and does not '
        'advance', () async {
      final h = harness(
        api: FakeDecisionApi(
          const DecisionFailed(
            'ambiguous_ref',
            'That ref matches cards on more than one of your boards — pass board: <slug>',
          ),
        ),
      );
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('B')]), backLabel: 'Board');

      expect(await queue.approveCurrent(cardRef: 'A', boardSlug: 'b'), isNull);
      expect(
        h.container.read(reviewQueueProvider).error,
        'That ref matches cards on more than one of your boards — pass board: <slug>',
      );
    });
  });

  group('RE466: a plan_paused refusal', () {
    const paused = DecisionFailed(
      planPausedCode,
      "This board's plan is paused.",
    );

    test('stays put and flags planPaused instead of an error', () async {
      final h = harness(api: FakeDecisionApi(paused));
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('B')]), backLabel: 'Board');

      final dest = await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');

      expect(dest, isNull);
      final state = h.container.read(reviewQueueProvider);
      expect(state.planPaused, isTrue);
      expect(state.error, isNull, reason: 'no generic snackbar + Retry');
      expect(state.current!.ref, 'A');
      expect(state.inFlight, isFalse);
    });

    test('a fresh approve clears planPaused as soon as it starts', () async {
      final fake = FakeDecisionApi(paused);
      final h = harness(api: fake);
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('B')]), backLabel: 'Board');
      await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');
      expect(h.container.read(reviewQueueProvider).planPaused, isTrue);

      fake.result = const DecisionOk({});
      final pending = queue.approveCurrent(cardRef: 'A', boardSlug: 'b');
      expect(
        h.container.read(reviewQueueProvider).planPaused,
        isFalse,
        reason: 'cleared when the approve starts, not when it lands',
      );
      await pending;
      expect(h.container.read(reviewQueueProvider).planPaused, isFalse);
      expect(fake.approved, ['A', 'A']);
    });

    test('a fresh reject clears planPaused as soon as it starts', () async {
      final fake = FakeDecisionApi(paused);
      final h = harness(api: fake);
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('B')]), backLabel: 'Board');
      await queue.rejectCurrent(cardRef: 'A', boardSlug: 'b', note: 'fix it');
      expect(h.container.read(reviewQueueProvider).planPaused, isTrue);

      fake.result = const DecisionOk({});
      final pending = queue.rejectCurrent(
        cardRef: 'A',
        boardSlug: 'b',
        note: 'fix it',
      );
      expect(h.container.read(reviewQueueProvider).planPaused, isFalse);
      await pending;
    });

    test('clearError also clears planPaused', () async {
      final h = harness(api: FakeDecisionApi(paused));
      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: walk([item('A'), item('B')]), backLabel: 'Board');
      await queue.approveCurrent(cardRef: 'A', boardSlug: 'b');
      expect(h.container.read(reviewQueueProvider).planPaused, isTrue);

      queue.clearError();

      expect(h.container.read(reviewQueueProvider).planPaused, isFalse);
    });
  });

  group('RLY-128 D2: the live inbox is reconciled in the background', () {
    CardNavContext relayWalk() =>
        walk([item('RLY-A', slug: 'relay'), item('RLY-B', slug: 'relay')]);

    test('a mid-queue approve drops the row from the live inbox immediately '
        'and fires one background reconcile', () async {
      final feed = StagedFeedRepository(page([row('RLY-A'), row('RLY-B')]));
      final h = harness(api: FakeDecisionApi(), feed: feed);
      await h.container.read(feedControllerProvider.future);
      expect(feed.calls, 1);

      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: relayWalk(), backLabel: 'Needs you');
      final dest = await queue.approveCurrent(
        cardRef: 'RLY-A',
        boardSlug: 'relay',
      );

      expect((dest! as ToCard).item.ref, 'RLY-B');
      // Optimistic: gone even though the reconcile hasn't answered yet.
      final inbox = h.container.read(feedControllerProvider).value!;
      expect(inbox.rows.map((r) => r.ref), ['RLY-B']);
      expect(inbox.count, 1);
      expect(feed.calls, 2, reason: 'the background reconcile fired');

      // The reconcile lands and is authoritative.
      feed.pending.complete(page([row('RLY-B')]));
      await pumpEventQueue();
      expect(
        h.container.read(feedControllerProvider).value!.rows.map((r) => r.ref),
        ['RLY-B'],
      );
    });

    test('a background reconcile that fails leaves the optimistic removal '
        'intact instead of flipping the inbox to the error screen', () async {
      final feed = StagedFeedRepository(page([row('RLY-A'), row('RLY-B')]));
      final h = harness(api: FakeDecisionApi(), feed: feed);
      await h.container.read(feedControllerProvider.future);

      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: relayWalk(), backLabel: 'Needs you');
      await queue.approveCurrent(cardRef: 'RLY-A', boardSlug: 'relay');

      feed.pending.completeError(const ApiException('down'));
      await pumpEventQueue();

      final inbox = h.container.read(feedControllerProvider);
      expect(inbox.hasError, isFalse);
      expect(inbox.value!.rows.map((r) => r.ref), ['RLY-B']);
    });

    test('an already-handled 422 also drops the row — either way it no '
        'longer needs you', () async {
      final feed = StagedFeedRepository(page([row('RLY-A'), row('RLY-B')]));
      final h = harness(
        api: FakeDecisionApi(
          const DecisionFailed(
            'not_in_review',
            'This card is not in a review stage',
          ),
        ),
        feed: feed,
      );
      await h.container.read(feedControllerProvider.future);

      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: relayWalk(), backLabel: 'Needs you');
      await queue.approveCurrent(cardRef: 'RLY-A', boardSlug: 'relay');

      expect(
        h.container.read(feedControllerProvider).value!.rows.map((r) => r.ref),
        ['RLY-B'],
      );
      expect(feed.calls, 2);
    });

    test('a real failure touches neither the inbox nor the network', () async {
      final feed = StagedFeedRepository(page([row('RLY-A'), row('RLY-B')]));
      final h = harness(
        api: FakeDecisionApi(
          const DecisionFailed(
            'network',
            'Network error — could not reach Hamaca.',
          ),
        ),
        feed: feed,
      );
      await h.container.read(feedControllerProvider.future);

      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: relayWalk(), backLabel: 'Needs you');
      final dest = await queue.approveCurrent(
        cardRef: 'RLY-A',
        boardSlug: 'relay',
      );

      expect(dest, isNull);
      expect(
        h.container.read(feedControllerProvider).value!.rows.map((r) => r.ref),
        ['RLY-A', 'RLY-B'],
      );
      expect(feed.calls, 1, reason: 'no reconcile for an unsettled decision');
    });

    test('a cold container pays nothing — no live inbox means no reconcile '
        'fetch', () async {
      final feed = FakeFeedRepository();
      final h = harness(api: FakeDecisionApi(), feed: feed);

      final queue = h.container.read(reviewQueueProvider.notifier);
      queue.enter(navContext: relayWalk(), backLabel: 'Needs you');
      await queue.approveCurrent(cardRef: 'RLY-A', boardSlug: 'relay');

      expect(feed.calls, 0);
    });
  });
}
