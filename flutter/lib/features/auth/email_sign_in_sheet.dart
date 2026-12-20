import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_controller.dart';
import 'sign_in_screen.dart';

/// RE511: slides the email sign-in sheet up over the sign-in screen. Dismissed
/// by dragging or tapping the scrim — there is deliberately no Cancel.
Future<void> showEmailSignInSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    // The theme surface, not white, so the sheet follows dark mode.
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (_) => const EmailSignInSheet(),
  );
}

/// RE511: email + password for the one App Review demo account, laid out as
/// card mockup "A — quiet "Sign in with email" text button opening a bottom
/// sheet". It owns its error and its in-flight state (it awaits
/// [AuthController.signInWithEmail]); on success it pops itself, and the
/// router takes the app on exactly as after Apple or Google.
class EmailSignInSheet extends ConsumerStatefulWidget {
  const EmailSignInSheet({super.key});

  static const fieldHeight = 44.0;
  static const fieldRadius = 10.0;

  @override
  ConsumerState<EmailSignInSheet> createState() => _EmailSignInSheetState();
}

class _EmailSignInSheetState extends ConsumerState<EmailSignInSheet> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _passwordFocus = FocusNode();
  bool _obscured = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Sign in enables as the fields fill.
    _email.addListener(_changed);
    _password.addListener(_changed);
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  bool get _canSubmit =>
      !_submitting && _email.text.isNotEmpty && _password.text.isNotEmpty;

  Future<void> _submit() async {
    if (!_canSubmit) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    final error = await ref
        .read(authProvider.notifier)
        .signInWithEmail(_email.text, _password.text);
    if (!mounted) return;
    if (error == null) {
      // A modal left on the navigator would strand the sheet over the app.
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _submitting = false;
      _error = error;
    });
    // Keep the email; ask for the password again.
    _password.clear();
    _passwordFocus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final labelStyle = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      color: scheme.onSurface.withValues(alpha: 0.60),
    );

    return Padding(
      key: const Key('email_sign_in_sheet'),
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Sign in with email',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.425, // tracking-tight at 17px
                ),
              ),
              const SizedBox(height: 16),
              Text('Email', style: labelStyle),
              const SizedBox(height: 6),
              TextField(
                key: const Key('email_sign_in_email'),
                controller: _email,
                readOnly: _submitting,
                autofocus: true,
                autocorrect: false,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                textAlignVertical: TextAlignVertical.center,
                style: const TextStyle(fontSize: 14),
                decoration: _fieldDecoration(),
              ),
              const SizedBox(height: 12),
              Text('Password', style: labelStyle),
              const SizedBox(height: 6),
              TextField(
                key: const Key('email_sign_in_password'),
                controller: _password,
                focusNode: _passwordFocus,
                readOnly: _submitting,
                obscureText: _obscured,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.go,
                onSubmitted: (_) => _submit(),
                textAlignVertical: TextAlignVertical.center,
                style: const TextStyle(fontSize: 14),
                decoration: _fieldDecoration(
                  suffixIcon: TextButton(
                    key: const Key('email_sign_in_show'),
                    onPressed: () => setState(() => _obscured = !_obscured),
                    style: TextButton.styleFrom(
                      foregroundColor: scheme.onSurface.withValues(alpha: 0.50),
                      textStyle: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(_obscured ? 'Show' : 'Hide'),
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                // The screen's `sign_in_error` look, minus its "Try again".
                Container(
                  key: const Key('email_sign_in_error'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(
                      SignInScreen.providerRadius,
                    ),
                  ),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
              ] else
                const SizedBox(height: 20),
              SizedBox(
                height: EmailSignInSheet.fieldHeight,
                child: FilledButton(
                  key: const Key('email_sign_in_submit'),
                  onPressed: _canSubmit ? _submit : null,
                  style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        SignInScreen.providerRadius,
                      ),
                    ),
                    textStyle: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: _submitting
                      ? const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            SizedBox(width: 8),
                            Text('Signing in…'),
                          ],
                        )
                      : const Text('Sign in'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  InputDecoration _fieldDecoration({Widget? suffixIcon}) => InputDecoration(
    isDense: true,
    constraints: const BoxConstraints.tightFor(
      height: EmailSignInSheet.fieldHeight,
    ),
    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(EmailSignInSheet.fieldRadius),
    ),
    suffixIcon: suffixIcon,
    suffixIconConstraints: const BoxConstraints(),
  );
}
