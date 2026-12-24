import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether the phone has a connection (RE534): what tells an offline page
/// failure from a server that isn't answering, and when to try again.
abstract interface class NetworkStatus {
  Future<bool> isOnline();

  /// `true`/`false` as the connection comes and goes. May repeat a value, and
  /// may start with the current one.
  Stream<bool> get onlineChanges;
}

/// [NetworkStatus] over `connectivity_plus`: any connection but `none` is
/// online. A failing plugin counts as online, never a crash — the same posture
/// as the Keychain stores, since `flutter test` has no platform channel.
class ConnectivityNetworkStatus implements NetworkStatus {
  ConnectivityNetworkStatus([Connectivity? connectivity])
    : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;

  static bool _isOnline(List<ConnectivityResult> results) =>
      results.any((result) => result != ConnectivityResult.none);

  @override
  Future<bool> isOnline() async {
    try {
      return _isOnline(await _connectivity.checkConnectivity());
    } catch (e) {
      debugPrint('[network] status check failed: $e');
      return true;
    }
  }

  @override
  Stream<bool> get onlineChanges => _connectivity.onConnectivityChanged
      .map(_isOnline)
      .handleError(
        (Object e) => debugPrint('[network] status stream failed: $e'),
      );
}

final networkStatusProvider = Provider<NetworkStatus>(
  (ref) => ConnectivityNetworkStatus(),
);
