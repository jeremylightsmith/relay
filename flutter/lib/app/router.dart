import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../features/auth/auth_controller.dart';
import '../features/auth/sign_in_screen.dart';
import '../features/auth/splash_screen.dart';
import '../features/auth/welcome_screen.dart';
import '../features/board/board_screen.dart';
import '../features/board/board_stage_memory.dart';
import '../features/board/last_place.dart';
import '../features/boards/choose_board_screen.dart';
import '../features/boards/current_board.dart';
import '../features/card/card_nav_context.dart';
import '../features/card/card_screen.dart';
import '../features/decisions/reject_note_screen.dart';
import '../features/needs_you/needs_you_screen.dart';
import '../features/push/push_onboarding.dart';
import '../features/push/push_permission_screen.dart';
import '../features/push/push_service.dart';
import '../features/settings/delete_account_page.dart';
import '../features/settings/settings_screen.dart';
import '../widgets/main_scaffold.dart';
import 'launch_restorer.dart';
import 'pending_deep_link.dart';
import 'tabs.dart';

/// Builds the app's GoRouter. Kept as a plain function so tests can construct the
/// tab shell directly (ungated). Production wraps it with the auth gate via
/// [routerProvider] (redirect + the extra `/welcome` auth stack).
///
/// [cardBodyBuilder] overrides the card screen's webview body — tests pass a stub,
/// because flutter_inappwebview has no host-platform implementation (RLY-81).
/// [boardBodyBuilder] is the same seam for the Board tab's webview (RLY-94).
GoRouter buildRouter({
  GoRouterRedirect? redirect,
  Listenable? refreshListenable,
  List<RouteBase> extraRoutes = const [],
  WidgetBuilder? cardBodyBuilder,
  WidgetBuilder? boardBodyBuilder,
}) {
  return GoRouter(
    initialLocation: '/needs-you',
    redirect: redirect,
    refreshListenable: refreshListenable,
    routes: [
      GoRoute(path: '/', redirect: (context, state) => '/needs-you'),
      ...extraRoutes,
      // AUTH-03. `onAllow` is what actually asks iOS and registers the token.
      GoRoute(
        path: '/push-permission',
        // The gate (RLY-84 §1). `routerProvider`'s redirect decides *when* this
        // is the right moment — an interactive sign-in with nothing to resume —
        // and this decides *whether* iOS and the cooldown actually allow it.
        // Splitting it that way keeps the async status read out of the top-level
        // redirect, which runs on every navigation and is effectively sync.
        //
        // Route-level, so only a navigation *here* pays for it. Returning
        // /needs-you is a no-op detour: the redirect was already sending the
        // user there.
        redirect: (context, state) async {
          final gate = ProviderScope.containerOf(
            context,
          ).read(pushOnboardingProvider);
          final decision = await gate.resolve();
          return decision == PushGateDecision.prime ? null : '/needs-you';
        },
        builder: (context, state) => Consumer(
          builder: (context, ref, _) => PushPermissionScreen(
            onAllow: () async {
              await ref.read(pushServiceProvider).enable();
              if (context.mounted) context.go('/needs-you');
            },
            onSkip: () async {
              // "Not now" never invokes the OS prompt, so iOS stays notDetermined
              // — if we don't remember this ourselves we re-prime every launch,
              // which is the defect RLY-84 exists to fix.
              await ref.read(pushOnboardingProvider).deferPriming();
              if (context.mounted) context.go('/needs-you');
            },
          ),
        ),
      ),
      // RE376 · BOARDS-00 — outside the shell: there is no board to put in a tab
      // title yet. Reached only through routerProvider's redirect.
      GoRoute(
        path: '/choose-board',
        builder: (context, state) => const ChooseBoardScreen(),
      ),
      // The card-detail host (RLY-87). Both entry paths land here: the inbox tap and a
      // notification tap. `board` and `kind` ride as query params — `extra` would not
      // survive a cold deep link.
      GoRoute(
        path: '/cards/:ref',
        builder: (context, state) => CardScreen(
          cardRef: state.pathParameters['ref']!,
          boardSlug: state.uri.queryParameters['board'] ?? '',
          kind: state.uri.queryParameters['kind'],
          backLabel: state.uri.queryParameters['back'],
          navContext: state.extra as CardNavContext?,
          bodyBuilder: cardBodyBuilder,
        ),
      ),
      // RLY-88 · CORE-07. Sibling of /cards/:ref, not a child: it is a full-screen step, not
      // part of the host. `board` rides as a query param like `kind` does above — `extra`
      // would not survive a cold deep link.
      GoRoute(
        path: '/card/:ref/reject',
        builder: (context, state) => RejectNoteScreen(
          cardRef: state.pathParameters['ref']!,
          boardSlug: state.uri.queryParameters['board'] ?? '',
        ),
      ),
      // RE509 · SET-03. Full-screen like the reject note: pushed from Settings
      // over the tab shell, so it is a top-level sibling, not a shell child.
      GoRoute(
        path: '/settings/delete-account',
        builder: (context, state) => const DeleteAccountPage(),
      ),
      ShellRoute(
        builder: (context, state, child) => MainScaffold(child: child),
        routes: [
          GoRoute(
            path: '/needs-you',
            pageBuilder: (context, state) => NoTransitionPage(
              key: state.pageKey,
              child: const NeedsYouScreen(),
            ),
          ),
          GoRoute(
            path: '/board',
            pageBuilder: (context, state) => NoTransitionPage(
              key: state.pageKey,
              child: BoardScreen(
                bodyBuilder: boardBodyBuilder,
                stageId: int.tryParse(state.uri.queryParameters['stage'] ?? ''),
              ),
            ),
          ),
          GoRoute(
            path: '/settings',
            pageBuilder: (context, state) => NoTransitionPage(
              key: state.pageKey,
              child: const SettingsScreen(),
            ),
          ),
        ],
      ),
    ],
  );
}

/// The launch scaffolding the redirect parks on while auth, the board and the
/// last place (RE452) are still being read — the only copy.
const splashLocation = '/splash';

/// Overrides the card screen's webview body. Null in production; tests override it
/// because flutter_inappwebview has no host-platform implementation (RLY-81), so
/// the gated router cannot otherwise be pumped through a card route.
final cardBodyBuilderProvider = Provider<WidgetBuilder?>((ref) => null);

/// Overrides the board screen's webview body. Null in production; tests override
/// it for the same reason as [cardBodyBuilderProvider] (RLY-81).
final boardBodyBuilderProvider = Provider<WidgetBuilder?>((ref) => null);

/// The app's single GoRouter instance, **auth-gated**: a signed-out user is sent to
/// `/welcome`, and Sign in lives *under* it at `/welcome/sign-in` so go_router builds
/// the `[Welcome, SignIn]` stack itself — back (and iOS swipe-back) returns to Welcome
/// with no manual push bookkeeping, even on a cold deep-link. A signed-in user anywhere
/// in the auth stack bounces to the shell; [refreshListenable] re-runs this the moment
/// sign-in succeeds, which is why no navigation call belongs in [AuthController].
///
/// RLY-86 adds the third state: while auth is *restoring*, the destination is stashed
/// and the router parks on `/splash` — so a cold-start deep link survives the Keychain
/// read, and then survives sign-in if the session turns out to be gone.
final routerProvider = Provider<GoRouter>((ref) {
  // Status *or* current board: the restoring → signedOut transition must re-run
  // the redirect, and so must a board switch, clear or launch restore (RE376).
  final refresh = ValueNotifier<int>(0);
  ref.onDispose(refresh.dispose);

  // Whether the most recent signedIn arrived via an *interactive* sign-in
  // (signingIn → signedIn) rather than a restore. AUTH-03 only primes for
  // permission after an interactive sign-in with nothing to resume — and the
  // redirect below is the only place that sees both auth and the pending
  // deep link, so it (not main.dart) is what decides. A launch-time bool in
  // main.dart can't: it answers "was this launch cold?", not "is there a card
  // to land on?", and a warm tap while signed out never touches it at all.
  var interactiveSignIn = false;
  // A deliberate sign-out is not a deep link to resume (RLY-90 §10): without
  // this, signing out from /account (or /settings, /board) stashes that
  // location as pending and the *next* sign-in lands back there instead of
  // the inbox.
  var justSignedOut = false;
  ref.listen(authProvider, (previous, next) {
    interactiveSignIn =
        previous?.status == AuthStatus.signingIn && next.signedIn;
    if (previous?.signedIn == true && next.status == AuthStatus.signedOut) {
      justSignedOut = true;
    }
    refresh.value++;
  });

  // RE376: the board decides between /needs-you and /choose-board, so its
  // restore, switch and clear re-run the redirect too.
  ref.listen(currentBoardProvider, (_, _) => refresh.value++);

  // RE452: the launch read of the last place ends the splash hold below. Only
  // `restored` matters here — every later write would be a wasted redirect.
  ref.listen(
    lastPlaceProvider.select((s) => s.restored),
    (_, _) => refresh.value++,
  );
  // RE534: so does the launch read of every board's stage — the Board tab
  // opens on it, so it must be read before any board shows.
  ref.listen(
    boardStageMemoryProvider.select((s) => s.restored),
    (_, _) => refresh.value++,
  );

  final router = buildRouter(
    refreshListenable: refresh,
    cardBodyBuilder: ref.watch(cardBodyBuilderProvider),
    boardBodyBuilder: ref.watch(boardBodyBuilderProvider),
    extraRoutes: [
      GoRoute(
        path: splashLocation,
        builder: (context, state) => const SplashScreen(),
      ),
      GoRoute(
        path: '/welcome',
        builder: (context, state) => const WelcomeScreen(),
        routes: [
          GoRoute(
            path: 'sign-in',
            builder: (context, state) => const SignInScreen(),
          ),
        ],
      ),
    ],
    redirect: (context, state) {
      final auth = ref.read(authProvider);
      final pending = ref.read(pendingDeepLinkProvider);
      final board = ref.read(currentBoardProvider);
      final loc = state.matchedLocation;
      final atAuth = loc.startsWith('/welcome');
      final atSplash = loc == splashLocation;
      // GoRouter always matches its `initialLocation` first, on every cold
      // launch, push or no push — so stashing it unconditionally would make
      // `pending` non-null even with nothing to resume, indistinguishable
      // from a real deep link. It's also already the fallback below, so
      // skipping it here changes nothing about where a plain launch lands.
      // Choose a board (RE376) is a landing too, not a deep link to resume.
      final isDefaultLanding = loc == '/needs-you' || loc == '/choose-board';

      // Still reading the Keychain: hold the destination, show the splash.
      if (auth.restoring) {
        if (atSplash) return null;
        if (!isDefaultLanding) pending.set(state.uri.toString());
        return splashLocation;
      }
      if (!auth.signedIn) {
        if (atAuth) return null;
        if (justSignedOut) {
          justSignedOut = false;
          return '/welcome';
        }
        // Never stash the splash itself — it is scaffolding, not a destination.
        if (!atSplash && !isDefaultLanding) pending.set(state.uri.toString());
        return '/welcome';
      }
      // Signed in, sitting on scaffolding → resume what the launch was actually
      // for. Nothing pending and this was an interactive sign-in: prime for
      // push permission instead (AUTH-03) — consumed once, so it doesn't fire
      // again on some later, unrelated visit to this scaffolding. Otherwise
      // reopen the remembered place (RE452) — a push tap, pending above, beats
      // it — holding the splash until the board, the place and every board's
      // stage (RE534) are read and a remembered card is checked, so Needs you
      // never flashes first.
      if (atAuth || atSplash) {
        final resumed = pending.take();
        if (resumed != null) return resumed;
        if (interactiveSignIn) {
          interactiveSignIn = false;
          return '/push-permission';
        }
        if (board.needsChoice) return '/choose-board';

        final restorer = ref.read(launchRestorerProvider);
        final hold = atSplash ? null : splashLocation;
        if (!board.restored ||
            !ref.read(lastPlaceProvider).restored ||
            !ref.read(boardStageMemoryProvider).restored ||
            restorer.resolving) {
          return hold;
        }
        switch (restorer.takeDestination()) {
          case RouteTo(:final location):
            return location;
          case ResolveCard(:final place):
            // Never awaited here: the redirect runs on every navigation and is
            // effectively sync. `resolving` holds the splash meanwhile.
            unawaited(restorer.resolveCard(place));
            return hold;
          case null:
            return AppTab.needsYou.path;
        }
      }
      // RE376 §3: the tabs are always about one board. Restored with none (first
      // sign-in, or BoardsController cleared a dead one) → Choose a board; and once
      // a board is chosen (picked, or auto-selected for a one-board user), Choose a
      // board moves on to its Needs you. `restored` keeps the launch-time Keychain
      // read from flashing the picker.
      // The tab-shell roots are all about the current board (RE376).
      if (board.needsChoice && AppTab.fromPath(loc) != null) {
        return '/choose-board';
      }
      if (loc == '/choose-board' && board.slug != null) return '/needs-you';
      return null;
    },
  );

  // RE452: remember the tab and the Board-tab card as the user moves around,
  // from the delegate (after navigation) — never from the redirect above.
  ref.onDispose(
    LastPlaceTracker.attach(router, ref.read(lastPlaceProvider.notifier)),
  );
  return router;
});

/// The route a push payload (RLY-81 §5) deep-links to. Null when the payload carries no
/// card — nothing to route to, so the tap just opens the app.
///
/// `kind` rides through so the host can pick its bottom bar without a fetch (RLY-87 §5);
/// `Hamaca.Push` has always emitted it (`message/2` sets it). **Accepted cost:** a
/// *stale* push — the card was `needs_input` when sent and `in_review` when tapped —
/// carries the old kind and shows the wrong bar. Harmless here (RLY-87's actions are
/// stubbed), but **RLY-88 must handle it** when the buttons start calling the API.
/// Absent kind → no bar, rather than the wrong one. This deliberately supersedes RLY-86
/// §8, which routed every push without `kind` on the assumption RLY-87 would read the
/// card's current state; the approved spec chose the URL instead.
String? pathForPayload(Map<String, dynamic> payload) {
  final ref = payload['card_ref'] as String?;
  final slug = payload['board_slug'] as String?;
  if (ref == null || slug == null) return null;

  final kind = payload['kind'] as String?;
  final base = '/cards/$ref?board=$slug';
  return kind == null ? base : '$base&kind=$kind';
}
