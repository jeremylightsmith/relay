import 'package:flutter/material.dart';

/// Hamaca's "who holds the baton" palette + Material 3 themes.
///
/// Colors are derived from the design tokens in `assets/css/app.css`
/// (converted oklch → sRGB). Human = blue (primary), AI = violet (secondary).
class RelayTheme {
  RelayTheme._();

  // --- Semantic tokens (light-theme values are the defaults) ---
  static const Color relayHumanLight = Color(
    0xFF3284D0,
  ); // primary · blue  (oklch 0.60 0.14 250)
  static const Color relayHumanDark = Color(
    0xFF3A93E6,
  ); //  primary · blue  (oklch 0.65 0.15 250)
  static const Color relayAILight = Color(
    0xFF795EC9,
  ); //    secondary · violet (oklch 0.56 0.16 292)
  static const Color relayAIDark = Color(
    0xFF9074E9,
  ); //     secondary · violet (oklch 0.64 0.17 292)
  static const Color relayDone = Color(
    0xFF4AB074,
  ); //       done · green  (oklch 0.68 0.13 155)
  static const Color relayBlocked = Color(
    0xFFD58C3B,
  ); //    blocked · amber (oklch 0.70 0.13 65)

  // INPUT-01's "NEEDS INPUT" pill (RLY-89) — the lighter trio beside relayBlocked's
  // solid amber, and the same values as the web's #needs-input-panel (RLY-71).
  static const Color relayNeedsInputText = Color(
    0xFF935A11,
  ); // needs-input · amber text (oklch 0.52 0.11 65)
  static const Color relayNeedsInputBg = Color(
    0xFFFFF3DF,
  ); //   needs-input · amber bg   (oklch 0.97 0.03 75)
  static const Color relayNeedsInputBorder = Color(
    0xFFF0CEA1,
  ); // needs-input · amber border (oklch 0.87 0.07 75)

  // --- Reject / send-back · CORE-07 in docs/designs/Relay Mobile.dc.html (RLY-88) ---
  // theme.dart had no reject-red; these are the artboard's own oklch values, converted.
  static const Color relayReject = Color(
    0xFFDB6656,
  ); //      reject · red   (oklch 0.65 0.15 30)
  static const Color relayRejectBorder = Color(
    0xFFF9C6BD,
  ); // note field border  (oklch 0.87 0.06 30)
  static const Color relayRejectHint = Color(
    0xFFAC5346,
  ); //   hint text         (oklch 0.55 0.12 30)
  static const Color relayRejectDisabledBg = Color(
    0xFFEBD9D6,
  ); // Send back disabled  (oklch 0.90 0.02 30)
  static const Color relayRejectDisabledFg = Color(
    0xFFC8978F,
  ); // Send back disabled  (oklch 0.72 0.06 30)

  // --- Card review bar · CORE-03 in docs/designs/Relay Mobile.dc.html line 188 (RLY-87) ---
  // The Reject label's red and the bar's hairline top border; the artboard's own oklch
  // values, converted. Approve needs no token — the artboard's oklch(0.60 0.14 250) is
  // already relayHumanLight, i.e. colorScheme.primary.
  static const Color relayRejectLabel = Color(
    0xFFA74639,
  ); //  Reject label      (oklch 0.52 0.13 30)
  static const Color relayHairline = Color(
    0xFFE2E5E9,
  ); //  bar top border    (oklch 0.92 0.006 255)

  // The mic, live as of RLY-99 (U5). These are CORE-07's own drawn values —
  // the ghost trio that sat here pre-RLY-99 was these, desaturated.
  static const Color relayMicFill = Color(
    0xFFF2EFFF,
  ); //   mic · violet fill   (oklch 0.96 0.03 292)
  static const Color relayMicBorder = Color(
    0xFFD7D2F7,
  ); // mic · violet border (oklch 0.88 0.05 292)
  static const Color relayMicGlyph = Color(
    0xFF6750AB,
  ); //  mic · violet glyph  (oklch 0.50 0.14 292)

  // --- Dictation (RE467) — Apple's volatile draft words in the field ---
  // relayAILight at 40% alpha: the AI's violet, faded until the words are final.
  static const Color relayDictationDraft = Color(
    0x66795EC9,
  ); // dictation draft · violet 40% (relayAILight @ 0x66)

  // --- Dictation (RE467) — the red of "the mic is listening" ---
  // The card mockup draws the active mic, the toolbar's stop and its waveform in
  // daisyUI's error red; on mobile that red is relayReject.
  static const Color relayMicActiveFill = Color(
    0x26DB6656,
  ); // active mic fill · relayReject @ 15% (mockup bg-error/15)
  static const Color relayMicActiveBorder = relayRejectBorder;
  static const Color relayMicActiveGlyph = relayReject; // mockup text-error
  static const Color relayDictationStop = relayReject; // mockup bg-error
  static const Color relayDictationWave = Color(
    0xB3DB6656,
  ); // waveform bars · relayReject @ 70% (mockup bg-error/70)
  static const Color relayDictationToolbarBg = Color(
    0xFFF8FAFD,
  ); // keyboard toolbar · daisyUI light base-200 (oklch 0.985 0.004 250)

  // --- New-card sheet chips · BOARD-04 in docs/designs/Relay Mobile.dc.html (RLY-126) ---
  static const Color relayChipSelectedBg = Color(
    0xFFE9F1FB,
  ); //  selected chip bg     (oklch 0.96 0.03 250)
  static const Color relayChipSelectedBorder = Color(
    0xFFBCD5F0,
  ); // selected chip border (oklch 0.86 0.05 250)

  // --- Context chips · CORE-03 "Card · review" chip row (RLY-98) ---
  // The artboard's own oklch values, converted (same method as relayHairline).
  static const Color relayChipBorder = Color(
    0xFFDBDEE2,
  ); // chip border   (oklch 0.9 0.006 255)
  static const Color relayChipLabel = Color(
    0xFF272E38,
  ); //  chip label    (oklch 0.3 0.02 255)
  static const Color relayPrChipTile = Color(
    0xFF13161B,
  ); // PR icon tile  (oklch 0.2 0.01 260)

  // --- Embedded page (RE534) — the web page's own background and line colours ---
  // The `--color-base-100` / `--color-base-300` of each theme in `assets/css/app.css`. The
  // scheme's `surfaceBright` / `surfaceContainerHighest`, which the cover over a loading page
  // is drawn in, so the screen keeps its tone when the page takes over.
  static const Color relayPageLight = Color(
    0xFFFFFFFF,
  ); // base-100 (oklch 1 0 0)
  static const Color relayPageDark = Color(
    0xFF1E252E,
  ); //  base-100 (oklch 0.26 0.02 255)
  static const Color relayPageLineLight = Color(
    0xFFE2E5E9,
  ); // base-300 (oklch 0.92 0.006 255)
  static const Color relayPageLineDark = Color(
    0xFF313942,
  ); //  base-300 (oklch 0.34 0.02 255)

  /// Convenience aliases used by downstream feature cards (badges, inbox rows).
  static const Color relayHuman = relayHumanLight;
  static const Color relayAI = relayAILight;

  // --- Stage-group bar · the mobile inbox's grouping colour (RLY-156) ---
  /// `queue`, and every stage type this build doesn't know about. The board's own
  /// band-header grey (`board_live.ex`), oklch(0.68 0.02 255) converted.
  static const Color relayStageNeutral = Color(0xFF9CA3AC);

  /// The colour of a stage group's bar, from the stage's behaviour `type`. Same baton
  /// palette the board uses: work = Human blue, planning = AI violet, review = amber,
  /// done = green. `done` is [relayDone], which already mirrors `--color-success` in
  /// `assets/css/app.css` (both oklch 0.68 0.13 155) — no separate token for it.
  ///
  /// An unknown or null type falls back to [relayStageNeutral]. That is a real path, not
  /// defensive padding: a stage type added server-side must not crash an older build.
  static Color stageTypeColor(String? type) => switch (type) {
    'work' => relayHuman,
    'planning' => relayAI,
    'review' => relayBlocked,
    'done' => relayDone,
    _ => relayStageNeutral,
  };

  static ThemeData get light => ThemeData(
    useMaterial3: true,
    colorScheme:
        ColorScheme.fromSeed(
          seedColor: relayHumanLight,
          brightness: Brightness.light,
        ).copyWith(
          primary: relayHumanLight,
          secondary: relayAILight,
          surfaceBright: relayPageLight,
          surfaceContainerHighest: relayPageLineLight,
        ),
  );

  static ThemeData get dark => ThemeData(
    useMaterial3: true,
    colorScheme:
        ColorScheme.fromSeed(
          seedColor: relayHumanDark,
          brightness: Brightness.dark,
        ).copyWith(
          primary: relayHumanDark,
          secondary: relayAIDark,
          surfaceBright: relayPageDark,
          surfaceContainerHighest: relayPageLineDark,
        ),
  );
}
