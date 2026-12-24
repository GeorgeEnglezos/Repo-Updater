import 'dart:io';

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
  test('each layout starts at its own width and ends at the next', () {
    for (final layout in UiLayout.values.skip(1)) {
      expect(UiLayout.of(layout.from), layout);
      expect(UiLayout.of(layout.from - 1), UiLayout.values[layout.index - 1]);
    }
    expect(UiLayout.of(0), UiLayout.phone);
  });

  test('screens and widgets take their text sizes from the tokens', () {
    final literals = [
      for (final folder in ['lib/screens', 'lib/widgets'])
        for (final f in Directory(folder).listSync(recursive: true))
          if (f is File && f.readAsStringSync().contains('fontSize:')) f.path,
    ];
    expect(literals, isEmpty, reason: 'use a text style from context.ui');
  });

  for (final (name, t, brightness) in [
    ('light', UiTokens.light, Brightness.light),
    ('OLED', UiTokens.oled, Brightness.dark),
  ]) {
    // WCAG AA: 4.5:1 for text on the cards most of it sits on.
    test('$name text keeps 4.5:1 contrast on cards', () {
      for (final text in {
        'foreground': t.foreground,
        'mutedForeground': t.mutedForeground,
        'accent': t.accent,
        'success': t.success,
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

    test('$name labels on the accent keep 4.5:1', () {
      expect(contrast(t.onAccent, t.accent), greaterThanOrEqualTo(4.5));
    });

    // Every place colored text sits.
    test('$name hues keep 4.5:1 on their chip, on hover and when picked', () {
      final picked = Color.alphaBlend(t.selection, t.card);
      for (final MapEntry(key: name, value: hue) in {
        'accent': t.accent,
        'success': t.success,
        'warning': t.warning,
        'error': t.error,
        'mutedForeground': t.mutedForeground,
      }.entries) {
        Color chip(Color on) =>
            Color.alphaBlend(hue.withValues(alpha: chipTint), on);
        for (final under in [t.muted, picked, chip(t.card), chip(t.muted)]) {
          expect(
            contrast(hue, under),
            greaterThanOrEqualTo(4.5),
            reason: '$name on $under',
          );
        }
      }
    });

    test('$name message buttons keep 4.5:1 on the message', () {
      final scheme = buildTheme(t, brightness).colorScheme;
      expect(
        contrast(scheme.inversePrimary, scheme.inverseSurface),
        greaterThanOrEqualTo(4.5),
      );
    });

    test('$name control outlines keep 3:1 against cards', () {
      expect(contrast(t.outline, t.card), greaterThanOrEqualTo(3));
    });
  }

  for (final t in [UiTokens.light, UiTokens.oled]) {
    test('a picked row stands out from the card and from hover', () {
      double step(Color tint) =>
          contrast(Color.alphaBlend(tint, t.card), t.card);
      // Two and a half times the step hover makes.
      expect(step(t.selection) - 1, greaterThan((step(t.hover) - 1) * 2.5));
    });
  }

  for (final density in [VisualDensity.standard, VisualDensity.compact]) {
    testWidgets('every button role is one height at $density', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(
            UiTokens.light,
            Brightness.light,
          ).copyWith(visualDensity: density),
          home: Builder(
            builder: (context) => Row(
              children: [
                FilledButton(onPressed: () {}, child: const Text('a')),
                OutlinedButton(onPressed: () {}, child: const Text('b')),
                OutlinedButton(
                  style: context.ui.destructiveButton,
                  onPressed: () {},
                  child: const Text('c'),
                ),
                TextButton(onPressed: () {}, child: const Text('d')),
              ],
            ),
          ),
        ),
      );
      double height(String label) => tester
          .getSize(
            find
                .ancestor(of: find.text(label), matching: find.byType(Material))
                .first,
          )
          .height;
      expect({for (final l in 'abcd'.split('')) height(l)}, hasLength(1));
    });
  }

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
