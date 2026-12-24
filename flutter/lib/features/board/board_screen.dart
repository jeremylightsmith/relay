import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/embedded_load_failure.dart';
import '../../app/embedded_page_host.dart';
import '../../app/embedded_webview.dart';
import '../../app/launch_restorer.dart';
import '../../app/messenger.dart';
import '../../app/network_status.dart';
import '../../app/tabs.dart';
import '../../config.dart';
import '../auth/auth_controller.dart';
import '../boards/board_switcher.dart';
import '../boards/current_board.dart';
import '../card/card_nav_context.dart';
import '../card/card_screen.dart';
import 'board_stage_memory.dart';
import 'last_place.dart';
import 'new_card_sheet.dart';
import 'widgets/board_loading_header.dart';
import 'widgets/board_skeleton.dart';

/// The Board tab: the **embedded chromeless LiveView board** (RLY-94 · BOARD-01) for
/// the app-wide **current board** (RE376).
///
/// The board is native state ([currentBoardProvider]), not something the webview
/// remembers. The tab loads `/board/<current>?embed=1` and remounts (that is, reloads)
/// when the current board changes. The embedded header's `<board> ▾` title bridges
/// out (`relayOpenBoardSwitcher`) to the same native Switch-board sheet the other
/// tabs use. If the board is gone ([isDeadBoard]: deleted, or membership revoked),
/// it is forgotten and the app goes to Choose a board.
///
/// RE534: while the page loads, or when it can't, the board's native name + `▾`
/// stands over a grey outline or a can't-load screen. The page appears once, when
/// the pager says it is on its stage ([boardReadyHandler]).
class BoardScreen extends ConsumerStatefulWidget {
  const BoardScreen({
    super.key,
    this.bodyBuilder,
    this.stageId,
    this.pageLoadFactory,
  });

  /// Overrides the webview body — same test seam as CardScreen.bodyBuilder:
  /// flutter_inappwebview has no host-platform implementation (RLY-81), so
  /// `flutter test` injects a stub. Null means the real webview.
  final WidgetBuilder? bodyBuilder;

  /// The stage page to open on (RE452, `/board?stage=`), or null for the
  /// board's own remembered stage (RE534) — else its first. Only the initial
  /// URL carries it: the webview stays keyed by board alone, so a different
  /// stage never remounts (reloads) the board.
  final int? stageId;

  /// Makes the page's load state (RE534), one per opened board — a test seam.
  /// Null: a real webview starts `loading`, and a stub [bodyBuilder] is `ready`,
  /// since it has no page to wait for. The screen disposes whatever it gets.
  @visibleForTesting
  final EmbeddedPageLoadController Function()? pageLoadFactory;

  /// The JS bridge the pager calls, once per page load, when the board is on the
  /// stage it opens on and can be shown (board_pager.js, RE534): `{board,
  /// stage_id}` — the only Dart copy of the name.
  static const boardReadyHandler = 'relayBoardReady';

  /// The JS bridge the embedded header's board title calls (board_pager.js).
  static const openSwitcherHandler = 'relayOpenBoardSwitcher';

  /// The JS bridge the pager calls when the showing stage page changes
  /// (board_pager.js, RE452): `{board, stage_id, stage_name}`.
  static const stageChangedHandler = 'relayStageChanged';

  /// The JS bridge the pager calls, once, when `?stage=` is not on the board
  /// (board_pager.js, RE452): `{stage_id}`.
  static const stageMissingHandler = 'relayStageMissing';

  /// The window event the pager listens for to re-show a stage page
  /// (board_pager.js, RE452): `{detail: {stage_id}}`.
  static const showStageEvent = 'relay:show-stage';

  /// The script that asks the loaded board to show [stageId]'s page.
  static String showStageScript(int stageId) =>
      'window.dispatchEvent(new CustomEvent("$showStageEvent", '
      '{detail: {stage_id: $stageId}}));';

  /// Whether the Board tab is the route on screen — not covered by a pushed
  /// card ([LastPlaceTracker.topLocation] sees through the push).
  static bool isOnTop(RouteMatchList config) =>
      LastPlaceTracker.topLocation(config).path == AppTab.board.path;

  /// Records a `relayStageChanged` payload as the current board's stage
  /// (RE534) — unless it is for another board (a stale page) or lacks a usable
  /// id or name. `ref` is read at call time, so a board switch is never raced
  /// by a captured slug.
  static void onStageChanged(WidgetRef ref, Map<dynamic, dynamic> payload) {
    final stageId = _stageIdOf(payload);
    final stageName = payload['stage_name'];
    if (stageId == null || stageName is! String || stageName.isEmpty) return;
    final slug = ref.read(currentBoardProvider).slug;
    if (slug == null || payload['board'] != slug) return;
    unawaited(
      ref
          .read(boardStageMemoryProvider.notifier)
          .record(slug, stageId, stageName),
    );
  }

  /// Toasts a `relayStageMissing` payload through the board's [arm] — only for
  /// the remembered stage it opened on, once, and not after a launch card
  /// toast ([LaunchRestorer.cardToasted]).
  static void onStageMissing(
    WidgetRef ref,
    StageMissingArm arm,
    Map<dynamic, dynamic> payload,
  ) {
    final stageId = _stageIdOf(payload);
    if (stageId == null) return;
    final message = arm.take(
      stageId,
      suppressed: ref.read(launchRestorerProvider).cardToasted,
    );
    if (message == null) return;
    showToast(
      ref.read(scaffoldMessengerKeyProvider),
      message,
      key: LaunchRestorer.toastKey,
    );
  }

  /// A bridge payload's `stage_id`: an int, or a numeric string.
  static int? _stageIdOf(Map<dynamic, dynamic> payload) {
    final rawId = payload['stage_id'];
    return rawId is int
        ? rawId
        : rawId is String
        ? int.tryParse(rawId)
        : null;
  }

  /// The stage page a board opens on (RE534): an [explicit] `?stage=`, else
  /// its [remembered] stage, else null (its first page).
  static int? initialStageId({int? explicit, BoardStageEntry? remembered}) =>
      explicit ?? remembered?.stageId;

  /// The Board tab's URL: [slug], embedded, opening on [stageId] when given.
  static String boardUrl({
    String? baseUrl,
    required String slug,
    int? stageId,
  }) {
    final base = baseUrl ?? AppConfig.baseUrl;
    final stage = stageId == null ? '' : '&stage=$stageId';
    return '$base/board/$slug?embed=1$stage';
  }

  /// The board slug in a visited path, or null. Matches exactly `/board/<slug>`
  /// — `/boards`, `/board/<slug>/settings`, and card paths never rebind the tab.
  static String? slugFromPath(String path) {
    final match = RegExp(r'^/board/([a-z0-9-]+)$').firstMatch(path);
    return match?.group(1);
  }

  /// Whether a webview HTTP error means the board is gone (deleted, or membership
  /// revoked), so it must be forgotten: a 4xx on the board page itself. Never a
  /// 5xx — a server hiccup must not forget the user's board.
  static bool isDeadBoard({
    required bool mainFrame,
    required int status,
    required String path,
  }) =>
      mainFrame && status >= 400 && status < 500 && slugFromPath(path) != null;

  /// The JS handler the web card-tap bridge calls (`phx:card-tap` in app.js) — the
  /// only Dart copy of the name. The board and the card host (RE474: a tapped
  /// dependency chip) both register it.
  static const String cardTapHandler = 'relayCardTap';

  /// Pushes the card a [cardTapHandler] call names — shared by the board and the
  /// card host, so both open a tapped card the same way. A **push**, never a
  /// replacement: Back returns to wherever the tap came from, whose label is
  /// [backLabel]. A no-op for a payload with no ref.
  static void pushCardTap(
    BuildContext context,
    List<dynamic> args, {
    String backLabel = CardScreen.backFromBoard,
  }) {
    final payload = args.isNotEmpty && args.first is Map
        ? args.first as Map
        : const <dynamic, dynamic>{};
    final path = cardPathForTap(payload, backLabel: backLabel);
    if (path != null && context.mounted) {
      context.push(path, extra: navContextForTap(payload));
    }
  }

  /// The native route for a `relayCardTap` payload (`{ref, board, kind}`) — the
  /// board-tap sibling of pathForPayload (app/router.dart). [backLabel] names the
  /// screen it was tapped from. Null when the payload carries no ref: nothing to
  /// route to.
  static String? cardPathForTap(
    Map<dynamic, dynamic> payload, {
    String backLabel = CardScreen.backFromBoard,
  }) {
    final ref = payload['ref'] as String?;
    if (ref == null || ref.isEmpty) return null;
    final board = payload['board'] as String? ?? '';
    final kind = payload['kind'] as String?;
    final kindParam = kind == null ? '' : '&kind=$kind';
    return '/cards/$ref?board=$board$kindParam'
        '&back=${Uri.encodeQueryComponent(backLabel)}';
  }

  /// The ‹ › navigation context for a `relayCardTap` payload (RLY-234): the tapped
  /// column's ordered `cards: [{ref, kind}]` (emitted by board_live's card-tap bridge),
  /// as a [CardNavContext] seeked to the tapped ref. Null when the payload carries no
  /// column (a build/browser fallback with no `cards`) — ‹ › are then inert.
  static CardNavContext? navContextForTap(Map<dynamic, dynamic> payload) {
    final ref = payload['ref'] as String?;
    if (ref == null || ref.isEmpty) return null;
    final board = payload['board'] as String? ?? '';
    final raw = payload['cards'];
    if (raw is! List) return null;

    final items = <CardNavItem>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final r = entry['ref'] as String?;
      if (r == null || r.isEmpty) continue;
      items.add(
        CardNavItem(ref: r, boardSlug: board, kind: entry['kind'] as String?),
      );
    }
    return CardNavContext.seed(items: items, currentRef: ref);
  }

  @override
  ConsumerState<BoardScreen> createState() => BoardScreenState();
}

/// Decides, for a board webview, which `relayStageChanged` reports to keep and
/// which stage page to re-show when the board is revealed (RE452).
///
/// A card restore loads the board UNDER the pushed card: its one-shot
/// `?stage=` scroll and its first page reports run there, with no real layout,
/// and land on an arbitrary page. So reports while hidden are dropped, and on
/// each reveal the page the user last saw on screen — else the requested one —
/// is shown again (a no-op scroll when nothing drifted).
class BoardStageGate {
  BoardStageGate({required this.requestedStageId});

  /// The `?stage=` the board was opened on, or null.
  final int? requestedStageId;

  bool _visible = true;
  int? _seenStageId;

  bool get visible => _visible;

  /// Whether a stage report counts: only while the board is on screen.
  bool accept(int stageId) {
    if (!_visible) return false;
    _seenStageId = stageId;
    return true;
  }

  /// The board's visibility changed. Returns the stage page to re-show when
  /// this is a reveal, else null.
  int? setVisible(bool visible) {
    final revealed = visible && !_visible;
    _visible = visible;
    return revealed ? stageToShow : null;
  }

  /// The stage page the board should show: the last one seen on screen, else
  /// the requested one.
  int? get stageToShow => _seenStageId ?? requestedStageId;
}

/// The one "The `<stage>` stage no longer exists" toast a board body may show
/// (RE534), armed when the body opens. The pager reports `relayStageMissing`
/// once, when the `?stage=` it opened on is not on the board: that toasts only
/// when it is the stage this body opened on and its name is known — a
/// remembered stage, never an in-session `?stage=` for some other id.
class StageMissingArm {
  StageMissingArm({this._stageId, this._stageName});

  /// Armed for the stage a board opens on ([BoardScreen.initialStageId]),
  /// named only when that is the [remembered] stage.
  factory StageMissingArm.forOpen({
    int? explicit,
    BoardStageEntry? remembered,
  }) {
    final stageId = BoardScreen.initialStageId(
      explicit: explicit,
      remembered: remembered,
    );
    return StageMissingArm(
      stageId: stageId,
      stageName: remembered?.stageId == stageId ? remembered?.stageName : null,
    );
  }

  int? _stageId;
  String? _stageName;

  /// The toast for a `relayStageMissing` of [reportedStageId], or null. The
  /// first call disarms, whatever it returns; [suppressed] (a card toast
  /// already explained the restore) silences it.
  String? take(int reportedStageId, {required bool suppressed}) {
    final stageId = _stageId;
    final stageName = _stageName;
    _stageId = null;
    _stageName = null;
    if (reportedStageId != stageId || stageName == null || suppressed) {
      return null;
    }
    return 'The $stageName stage no longer exists';
  }
}

class BoardScreenState extends ConsumerState<BoardScreen> {
  /// Rebuilt per opened board ([_openIfNew]): go_router reuses this State
  /// across `/board` ↔ `/board?stage=` and across board switches, while the
  /// webview is keyed per slug.
  BoardStageGate _gate = BoardStageGate(requestedStageId: null);
  StageMissingArm _arm = StageMissingArm();

  /// The slug this screen first built a body for — the only one an explicit
  /// `?stage=` applies to (stage ids are global).
  String? _firstSlug;

  /// The slug the current body was opened for; null when there is none.
  String? _openedSlug;
  int? _openedStageId;

  /// The stage the current board body was opened on.
  @visibleForTesting
  int? get openedStageId => _openedStageId;

  @visibleForTesting
  StageMissingArm get stageMissingArm => _arm;

  /// Opens [slug] when the current body is not already for it: picks the
  /// stage it opens on, and arms a fresh gate and stage-missing toast for it.
  /// The memory is `read`, never watched — every swipe records into it.
  /// Its page's load starts over too (RE534).
  void _openIfNew(String? slug) {
    if (slug == _openedSlug) return;
    _openedSlug = slug;
    _dropPageLoad();
    if (slug == null) return;
    _startPageLoad();
    _firstSlug ??= slug;
    final explicit = slug == _firstSlug ? widget.stageId : null;
    final remembered = ref.read(boardStageMemoryProvider).forBoard(slug);
    _openedStageId = BoardScreen.initialStageId(
      explicit: explicit,
      remembered: remembered,
    );
    final visible = _gate.visible;
    _gate = BoardStageGate(requestedStageId: _openedStageId)
      ..setVisible(visible);
    _arm = StageMissingArm.forOpen(explicit: explicit, remembered: remembered);
  }

  GoRouter? _router;
  InAppWebViewController? _controller;

  /// The stage pages re-shown on reveal, in order — the test seam for the
  /// stubbed body, which has no webview to script.
  @visibleForTesting
  final List<int> shownStages = [];

  @visibleForTesting
  BoardStageGate get stageGate => _gate;

  /// The opened board's page load (RE534), owned here; null without a board.
  EmbeddedPageLoadController? _pageLoad;

  /// Where [_pageLoad] stood when it last changed, to tell a retry (a load that
  /// follows a failure) from any other load.
  EmbeddedPageStatus? _lastLoadStatus;

  /// The current webview's driver, and how many webviews replaced a dead one.
  BoardPageDriver? _driver;
  int _webViewGeneration = 0;

  bool get _loadFailed => _pageLoad?.value.status == EmbeddedPageStatus.failed;

  void _startPageLoad() {
    final load =
        widget.pageLoadFactory?.call() ??
        EmbeddedPageLoadController(
          network: ref.read(networkStatusProvider),
          initial: widget.bodyBuilder == null
              ? const EmbeddedPageLoad.loading()
              : const EmbeddedPageLoad.ready(),
        );
    _pageLoad = load..addListener(_onPageLoadChanged);
    _lastLoadStatus = load.value.status;
  }

  /// Lets go of the previous board's load. The host still listens to it until
  /// this frame rebuilds it, so it is disposed after.
  void _dropPageLoad() {
    final old = _pageLoad?..removeListener(_onPageLoadChanged);
    _pageLoad = null;
    if (old == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  /// A retry — the Retry tap, the connection coming back, the app being reopened
  /// — also re-verifies a session the launch couldn't (RE532).
  void _onPageLoadChanged() {
    final status = _pageLoad?.value.status;
    final retried =
        _lastLoadStatus == EmbeddedPageStatus.failed &&
        status == EmbeddedPageStatus.loading;
    _lastLoadStatus = status;
    if (retried) unawaited(ref.read(authProvider.notifier).reverify());
  }

  /// The URL [slug]'s page opens on, whether first, reloaded or in a fresh
  /// webview: on the stage last seen — which is the one remembered for it — else
  /// the one it was opened on.
  @visibleForTesting
  String pageUrl(String slug) =>
      BoardScreen.boardUrl(slug: slug, stageId: _gate.stageToShow);

  /// Handles a [BoardScreen.boardReadyHandler] call: shows the board, unless the
  /// call is from another board's page (one just switched away from).
  @visibleForTesting
  void boardReady(List<dynamic> args) {
    final payload = args.firstOrNull;
    final board = payload is Map ? payload['board'] : null;
    if (board is String && board != _openedSlug) return;
    _pageLoad?.markReady();
  }

  /// Handles a [BoardScreen.stageChangedHandler] payload: remembers the showing
  /// stage page as this board's, so the Board tab, the switcher and a cold launch
  /// reopen it there (RE452/RE534). Not while a card covers the board: that page
  /// is not what the user is looking at.
  @visibleForTesting
  void stageChanged(Map<dynamic, dynamic> payload) {
    final stageId = BoardScreen._stageIdOf(payload);
    if (stageId == null || !_gate.accept(stageId)) return;
    BoardScreen.onStageChanged(ref, payload);
  }

  void _remountWebView() {
    if (mounted) setState(() => _webViewGeneration++);
  }

  // Subscribed here, not initState: GoRouter.of needs an inherited lookup.
  // maybeOf, because the bare-widget tests pump this screen with no router.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_router != null) return;
    final router = GoRouter.maybeOf(context);
    if (router == null) return;
    _router = router;
    router.routerDelegate.addListener(_onRouteChanged);
    _gate.setVisible(
      BoardScreen.isOnTop(router.routerDelegate.currentConfiguration),
    );
  }

  @override
  void dispose() {
    _router?.routerDelegate.removeListener(_onRouteChanged);
    _dropPageLoad();
    super.dispose();
  }

  void _onRouteChanged() {
    final router = _router;
    if (router == null || !mounted) return;
    final wasVisible = _gate.visible;
    final stageId = _gate.setVisible(
      BoardScreen.isOnTop(router.routerDelegate.currentConfiguration),
    );
    // RE532: a board whose load failed under a card (a restore, offline) loads
    // again when revealed, on the stage the gate would show.
    if (!wasVisible && _gate.visible && _loadFailed) {
      _pageLoad?.retry();
      return;
    }
    if (stageId == null) return;
    shownStages.add(stageId);
    // After the frame that puts the board back on screen, so the page has its
    // real layout when it scrolls.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final controller = _controller;
      if (!mounted || controller == null) return;
      unawaited(
        controller.evaluateJavascript(
          source: BoardScreen.showStageScript(stageId),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final slug = ref.watch(currentBoardProvider.select((s) => s.slug));
    _openIfNew(slug);
    // `?stage=` belongs to the board it was opened on, and stage ids are
    // global: a switch from here drops it, so the new board opens on its first
    // page. This runs inside switchTo, before the remount builds its URL.
    ref.listen(currentBoardProvider.select((s) => s.slug), (prev, next) {
      if (widget.stageId != null &&
          prev != null &&
          prev != next &&
          context.mounted) {
        context.go(AppTab.board.path);
      }
    });
    // RE532: an offline session that re-verifies (the server is back) reloads
    // a board that failed to load while it was unreachable.
    ref.listen(authProvider.select((s) => s.offline), (prev, next) {
      if (prev == true && !next && _loadFailed) _pageLoad?.retry();
    });
    final builder = widget.bodyBuilder;

    final Widget body;
    if (builder != null) {
      // Keyed by board so a switch remounts the body, as it does the webview.
      body = KeyedSubtree(
        key: ValueKey('board_body_${slug ?? ''}'),
        child: builder(context),
      );
    } else if (slug == null) {
      // No board: the router is already on its way to Choose a board.
      body = const SizedBox.shrink();
    } else {
      body = InAppWebView(
        // One key per board: initialUrlRequest only applies on mount, so a
        // switch has to remount to load the new board — and so does replacing a
        // dead webview.
        key: ValueKey('board_webview_$slug#$_webViewGeneration'),
        initialSettings: embeddedWebViewSettings(),
        initialUrlRequest: URLRequest(url: WebUri(pageUrl(slug))),
        onWebViewCreated: (controller) {
          _controller = controller;
          final driver = BoardPageDriver(
            controller,
            reloadUrl: () => pageUrl(slug),
            remount: _remountWebView,
          );
          _driver = driver;
          _pageLoad?.attach(driver);
          controller.addJavaScriptHandler(
            handlerName: BoardScreen.boardReadyHandler,
            callback: boardReady,
          );
          controller.addJavaScriptHandler(
            handlerName: BoardScreen.cardTapHandler,
            callback: (args) => BoardScreen.pushCardTap(context, args),
          );
          // RLY-126 · BOARD-04 — the board header "+" bubbles out of the
          // webview; the shell opens the native New-card sheet over the tab.
          controller.addJavaScriptHandler(
            handlerName: 'relayCreateCard',
            callback: (args) {
              final payload = args.isNotEmpty && args.first is Map
                  ? args.first as Map
                  : const <dynamic, dynamic>{};
              final request = CreateCardRequest.fromPayload(payload);
              if (request != null && context.mounted) {
                showNewCardSheet(context, request);
              }
            },
          );
          // RE376 · BOARD-01 — the embedded header's "<board> ▾" bubbles out;
          // the shell opens the same native Switch-board sheet as every tab.
          controller.addJavaScriptHandler(
            handlerName: BoardScreen.openSwitcherHandler,
            callback: (_) {
              if (context.mounted) showBoardSwitcherSheet(context);
            },
          );
          controller.addJavaScriptHandler(
            handlerName: BoardScreen.stageChangedHandler,
            callback: (args) {
              if (args.isNotEmpty && args.first is Map) {
                stageChanged(args.first as Map);
              }
            },
          );
          // RE452/RE534 — `?stage=` named a stage the board no longer has;
          // the pager fell back to the first page. Say why, if it was the
          // board's remembered stage.
          controller.addJavaScriptHandler(
            handlerName: BoardScreen.stageMissingHandler,
            callback: (args) {
              if (args.isNotEmpty && args.first is Map) {
                BoardScreen.onStageMissing(ref, _arm, args.first as Map);
              }
            },
          );
        },
        onWebContentProcessDidTerminate: (_) =>
            _pageLoad?.onProcessTerminated(),
        // Handled, or Android would kill the app (RE517).
        onRenderProcessGone: (_, _) {
          _driver?.rendererGone = true;
          _pageLoad?.onProcessTerminated();
        },
        onReceivedError: (_, request, error) {
          if (request.isForMainFrame == true) {
            _pageLoad?.onMainFrameError(error.type);
          }
        },
        onReceivedHttpError: (controller, request, errorResponse) {
          final mainFrame = request.isForMainFrame == true;
          final status = errorResponse.statusCode ?? 0;
          if (!BoardScreen.isDeadBoard(
            mainFrame: mainFrame,
            status: status,
            path: request.url.path,
          )) {
            if (mainFrame) _pageLoad?.onMainFrameHttpStatus(status);
            return;
          }
          // The current board is gone (deleted / membership revoked): forget it
          // app-wide and choose another, or every launch re-fails.
          ref.read(currentBoardProvider.notifier).clear();
          if (context.mounted) context.go('/choose-board');
        },
      );
    }

    final load = _pageLoad;
    return Scaffold(
      body: load == null
          ? body
          : EmbeddedPageHost(
              controller: load,
              topBar: const BoardLoadingHeader(),
              outline: const BoardSkeleton(),
              failureBuilder: (_, failure, retry) => EmbeddedLoadFailure(
                title: EmbeddedLoadFailure.boardTitle,
                failure: failure,
                onRetry: retry,
              ),
              child: body,
            ),
    );
  }
}

/// The board page's [EmbeddedPageDriver]: it loads the board where it is now, in
/// the same webview — or, once that webview's renderer is gone (Android), by
/// [remount]ing, since such a webview can't be used again (RE517).
@visibleForTesting
class BoardPageDriver extends InAppWebViewPageDriver {
  BoardPageDriver(
    super.controller, {
    required super.reloadUrl,
    required this.remount,
  });

  final VoidCallback remount;

  bool rendererGone = false;

  @override
  Future<void> reload() async =>
      rendererGone ? remount() : await super.reload();
}
