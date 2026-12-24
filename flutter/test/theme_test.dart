import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:relay_mobile/app/theme.dart';

void main() {
  test('light theme: primary is Hamaca blue, secondary is Hamaca violet', () {
    final scheme = RelayTheme.light.colorScheme;
    expect(scheme.brightness, Brightness.light);
    expect(scheme.primary, const Color(0xFF3284D0));
    expect(scheme.secondary, const Color(0xFF795EC9));
  });

  test('dark theme: primary is Hamaca blue, secondary is Hamaca violet', () {
    final scheme = RelayTheme.dark.colorScheme;
    expect(scheme.brightness, Brightness.dark);
    expect(scheme.primary, const Color(0xFF3A93E6));
    expect(scheme.secondary, const Color(0xFF9074E9));
  });

  // An embedded page's loading cover must not change the screen's tone when the page takes over.
  test(
    'the embedded page colours are the web base-100 and base-300 (RE534)',
    () {
      final light = RelayTheme.light.colorScheme;
      expect(light.surfaceBright, const Color(0xFFFFFFFF)); // oklch(1 0 0)
      expect(
        light.surfaceContainerHighest,
        const Color(0xFFE2E5E9),
      ); // oklch(0.92 0.006 255)

      final dark = RelayTheme.dark.colorScheme;
      expect(
        dark.surfaceBright,
        const Color(0xFF1E252E),
      ); // oklch(0.26 0.02 255)
      expect(
        dark.surfaceContainerHighest,
        const Color(0xFF313942),
      ); // oklch(0.34 0.02 255)
    },
  );

  test('semantic baton tokens are exposed for downstream cards', () {
    expect(RelayTheme.relayHuman, RelayTheme.relayHumanLight);
    expect(RelayTheme.relayAI, RelayTheme.relayAILight);
    expect(RelayTheme.relayDone, const Color(0xFF4AB074));
    expect(RelayTheme.relayBlocked, const Color(0xFFD58C3B));
  });

  test('CORE-07 reject tokens are the artboard oklch values, converted', () {
    expect(
      RelayTheme.relayReject,
      const Color(0xFFDB6656),
    ); // oklch(0.65 0.15 30)
    expect(
      RelayTheme.relayRejectBorder,
      const Color(0xFFF9C6BD),
    ); // oklch(0.87 0.06 30)
    expect(
      RelayTheme.relayRejectHint,
      const Color(0xFFAC5346),
    ); // oklch(0.55 0.12 30)
    expect(
      RelayTheme.relayRejectDisabledBg,
      const Color(0xFFEBD9D6),
    ); // oklch(0.9 0.02 30)
    expect(
      RelayTheme.relayRejectDisabledFg,
      const Color(0xFFC8978F),
    ); // oklch(0.72 0.06 30)
  });

  test('the mic wears its own live violet trio (RLY-99)', () {
    expect(
      RelayTheme.relayMicFill,
      const Color(0xFFF2EFFF),
    ); // oklch(0.96 0.03 292)
    expect(
      RelayTheme.relayMicBorder,
      const Color(0xFFD7D2F7),
    ); // oklch(0.88 0.05 292)
    expect(
      RelayTheme.relayMicGlyph,
      const Color(0xFF6750AB),
    ); // oklch(0.50 0.14 292)
  });

  test('dictation drafts are relayAILight at 40% alpha (RE467)', () {
    expect(RelayTheme.relayDictationDraft, const Color(0x66795EC9));
    expect(
      RelayTheme.relayDictationDraft.toARGB32() & 0x00FFFFFF,
      RelayTheme.relayAILight.toARGB32() & 0x00FFFFFF,
    );
    expect(RelayTheme.relayDictationDraft.toARGB32() >> 24, 0x66);
  });

  test('dictation reds and the toolbar background (RE467)', () {
    // relayReject at 15% — the mockup's bg-error/15 behind the active mic.
    expect(RelayTheme.relayMicActiveFill, const Color(0x26DB6656));
    expect(RelayTheme.relayMicActiveBorder, RelayTheme.relayRejectBorder);
    expect(RelayTheme.relayMicActiveGlyph, RelayTheme.relayReject);
    expect(RelayTheme.relayDictationStop, RelayTheme.relayReject);
    // relayReject at 70% — the mockup's bg-error/70 waveform bars.
    expect(RelayTheme.relayDictationWave, const Color(0xB3DB6656));
    // daisyUI light base-200, oklch(0.985 0.004 250).
    expect(RelayTheme.relayDictationToolbarBg, const Color(0xFFF8FAFD));
  });

  test('the NEEDS INPUT pill is the artboard oklch trio, converted', () {
    // INPUT-01's pill (Relay Mobile.dc.html ~line 329) — the same three tokens as the
    // web's #needs-input-panel, so the two surfaces stay recognizably one feature.
    expect(
      RelayTheme.relayNeedsInputText,
      const Color(0xFF935A11),
    ); // oklch(0.52 0.11 65)
    expect(
      RelayTheme.relayNeedsInputBg,
      const Color(0xFFFFF3DF),
    ); // oklch(0.97 0.03 75)
    expect(
      RelayTheme.relayNeedsInputBorder,
      const Color(0xFFF0CEA1),
    ); // oklch(0.87 0.07 75)

    // The lighter pill trio, not the existing needs-you amber it sits beside.
    expect(RelayTheme.relayNeedsInputText, isNot(RelayTheme.relayBlocked));
  });

  test('stageTypeColor maps each stage type to its baton colour (RLY-156)', () {
    expect(RelayTheme.stageTypeColor('work'), RelayTheme.relayHuman);
    expect(RelayTheme.stageTypeColor('planning'), RelayTheme.relayAI);
    expect(RelayTheme.stageTypeColor('review'), RelayTheme.relayBlocked);
    expect(RelayTheme.stageTypeColor('done'), RelayTheme.relayDone);
    expect(RelayTheme.stageTypeColor('queue'), RelayTheme.relayStageNeutral);
  });

  test(
    'an unknown or absent stage type falls back to neutral, never throws',
    () {
      // A stage type added server-side must not crash an older build.
      expect(
        RelayTheme.stageTypeColor('teleportation'),
        RelayTheme.relayStageNeutral,
      );
      expect(RelayTheme.stageTypeColor(null), RelayTheme.relayStageNeutral);
      expect(RelayTheme.stageTypeColor(''), RelayTheme.relayStageNeutral);
    },
  );
}
