import 'package:flutter/material.dart';

/// The native `‹ Back · REF` bar over a card whose page isn't there yet
/// (RE534): it stands in for the page's own nav bar, which it matches, so the
/// top of the screen doesn't move when the page takes over.
class CardLoadingBar extends StatelessWidget {
  const CardLoadingBar({
    super.key,
    required this.cardRef,
    required this.backLabel,
    required this.onBack,
  });

  final String cardRef;

  /// Where Back goes; null or blank reads `Back`, as on the web nav bar.
  final String? backLabel;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = backLabel ?? '';
    return SizedBox(
      key: const Key('card_loading_bar'),
      height: 44,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceBright,
          border: Border(
            bottom: BorderSide(color: scheme.surfaceContainerHighest),
          ),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 96),
              child: Text(
                cardRef,
                key: const Key('card_loading_ref'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('card_loading_back'),
                onPressed: onBack,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.only(left: 4, right: 8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 2,
                  children: [
                    Icon(Icons.chevron_left, size: 22, color: scheme.primary),
                    Text(
                      label.trim().isEmpty ? 'Back' : label,
                      style: TextStyle(fontSize: 17, color: scheme.primary),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
