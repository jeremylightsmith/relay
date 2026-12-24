import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/app/network_status.dart';

class _FakeConnectivity extends Fake implements Connectivity {
  _FakeConnectivity({this.check, this.changes = const Stream.empty()});

  final Future<List<ConnectivityResult>> Function()? check;
  final Stream<List<ConnectivityResult>> changes;

  @override
  Future<List<ConnectivityResult>> checkConnectivity() => check!();

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged => changes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('online is any connection other than none', () async {
    Future<bool> online(List<ConnectivityResult> results) =>
        ConnectivityNetworkStatus(
          _FakeConnectivity(check: () async => results),
        ).isOnline();

    expect(await online([ConnectivityResult.none]), isFalse);
    expect(await online([ConnectivityResult.wifi]), isTrue);
    expect(
      await online([ConnectivityResult.none, ConnectivityResult.vpn]),
      isTrue,
    );
  });

  test('a failing plugin counts as online', () async {
    final status = ConnectivityNetworkStatus(
      _FakeConnectivity(check: () async => throw PlatformException(code: 'x')),
    );

    expect(await status.isOnline(), isTrue);
  });

  test('no plugin at all (flutter test) counts as online', () async {
    expect(await ConnectivityNetworkStatus().isOnline(), isTrue);
  });

  test('onlineChanges maps results and swallows errors', () async {
    final changes = StreamController<List<ConnectivityResult>>();
    final seen = <bool>[];
    ConnectivityNetworkStatus(
      _FakeConnectivity(changes: changes.stream),
    ).onlineChanges.listen(seen.add);

    changes
      ..add([ConnectivityResult.none])
      ..addError(PlatformException(code: 'x'))
      ..add([ConnectivityResult.mobile]);
    await changes.close();

    expect(seen, [false, true]);
  });
}
