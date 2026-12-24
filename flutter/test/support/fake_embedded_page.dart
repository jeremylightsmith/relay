import 'dart:async';

import 'package:relay_mobile/app/embedded_page_host.dart';
import 'package:relay_mobile/app/network_status.dart';

/// A [NetworkStatus] the test drives, counting every use (RE534).
class FakeNetworkStatus implements NetworkStatus {
  FakeNetworkStatus({this.online = true, this.emitsOnListen = false});

  /// What [isOnline] answers.
  bool online;

  /// Whether [onlineChanges] starts with the current [online], as the real
  /// plugin does: a moment after the listen, never during it.
  final bool emitsOnListen;

  /// Holds back [isOnline]'s answer until it completes, when set.
  Completer<void>? gate;

  int isOnlineCalls = 0;

  /// How often [onlineChanges] was listened to, ever.
  int listens = 0;

  /// How many of those listeners are still there.
  int listeners = 0;

  final Set<StreamController<bool>> _active = {};

  @override
  Future<bool> isOnline() async {
    isOnlineCalls++;
    await gate?.future;
    return online;
  }

  @override
  Stream<bool> get onlineChanges {
    late final StreamController<bool> changes;
    changes = StreamController<bool>(
      sync: true,
      onListen: () {
        listens++;
        listeners++;
        _active.add(changes);
        if (emitsOnListen) {
          scheduleMicrotask(() {
            if (_active.contains(changes)) changes.add(online);
          });
        }
      },
      onCancel: () {
        listeners--;
        _active.remove(changes);
      },
    );
    return changes.stream;
  }

  /// Emits a connectivity change to whoever listens.
  void emit(bool value) {
    for (final changes in _active.toList()) {
      changes.add(value);
    }
  }
}

/// An [EmbeddedPageDriver] that counts reloads and answers the resume probe
/// with [probe] (RE534).
class FakePageDriver implements EmbeddedPageDriver {
  FakePageDriver({Future<Object?> Function()? probe})
    : probe = probe ?? (() async => 1);

  Future<Object?> Function() probe;

  int reloads = 0;
  int probes = 0;

  @override
  Future<void> reload() async => reloads++;

  @override
  Future<Object?> probeBody() {
    probes++;
    return probe();
  }
}
