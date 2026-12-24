// RE534: the load state of an embedded LiveView page — `loading` until the page
// itself says it is ready, or a failure that knows offline from a silent server.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/app/embedded_page_host.dart';

import 'support/fake_embedded_page.dart';

const _loading = EmbeddedPageLoad.loading();
const _ready = EmbeddedPageLoad.ready();
const _offline = EmbeddedPageLoad.failed(EmbeddedPageFailure.offline);
const _server = EmbeddedPageLoad.failed(EmbeddedPageFailure.server);
const _gone = EmbeddedPageLoad.failed(EmbeddedPageFailure.gone);

/// A controller in [initial], disposed with the test.
EmbeddedPageLoadController _controller({
  FakeNetworkStatus? network,
  FakePageDriver? driver,
  EmbeddedPageLoad initial = _loading,
}) {
  final ctrl = EmbeddedPageLoadController(
    network: network ?? FakeNetworkStatus(),
    initial: initial,
  );
  addTearDown(ctrl.dispose);
  if (driver != null) ctrl.attach(driver);
  return ctrl;
}

/// The number of notifications [ctrl] sends from now on.
int Function() _notifications(EmbeddedPageLoadController ctrl) {
  var count = 0;
  ctrl.addListener(() => count++);
  return () => count;
}

void main() {
  test('the policy durations are 10 s to load, 1 s to answer the probe and '
      '5 s between automatic retries', () {
    expect(EmbeddedPageLoad.timeout, const Duration(seconds: 10));
    expect(EmbeddedPageLoad.probeTimeout, const Duration(seconds: 1));
    expect(EmbeddedPageLoad.autoRetryDelay, const Duration(seconds: 5));
  });

  test('1 · markReady() makes it ready, and a second one is silent', () {
    final ctrl = _controller();
    final notifications = _notifications(ctrl);

    ctrl.markReady();
    expect(ctrl.value, _ready);
    expect(notifications(), 1);

    ctrl.markReady();
    expect(ctrl.value, _ready);
    expect(notifications(), 1);
  });

  test('2 · online with no ready for 10 s fails as a server failure', () {
    fakeAsync((async) {
      final ctrl = _controller();

      async.elapse(const Duration(milliseconds: 9900));
      expect(ctrl.value, _loading);

      async.elapse(const Duration(milliseconds: 100));
      expect(ctrl.value, _server);
    });
  });

  test('3 · offline with no ready for 10 s fails as offline', () {
    fakeAsync((async) {
      final ctrl = _controller(network: FakeNetworkStatus(online: false));

      async.elapse(EmbeddedPageLoad.timeout);

      expect(ctrl.value, _offline);
    });
  });

  test('4 · ready cancels the timeout', () {
    fakeAsync((async) {
      final ctrl = _controller();

      async.elapse(const Duration(seconds: 5));
      ctrl.markReady();
      async.elapse(const Duration(seconds: 10));

      expect(ctrl.value, _ready);
      expect(async.pendingTimers, isEmpty);
    });
  });

  test('a ready that lands while the network is being asked wins', () {
    fakeAsync((async) {
      final network = FakeNetworkStatus()..gate = Completer<void>();
      final ctrl = _controller(network: network);

      async.elapse(EmbeddedPageLoad.timeout);
      expect(network.isOnlineCalls, 1);
      ctrl.markReady();
      network.gate!.complete();
      async.flushMicrotasks();

      expect(ctrl.value, _ready);
    });
  });

  test('an answer about an earlier load never fails the retried one', () {
    fakeAsync((async) {
      final network = FakeNetworkStatus()..gate = Completer<void>();
      final ctrl = _controller(network: network);

      ctrl.onMainFrameError(WebResourceErrorType.TIMEOUT);
      ctrl.retry();
      network.gate!.complete();
      async.flushMicrotasks();

      expect(ctrl.value, _loading);
    });
  });

  test('disposing while the network is being asked changes nothing', () {
    fakeAsync((async) {
      final network = FakeNetworkStatus()..gate = Completer<void>();
      final ctrl = EmbeddedPageLoadController(network: network);
      async.elapse(EmbeddedPageLoad.timeout);

      ctrl.dispose();
      network.gate!.complete();
      async.flushMicrotasks();

      expect(async.pendingTimers, isEmpty);
    });
  });

  group('5 · a main-frame error', () {
    test('with no connection is offline', () async {
      final ctrl = _controller();
      await ctrl.onMainFrameError(
        WebResourceErrorType.NOT_CONNECTED_TO_INTERNET,
      );
      expect(ctrl.value, _offline);
    });

    test('from an interrupted navigation is ignored', () async {
      final ctrl = _controller();
      await ctrl.onMainFrameError(WebResourceErrorType.CANCELLED);
      expect(ctrl.value, _loading);
    });

    test('of any other type is a server failure while online', () async {
      final ctrl = _controller();
      await ctrl.onMainFrameError(WebResourceErrorType.TIMEOUT);
      expect(ctrl.value, _server);
    });

    test('of any other type is offline while offline', () async {
      final ctrl = _controller(network: FakeNetworkStatus(online: false));
      await ctrl.onMainFrameError(WebResourceErrorType.TIMEOUT);
      expect(ctrl.value, _offline);
    });

    test('once ready changes nothing', () async {
      final ctrl = _controller(initial: _ready);
      await ctrl.onMainFrameError(
        WebResourceErrorType.NOT_CONNECTED_TO_INTERNET,
      );
      expect(ctrl.value, _ready);
    });

    test('is offline without asking for exactly these types', () {
      expect(EmbeddedPageLoadController.offlineErrorTypes, {
        WebResourceErrorType.NOT_CONNECTED_TO_INTERNET,
        WebResourceErrorType.NETWORK_CONNECTION_LOST,
        WebResourceErrorType.DATA_NOT_ALLOWED,
        WebResourceErrorType.INTERNATIONAL_ROAMING_OFF,
      });
    });
  });

  group('6 · a main-frame HTTP status', () {
    test('of 502 is a server failure', () {
      final ctrl = _controller()..onMainFrameHttpStatus(502);
      expect(ctrl.value, _server);
    });

    test('of 500, the boundary, is a server failure', () {
      final ctrl = _controller()..onMainFrameHttpStatus(500);
      expect(ctrl.value, _server);
    });

    test('of 404 is ignored: the board handles its own', () {
      final ctrl = _controller()..onMainFrameHttpStatus(404);
      expect(ctrl.value, _loading);
    });

    test('of 500 once ready is ignored', () {
      final ctrl = _controller(initial: _ready)..onMainFrameHttpStatus(500);
      expect(ctrl.value, _ready);
    });
  });

  group('a page that is gone', () {
    test('fails at once, with no timeout left', () {
      fakeAsync((async) {
        final ctrl = _controller()..onMainFrameGone();

        expect(ctrl.value, _gone);
        expect(async.pendingTimers, isEmpty);
      });
    });

    test('once ready is ignored', () {
      final ctrl = _controller(initial: _ready)..onMainFrameGone();
      expect(ctrl.value, _ready);
    });

    test('is not retried when the app resumes', () {
      fakeAsync((async) {
        final driver = FakePageDriver();
        final ctrl = _controller(driver: driver)..onMainFrameGone();

        ctrl.onResumed();
        async.elapse(const Duration(seconds: 2));

        expect(ctrl.value, _gone);
        expect(driver.reloads, 0);
        expect(driver.probes, 0);
      });
    });

    test('is not retried when the connection returns', () {
      final network = FakeNetworkStatus();
      final driver = FakePageDriver();
      final ctrl = _controller(network: network, driver: driver)
        ..onMainFrameGone();

      network.emit(true);

      expect(ctrl.value, _gone);
      expect(driver.reloads, 0);
      expect(network.listens, 0);
    });

    test('is not retried when its content process is killed', () {
      final driver = FakePageDriver();
      final ctrl = _controller(driver: driver)..onMainFrameGone();

      ctrl.onProcessTerminated();

      expect(ctrl.value, _gone);
      expect(driver.reloads, 0);
    });
  });

  test('7 · a killed content process reloads in place', () {
    final driver = FakePageDriver();
    final ctrl = _controller(driver: driver, initial: _ready);

    ctrl.onProcessTerminated();

    expect(ctrl.value, _loading);
    expect(driver.reloads, 1);
  });

  test('7 · the reload after a killed process gets its own 10 s', () {
    fakeAsync((async) {
      final ctrl = _controller(driver: FakePageDriver(), initial: _ready);

      ctrl.onProcessTerminated();
      async.elapse(const Duration(milliseconds: 9900));
      expect(ctrl.value, _loading);
      async.elapse(const Duration(milliseconds: 100));

      expect(ctrl.value, _server);
    });
  });

  group('8 · resuming on a ready page', () {
    test('whose body answers changes nothing', () {
      fakeAsync((async) {
        final driver = FakePageDriver(probe: () async => 3);
        final ctrl = _controller(driver: driver, initial: _ready);
        final notifications = _notifications(ctrl);

        ctrl.onResumed();
        async.elapse(const Duration(seconds: 2));

        expect(driver.probes, 1);
        expect(ctrl.value, _ready);
        expect(driver.reloads, 0);
        expect(notifications(), 0);
      });
    });

    final dead = <String, Future<Object?> Function()>{
      'is empty': () async => 0,
      'answers null': () async => null,
      'throws': () async => throw StateError('dead webview'),
      'never answers': () => Completer<Object?>().future,
    };
    dead.forEach((how, probe) {
      test('whose body $how reloads it', () {
        fakeAsync((async) {
          final driver = FakePageDriver(probe: probe);
          final ctrl = _controller(driver: driver, initial: _ready);

          ctrl.onResumed();
          async.elapse(EmbeddedPageLoad.probeTimeout);

          expect(ctrl.value, _loading);
          expect(driver.reloads, 1);
        });
      });
    });

    test('the OS already reported killed reloads it once, not twice', () {
      fakeAsync((async) {
        final driver = FakePageDriver(probe: () => Completer<Object?>().future);
        final ctrl = _controller(driver: driver, initial: _ready);

        ctrl.onResumed();
        ctrl.onProcessTerminated();
        async.elapse(EmbeddedPageLoad.probeTimeout);

        expect(driver.reloads, 1);
      });
    });

    test('with no driver attached does nothing', () {
      fakeAsync((async) {
        final ctrl = _controller(initial: _ready);

        ctrl.onResumed();
        async.elapse(const Duration(seconds: 2));

        expect(ctrl.value, _ready);
      });
    });
  });

  group('9 · resuming', () {
    test('on a server failure retries, with a fresh 10 s', () {
      fakeAsync((async) {
        final driver = FakePageDriver();
        final ctrl = _controller(driver: driver, initial: _server);

        ctrl.onResumed();
        async.flushMicrotasks();
        expect(ctrl.value, _loading);
        expect(driver.reloads, 1);

        async.elapse(const Duration(milliseconds: 9900));
        expect(ctrl.value, _loading);
        async.elapse(const Duration(milliseconds: 100));
        expect(ctrl.value, _server);
      });
    });

    test('while offline waits for the connection instead', () {
      fakeAsync((async) {
        final driver = FakePageDriver();
        final ctrl = _controller(driver: driver, initial: _offline);

        ctrl.onResumed();
        async.elapse(const Duration(seconds: 2));

        expect(ctrl.value, _offline);
        expect(driver.reloads, 0);
      });
    });

    test('while loading leaves the load alone', () {
      fakeAsync((async) {
        final driver = FakePageDriver();
        final ctrl = _controller(driver: driver);

        ctrl.onResumed();
        async.elapse(const Duration(seconds: 2));

        expect(ctrl.value, _loading);
        expect(driver.reloads, 0);
        expect(driver.probes, 0);
      });
    });
  });

  group('10 · a connection that comes back', () {
    test('retries an offline failure on the first `true`', () async {
      final network = FakeNetworkStatus();
      final driver = FakePageDriver();
      final ctrl = _controller(network: network, driver: driver);
      await ctrl.onMainFrameError(
        WebResourceErrorType.NOT_CONNECTED_TO_INTERNET,
      );

      network.emit(false);
      expect(ctrl.value, _offline);
      expect(driver.reloads, 0);

      network.emit(true);
      expect(ctrl.value, _loading);
      expect(driver.reloads, 1);
      expect(network.listeners, 0);
    });

    test('never retries a server failure', () {
      final network = FakeNetworkStatus();
      final driver = FakePageDriver();
      final ctrl = _controller(network: network, driver: driver)
        ..onMainFrameHttpStatus(502);

      network.emit(true);

      expect(ctrl.value, _server);
      expect(driver.reloads, 0);
      expect(network.listens, 0);
    });
  });

  group('a connection dropped again and again while the phone is online', () {
    final dropped = WebResourceErrorType.NETWORK_CONNECTION_LOST;

    /// Runs [body] on a load that was dropped, retried at once by itself, and
    /// dropped again: offline, with the next automatic retry pending.
    void droppedTwice(
      void Function(
        FakeAsync async,
        EmbeddedPageLoadController ctrl,
        FakePageDriver driver,
        FakeNetworkStatus network,
      )
      body,
    ) {
      fakeAsync((async) {
        final network = FakeNetworkStatus(emitsOnListen: true);
        final driver = FakePageDriver();
        final ctrl = EmbeddedPageLoadController(network: network)
          ..attach(driver);
        ctrl.onMainFrameError(dropped);
        async.flushMicrotasks();
        expect(ctrl.value, _loading);
        expect(driver.reloads, 1, reason: 'the first retry is immediate');

        ctrl.onMainFrameError(dropped);
        async.flushMicrotasks();
        expect(ctrl.value, _offline);
        expect(driver.reloads, 1);

        body(async, ctrl, driver, network);
      });
    }

    test('reloads a bounded number of times', () {
      fakeAsync((async) {
        final driver = FakePageDriver();
        final ctrl = _controller(
          network: FakeNetworkStatus(emitsOnListen: true),
          driver: driver,
        );

        // Every load is dropped 100 ms in, for 30 s.
        for (var i = 0; i < 300; i++) {
          ctrl.onMainFrameError(dropped);
          async.elapse(const Duration(milliseconds: 100));
        }

        expect(driver.reloads, inInclusiveRange(5, 7));
      });
    });

    test('is retried once the delay has passed', () {
      droppedTwice((async, ctrl, driver, _) {
        async.elapse(
          EmbeddedPageLoad.autoRetryDelay - const Duration(milliseconds: 1),
        );
        expect(ctrl.value, _offline);
        expect(driver.reloads, 1);

        async.elapse(const Duration(milliseconds: 1));
        expect(ctrl.value, _loading);
        expect(driver.reloads, 2);
      });
    });

    test('a repeated `true` does not push the retry back', () {
      droppedTwice((async, ctrl, driver, network) {
        async.elapse(const Duration(seconds: 3));
        network.emit(true);
        async.elapse(const Duration(seconds: 2));

        expect(driver.reloads, 2);
      });
    });

    test('losing the connection drops the pending retry until it returns', () {
      droppedTwice((async, ctrl, driver, network) {
        network.emit(false);
        async.elapse(const Duration(seconds: 20));
        expect(ctrl.value, _offline);
        expect(driver.reloads, 1);

        network.emit(true);
        async.elapse(EmbeddedPageLoad.autoRetryDelay);
        expect(driver.reloads, 2);
      });
    });

    test('ready cancels the pending retry, and the next is immediate', () {
      droppedTwice((async, ctrl, driver, _) {
        ctrl.markReady();
        async.elapse(const Duration(seconds: 20));
        expect(ctrl.value, _ready);
        expect(driver.reloads, 1);
        expect(async.pendingTimers, isEmpty);

        ctrl.onProcessTerminated();
        ctrl.onMainFrameError(dropped);
        async.flushMicrotasks();
        expect(ctrl.value, _loading);
        expect(driver.reloads, 3);
      });
    });

    test('a manual retry replaces the pending one, and the next is '
        'immediate', () {
      droppedTwice((async, ctrl, driver, _) {
        ctrl.retry();
        expect(ctrl.value, _loading);
        expect(driver.reloads, 2);

        ctrl.onMainFrameError(dropped);
        async.flushMicrotasks();
        expect(ctrl.value, _loading);
        expect(driver.reloads, 3);
      });
    });

    test('dispose cancels the pending retry', () {
      droppedTwice((async, ctrl, driver, _) {
        ctrl.dispose();
        expect(async.pendingTimers, isEmpty);
        async.elapse(const Duration(seconds: 20));
        expect(driver.reloads, 1);
      });
    });
  });

  test('11 · a ready page never touches the network', () {
    fakeAsync((async) {
      final network = FakeNetworkStatus();
      final ctrl = _controller(network: network, initial: _ready);

      async.elapse(const Duration(seconds: 20));

      expect(ctrl.value, _ready);
      expect(network.isOnlineCalls, 0);
      expect(network.listens, 0);
    });
  });

  group('12 · leaving a failure', () {
    test('retry() loads again', () {
      final driver = FakePageDriver();
      final ctrl = _controller(driver: driver)..onMainFrameHttpStatus(500);
      expect(ctrl.value, _server);

      ctrl.retry();

      expect(ctrl.value, _loading);
      expect(driver.reloads, 1);
    });

    test('a late ready shows the page and stops waiting for the network', () {
      final network = FakeNetworkStatus();
      final ctrl = _controller(network: network, initial: _offline);
      expect(network.listeners, 1);

      ctrl.markReady();

      expect(ctrl.value, _ready);
      expect(network.listeners, 0);
    });

    test('dispose stops waiting for the network', () {
      final network = FakeNetworkStatus();
      final ctrl = EmbeddedPageLoadController(
        network: network,
        initial: _offline,
      );
      expect(network.listeners, 1);

      ctrl.dispose();

      expect(network.listeners, 0);
    });
  });

  group('InAppWebViewPageDriver', () {
    test('reloads the webview, or loads the given URL afresh', () async {
      final plain = _FakeWebView();
      await InAppWebViewPageDriver(plain).reload();
      expect(plain.calls, ['reload']);

      final board = _FakeWebView();
      await InAppWebViewPageDriver(
        board,
        reloadUrl: () => 'https://r.test/board/relay?embed=1',
      ).reload();
      expect(board.calls, ['load https://r.test/board/relay?embed=1']);
    });

    test('probes the body with the one script', () async {
      final webView = _FakeWebView();

      expect(await InAppWebViewPageDriver(webView).probeBody(), 4);

      expect(
        InAppWebViewPageDriver.probeScript,
        'document.body && document.body.childElementCount',
      );
      expect(webView.calls, ['eval ${InAppWebViewPageDriver.probeScript}']);
    });
  });
}

/// The three [InAppWebViewController] calls the driver makes: the real one
/// needs a platform webview.
class _FakeWebView extends Fake implements InAppWebViewController {
  final calls = <String>[];

  @override
  Future<void> reload() async => calls.add('reload');

  @override
  Future<void> loadUrl({
    required URLRequest urlRequest,
    @Deprecated('Use `allowingReadAccessTo` instead')
    Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async => calls.add('load ${urlRequest.url}');

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    calls.add('eval $source');
    return 4;
  }
}
