// RE532: the card screen's load state — a restored (or any) card never shows a
// blank page. Driven by the webview's callbacks; rendered by CardScreen as the
// `Opening REF…` spinner or the `Couldn't open REF` error over the body.
import 'dart:async';

import 'package:flutter/foundation.dart';

/// Where the card page's main-frame load stands.
enum CardLoadPhase { loading, loaded, failed }

/// The card page's load state: [start] arms a one-shot [timeout] that fails the
/// load unless [loadStopped] lands first; [mainFrameError] fails it at once.
class CardLoadController extends ValueNotifier<CardLoadPhase> {
  CardLoadController({
    required this.timeout,
    CardLoadPhase initial = CardLoadPhase.loading,
  }) : super(initial);

  /// How long a load may take before it counts as failed.
  final Duration timeout;

  Timer? _timer;

  /// A (re)load began: back to [CardLoadPhase.loading], with the timer re-armed.
  void start() {
    _timer?.cancel();
    value = CardLoadPhase.loading;
    _timer = Timer(timeout, () => value = CardLoadPhase.failed);
  }

  /// The main frame finished loading. A no-op once failed: iOS fires
  /// `onLoadStop` after an HTTP error page renders, and that must not hide the
  /// error.
  void loadStopped() {
    if (value == CardLoadPhase.failed) return;
    _timer?.cancel();
    value = CardLoadPhase.loaded;
  }

  /// The main frame failed (a network error or an HTTP status ≥ 400).
  void mainFrameError() {
    _timer?.cancel();
    value = CardLoadPhase.failed;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
