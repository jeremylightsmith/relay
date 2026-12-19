import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/plan_paused.dart';
import '../../app/embedded_webview.dart';
import '../../app/messenger.dart';
import '../../app/tabs.dart';
import '../../app/theme.dart';
import '../../config.dart';
import '../auth/auth_controller.dart';
import '../board/board_screen.dart';
import '../decisions/review_queue.dart';
import 'card_load_controller.dart';
import 'card_nav_context.dart';
import 'card_summary.dart';
import 'pr_launcher.dart';
import 'widgets/card_context_chips.dart';
import 'widgets/card_review_bar.dart';

/// The card-detail host: the **embedded chromeless LiveView card
/// body**, and a persistent native action bar beneath it (RLY-87 · CORE-03).
///
/// The body is embedded chromeless LiveView content (ADR 0001), never re-implemented
/// natively; the review action bar beneath it is a native decision surface (ADR 0005).
/// It loads `/cards/:ref`, the standalone chromeless route, which renders the card
/// drawer alone with no board and no web chrome. F2 already injected the session
/// cookie into the webview store, so it renders signed-in.
///
/// The bar swaps by [kind] and lives in `bottomNavigationBar` — outside the webview's
/// scroll, so no amount of body scrolling can lose it (brief §04).
///
/// RLY-88 wires the bar: Approve posts through [ReviewQueue.approveCurrent] and
/// auto-advances (D1 — no confirmation screens); Reject opens the CORE-07 note
/// screen. Arrivals the inbox tap didn't snapshot (a push deep link) are seeded as a
/// one-item queue here, so the bar is never dead and never decides a different card
/// than the one on screen.
class CardScreen extends ConsumerStatefulWidget {
  const CardScreen({
    super.key,
    required this.cardRef,
    required this.boardSlug,
    this.kind,
    this.navContext,
    this.backLabel,
    this.bodyBuilder,
    this.loadController,
  });

  final String cardRef;
  final String boardSlug;

  /// `in_review` | `needs_input`, from the inbox row or the push payload. Null/unknown
  /// renders no bar: the wrong bar on a card is worse than no bar.
  final String? kind;

  /// The ordered cards surrounding this one (RLY-234), for the web page's ‹ › buttons
  /// (RE400). Null on a cold deep link / push (go_router `extra` is in-memory) → ‹ ›
  /// are inert.
  final CardNavContext? navContext;

  /// The label of the screen this card was pushed from ([backFromBoard] or
  /// [backFromNeedsYou]), from the route's `back` query param (RE393). The web nav
  /// bar shows it after "‹"; null (an orphan push deep link) shows plain "Back".
  final String? backLabel;

  /// The JS handler the web nav bar's back control calls (RE393) — the only Dart
  /// copy of the name; the web side lives in the `.NativeBack` hook.
  static const navBackHandler = 'relayNavBack';

  /// The `back` labels for each entry path — the only Dart copies.
  static const backFromBoard = 'Board';
  static const backFromNeedsYou = 'Needs you';

  /// What the web nav bar's back control does: pop to wherever the card was pushed
  /// from, or — for a card opened by a push (RE376 · PUSH-01: a root route with
  /// nothing to pop) — land on the now-current board's Needs you, never a dead end.
  /// Given a [message] (RE498 — e.g. "RE12 archived" when the card left the board)
  /// and the app-wide [messenger] (from [scaffoldMessengerKeyProvider]), it then
  /// toasts it through the app's one [showToast], so it shows over wherever it
  /// landed — never this screen's own Scaffold, which the pop is disposing.
  static void navBack(
    GoRouter router, {
    GlobalKey<ScaffoldMessengerState>? messenger,
    String? message,
  }) {
    if (router.canPop()) {
      router.pop();
    } else {
      router.go('/needs-you');
    }
    if (messenger != null && message != null) {
      showToast(messenger, message, key: leftToastKey);
    }
  }

  /// The key of the [navBack] toast, for tests.
  static const leftToastKey = Key('card_left_toast');

  /// Decodes the [navBackHandler] args: the toast message only for a leading
  /// String that is non-blank (returned trimmed); the plain back control passes
  /// none, and a malformed call never toasts.
  static String? navBackMessageFromArgs(List<dynamic> args) {
    if (args.isEmpty) return null;
    final message = args.first;
    if (message is! String) return null;
    final trimmed = message.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// The JS handler the web drawer's ‹ › chevrons call (RE400) with `"prev"` or
  /// `"next"` — the only Dart copy of the name; the web side lives in the drawer's
  /// native-mode chevrons.
  static const cardNavHandler = 'relayCardNav';

  /// Decodes the [cardNavHandler] args: a direction only for a leading String that
  /// is exactly a [CardNavDirection] name, so a malformed call never navigates.
  static CardNavDirection? cardNavDirectionFromArgs(List<dynamic> args) {
    if (args.isEmpty) return null;
    final token = args.first;
    if (token is! String) return null;
    for (final direction in CardNavDirection.values) {
      if (direction.name == token) return direction;
    }
    return null;
  }

  /// The JS handler the embedded mockup viewer calls (RE517) with `true` when it
  /// opens (or lands on a new item) and `false` when it closes (or before a
  /// switch) — the only Dart copy of the name; the web side is the viewer's
  /// `.ViewerPinch` hook (`HamacaWeb.CoreComponents.viewer_zoom_handler/0`).
  static const viewerZoomHandler = 'relayViewerZoom';

  /// Decodes the [viewerZoomHandler] args: the flag only for a leading `bool`, so
  /// a malformed call changes nothing.
  static bool? viewerZoomFromArgs(List<dynamic> args) {
    if (args.isEmpty) return null;
    final enabled = args.first;
    return enabled is bool ? enabled : null;
  }

  /// The webview settings for a [viewerZoomHandler] call: native pinch-zoom while
  /// the viewer is open, else the locked RE400 settings.
  static InAppWebViewSettings viewerZoomSettings(bool enabled) =>
      enabled ? viewerZoomWebViewSettings() : embeddedWebViewSettings();

  /// Whether a [viewerZoomHandler] call changes native webview settings on
  /// [platform] (RE517): Android only. On iOS zoom is governed solely by the
  /// viewport meta the web `.ViewerPinch` hook owns — `flutter_inappwebview`'s
  /// `supportZoom` toggle there doesn't flip a native flag, it *appends* a
  /// `<meta name="viewport">` (and `zoomBy` drives WKWebView's scroll view
  /// behind WebKit), which fought the hook and blanked the webview mid-pinch.
  /// Callers pass `defaultTargetPlatform` (not `dart:io`'s `Platform`), so
  /// tests can name the platform.
  static bool viewerZoomUsesNativeSettings(TargetPlatform platform) =>
      platform == TargetPlatform.android;

  /// The card webview's key for remount [generation] (RE517). A dead webview
  /// (iOS web content process terminated, Android renderer gone) can't be
  /// reused, and `initialUrlRequest` only applies on mount — so recovery bumps
  /// the generation, the key changes, and a fresh webview reloads the card.
  static Key webViewKey(int generation) => ValueKey('card_webview_$generation');

  /// Chains a [viewerZoomHandler] call onto [previous] so calls apply strictly in
  /// arrival order (RE517). Each JS handler call runs as its own async callback,
  /// and a viewer switch sends `false` then `true` within a frame or two: the
  /// `false` path awaits a zoom reset before its settings change, so unchained,
  /// the later `true` could apply first and leave the open viewer locked. The
  /// returned future never fails — an error is logged and the next call still
  /// runs — so it can be stored as the next call's [previous].
  static Future<void> serialViewerZoom(
    Future<void> previous,
    Future<void> Function() apply,
  ) => previous.then((_) => apply()).catchError((Object error) {
    debugPrint('relayViewerZoom failed: $error');
  });

  /// Moves the enclosing card screen to its neighbor in [direction]. The
  /// [cardNavHandler] callback lands here — a static, testable entry point (the
  /// real webview can't build under `flutter test`). A no-op outside a
  /// [CardScreen]. The callback's context is the screen's own (an ancestor lookup
  /// starts *above* it), so that element is checked first.
  static void navigate(BuildContext context, CardNavDirection direction) {
    final own = context is StatefulElement ? context.state : null;
    final state = own is _CardScreenState
        ? own
        : context.findAncestorStateOfType<_CardScreenState>();
    state?._navigate(direction);
  }

  /// Pushes the card a tapped dependency chip names (RE474) on top of the
  /// enclosing card screen, labelled with this card's ref so Back reads
  /// "‹ RE1" and returns here. The [BoardScreen.cardTapHandler] callback lands
  /// here — a static, testable entry point like [navigate], with the same
  /// own-element-first lookup. A no-op outside a [CardScreen].
  static void onCardTap(BuildContext context, List<dynamic> args) {
    final own = context is StatefulElement ? context.state : null;
    final state = own is _CardScreenState
        ? own
        : context.findAncestorStateOfType<_CardScreenState>();
    if (state == null) return;
    BoardScreen.pushCardTap(context, args, backLabel: state.widget.cardRef);
  }

  /// Overrides the webview body. `flutter test` runs on the host, where
  /// flutter_inappwebview has no platform implementation and throws on build —
  /// so tests inject a stub here. Same structural-seam idea as buildRouter's
  /// named params (see app/router.dart); null means the real webview.
  final WidgetBuilder? bodyBuilder;

  /// The card page's load state (RE532) — a test seam. Null: the screen owns
  /// one, which starts `loading` (and its [loadTimeout]) for the real webview,
  /// and stays `loaded` with no timer behind a stub [bodyBuilder], so a stub
  /// body never shows the load states. The screen disposes only a controller
  /// it created.
  final CardLoadController? loadController;

  /// How long the card page may take to load before `Couldn't open REF`
  /// (RE532). Unrelated to the launch restore's `LaunchRestorer.verifyTimeout`.
  static const Duration loadTimeout = Duration(seconds: 15);

  /// The error state's **Back to board** (RE532): pop to whatever the card
  /// was pushed over (a restored card sits over its board), or — with nothing
  /// to pop — go to the Board tab.
  static void backToBoard(GoRouter router) {
    if (router.canPop()) {
      router.pop();
    } else {
      router.go(AppTab.board.path);
    }
  }

  /// Whether a webview `onReceivedError` fails the card load: only a
  /// main-frame error, and never a cancelled navigation — iOS reports one
  /// (NSURLErrorCancelled) when a LiveView redirect or a newer load supersedes
  /// the first, and a healthy card must not flip to the error state.
  static bool failsLoad({
    required bool? isForMainFrame,
    required WebResourceErrorType type,
  }) => isForMainFrame == true && type != WebResourceErrorType.CANCELLED;

  /// Whether a webview `onReceivedHttpError` fails the card load: a main-frame
  /// status ≥ 400 — the board screen's dead-board filter.
  static bool httpFailsLoad({
    required bool? isForMainFrame,
    required int? status,
  }) => isForMainFrame == true && (status ?? 0) >= 400;

  /// The embedded LiveView URL for a card. `/cards/:ref` is chromeless by construction,
  /// so `embed=1` is redundant — it is passed anyway to keep the Phoenix session flag
  /// set (via RelayWeb.Plugs.Embed) if the body ever navigates.
  static String cardUrl({
    required String cardRef,
    required String boardSlug,
    String? backLabel,
    CardNavContext? navContext,
    String? baseUrl,
  }) {
    final base = baseUrl ?? AppConfig.baseUrl;
    return '$base/cards/$cardRef?board=$boardSlug&embed=1'
        '${_backParam(backLabel)}${_navParam(navContext)}';
  }

  /// `&back=<encoded label>`, or nothing for a null/empty label — shared by the
  /// webview URL and the ‹ › replacement route so both encode it once.
  static String _backParam(String? backLabel) =>
      backLabel == null || backLabel.isEmpty
      ? ''
      : '&back=${Uri.encodeQueryComponent(backLabel)}';

  /// `&nav=prev`, `&nav=next` or `&nav=prev,next` — which ‹ › the web drawer
  /// enables (RE400) — or nothing when there is no neighbor (or no context).
  static String _navParam(CardNavContext? ctx) {
    if (ctx == null) return '';
    final tokens = [
      for (final direction in CardNavDirection.values)
        if (ctx.neighbor(direction) != null) direction.name,
    ];
    return tokens.isEmpty ? '' : '&nav=${tokens.join(',')}';
  }

  @override
  ConsumerState<CardScreen> createState() => _CardScreenState();
}

class _CardScreenState extends ConsumerState<CardScreen> {
  /// The tail of the [CardScreen.viewerZoomHandler] calls — see
  /// [CardScreen.serialViewerZoom].
  Future<void> _viewerZoomQueue = Future<void>.value();

  /// Bumped by [_recoverWebView] to remount a dead webview (RE517).
  int _webViewGeneration = 0;

  /// The card page's load state (RE532): [CardScreen.loadController], or one
  /// this State created ([_ownsLoad]) and so disposes.
  late CardLoadController _load;
  bool _ownsLoad = false;

  /// The live webview's controller, for Retry's `loadUrl` (RE532). Null under
  /// a stub body, and until the webview is created.
  InAppWebViewController? _webView;

  /// Whether this screen drives the load state: the real webview always, a
  /// stub body only through an injected controller (tests) — so an owned
  /// controller behind a stub stays `loaded` and never shows the load states.
  bool get _tracksLoad =>
      widget.bodyBuilder == null || widget.loadController != null;

  @override
  void initState() {
    super.initState();
    _adoptLoadController();
    if (widget.bodyBuilder == null) _load.start();
    _seedIfNeeded();
    _scheduleBanner();
  }

  /// Takes [CardScreen.loadController], or creates one: `loading` for the real
  /// webview, `loaded` (no timer) behind a stub body.
  void _adoptLoadController() {
    final injected = widget.loadController;
    _ownsLoad = injected == null;
    _load =
        injected ??
        CardLoadController(
          timeout: CardScreen.loadTimeout,
          initial: widget.bodyBuilder == null
              ? CardLoadPhase.loading
              : CardLoadPhase.loaded,
        );
  }

  @override
  void dispose() {
    if (_ownsLoad) _load.dispose();
    super.dispose();
  }

  /// Step to the neighbor in [direction] (a web ‹ › tap). At a list boundary
  /// (neighbor null) or with no nav context it is a no-op — no wrap, no crash. It
  /// *replaces* the route, carrying the context re-centered on the neighbor, so Back
  /// still returns to the originating list (Decision 3 — mirrors navigateQueue's
  /// pushReplacement). Reads [widget] at call time: go_router reuses this State.
  void _navigate(CardNavDirection direction) {
    final target = widget.navContext?.neighbor(direction);
    if (target == null) return;
    // The landed card keeps the label of the list it was opened from.
    GoRouter.of(context).pushReplacement(
      routeFor(target, backLabel: widget.backLabel),
      extra: widget.navContext?.at(target.ref),
    );
  }

  // go_router's default page key is derived from the route *pattern*
  // (`/cards/:ref`), not the resolved path — advancing from RLY-A's card to
  // RLY-B's via pushReplacement reuses this State rather than remounting it
  // (the same trap a per-card stateful body always has). didUpdateWidget is what notices the
  // ref changed.
  @override
  void didUpdateWidget(covariant CardScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.loadController, oldWidget.loadController)) {
      if (_ownsLoad) _load.dispose();
      _adoptLoadController();
    }
    final moved =
        widget.cardRef != oldWidget.cardRef ||
        widget.boardSlug != oldWidget.boardSlug;
    if (moved || !identical(widget.navContext, oldWidget.navContext)) {
      _seedIfNeeded();
    }
    if (moved) _scheduleBanner();
    // The re-keyed body mounts a fresh webview for the new card: its load
    // starts over, so the spinner shows instead of a blank page.
    if (moved && _tracksLoad) _load.start();
  }

  /// The review walk is this card's own ‹ › list (RE532: one list, not two), so
  /// the queue is seeded from [CardScreen.navContext] and [CardScreen.backLabel]:
  ///
  /// - With a context, seed **unless** the queue already holds that very object —
  ///   a walk's [ToCard] lands with the context stored in the queue, and
  ///   re-seeding would wipe the decision banner before [_scheduleBanner] takes
  ///   it. A ‹ › move or a fresh tap builds a new context, so it re-seeds.
  /// - Without one (a push deep link — go_router `extra` is in-memory), seed a
  ///   one-item walk of this card unless the queue already sits on it, so
  ///   Approve decides *this* card; deciding it then returns to the origin.
  ///
  /// Reads [widget] at call time: go_router reuses this State across
  /// pushReplacement. The notifier write is deferred a frame (same reason as
  /// [_scheduleBanner]): Riverpod forbids modifying a provider synchronously
  /// from initState/didUpdateWidget/build.
  void _seedIfNeeded() {
    if (widget.kind != 'in_review') return;
    final queue = ref.read(reviewQueueProvider);
    final navContext = widget.navContext;
    if (navContext != null) {
      if (identical(queue.navContext, navContext)) return;
    } else {
      final current = queue.current;
      if (current != null &&
          current.ref == widget.cardRef &&
          current.boardSlug == widget.boardSlug) {
        return;
      }
    }
    final seed =
        navContext ??
        CardNavContext(
          items: [
            CardNavItem(
              ref: widget.cardRef,
              boardSlug: widget.boardSlug,
              kind: widget.kind,
            ),
          ],
          index: 0,
        );
    final backLabel = widget.backLabel;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref
          .read(reviewQueueProvider.notifier)
          .enter(navContext: seed, backLabel: backLabel);
    });
  }

  /// The banner belongs to the card just decided, shown over the one we land
  /// on (the post-frame banner pattern) — the D1 replacement
  /// for the superseded CORE-06/CORE-08 confirmation screens.
  void _scheduleBanner() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final banner = ref.read(reviewQueueProvider.notifier).takeBanner();
      if (banner != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(banner)));
      }
    });
  }

  Future<void> _approve() async {
    // Read before the await: a BackToOrigin pop disposes this State, and its
    // toast goes through the app-wide messenger, never this Scaffold.
    final messenger = ref.read(scaffoldMessengerKeyProvider);
    final dest = await ref
        .read(reviewQueueProvider.notifier)
        .approveCurrent(cardRef: widget.cardRef, boardSlug: widget.boardSlug);
    if (!mounted || dest == null) return;
    navigateQueue(GoRouter.of(context), dest, messenger: messenger);
  }

  void _reject() {
    context.push('/card/${widget.cardRef}/reject?board=${widget.boardSlug}');
  }

  /// Decision 4's chain lives in PrLauncher; total failure is the only user-visible
  /// error this feature has (supplemental context never blocks the primary action).
  Future<void> _openPr(Uri uri) async {
    final opened = await ref.read(prLauncherProvider).open(uri);
    if (!mounted || opened) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text("Couldn't open the PR.")));
  }

  @override
  Widget build(BuildContext context) {
    // A failed decision surfaces here (spec: snackbar + Retry, stay put).
    // Only when this screen is current — the reject screen handles its own
    // failures with an inline strip, and must not get a second snackbar.
    ref.listen(reviewQueueProvider.select((s) => s.error), (previous, error) {
      if (error == null || !(ModalRoute.of(context)?.isCurrent ?? true)) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error),
          action: SnackBarAction(label: 'Retry', onPressed: _approve),
        ),
      );
    });

    // RE393: no AppBar — the embedded page's web nav bar is the top bar; its
    // back control calls [navBackHandler]. RE405: env(safe-area-inset-top) is
    // 0 inside the InAppWebView platform view, so the shell supplies the top
    // inset via the body SafeArea and paints the status-bar strip with the
    // surface color (the web base-100), matching the bottom bar.
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      // Advancing reuses this State (see didUpdateWidget) — and an *updated*
      // InAppWebView keeps the old card's page, since initialUrlRequest only
      // applies on mount. The per-card key remounts the body so the new card
      // actually loads.
      // RE532: the load overlay sits over the body, which stays mounted so the
      // webview's onLoadStop can still arrive and Retry has a controller.
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: [
            KeyedSubtree(
              key: ValueKey('card_body_${widget.cardRef}'),
              child:
                  widget.bodyBuilder?.call(context) ??
                  InAppWebView(
                    key: CardScreen.webViewKey(_webViewGeneration),
                    // RE400: no native swipe — the webview owns every gesture
                    // (vertical scroll and in-page horizontal scrollers alike), with
                    // no arena ambiguity; cards change through the web ‹ › chevrons.
                    gestureRecognizers: {
                      Factory<OneSequenceGestureRecognizer>(
                        EagerGestureRecognizer.new,
                      ),
                    },
                    initialSettings: embeddedWebViewSettings(),
                    initialUrlRequest: URLRequest(
                      url: WebUri(
                        CardScreen.cardUrl(
                          cardRef: widget.cardRef,
                          boardSlug: widget.boardSlug,
                          // Read from the widget, never cached: go_router reuses
                          // this State across pushReplacement.
                          backLabel: widget.backLabel,
                          navContext: widget.navContext,
                        ),
                      ),
                    ),
                    // RE517: a killed web process leaves a blank, dead webview (iOS)
                    // or, unhandled, kills the app (Android) — remount instead.
                    onWebContentProcessDidTerminate: (_) => _recoverWebView(),
                    onRenderProcessGone: (_, _) => _recoverWebView(),
                    // RE532: the load state — never a blank page.
                    onLoadStop: (_, _) => _load.loadStopped(),
                    onReceivedError: (_, request, error) {
                      if (CardScreen.failsLoad(
                        isForMainFrame: request.isForMainFrame,
                        type: error.type,
                      )) {
                        _load.mainFrameError();
                      }
                    },
                    onReceivedHttpError: (_, request, response) {
                      if (CardScreen.httpFailsLoad(
                        isForMainFrame: request.isForMainFrame,
                        status: response.statusCode,
                      )) {
                        _load.mainFrameError();
                      }
                    },
                    onWebViewCreated: (controller) {
                      _webView = controller;
                      controller.addJavaScriptHandler(
                        handlerName: CardScreen.navBackHandler,
                        callback: (args) {
                          if (!context.mounted) return;
                          // Read before the pop disposes this State.
                          final messenger = ref.read(
                            scaffoldMessengerKeyProvider,
                          );
                          CardScreen.navBack(
                            GoRouter.of(context),
                            messenger: messenger,
                            message: CardScreen.navBackMessageFromArgs(args),
                          );
                        },
                      );
                      controller.addJavaScriptHandler(
                        handlerName: BoardScreen.cardTapHandler,
                        callback: (args) {
                          if (!context.mounted) return;
                          CardScreen.onCardTap(context, args);
                        },
                      );
                      controller.addJavaScriptHandler(
                        handlerName: CardScreen.cardNavHandler,
                        callback: (args) {
                          if (!context.mounted) return;
                          final direction = CardScreen.cardNavDirectionFromArgs(
                            args,
                          );
                          if (direction != null) {
                            CardScreen.navigate(context, direction);
                          }
                        },
                      );
                      controller.addJavaScriptHandler(
                        handlerName: CardScreen.viewerZoomHandler,
                        callback: (args) async {
                          if (!context.mounted) return;
                          final enabled = CardScreen.viewerZoomFromArgs(args);
                          if (enabled != null) {
                            await (_viewerZoomQueue =
                                CardScreen.serialViewerZoom(
                                  _viewerZoomQueue,
                                  () => _setViewerZoom(controller, enabled),
                                ));
                          }
                        },
                      );
                    },
                  ),
            ),
            ValueListenableBuilder<CardLoadPhase>(
              valueListenable: _load,
              builder: (context, phase, _) => switch (phase) {
                CardLoadPhase.loaded => const SizedBox.shrink(),
                CardLoadPhase.loading || CardLoadPhase.failed => _LoadOverlay(
                  cardRef: widget.cardRef,
                  backLabel: widget.backLabel,
                  failed: phase == CardLoadPhase.failed,
                  onBack: _navBackFromHeader,
                  onRetry: _retryLoad,
                  onBackToBoard: () =>
                      CardScreen.backToBoard(GoRouter.of(context)),
                ),
              },
            ),
          ],
        ),
      ),
      bottomNavigationBar: _bottomBar(),
    );
  }

  /// Remounts the card webview after its web process died (RE517): a new
  /// [CardScreen.webViewKey] builds a fresh webview that reloads the card page.
  /// The old controller is never touched again — any queued
  /// [CardScreen.viewerZoomHandler] chain still pointing at it is dropped.
  void _recoverWebView() {
    debugPrint('card webview process died; remounting ${widget.cardRef}');
    _viewerZoomQueue = Future<void>.value();
    _webView = null;
    if (!mounted) return;
    setState(() => _webViewGeneration++);
    // The remounted webview loads the card from scratch (RE532).
    _load.start();
  }

  /// The error state's Retry (RE532): start the load state over and load the
  /// card URL afresh — `loadUrl`, not `reload()`: after a failed first load
  /// there may be no page to reload. A session the launch couldn't verify
  /// (server unreachable) re-verifies too, so it gets its API token once the
  /// server is back — or signs out if the server now rejects it.
  void _retryLoad() {
    unawaited(ref.read(authProvider.notifier).reverify());
    _load.start();
    _webView?.loadUrl(
      urlRequest: URLRequest(
        url: WebUri(
          CardScreen.cardUrl(
            cardRef: widget.cardRef,
            boardSlug: widget.boardSlug,
            backLabel: widget.backLabel,
            navContext: widget.navContext,
          ),
        ),
      ),
    );
  }

  /// The native header's back control (RE532) — the web nav bar's semantics,
  /// standing in for it while the page isn't there.
  void _navBackFromHeader() {
    CardScreen.navBack(GoRouter.of(context));
  }

  /// Applies a [CardScreen.viewerZoomHandler] call (RE517) — on Android only
  /// ([CardScreen.viewerZoomUsesNativeSettings]). On iOS the viewport meta alone
  /// governs zoom: the plugin's `supportZoom` toggle appends viewport metas and
  /// `zoomBy` drives WKWebView's scroll view directly, so nothing native is
  /// touched there. Leaving the viewer must land the card at scale 1: Android
  /// keeps a pinched zoom after `supportZoom` turns off, so the scale is reset
  /// first — while zoom is still supported — and the locked settings applied
  /// after. The reset is best-effort and never blocks the settings change.
  Future<void> _setViewerZoom(
    InAppWebViewController controller,
    bool enabled,
  ) async {
    if (!CardScreen.viewerZoomUsesNativeSettings(defaultTargetPlatform)) {
      return;
    }
    if (!enabled) {
      try {
        final scale = await controller.getZoomScale();
        if (scale != null && scale > 1) {
          // Android's factor must lie within (0.01, 100); a 4× cap keeps
          // 1 / scale well inside it.
          await controller.zoomBy(zoomFactor: 1 / scale);
        }
      } catch (error) {
        // Best-effort: a platform without these zoom APIs falls back on the web
        // side's viewport restore. Logged so a real failure stays visible.
        debugPrint('relayViewerZoom: zoom reset skipped: $error');
      }
    }
    if (!mounted) return;
    await controller.setSettings(
      settings: CardScreen.viewerZoomSettings(enabled),
    );
  }

  /// The native bottom chrome: the context-chip strip (RLY-98) stacked over the review
  /// bar (RLY-87) in one min-size Column, so the chip survives every entry path —
  /// including needs_input cards, where no review bar renders. The ColoredBox + outer
  /// SafeArea keep the surface painted under the home indicator whichever children
  /// render (CardReviewBar's own SafeArea becomes a no-op inside this one). The chip
  /// hides until the summary fetch lands (value is null while loading and on
  /// every failure — the spec's failure posture).
  Widget? _bottomBar() {
    final prUrl = ref
        .watch(
          cardPrUrlProvider((
            cardRef: widget.cardRef,
            boardSlug: widget.boardSlug,
          )),
        )
        .value;
    final reviewBar = _actionBar();
    if (prUrl == null && reviewBar == null) return null;

    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (prUrl != null) CardContextChips(onOpenPr: () => _openPr(prUrl)),
            ?reviewBar,
          ],
        ),
      ),
    );
  }

  /// The action-bar slot. RLY-89's needs_input answering still happens through
  /// the web stepper inside the body, so rendering nothing there is correct.
  Widget? _actionBar() {
    final inFlight = ref.watch(reviewQueueProvider.select((s) => s.inFlight));
    final planPaused = ref.watch(
      reviewQueueProvider.select((s) => s.planPaused),
    );
    return switch (widget.kind) {
      // Disabling while a POST is in flight is the visible half of the
      // double-tap guard (the queue's inFlight short-circuit is the
      // authoritative half). Approve/reject are irreversible — no domain
      // undo — so both go quiet together.
      //
      // RE466: a plan_paused refusal is explained right above the bar it
      // refused — never as the snackbar + Retry (it sets no queue error).
      'in_review' => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (planPaused) const _PlanPausedNotice(),
          CardReviewBar(
            onApprove: inFlight ? null : _approve,
            onReject: inFlight ? null : _reject,
          ),
        ],
      ),
      _ => null,
    };
  }
}

/// RE466: "this board is read-only" over the review bar, in the blocked-amber
/// text the needs-input pill uses — a paused plan is a block, not an error.
class _PlanPausedNotice extends StatelessWidget {
  const _PlanPausedNotice();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      key: Key('card_plan_paused'),
      padding: EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Text(
        planPausedMessage,
        style: TextStyle(fontSize: 13, color: RelayTheme.relayNeedsInputText),
      ),
    );
  }
}

/// RE532: what shows over the card body until its page loads — the native
/// header (the web nav bar isn't there yet) above `Opening REF…`, or, when the
/// load failed, `Couldn't open REF` with Retry / Back to board. Opaque, so a
/// half-rendered or error page never shows through.
class _LoadOverlay extends StatelessWidget {
  const _LoadOverlay({
    required this.cardRef,
    required this.backLabel,
    required this.failed,
    required this.onBack,
    required this.onRetry,
    required this.onBackToBoard,
  });

  final String cardRef;
  final String? backLabel;
  final bool failed;
  final VoidCallback onBack;
  final VoidCallback onRetry;
  final VoidCallback onBackToBoard;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      color: scheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _LoadHeader(cardRef: cardRef, backLabel: backLabel, onBack: onBack),
          Expanded(
            child: Center(
              child: failed
                  ? _LoadError(
                      cardRef: cardRef,
                      onRetry: onRetry,
                      onBackToBoard: onBackToBoard,
                    )
                  : _Loading(cardRef: cardRef),
            ),
          ),
        ],
      ),
    );
  }
}

/// The 44 px native header: `‹ <back label>` on the left, the ref centred,
/// over a hairline.
class _LoadHeader extends StatelessWidget {
  const _LoadHeader({
    required this.cardRef,
    required this.backLabel,
    required this.onBack,
  });

  final String cardRef;
  final String? backLabel;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      key: const Key('card_load_header'),
      height: 44,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Text(
              cardRef,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: onBack,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.only(left: 4, right: 8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.chevron_left, color: scheme.primary),
                    Text(
                      backLabel ?? 'Back',
                      style: TextStyle(fontSize: 17, color: scheme.primary),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// `Opening REF…` under a primary spinner (the daisyUI `loading-md`).
class _Loading extends StatelessWidget {
  const _Loading({required this.cardRef});

  final String cardRef;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      key: const Key('card_loading'),
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        SizedBox.square(
          dimension: 24,
          child: CircularProgressIndicator(
            color: scheme.primary,
            strokeWidth: 2.5,
          ),
        ),
        Text(
          'Opening $cardRef\u2026',
          style: TextStyle(
            fontSize: 14,
            color: scheme.onSurface.withValues(alpha: 0.65),
          ),
        ),
      ],
    );
  }
}

/// `Couldn't open REF`: the amber warning, the reason, then Retry (filled
/// primary) and Back to board (text) 8 px apart.
class _LoadError extends StatelessWidget {
  const _LoadError({
    required this.cardRef,
    required this.onRetry,
    required this.onBackToBoard,
  });

  final String cardRef;
  final VoidCallback onRetry;
  final VoidCallback onBackToBoard;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const small = VisualDensity.compact;
    return Padding(
      key: const Key('card_load_error'),
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            size: 30,
            color: RelayTheme.relayBlocked,
          ),
          Text(
            "Couldn't open $cardRef",
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
          Text(
            'Check your connection and try again.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              color: scheme.onSurface.withValues(alpha: 0.65),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                FilledButton(
                  key: const Key('card_load_retry'),
                  onPressed: onRetry,
                  style: FilledButton.styleFrom(visualDensity: small),
                  child: const Text('Retry'),
                ),
                TextButton(
                  key: const Key('card_load_back'),
                  onPressed: onBackToBoard,
                  style: TextButton.styleFrom(visualDensity: small),
                  child: const Text('Back to board'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
