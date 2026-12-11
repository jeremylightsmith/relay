import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/config.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';

const _ios = 'ios-123.apps.googleusercontent.com';

void main() {
  test('iOS passes the iOS OAuth client id', () {
    expect(
      AuthController.googleClientIdFor(TargetPlatform.iOS, iosClientId: _ios),
      _ios,
    );
  });

  test('Android passes no client id, even when an iOS one is configured', () {
    expect(
      AuthController.googleClientIdFor(
        TargetPlatform.android,
        iosClientId: _ios,
      ),
      isNull,
    );
  });

  test('Android passes no client id by default', () {
    expect(AuthController.googleClientIdFor(TargetPlatform.android), isNull);
  });

  test('iOS defaults to AppConfig.googleIosClientId', () {
    expect(
      AuthController.googleClientIdFor(TargetPlatform.iOS),
      AppConfig.googleIosClientId,
    );
  });
}
