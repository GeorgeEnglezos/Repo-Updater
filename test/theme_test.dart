import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';

double contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  test('the OLED theme is true black', () {
    expect(
      buildTheme(UiTokens.oled, Brightness.dark).scaffoldBackgroundColor,
      const Color(0xFF000000),
    );
  });

  for (final (name, t) in [
    ('light', UiTokens.light),
    ('OLED', UiTokens.oled),
  ]) {
    // WCAG AA: 4.5:1 for text on the cards most of it sits on.
    test('$name text keeps 4.5:1 contrast on cards', () {
      for (final text in {
        'foreground': t.foreground,
        'mutedForeground': t.mutedForeground,
        'info': t.info,
        'warning': t.warning,
        'error': t.error,
      }.entries) {
        expect(
          contrast(text.value, t.card),
          greaterThanOrEqualTo(4.5),
          reason: text.key,
        );
      }
    });

    test('$name white labels on coral keep 4:1', () {
      expect(contrast(t.onAccent, t.accent), greaterThanOrEqualTo(4));
    });

    test('$name control outlines keep 3:1 against cards', () {
      expect(contrast(t.outline, t.card), greaterThanOrEqualTo(3));
    });
  }

  // Status chips, hover and picked rows: every place coloured text sits.
  test('light hues keep 4.5:1 wherever they are text', () {
    const t = UiTokens.light;
    final picked = Color.alphaBlend(t.selection, t.card);
    for (final c in [t.accent, t.success, t.info, t.warning, t.error]) {
      for (final under in [t.card, t.muted, picked]) {
        expect(contrast(c, under), greaterThanOrEqualTo(4.5));
      }
      for (final base in [t.card, picked]) {
        final chip = Color.alphaBlend(c.withValues(alpha: chipTint), base);
        expect(contrast(c, chip), greaterThanOrEqualTo(4.5));
      }
    }
    expect(contrast(t.onAccent, t.accent), greaterThanOrEqualTo(4.5));
  });

  // Black surfaces keep the brighter hues.
  test('OLED hues keep 3:1 on chips and picked rows', () {
    const t = UiTokens.oled;
    final picked = Color.alphaBlend(t.selection, t.card);
    for (final c in [t.accent, t.success, t.info, t.warning, t.error]) {
      for (final under in [t.muted, picked]) {
        expect(contrast(c, under), greaterThanOrEqualTo(3));
      }
    }
  });

  test('unthemed widgets get the app colours', () {
    for (final (t, brightness) in [
      (UiTokens.light, Brightness.light),
      (UiTokens.oled, Brightness.dark),
    ]) {
      final theme = buildTheme(t, brightness);
      expect(theme.colorScheme.primary, t.accent);
      expect(theme.colorScheme.error, t.error);
      expect(theme.colorScheme.surface, t.card);
      expect(theme.badgeTheme.backgroundColor, t.accent);
    }
  });

  testWidgets('context.ui reads the tokens from the theme', (tester) async {
    late UiTokens read;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(UiTokens.light, Brightness.light),
        home: Builder(
          builder: (context) {
            read = context.ui;
            return const SizedBox();
          },
        ),
      ),
    );
    expect(read.card, UiTokens.light.card);
  });
}
