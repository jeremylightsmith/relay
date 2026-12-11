import 'package:flutter/services.dart';

/// What the OS currently thinks about this app's notification permission. Mirrors
/// iOS's UNAuthorizationStatus (RLY-84 §1); Android reports only
/// notDetermined / denied / authorized (RE528).
enum PushAuthorizationStatus {
  /// The one-shot OS prompt is unspent — AUTH-03 is what stops us burning it cold.
  notDetermined,

  /// iOS will not show the prompt again.
  denied,
  authorized,
  provisional,
  ephemeral,
}

/// The native push seam: APNs on iOS, FCM on Android (RE528). Android uses native
/// Firebase (`firebase-messaging` in Gradle) behind the same `relay/push` channel,
/// deliberately without the firebase_messaging Flutter plugin — one token and a
/// tap callback do not need its weight.
///
/// An interface rather than a bare MethodChannel so PushService is testable
/// without the OS (see test/push_service_test.dart).
abstract class PushPlatform {
  /// The `platform` this device's token is registered as with the backend:
  /// `'ios'` (APNs) or `'android'` (FCM).
  String get apiPlatform;

  /// Shows the OS permission dialog and, if granted, resolves the push token
  /// (APNs device token on iOS, FCM token on Android). Null when the user
  /// declines or registration fails.
  Future<String?> requestPermissionAndToken();

  /// The notification payload the app was cold-started from, if any.
  Future<Map<String, dynamic>?> initialNotification();

  /// Called with the payload whenever a notification is tapped while the app is
  /// already running (foreground or background).
  void onNotificationTap(void Function(Map<String, dynamic> payload) handler);

  /// What the OS currently thinks about notification permission. **Throws** when
  /// the status cannot be read (channel error, unknown status); callers treat
  /// that as "unavailable" and skip (RLY-84 §1).
  Future<PushAuthorizationStatus> authorizationStatus();

  /// Resolves the push token **without** requesting authorization — no prompt,
  /// no dialog. Null when the app is not authorized or registration fails.
  ///
  /// This is the silent re-registration path (RLY-84 §2): once the gate stops
  /// showing AUTH-03, this is the only thing keeping an authorized device
  /// registered.
  Future<String?> tokenIfAuthorized();
}

/// Picks the native push seam for [platform]: FCM on Android, APNs otherwise.
PushPlatform pushPlatformFor(TargetPlatform platform) {
  return platform == TargetPlatform.android
      ? AndroidPushPlatform()
      : IosPushPlatform();
}

/// The real implementation, over the `relay/push` channel — implemented with the
/// same name and methods in ios/Runner/AppDelegate.swift and
/// android/app/src/main/kotlin/app/hamaca/hamaca/MainActivity.kt.
///
/// The constructor installs the channel's MethodCallHandler, and a channel has
/// exactly one: build it only through `pushPlatformProvider`.
abstract class ChannelPushPlatform implements PushPlatform {
  ChannelPushPlatform() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onNotificationTap' && _handler != null) {
        _handler!(Map<String, dynamic>.from(call.arguments as Map));
      }
    });
  }

  static const MethodChannel _channel = MethodChannel('relay/push');
  void Function(Map<String, dynamic>)? _handler;

  @override
  Future<String?> requestPermissionAndToken() async {
    return _channel.invokeMethod<String>('requestPermissionAndToken');
  }

  @override
  Future<Map<String, dynamic>?> initialNotification() async {
    final payload = await _channel.invokeMethod<Map<Object?, Object?>>(
      'initialNotification',
    );
    return payload == null ? null : Map<String, dynamic>.from(payload);
  }

  @override
  void onNotificationTap(void Function(Map<String, dynamic> payload) handler) {
    _handler = handler;
  }

  @override
  Future<PushAuthorizationStatus> authorizationStatus() async {
    final name = await _channel.invokeMethod<String>('authorizationStatus');
    return _statusFromName(name);
  }

  @override
  Future<String?> tokenIfAuthorized() {
    return _channel.invokeMethod<String>('tokenIfAuthorized');
  }

  /// Null (an iOS `@unknown` UNAuthorizationStatus) or an unrecognised name means the
  /// status is unavailable. Throw rather than guess: every gate decision hangs off
  /// this value, and PushOnboarding already turns a throw into a safe skip.
  PushAuthorizationStatus _statusFromName(String? name) {
    switch (name) {
      case 'notDetermined':
        return PushAuthorizationStatus.notDetermined;
      case 'denied':
        return PushAuthorizationStatus.denied;
      case 'authorized':
        return PushAuthorizationStatus.authorized;
      case 'provisional':
        return PushAuthorizationStatus.provisional;
      case 'ephemeral':
        return PushAuthorizationStatus.ephemeral;
      default:
        throw StateError('unknown push authorization status: $name');
    }
  }
}

/// APNs, over the channel in ios/Runner/AppDelegate.swift.
class IosPushPlatform extends ChannelPushPlatform {
  @override
  String get apiPlatform => 'ios';
}

/// FCM, over the channel in android/…/MainActivity.kt (RE528).
class AndroidPushPlatform extends ChannelPushPlatform {
  @override
  String get apiPlatform => 'android';
}
