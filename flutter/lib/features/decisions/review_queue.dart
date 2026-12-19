import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/plan_paused.dart';
import '../auth/auth_controller.dart';
import '../card/card_nav_context.dart';
import '../card/card_screen.dart';
import '../needs_you/feed_controller.dart';
import 'decision_api.dart';

class ReviewQueueState {
  const ReviewQueueState({
    this.navContext,
    this.backLabel,
    this.banner,
    this.error,
    this.inFlight = false,
    this.planPaused = false,
  });

  /// The list the human is walking — the very ‹ › context the card was opened
  /// with (RE532: one list, not two), sitting on the card on screen.
  final CardNavContext? navContext;

  /// The origin's back label ([CardScreen.backFromBoard] /
  /// [CardScreen.backFromNeedsYou]); it rides onto every card the walk lands on
  /// and decides which kinds the walk stops at.
  final String? backLabel;

  /// Consumed by the *next* screen (via [ReviewQueue.takeBanner]), so "Approved ·
  /// RLY-42 → Plan" lands over the card you arrive at — never over a screen about
  /// to be replaced.
  final String? banner;

  /// Shown on the screen we stayed on, because the decision failed.
  final String? error;

  /// A decision is in flight. Approve/reject are irreversible and have no domain
  /// undo, so this is the double-tap guard (RLY-100 revisits mis-tap protection).
  final bool inFlight;

  /// RE466: the last decision was refused because the board's plan is paused.
  /// Deliberately *not* [error]: the card screen's snackbar + Retry fires on
  /// [error], and retrying a paused board only loops. The decision surfaces
  /// render [planPausedMessage] inline instead.
  final bool planPaused;

  CardNavItem? get current => navContext?.current;

  /// Opened from the Needs-you inbox, whose walk also stops at needs_input cards
  /// ([CardNavContext.walkKinds]).
  bool get needsYouOrigin => backLabel == CardScreen.backFromNeedsYou;

  ReviewQueueState copyWith({
    CardNavContext? navContext,
    String? backLabel,
    String? banner,
    String? error,
    bool? inFlight,
    bool? planPaused,
    bool clearBanner = false,
    bool clearError = false,
  }) => ReviewQueueState(
    navContext: navContext ?? this.navContext,
    backLabel: backLabel ?? this.backLabel,
    banner: clearBanner ? null : (banner ?? this.banner),
    error: clearError ? null : (error ?? this.error),
    inFlight: inFlight ?? this.inFlight,
    planPaused: planPaused ?? this.planPaused,
  );
}

/// Where a settled decision sends the human (RE532). Sealed so [navigateQueue]
/// handles both arms.
sealed class QueueDestination {
  const QueueDestination();
}

/// The next card in the origin list that still needs review. [navContext] is the
/// shrunken list sitting on [item] — pushed as the route's `extra`, so ‹ › keep
/// working and the landing card leaves the queue as is (see `CardScreen`'s seed).
final class ToCard extends QueueDestination {
  const ToCard({
    required this.item,
    required this.navContext,
    required this.path,
  });

  final CardNavItem item;
  final CardNavContext navContext;
  final String path;
}

/// Nothing left to review in the origin list: pop back to it and toast [banner].
final class BackToOrigin extends QueueDestination {
  const BackToOrigin({required this.banner});

  final String banner;
}

/// The review walk: decide, advance to the next card that still needs review,
/// repeat until nothing in the origin list does.
///
/// **A snapshot, not a live list** (D3). The list is the one the card was opened
/// from — a board column or the Needs-you inbox, as the human saw it — and the
/// walk never refetches it: a card blocked *while you were deciding* must not
/// jump the line and reorder the walk under you. The decided card leaves the
/// list ([CardNavContext.afterDecision]), so ‹ › step through what is left.
///
/// Reused by RLY-89 for the needs-input auto-advance, so the name and shape are a
/// published contract.
class ReviewQueue extends Notifier<ReviewQueueState> {
  @override
  ReviewQueueState build() => const ReviewQueueState();

  /// Start a fresh walk over [navContext], opened from [backLabel]'s list.
  /// Clears any lingering banner, error and planPaused.
  void enter({required CardNavContext navContext, String? backLabel}) {
    state = ReviewQueueState(navContext: navContext, backLabel: backLabel);
  }

  /// Approve the current item. Returns where to go, or null to stay put.
  ///
  /// [cardRef] and [boardSlug] are what the *screen* believes it is approving —
  /// the card host is reachable by a push deep link, so the route can disagree
  /// with `state.current` (see [rejectCurrent], which grew this guard first).
  /// Approve is irreversible and refs are only unique within a board, so a
  /// mismatch surfaces as [ReviewQueueState.error] and issues no POST — never a
  /// silent approve of whatever the cursor happens to sit on.
  Future<QueueDestination?> approveCurrent({
    required String cardRef,
    required String boardSlug,
  }) async {
    if (state.inFlight) return null;
    final item = state.current;
    if (item == null || item.ref != cardRef || item.boardSlug != boardSlug) {
      state = state.copyWith(
        error:
            "This card isn't in your queue anymore — go back to Needs you "
            'and try again.',
      );
      return null;
    }

    state = state.copyWith(inFlight: true, planPaused: false, clearError: true);
    try {
      final result = await ref
          .read(decisionApiProvider)
          .approve(ref: item.ref, boardSlug: item.boardSlug);
      return await _settle(result, item, okVerb: 'Approved');
    } finally {
      state = state.copyWith(inFlight: false);
    }
  }

  /// Reject (send back) the current item with [note]. Same shape and policy as
  /// [approveCurrent] — routed through the same [_settle], so `not_in_review` and
  /// `unauthorized` behave identically regardless of which button the human
  /// pressed, and reject gets the [ReviewQueueState.inFlight] double-tap guard
  /// for free.
  ///
  /// [cardRef] and [boardSlug] are what the *route* believes it is rejecting —
  /// the reject screen is reachable by a deep link, whose `:ref`/`?board=` can
  /// disagree with `state.current` (a stale queue, or a genuine cold start with
  /// nothing snapshotted at all). Refs are only unique within a board, so both
  /// must match. A mismatch surfaces as `state.error` rather than silently
  /// returning null: an inert Send back button that never explains itself would
  /// otherwise look enabled and just do nothing forever.
  Future<QueueDestination?> rejectCurrent({
    required String cardRef,
    required String boardSlug,
    required String note,
  }) async {
    if (state.inFlight) return null;
    final item = state.current;
    if (item == null || item.ref != cardRef || item.boardSlug != boardSlug) {
      state = state.copyWith(
        error:
            "This card isn't in your queue anymore — go back to Needs you "
            'and try again.',
      );
      return null;
    }

    state = state.copyWith(inFlight: true, planPaused: false, clearError: true);
    try {
      final result = await ref
          .read(decisionApiProvider)
          .reject(ref: item.ref, boardSlug: item.boardSlug, note: note);
      return await _settle(result, item, okVerb: 'Sent back');
    } finally {
      state = state.copyWith(inFlight: false);
    }
  }

  Future<QueueDestination?> _settle(
    DecisionResult result,
    CardNavItem item, {
    required String okVerb,
  }) async {
    switch (result) {
      case DecisionOk(:final stageName):
        _reconcileFeed(item);
        final stage = stageName == null ? '' : ' → $stageName';
        return advanceAfter(
          banner: '$okVerb · ${item.ref}$stage',
          decidedRef: item.ref,
        );
      // Someone cleared it on the web while we walked. Not a failure — and
      // either way the row no longer needs you, so it leaves the inbox too.
      case DecisionFailed(code: 'not_in_review'):
        // Same advance rule, but the banner never carries the "nothing left"
        // suffix — "Already handled · <REF>" is the whole message (RE532).
        _reconcileFeed(item);
        final handled = 'Already handled · ${item.ref}';
        final dest = advanceAfter(banner: handled, decidedRef: item.ref);
        return dest is BackToOrigin ? BackToOrigin(banner: handled) : dest;
      // The token expired or was revoked; the router sends a signed-out user to /welcome.
      case DecisionFailed(code: 'unauthorized'):
        await ref.read(authProvider.notifier).signOut();
        return null;
      // RE466: the board's plan is paused — the surfaces explain it inline.
      // No error (so no snackbar + Retry loop), no reconcile, no advance: the
      // card still needs you once the plan resumes.
      case DecisionFailed(code: planPausedCode):
        state = state.copyWith(planPaused: true);
        return null;
      case DecisionFailed(:final message):
        state = state.copyWith(error: message);
        return null;
    }
  }

  /// RLY-128 D2: a settled decision means the row no longer needs you — drop
  /// it from the live inbox immediately, then reconcile with an unawaited
  /// background refetch, so the row is gone the moment you back out, mid-walk
  /// or not. Guarded by [Ref.exists]: a cold container (nothing has watched
  /// the inbox yet) must not pay for a build-time fetch. The walk itself never
  /// reads the feed — snapshot semantics (D3 of RLY-88) are untouched.
  ///
  /// Uses [FeedController.reconcile], not [FeedController.refresh]: this is an
  /// automatic background fetch, not a user-initiated one, so a transient
  /// failure must not flip the optimistically-cleared inbox to the full-screen
  /// error state.
  void _reconcileFeed(CardNavItem item) {
    if (!ref.exists(feedControllerProvider)) return;
    final feed = ref.read(feedControllerProvider.notifier);
    feed.removeRow(ref: item.ref, boardSlug: item.boardSlug);
    unawaited(feed.reconcile());
  }

  /// Step the walk past [decidedRef] ([CardNavContext.afterDecision]) and say
  /// where to go. A next card records [banner] for the screen we land on; with
  /// nothing left the walk is over — [banner] travels on the [BackToOrigin]
  /// (toasted over the origin) and the state keeps none for a card screen to take.
  QueueDestination advanceAfter({
    required String banner,
    required String decidedRef,
  }) {
    final next = state.navContext?.afterDecision(
      decidedRef,
      needsYouOrigin: state.needsYouOrigin,
    );
    final item = next?.current;
    if (next == null || item == null) {
      state = ReviewQueueState(backLabel: state.backLabel);
      return BackToOrigin(banner: '$banner$_nothingLeftSuffix');
    }
    state = state.copyWith(navContext: next, banner: banner, clearError: true);
    return ToCard(
      item: item,
      navContext: next,
      path: routeFor(item, backLabel: state.backLabel),
    );
  }

  static const _nothingLeftSuffix = ' · Nothing left to review here';

  /// The banner, once. Null afterwards, so the next screen does not re-show it.
  String? takeBanner() {
    final banner = state.banner;
    if (banner != null) state = state.copyWith(clearBanner: true);
    return banner;
  }

  /// Also clears [ReviewQueueState.planPaused]: both are "the last decision
  /// failed" notices, so the reject screen's fresh-visit reset covers both.
  void clearError() =>
      state = state.copyWith(planPaused: false, clearError: true);
}

final reviewQueueProvider = NotifierProvider<ReviewQueue, ReviewQueueState>(
  ReviewQueue.new,
);

/// The card host route for [item]. **The one card-route rule** (RE532) — the
/// inbox tap, the ‹ › step and the walk's [ToCard] all build it here, or opening a
/// card and advancing to it would land on different screens.
///
/// RLY-156: every kind goes to the unified `/cards/:ref` card host (RLY-87), `board`
/// and `kind` riding along so it picks its bottom bar. RE393: `back` names the list
/// the card was opened from for the web nav bar.
String routeFor(CardNavItem item, {String? backLabel}) {
  final kind = item.kind == null ? '' : '&kind=${item.kind}';
  final back = backLabel == null || backLabel.isEmpty
      ? ''
      : '&back=${Uri.encodeQueryComponent(backLabel)}';
  return '/cards/${item.ref}?board=${item.boardSlug}$kind$back';
}

/// Applies a [QueueDestination]. A next card *replaces* the one just decided —
/// carrying the walk's context as `extra`, so ‹ › keep working — and clearing a
/// long walk never grows the stack. [BackToOrigin] pops to the origin (or, on a
/// root route, lands on Needs you) via [CardScreen.navBack], which toasts through
/// the app-wide [messenger] — never the disposed card's own Scaffold.
void navigateQueue(
  GoRouter router,
  QueueDestination dest, {
  GlobalKey<ScaffoldMessengerState>? messenger,
}) {
  switch (dest) {
    case ToCard(:final path, :final navContext):
      router.pushReplacement(path, extra: navContext);
    case BackToOrigin(:final banner):
      CardScreen.navBack(router, messenger: messenger, message: banner);
  }
}
