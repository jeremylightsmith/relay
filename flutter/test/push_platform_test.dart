import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/features/push/push_platform.dart';
import 'package:relay_mobile/features/push/push_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('relay/push');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// Answers every `relay/push` call with [answer] and records the calls.
  List<MethodCall> mockChannel(Object? Function(MethodCall call) answer) {
    final recorded = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      recorded.add(call);
      return answer(call);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    return recorded;
  }

  group('pushPlatformFor', () {
    test('android gets the AndroidPushPlatform, posted as android', () {
      final platform = pushPlatformFor(TargetPlatform.android);

      expect(platform, isA<AndroidPushPlatform>());
      expect(platform.apiPlatform, 'android');
    });

    test('iOS gets the IosPushPlatform, posted as ios', () {
      final platform = pushPlatformFor(TargetPlatform.iOS);

      expect(platform, isA<IosPushPlatform>());
      expect(platform.apiPlatform, 'ios');
    });
  });

  group('pushPlatformProvider', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('picks the AndroidPushPlatform on Android', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(pushPlatformProvider), isA<AndroidPushPlatform>());
    });
  });

  group('AndroidPushPlatform over relay/push', () {
    test('maps the native authorization status names', () async {
      final answers = ['notDetermined', 'denied', 'authorized'];
      mockChannel((call) => answers.removeAt(0));
      final platform = AndroidPushPlatform();

      expect(
        await platform.authorizationStatus(),
        PushAuthorizationStatus.notDetermined,
      );
      expect(
        await platform.authorizationStatus(),
        PushAuthorizationStatus.denied,
      );
      expect(
        await platform.authorizationStatus(),
        PushAuthorizationStatus.authorized,
      );
    });

    test('an unknown status name throws StateError', () async {
      mockChannel((call) => 'granted');

      expect(
        AndroidPushPlatform().authorizationStatus(),
        throwsA(isA<StateError>()),
      );
    });

    test('delivers a native onNotificationTap to the tap handler', () async {
      final platform = AndroidPushPlatform();
      Map<String, dynamic>? received;
      platform.onNotificationTap((payload) => received = payload);
      // The platform installed the channel's inbound handler; drop it after.
      addTearDown(() => channel.setMethodCallHandler(null));

      await messenger.handlePlatformMessage(
        'relay/push',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onNotificationTap', {
            'card_ref': 'RE1',
            'board_slug': 'relay',
            'kind': 'needs_input',
          }),
        ),
        (_) {},
      );

      expect(received, {
        'card_ref': 'RE1',
        'board_slug': 'relay',
        'kind': 'needs_input',
      });
    });

    test('requestPermissionAndToken resolves the FCM token', () async {
      final recorded = mockChannel((call) => 'fcm-tok-3');

      expect(
        await AndroidPushPlatform().requestPermissionAndToken(),
        'fcm-tok-3',
      );
      expect(recorded.single.method, 'requestPermissionAndToken');
    });
  });
}
