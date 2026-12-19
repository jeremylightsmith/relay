import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:relay_mobile/api/plan_paused.dart';
import 'package:relay_mobile/app/messenger.dart';
import 'package:relay_mobile/app/theme.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';
import 'package:relay_mobile/features/card/card_nav_context.dart';
import 'package:relay_mobile/features/card/card_screen.dart';
import 'package:relay_mobile/features/decisions/decision_api.dart';
import 'package:relay_mobile/features/decisions/reject_note_screen.dart';
import 'package:relay_mobile/features/decisions/review_queue.dart';
import 'package:relay_mobile/features/needs_you/feed_repository.dart';
import 'package:relay_mobile/features/voice/voice_engines.dart';

import 'review_queue_test.dart'
    show FakeDecisionApi, FakeFeedRepository, item, okTo, walk;
import 'support/fake_auth.dart';
import 'support/fake_voice_transcriber.dart';

final _input = find.byKey(const Key('reject_note_input'));
final _send = find.byKey(const Key('reject_send'));

FilledButton _sendButton(WidgetTester tester) =>
    tester.widget<FilledButton>(_send);

GoRouter _router({
  String initialLocation = '/cards/RLY-A',
  VoiceEngines? voice,
}) => GoRouter(
  initialLocation: initialLocation,
  routes: [
    GoRoute(
      path: '/needs-you',
      builder: (c, s) =>
          const Scaffold(body: Text('inbox', key: Key('inbox_stub'))),
    ),
    GoRoute(
      path: '/cards/:ref',
      builder: (c, s) => Scaffold(
        body: Text(
          'card ${s.pathParameters['ref']}',
          key: const Key('card_stub'),
        ),
      ),
    ),
    GoRoute(
      path: '/card/:ref/reject',
      builder: (c, s) => RejectNoteScreen(
        cardRef: s.pathParameters['ref']!,
        boardSlug: s.uri.queryParameters['board'] ?? '',
        voice: voice,
      ),
    ),
  ],
);

/// Signed-in by default so `rejectCurrent`'s `unauthorized` arm has an
/// `authProvider` to sign out — tests that care about that pass their own [auth].
FakeAuthController _signedInAuth() => FakeAuthController(
  const AuthState(status: AuthStatus.signedIn, token: 'relayu_t'),
);

Future<GoRouter> pumpReject(
  WidgetTester tester, {
  required DecisionApi api,
  FeedRepository? feed,
  FakeAuthController? auth,
  String initialLocation = '/cards/RLY-A',
  bool seedQueue = true,
  VoiceEngines? voice,
}) async {
  final container = ProviderContainer(
    overrides: [
      decisionApiProvider.overrideWithValue(api),
      feedRepositoryProvider.overrideWithValue(feed ?? FakeFeedRepository()),
      authProvider.overrideWith(() => auth ?? _signedInAuth()),
    ],
  );
  addTearDown(container.dispose);
  if (seedQueue) {
    container
        .read(reviewQueueProvider.notifier)
        .enter(
          navContext: walk([
            item('RLY-A', slug: 'relay'),
            item('RLY-B', slug: 'relay'),
          ]),
        );
  }

  final router = _router(initialLocation: initialLocation, voice: voice);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(theme: RelayTheme.light, routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  if (initialLocation != '/card/RLY-A/reject?board=relay') {
    router.push('/card/RLY-A/reject?board=relay');
    await tester.pumpAndSettle();
  }
  return router;
}

void main() {
  group('CORE-07 fidelity', () {
    testWidgets('the nav title reads "Send back", not "Reject"', (
      tester,
    ) async {
      await pumpReject(tester, api: FakeDecisionApi());

      expect(
        tester.widget<Text>(find.byKey(const Key('reject_nav_title'))).data,
        'Send back',
      );
      expect(find.text('Reject'), findsNothing);
    });

    testWidgets('the body copy bolds "required"', (tester) async {
      await pumpReject(tester, api: FakeDecisionApi());

      final copy = tester.widget<Text>(
        find.byKey(const Key('reject_body_copy')),
      );
      expect(
        copy.textSpan!.toPlainText(),
        'Tell Hamaca AI what to fix. A note is required so it can revise.',
      );
      final bolded = (copy.textSpan! as TextSpan).children!
          .cast<TextSpan>()
          .firstWhere((s) => s.text == 'required');
      expect(bolded.style!.fontWeight, FontWeight.w700);
    });

    testWidgets(
      'the note field carries the artboard border, radius and min-height',
      (tester) async {
        await pumpReject(tester, api: FakeDecisionApi());

        final field = tester.widget<Container>(
          find.byKey(const Key('reject_note_field')),
        );
        final deco = field.decoration! as BoxDecoration;
        expect(
          deco.border,
          Border.all(color: RelayTheme.relayRejectBorder, width: 1.5),
        );
        expect(deco.borderRadius, BorderRadius.circular(12));
        expect(field.constraints!.minHeight, 120);
      },
    );

    testWidgets('the placeholder reads "Reason…"', (tester) async {
      await pumpReject(tester, api: FakeDecisionApi());

      final input = tester.widget<TextField>(_input);
      expect(input.decoration!.hintText, 'Reason…');
      expect(
        input.maxLines,
        isNull,
        reason: 'the artboard field is multi-line',
      );
    });

    testWidgets('the hint restores the artboard copy now the mic is live', (
      tester,
    ) async {
      await pumpReject(tester, api: FakeDecisionApi());

      expect(
        find.text('Add a reason to continue · or dictate it'),
        findsOneWidget,
      );
    });

    testWidgets(
      'the mic keeps the artboard geometry, now in the live violet trio',
      (tester) async {
        await pumpReject(tester, api: FakeDecisionApi());

        final mic = tester.widget<Container>(
          find
              .descendant(
                of: find.byKey(const Key('reject_mic')),
                matching: find.byType(Container),
              )
              .first,
        );
        expect(mic.constraints, BoxConstraints.tight(const Size(30, 30)));
        final deco = mic.decoration! as BoxDecoration;
        expect(deco.shape, BoxShape.circle);
        expect(deco.color, RelayTheme.relayMicFill);
        expect(deco.border, Border.all(color: RelayTheme.relayMicBorder));

        // The artboard anchors the mic 10px off the note field's own border —
        // not 10px off the 12px text padding, which would drift it to 22px.
        final fieldRect = tester.getRect(
          find.byKey(const Key('reject_note_field')),
        );
        final micRect = tester.getRect(find.byKey(const Key('reject_mic')));
        const borderWidth = 1.5;
        expect(fieldRect.right - micRect.right, closeTo(10 + borderWidth, 0.1));
        expect(
          fieldRect.bottom - micRect.bottom,
          closeTo(10 + borderWidth, 0.1),
        );
      },
    );

    testWidgets('dictating into the note enables Send back and never '
        'submits (RE467)', (tester) async {
      final api = FakeDecisionApi();
      final fake = FakeVoiceTranscriber();
      await pumpReject(tester, api: api, voice: fake.engines);

      expect(_sendButton(tester).onPressed, isNull, reason: 'empty note');

      await tester.tap(find.byKey(const Key('reject_mic')));
      await tester.pump();
      await tester.pump();
      fake.emitResult('not quite, the copy is wrong', isFinal: true);
      await tester.pump();
      await tester.tap(find.byKey(const Key('dictation_stop')));
      await tester.pumpAndSettle();

      final input = tester.widget<TextField>(_input);
      expect(input.controller!.text, 'not quite, the copy is wrong');
      expect(
        api.rejected,
        isEmpty,
        reason: 'dictation fills; the human still sends (D6)',
      );
      expect(
        _sendButton(tester).onPressed,
        isNotNull,
        reason: 'dictated text must enable Send back like typed text does',
      );
    });

    testWidgets('the disabled button wears the artboard disabled treatment', (
      tester,
    ) async {
      await pumpReject(tester, api: FakeDecisionApi());

      final style = _sendButton(tester).style!;
      expect(
        style.backgroundColor!.resolve({WidgetState.disabled}),
        RelayTheme.relayRejectDisabledBg,
      );
      expect(
        style.foregroundColor!.resolve({WidgetState.disabled}),
        RelayTheme.relayRejectDisabledFg,
      );
      expect(style.backgroundColor!.resolve({}), RelayTheme.relayReject);
    });
  });

  testWidgets('Send back is disabled while the note is blank or whitespace', (
    tester,
  ) async {
    await pumpReject(tester, api: FakeDecisionApi());

    expect(_sendButton(tester).onPressed, isNull, reason: 'empty');

    await tester.enterText(_input, '   ');
    await tester.pump();
    expect(_sendButton(tester).onPressed, isNull, reason: 'whitespace-only');

    await tester.enterText(_input, 'Needs error handling');
    await tester.pump();
    expect(_sendButton(tester).onPressed, isNotNull);
  });

  testWidgets(
    'sending posts the note and board slug and auto-advances to the next item',
    (tester) async {
      final api = FakeDecisionApi();
      await pumpReject(tester, api: api);

      await tester.enterText(_input, 'Needs error handling');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();

      expect(api.rejected, ['RLY-A']);
      expect(api.rejectedNotes, ['Needs error handling']);
      expect(api.rejectedBoards, ['relay']);
      expect(find.text('card RLY-B'), findsOneWidget);
      expect(_send, findsNothing, reason: 'the reject screen is gone');
      expect(
        find.text('card RLY-A'),
        findsNothing,
        reason: 'RLY-A was replaced, not stacked under RLY-B',
      );
    },
  );

  testWidgets('sending trims the note before it reaches the server', (
    tester,
  ) async {
    final api = FakeDecisionApi();
    await pumpReject(tester, api: api);

    await tester.enterText(_input, '  fix it  ');
    await tester.pump();
    await tester.tap(_send);
    await tester.pumpAndSettle();

    expect(api.rejectedNotes, ['fix it']);
  });

  testWidgets('a failure keeps the typed note and shows the server message', (
    tester,
  ) async {
    final api = FakeDecisionApi(
      const DecisionFailed(
        'network',
        'Network error — could not reach Hamaca.',
      ),
    );
    await pumpReject(tester, api: api);

    await tester.enterText(_input, 'Please revise');
    await tester.pump();
    await tester.tap(_send);
    await tester.pumpAndSettle();

    // Never silently discard a typed note.
    expect(find.text('Please revise'), findsOneWidget);
    expect(
      find.text('Network error — could not reach Hamaca.'),
      findsOneWidget,
    );
    expect(find.text('card RLY-B'), findsNothing, reason: 'must not advance');
    expect(_sendButton(tester).onPressed, isNotNull, reason: 'retryable');
  });

  testWidgets(
    'RE466: a plan_paused refusal shows the read-only notice inline and stays',
    (tester) async {
      final api = FakeDecisionApi(
        const DecisionFailed('plan_paused', "This board's plan is paused."),
      );
      await pumpReject(tester, api: api);

      await tester.enterText(_input, 'Please revise');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();

      expect(
        tester.widget<Text>(find.byKey(const Key('reject_plan_paused'))).data,
        planPausedMessage,
      );
      expect(_input, findsOneWidget, reason: 'the screen does not pop');
      expect(find.text('Please revise'), findsOneWidget);
      expect(find.text('card RLY-B'), findsNothing);
      expect(find.byKey(const Key('reject_error')), findsNothing);
    },
  );

  testWidgets(
    'a 401 mid-note follows the same policy as approve: signed out, no dead-end error',
    (tester) async {
      final api = FakeDecisionApi(
        const DecisionFailed('unauthorized', 'Invalid or missing user token'),
      );
      final auth = _signedInAuth();
      await pumpReject(tester, api: api, auth: auth);

      await tester.enterText(_input, 'Please revise');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();

      expect(auth.signOutCalls, 1);
      // Unlike a generic failure, this must not strand the human on a screen
      // that keeps 401ing on retry — there is no inline error to retry against.
      expect(find.byKey(const Key('reject_error')), findsNothing);
      expect(
        find.text('Invalid or missing user token'),
        findsNothing,
        reason:
            'the router (production side) sends a signed-out user to /welcome',
      );
    },
  );

  testWidgets(
    'a 422 not_in_review advances like approve\'s "Already handled", not an error',
    (tester) async {
      final api = FakeDecisionApi(
        const DecisionFailed(
          'not_in_review',
          'This card is not in a review stage',
        ),
      );
      await pumpReject(tester, api: api);

      await tester.enterText(_input, 'Please revise');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();

      expect(find.text('card RLY-B'), findsOneWidget);
      expect(_send, findsNothing, reason: 'the reject screen is gone');
    },
  );

  testWidgets(
    'nothing to pop (a queue seeded but no back-stack) still advances after '
    'sending',
    (tester) async {
      final api = FakeDecisionApi();
      await pumpReject(
        tester,
        api: api,
        initialLocation: '/card/RLY-A/reject?board=relay',
      );

      await tester.enterText(_input, 'Needs error handling');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();

      expect(api.rejected, ['RLY-A']);
      expect(find.text('card RLY-B'), findsOneWidget);
    },
  );

  testWidgets(
    'a stale error from an earlier failed decision does not linger onto a '
    'fresh visit to this screen',
    (tester) async {
      final api = FakeDecisionApi(
        const DecisionFailed(
          'network',
          'Network error — could not reach Hamaca.',
        ),
      );
      final router = await pumpReject(tester, api: api);

      await tester.enterText(_input, 'Please revise');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('reject_error')), findsOneWidget);

      // Leave the reject screen and come back — a fresh visit, nothing done yet.
      router.pop();
      await tester.pumpAndSettle();
      router.push('/card/RLY-A/reject?board=relay');
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('reject_error')),
        findsNothing,
        reason: 'the human has not done anything on this fresh visit yet',
      );
    },
  );

  testWidgets(
    'a genuine cold deep link — the queue holds nothing at all — errors '
    'instead of leaving Send back a dead-end button',
    (tester) async {
      final api = FakeDecisionApi();
      await pumpReject(
        tester,
        api: api,
        initialLocation: '/card/RLY-A/reject?board=relay',
        seedQueue: false,
      );

      await tester.enterText(_input, 'Needs error handling');
      await tester.pump();
      expect(
        _sendButton(tester).onPressed,
        isNotNull,
        reason: 'the button has no way to know the queue is empty upfront',
      );

      await tester.tap(_send);
      await tester.pumpAndSettle();

      expect(api.rejected, isEmpty, reason: 'nothing to reject against');
      expect(
        find.text('Needs error handling'),
        findsOneWidget,
        reason: 'the typed note must not be silently discarded',
      );
      expect(
        find.byKey(const Key('reject_error')),
        findsOneWidget,
        reason: 'must not stay silently inert forever',
      );
      expect(_send, findsOneWidget, reason: 'still on the reject screen');
    },
  );

  group('RE532: Send back follows the origin list', () {
    /// The real card host over a `/board` origin, so the walk's landing
    /// [CardScreen] (and its ‹ › context) is observable.
    Future<void> pumpHost(
      WidgetTester tester, {
      required DecisionApi api,
      required CardNavContext navContext,
    }) async {
      final container = ProviderContainer(
        overrides: [
          decisionApiProvider.overrideWithValue(api),
          feedRepositoryProvider.overrideWithValue(FakeFeedRepository()),
          authProvider.overrideWith(_signedInAuth),
        ],
      );
      addTearDown(container.dispose);
      final router = GoRouter(
        initialLocation: '/board',
        routes: [
          GoRoute(
            path: '/board',
            builder: (c, s) =>
                const Scaffold(body: Text('board', key: Key('board_stub'))),
          ),
          GoRoute(
            path: '/cards/:ref',
            builder: (c, s) => CardScreen(
              cardRef: s.pathParameters['ref']!,
              boardSlug: s.uri.queryParameters['board'] ?? '',
              kind: s.uri.queryParameters['kind'],
              backLabel: s.uri.queryParameters['back'],
              navContext: s.extra as CardNavContext?,
              bodyBuilder: (_) => const Text('card body'),
            ),
          ),
          GoRoute(
            path: '/card/:ref/reject',
            builder: (c, s) => RejectNoteScreen(
              cardRef: s.pathParameters['ref']!,
              boardSlug: s.uri.queryParameters['board'] ?? '',
            ),
          ),
        ],
      );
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
      await tester.pumpAndSettle();
      router.push(
        '/cards/A?board=b&kind=in_review&back=Board',
        extra: navContext,
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('card_reject')));
      await tester.pumpAndSettle();
      await tester.enterText(_input, 'nope');
      await tester.pump();
      await tester.tap(_send);
      await tester.pumpAndSettle();
    }

    Finder snack(String text) =>
        find.descendant(of: find.byType(SnackBar), matching: find.text(text));

    testWidgets('lands on the next card needing review with its context', (
      tester,
    ) async {
      await pumpHost(
        tester,
        api: FakeDecisionApi(okTo('Spec')),
        navContext: walk([item('A'), item('C')]),
      );

      expect(_send, findsNothing, reason: 'the reject screen is gone');
      expect(find.byType(CardScreen), findsOneWidget, reason: 'A was replaced');
      final card = tester.widget<CardScreen>(find.byType(CardScreen));
      expect(card.cardRef, 'C');
      expect(card.navContext, isNotNull);
      expect(snack('Sent back · A → Spec'), findsOneWidget);
    });

    testWidgets('with nothing left, pops back to the origin with the toast', (
      tester,
    ) async {
      await pumpHost(
        tester,
        api: FakeDecisionApi(okTo('Spec')),
        navContext: walk([item('A')]),
      );

      expect(_send, findsNothing);
      expect(find.byType(CardScreen), findsNothing);
      expect(find.byKey(const Key('board_stub')), findsOneWidget);
      expect(
        snack('Sent back · A → Spec · Nothing left to review here'),
        findsOneWidget,
      );
    });
  });
}
