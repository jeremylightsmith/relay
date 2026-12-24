// RE534: how the app hosts an embedded LiveView page while it isn't on screen
// yet — never a white screen, and one swap when the page says it is ready.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'network_status.dart';

/// Where an embedded page's load stands.
enum EmbeddedPageStatus { loading, ready, failed }

/// Why a page couldn't load: the phone has no connection, the server isn't
/// answering, or the server says there is no such page for this user (deleted,
/// or access lost) — which loading again can't fix.
enum EmbeddedPageFailure { offline, server, gone }

/// An embedded page's load state: a [status], with a [failure] when `failed`.
@immutable
class EmbeddedPageLoad {
  const EmbeddedPageLoad.loading()
    : status = EmbeddedPageStatus.loading,
      failure = null;

  const EmbeddedPageLoad.ready()
    : status = EmbeddedPageStatus.ready,
      failure = null;

  const EmbeddedPageLoad.failed(EmbeddedPageFailure this.failure)
    : status = EmbeddedPageStatus.failed;

  final EmbeddedPageStatus status;
  final EmbeddedPageFailure? failure;

  /// How long a page may take to say it is ready before it counts as failed.
  static const timeout = Duration(seconds: 10);

  /// How long a page may take to answer the resume probe before its content
  /// process counts as killed.
  static const probeTimeout = Duration(seconds: 1);

  /// How long to wait before retrying by itself again, when the last automatic
  /// retry failed offline too.
  static const autoRetryDelay = Duration(seconds: 5);

  @override
  bool operator ==(Object other) =>
      other is EmbeddedPageLoad &&
      other.status == status &&
      other.failure == failure;

  @override
  int get hashCode => Object.hash(status, failure);

  @override
  String toString() =>
      'EmbeddedPageLoad(${status.name}${failure == null ? '' : ', ${failure!.name}'})';
}

/// What the load controller needs from the webview it follows.
abstract interface class EmbeddedPageDriver {
  /// Loads the page again.
  Future<void> reload();

  /// How many elements the page's body holds — null or 0 when there is no page
  /// left to ask.
  Future<Object?> probeBody();
}

/// The [EmbeddedPageDriver] of a real webview. [reload] loads `reloadUrl()`
/// when given, else reloads the page the webview is on.
class InAppWebViewPageDriver implements EmbeddedPageDriver {
  InAppWebViewPageDriver(this._controller, {this._reloadUrl});

  static const probeScript = 'document.body && document.body.childElementCount';

  final InAppWebViewController _controller;
  final String Function()? _reloadUrl;

  @override
  Future<void> reload() {
    final reloadUrl = _reloadUrl;
    return reloadUrl == null
        ? _controller.reload()
        : _controller.loadUrl(urlRequest: URLRequest(url: WebUri(reloadUrl())));
  }

  @override
  Future<Object?> probeBody() =>
      _controller.evaluateJavascript(source: probeScript);
}

/// An embedded page's load state, driven by the webview's callbacks.
///
/// Only the page's own bridge call makes it ready ([markReady]) — never
/// `onLoadStop`, which fires before LiveView has rendered the page and after an
/// error page too. While `loading`, a timer of [EmbeddedPageLoad.timeout] fails
/// a page that stays silent. An offline failure retries by itself when the
/// connection returns: at once the first time, then no sooner than
/// [EmbeddedPageLoad.autoRetryDelay] while those retries keep failing. A server
/// failure waits for Retry or for the app to be reopened. A gone page is never
/// loaded again. The network is asked only about a failure, never for a healthy
/// page.
class EmbeddedPageLoadController extends ValueNotifier<EmbeddedPageLoad> {
  EmbeddedPageLoadController({
    required this._network,
    EmbeddedPageLoad initial = const EmbeddedPageLoad.loading(),
  }) : super(initial) {
    _enter(initial);
  }

  /// Errors that mean "no connection" on their own. Any other (Android reports
  /// a plain host lookup failure) is settled by asking the network.
  static final Set<WebResourceErrorType> offlineErrorTypes = {
    WebResourceErrorType.NOT_CONNECTED_TO_INTERNET,
    WebResourceErrorType.NETWORK_CONNECTION_LOST,
    WebResourceErrorType.DATA_NOT_ALLOWED,
    WebResourceErrorType.INTERNATIONAL_ROAMING_OFF,
  };

  final NetworkStatus _network;
  EmbeddedPageDriver? _driver;
  Timer? _timeout;
  StreamSubscription<bool>? _reconnect;
  Timer? _pendingAutoRetry;

  /// Whether the last retry was automatic and no page has come of it yet. The
  /// next automatic one then waits: the network status says "online" as soon as
  /// it is listened to, so a server that keeps dropping connections would
  /// otherwise be retried without a pause.
  bool _autoRetried = false;

  /// Bumped by every state entered (and by [dispose]), so an answer that was
  /// awaited meanwhile — the network's, the probe's — is dropped as stale.
  int _epoch = 0;

  bool get _isLoading => value.status == EmbeddedPageStatus.loading;

  /// Follows [driver]'s webview from now on. A remounted webview attaches its
  /// own.
  void attach(EmbeddedPageDriver driver) => _driver = driver;

  /// The page says it is on screen-ready. Harmless to repeat: LiveView
  /// re-mounts the page's hook when its socket reconnects.
  void markReady() {
    if (value.status == EmbeddedPageStatus.ready) return;
    _autoRetried = false;
    _enter(const EmbeddedPageLoad.ready());
  }

  /// The main frame failed to load. An interrupted navigation (iOS's -999,
  /// which our own reload causes too) is not a failure.
  Future<void> onMainFrameError(WebResourceErrorType type) async {
    if (!_isLoading || type == WebResourceErrorType.CANCELLED) return;
    if (offlineErrorTypes.contains(type)) {
      _enter(const EmbeddedPageLoad.failed(EmbeddedPageFailure.offline));
    } else {
      await _failByNetwork();
    }
  }

  /// The main frame answered with an HTTP error. A 4xx is the screen's own
  /// business, not a server that is down: the card calls [onMainFrameGone], the
  /// board leaves a dead board.
  void onMainFrameHttpStatus(int status) {
    if (!_isLoading || status < 500) return;
    _enter(const EmbeddedPageLoad.failed(EmbeddedPageFailure.server));
  }

  /// The server says there is no such page for this user.
  void onMainFrameGone() {
    if (!_isLoading) return;
    _enter(const EmbeddedPageLoad.failed(EmbeddedPageFailure.gone));
  }

  /// The OS killed the page's content process: load it again where it is,
  /// unless the page is gone.
  void onProcessTerminated() {
    if (value.failure == EmbeddedPageFailure.gone) return;
    _reload();
  }

  /// The app came back to the foreground. iOS may have killed the page without
  /// saying so, so a ready page is asked whether it is still there; a server
  /// failure gets another try.
  Future<void> onResumed() async {
    switch (value) {
      case EmbeddedPageLoad(status: EmbeddedPageStatus.ready):
        final driver = _driver;
        if (driver == null) return;
        final epoch = _epoch;
        final alive = await _answers(driver);
        if (!alive && epoch == _epoch) onProcessTerminated();
      case EmbeddedPageLoad(failure: EmbeddedPageFailure.server):
        retry();
      default:
    }
  }

  /// Loads the page again after a failure.
  void retry() {
    _autoRetried = false;
    _reload();
  }

  void _autoRetry() {
    _autoRetried = true;
    _reload();
  }

  /// The connection came or went while an offline failure is up. An `online`
  /// that comes too soon is held, not dropped: it may not be repeated.
  void _onOnlineChange(bool online) {
    if (!online) {
      _pendingAutoRetry?.cancel();
      _pendingAutoRetry = null;
    } else if (_autoRetried) {
      _pendingAutoRetry ??= Timer(EmbeddedPageLoad.autoRetryDelay, _autoRetry);
    } else {
      _autoRetry();
    }
  }

  void _reload() {
    _enter(const EmbeddedPageLoad.loading());
    unawaited(
      _driver?.reload().catchError(
        (Object e) => debugPrint('[embedded-page] reload failed: $e'),
      ),
    );
  }

  static Future<bool> _answers(EmbeddedPageDriver driver) async {
    try {
      final count = await driver.probeBody().timeout(
        EmbeddedPageLoad.probeTimeout,
      );
      return count is num && count > 0;
    } catch (e) {
      debugPrint('[embedded-page] probe failed: $e');
      return false;
    }
  }

  /// Fails this load as offline or as a server failure, whichever the network
  /// says — unless it settled some other way while we asked.
  Future<void> _failByNetwork() async {
    final epoch = _epoch;
    final online = await _network.isOnline();
    if (epoch != _epoch) return;
    _enter(
      EmbeddedPageLoad.failed(
        online ? EmbeddedPageFailure.server : EmbeddedPageFailure.offline,
      ),
    );
  }

  /// Moves to [next], with exactly the timer and subscription that state needs.
  void _enter(EmbeddedPageLoad next) {
    _release();
    if (next.status == EmbeddedPageStatus.loading) {
      _timeout = Timer(EmbeddedPageLoad.timeout, _failByNetwork);
    } else if (next.failure == EmbeddedPageFailure.offline) {
      _reconnect = _network.onlineChanges.listen(_onOnlineChange);
    }
    value = next;
  }

  void _release() {
    _epoch++;
    _timeout?.cancel();
    _timeout = null;
    unawaited(_reconnect?.cancel());
    _reconnect = null;
    _pendingAutoRetry?.cancel();
    _pendingAutoRetry = null;
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }
}

/// Hosts an embedded page's webview ([child]) and covers it until the page is
/// ready: with [outline] while it loads, with [failureBuilder]'s screen when it
/// can't, both under [topBar] — the native chrome standing in for the page's
/// own. Going ready removes the cover in one frame. The cover has the page's own
/// background (`surfaceBright`), so the screen's tone doesn't change with it.
///
/// The cover only overlays the page, which keeps its full size and stays
/// painted throughout. Hiding it with `Opacity(0)` or `Offstage` instead takes
/// the webview off screen: iOS then reports the page hidden and 0 px wide and
/// never runs its animation frames, so it could never say it is ready.
class EmbeddedPageHost extends StatefulWidget {
  const EmbeddedPageHost({
    super.key,
    required this.controller,
    required this.child,
    required this.outline,
    required this.failureBuilder,
    this.topBar,
  });

  final EmbeddedPageLoadController controller;
  final Widget child;
  final Widget outline;
  final Widget Function(
    BuildContext context,
    EmbeddedPageFailure failure,
    VoidCallback retry,
  )
  failureBuilder;
  final Widget? topBar;

  @override
  State<EmbeddedPageHost> createState() => _EmbeddedPageHostState();
}

class _EmbeddedPageHostState extends State<EmbeddedPageHost> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () => widget.controller.onResumed(),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<EmbeddedPageLoad>(
      valueListenable: widget.controller,
      child: widget.child,
      builder: (context, load, child) {
        final ready = load.status == EmbeddedPageStatus.ready;
        return Stack(
          fit: StackFit.expand,
          children: [
            IgnorePointer(ignoring: !ready, child: child),
            if (!ready)
              Positioned.fill(
                child: Material(
                  color: Theme.of(context).colorScheme.surfaceBright,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ?widget.topBar,
                      Expanded(
                        child: switch (load.failure) {
                          null => widget.outline,
                          final failure => widget.failureBuilder(
                            context,
                            failure,
                            widget.controller.retry,
                          ),
                        },
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
