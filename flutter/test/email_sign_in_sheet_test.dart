// RE511: the quiet "Sign in with email" button on the sign-in screen and the
// bottom sheet it opens — card mockup "A — quiet "Sign in with email" text
// button opening a bottom sheet".
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/app/theme.dart';
import 'package:relay_mobile/features/auth/auth_controller.dart';
import 'package:relay_mobile/features/auth/sign_in_screen.dart';

import 'support/fake_auth.dart';

const _button = Key('sign_in_email');
const _sheet = Key('email_sign_in_sheet');
const _email = Key('email_sign_in_email');
const _password = Key('email_sign_in_password');
const _show = Key('email_sign_in_show');
const _submit = Key('email_sign_in_submit');
const _error = Key('email_sign_in_error');

const _mismatch = "That email and password don't match.";
const _unreachable = "Couldn't reach Hamaca. Check your connection.";

final _ios = TargetPlatformVariant.only(TargetPlatform.iOS);
final _android = TargetPlatformVariant.only(TargetPlatform.android);
final _scheme = RelayTheme.light.colorScheme;

Future<FakeAuthController> pumpSignIn(
  WidgetTester tester, {
  AuthState seed = const AuthState(status: AuthStatus.signedOut),
}) async {
  final fake = FakeAuthController(seed);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [authProvider.overrideWith(() => fake)],
      child: MaterialApp(theme: RelayTheme.light, home: const SignInScreen()),
    ),
  );
  // pump(), not pumpAndSettle(): a signingIn seed spins a progress indicator.
  await tester.pump();
  return fake;
}

/// The signed-out screen with the email sheet opened over it.
Future<FakeAuthController> openSheet(WidgetTester tester) async {
  final fake = await pumpSignIn(tester);
  await tester.tap(find.byKey(_button));
  await tester.pumpAndSettle();
  return fake;
}

TextField field(WidgetTester tester, Key key) =>
    tester.widget<TextField>(find.byKey(key));

FilledButton submitButton(WidgetTester tester) =>
    tester.widget<FilledButton>(find.byKey(_submit));

/// The style the text is actually painted with (theme + button + widget merged).
TextStyle paintedStyle(WidgetTester tester, Finder text) =>
    tester.renderObject<RenderParagraph>(text).text.style!;

Future<void> fillAndSubmit(
  WidgetTester tester, {
  String email = 'review@example.com',
  String password = 'wrong',
}) async {
  await tester.enterText(find.byKey(_email), email);
  await tester.enterText(find.byKey(_password), password);
  await tester.pump();
  await tester.tap(find.byKey(_submit));
}

void main() {
  for (final (variant, lastProvider) in [
    (_ios, const Key('sign_in_apple')),
    (_android, const Key('sign_in_google')),
  ]) {
    testWidgets('a quiet text button sits under the last provider button', (
      tester,
    ) async {
      await pumpSignIn(tester);

      final button = find.byKey(_button);
      expect(button, findsOneWidget);
      expect(tester.widget(button), isA<TextButton>());
      expect(
        find.descendant(of: button, matching: find.text('Sign in with email')),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(button).dy,
        greaterThan(tester.getBottomLeft(find.byKey(lastProvider)).dy),
      );
      expect(
        find.descendant(of: button, matching: find.byType(Icon)),
        findsNothing,
      );
      expect(find.text('or'), findsNothing);

      final style = paintedStyle(tester, find.text('Sign in with email'));
      expect(style.fontSize, 13);
      expect(style.fontWeight, FontWeight.w500);
      expect(style.color!.a, closeTo(0.55, 0.01));
      expect(
        style.color!.withValues(alpha: 1),
        _scheme.onSurface.withValues(alpha: 1),
      );
    }, variant: variant);
  }

  testWidgets('the text button is 20px below Apple and centred', (
    tester,
  ) async {
    await pumpSignIn(tester);

    final button = find.byKey(_button);
    final apple = find.byKey(const Key('sign_in_apple'));
    expect(tester.getTopLeft(button).dy - tester.getBottomLeft(apple).dy, 20);
    expect(tester.getCenter(button).dx, tester.getCenter(apple).dx);
  }, variant: _ios);

  testWidgets('the text button is disabled while any sign-in is in flight', (
    tester,
  ) async {
    await pumpSignIn(
      tester,
      seed: const AuthState(
        status: AuthStatus.signingIn,
        method: SignInMethod.google,
      ),
    );

    expect(tester.widget<TextButton>(find.byKey(_button)).onPressed, isNull);
  });

  testWidgets('tapping it opens the email sheet with its two fields', (
    tester,
  ) async {
    await openSheet(tester);

    expect(find.byKey(_sheet), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(_sheet),
        matching: find.text('Sign in with email'),
      ),
      findsOneWidget,
    );
    expect(find.text('Email'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);

    final email = field(tester, _email);
    expect(email.keyboardType, TextInputType.emailAddress);
    expect(email.autofocus, isTrue);
    expect(email.autocorrect, isFalse);
    expect(email.textInputAction, TextInputAction.next);

    final password = field(tester, _password);
    expect(password.obscureText, isTrue);
    expect(password.textInputAction, TextInputAction.go);

    expect(find.text('Cancel'), findsNothing);
    expect(find.text('Forgot password?'), findsNothing);
    expect(find.textContaining('Sign up'), findsNothing);
  });

  testWidgets('the sheet matches the mockup: 22px top corners, title, labels, '
      '44px fields and button', (tester) async {
    await openSheet(tester);

    final sheet = tester.widget<BottomSheet>(find.byType(BottomSheet));
    expect(
      sheet.shape,
      const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
    );
    expect(sheet.showDragHandle, isTrue);
    expect(sheet.backgroundColor, _scheme.surface);

    final title = paintedStyle(
      tester,
      find.descendant(
        of: find.byKey(_sheet),
        matching: find.text('Sign in with email'),
      ),
    );
    expect(title.fontSize, 17);
    expect(title.fontWeight, FontWeight.w600);

    for (final label in ['Email', 'Password']) {
      final style = paintedStyle(tester, find.text(label));
      expect(style.fontSize, 11);
      expect(style.fontWeight, FontWeight.w600);
      expect(style.color!.a, closeTo(0.60, 0.01));
    }

    // 24px horizontal padding inside the sheet.
    expect(
      tester.getTopLeft(find.byKey(_email)).dx -
          tester.getTopLeft(find.byKey(_sheet)).dx,
      24,
    );

    for (final key in [_email, _password]) {
      expect(tester.getSize(find.byKey(key)).height, 44);
      final border = field(tester, key).decoration!.border!;
      expect(
        (border as OutlineInputBorder).borderRadius,
        BorderRadius.circular(10),
      );
      expect(field(tester, key).style!.fontSize, 14);
    }

    final showStyle = paintedStyle(tester, find.text('Show'));
    expect(showStyle.fontSize, 11);
    expect(showStyle.fontWeight, FontWeight.w600);
    expect(showStyle.color!.a, closeTo(0.50, 0.01));

    expect(tester.getSize(find.byKey(_submit)).height, 44);
    expect(
      tester.getSize(find.byKey(_submit)).width,
      tester.getSize(find.byKey(_email)).width,
    );
    expect(
      submitButton(tester).style!.shape!.resolve({}),
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
    );
    expect(
      tester.getTopLeft(find.byKey(_submit)).dy -
          tester.getBottomLeft(find.byKey(_password)).dy,
      20,
    );
    final label = paintedStyle(
      tester,
      find.descendant(of: find.byKey(_submit), matching: find.text('Sign in')),
    );
    expect(label.fontSize, 14.5);
    expect(label.fontWeight, FontWeight.w600);
  });

  testWidgets('Sign in stays disabled until both fields are filled', (
    tester,
  ) async {
    await openSheet(tester);
    expect(submitButton(tester).onPressed, isNull);

    await tester.enterText(find.byKey(_email), 'review@example.com');
    await tester.pump();
    expect(submitButton(tester).onPressed, isNull);

    await tester.enterText(find.byKey(_email), '');
    await tester.enterText(find.byKey(_password), 'correct-horse');
    await tester.pump();
    expect(submitButton(tester).onPressed, isNull);

    await tester.enterText(find.byKey(_email), 'review@example.com');
    await tester.pump();
    expect(submitButton(tester).onPressed, isNotNull);
  });

  testWidgets('Show reveals the password and Hide hides it again', (
    tester,
  ) async {
    await openSheet(tester);
    await tester.enterText(find.byKey(_password), 'correct-horse');
    await tester.pump();

    await tester.tap(find.byKey(_show));
    await tester.pump();
    expect(field(tester, _password).obscureText, isFalse);
    expect(
      find.descendant(of: find.byKey(_show), matching: find.text('Hide')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(_show));
    await tester.pump();
    expect(field(tester, _password).obscureText, isTrue);
    expect(
      find.descendant(of: find.byKey(_show), matching: find.text('Show')),
      findsOneWidget,
    );
  });

  testWidgets('while signing in the button spins, everything is locked, and '
      'the typed credentials were sent', (tester) async {
    final fake = await openSheet(tester);
    fake.emailSignInReply = () => Completer<String?>().future;

    await fillAndSubmit(tester);
    // pump(), not pumpAndSettle(): the spinner animates forever.
    await tester.pump();

    expect(find.text('Signing in…'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(_submit),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    final spinner = tester.getSize(
      find
          .ancestor(
            of: find.byType(CircularProgressIndicator),
            matching: find.byType(SizedBox),
          )
          .first,
    );
    expect(spinner, const Size(16, 16));
    expect(submitButton(tester).onPressed, isNull);
    expect(field(tester, _email).readOnly, isTrue);
    expect(field(tester, _password).readOnly, isTrue);
    expect(fake.emailSignInCalls.single, (
      email: 'review@example.com',
      password: 'wrong',
    ));
  });

  testWidgets('a mismatch shows the error above Sign in, keeps the email, '
      'clears and refocuses the password', (tester) async {
    final fake = await openSheet(tester);
    fake.emailSignInReply = () => Future.value(_mismatch);

    await tester.enterText(find.byKey(_email), 'review@example.com');
    await tester.enterText(find.byKey(_password), 'wrong');
    await tester.pump();
    // Submit with `go`, which drops the field's focus the way the keyboard
    // does — so a focused password afterwards is the sheet's doing.
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();

    final error = find.byKey(_error);
    expect(
      find.descendant(of: error, matching: find.text(_mismatch)),
      findsOneWidget,
    );
    expect(
      tester.getBottomLeft(error).dy,
      lessThan(tester.getTopLeft(find.byKey(_submit)).dy),
    );
    expect(
      tester.getTopLeft(find.byKey(_submit)).dy -
          tester.getBottomLeft(error).dy,
      16,
    );
    final decoration =
        tester.widget<Container>(error).decoration! as BoxDecoration;
    expect(decoration.color, _scheme.errorContainer);
    expect(decoration.borderRadius, BorderRadius.circular(11));
    final text = tester.widget<Text>(
      find.descendant(of: error, matching: find.text(_mismatch)),
    );
    expect(text.style!.fontSize, 12.5);
    expect(text.style!.color, _scheme.onErrorContainer);
    expect(
      find.descendant(of: error, matching: find.byType(TextButton)),
      findsNothing,
    );

    expect(field(tester, _email).controller!.text, 'review@example.com');
    expect(field(tester, _password).controller!.text, isEmpty);
    expect(field(tester, _password).focusNode!.hasFocus, isTrue);
    expect(find.byKey(_sheet), findsOneWidget);
  });

  testWidgets('a network failure shows the connection message', (tester) async {
    final fake = await openSheet(tester);
    fake.emailSignInReply = () => Future.value(_unreachable);

    await fillAndSubmit(tester);
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(_error),
        matching: find.text(_unreachable),
      ),
      findsOneWidget,
    );
  });

  testWidgets('success closes the sheet', (tester) async {
    final fake = await openSheet(tester);
    fake.emailSignInReply = () => Future.value(null);

    await fillAndSubmit(tester);
    await tester.pumpAndSettle();

    expect(find.byKey(_sheet), findsNothing);
    expect(fake.emailSignInCalls, hasLength(1));
  });

  testWidgets('go on the password field submits when both are filled', (
    tester,
  ) async {
    final fake = await openSheet(tester);
    fake.emailSignInReply = () => Completer<String?>().future;

    await tester.enterText(find.byKey(_email), 'review@example.com');
    await tester.enterText(find.byKey(_password), 'correct-horse');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();

    expect(fake.emailSignInCalls, hasLength(1));
  });

  testWidgets('go with the password empty makes no call', (tester) async {
    final fake = await openSheet(tester);

    await tester.enterText(find.byKey(_email), 'review@example.com');
    await tester.showKeyboard(find.byKey(_password));
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();

    expect(fake.emailSignInCalls, isEmpty);
  });
}
