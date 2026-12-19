import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/features/card/card_load_controller.dart';

const _timeout = Duration(seconds: 15);

void main() {
  test('1 · a load that stops is loaded, and the timer is cancelled', () {
    fakeAsync((async) {
      final ctrl = CardLoadController(timeout: _timeout)
        ..start()
        ..loadStopped();

      expect(ctrl.value, CardLoadPhase.loaded);
      async.elapse(const Duration(seconds: 20));
      expect(ctrl.value, CardLoadPhase.loaded);
      ctrl.dispose();
    });
  });

  test('2 · a load with no stop fails when the timeout elapses', () {
    fakeAsync((async) {
      final ctrl = CardLoadController(timeout: _timeout)..start();

      async.elapse(const Duration(seconds: 14));
      expect(ctrl.value, CardLoadPhase.loading);
      async.elapse(const Duration(seconds: 1));
      expect(ctrl.value, CardLoadPhase.failed);
      ctrl.dispose();
    });
  });

  test('3 · a late load-stop never hides a main-frame error', () {
    fakeAsync((async) {
      final ctrl = CardLoadController(timeout: _timeout)
        ..start()
        ..mainFrameError()
        ..loadStopped();

      expect(ctrl.value, CardLoadPhase.failed);
      ctrl.dispose();
    });
  });

  test('4 · start() after a failure re-arms the timer', () {
    fakeAsync((async) {
      final ctrl = CardLoadController(
        timeout: _timeout,
        initial: CardLoadPhase.failed,
      )..start();

      expect(ctrl.value, CardLoadPhase.loading);
      async.elapse(_timeout);
      expect(ctrl.value, CardLoadPhase.failed);
      ctrl.dispose();
    });
  });

  test('defaults to loading before start()', () {
    final ctrl = CardLoadController(timeout: _timeout);
    expect(ctrl.value, CardLoadPhase.loading);
    ctrl.dispose();
  });
}
