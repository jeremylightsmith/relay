import 'package:flutter/material.dart';

import 'embedded_page_host.dart';

/// The can't-load screen of an embedded page (RE534): what happened, and Retry.
/// Offline and a silent server read differently, because only the offline one
/// fixes itself. A gone page has no Retry: it would only fail again.
class EmbeddedLoadFailure extends StatelessWidget {
  const EmbeddedLoadFailure({
    super.key,
    required this.title,
    required this.failure,
    required this.onRetry,
  });

  final String title;
  final EmbeddedPageFailure failure;
  final VoidCallback onRetry;

  static const offlineMessage =
      "You're offline. This will load by itself when you're connected again.";
  static const serverMessage =
      "Hamaca isn't responding. Try again in a moment.";
  static const goneMessage =
      'This card was deleted, or you no longer have access to it.';

  static String cardTitle(String cardRef) => "Couldn't load $cardRef";
  static const boardTitle = "Couldn't load this board";

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, message) = switch (failure) {
      EmbeddedPageFailure.offline => (Icons.wifi_off, offlineMessage),
      EmbeddedPageFailure.server => (Icons.error_outline, serverMessage),
      EmbeddedPageFailure.gone => (Icons.error_outline, goneMessage),
    };
    return Center(
      key: const Key('embedded_load_failure'),
      // Scrolls only when large text or a short screen leaves no room.
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: scheme.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(
              title,
              key: const Key('embedded_load_failure_title'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              key: const Key('embedded_load_failure_message'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                height: 1.625,
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (failure != EmbeddedPageFailure.gone) ...[
              const SizedBox(height: 24),
              FilledButton(
                key: const Key('embedded_load_retry'),
                onPressed: onRetry,
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.primary,
                  fixedSize: const Size(160, 50),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                child: const Text('Retry'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
