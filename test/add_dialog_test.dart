import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/screens/add_dialog.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/device.dart';
import 'package:repo_updater/services/update_checker.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';

import 'fixtures.dart';

void main() {
  AppState make() => AppState(
    checkerFor: (s) => UpdateChecker(
      hosts: {
        Host.github: FakeHost({
          'pixelforge': repoInfo([rel('v1', const Duration(days: 3))]),
        }),
      },
      clock: () => fixedNow,
      window: s.window,
    ),
  );

  Future<void> open(
    WidgetTester tester,
    Size size, {
    double keyboard = 0,
    bool android = false,
  }) async {
    isAndroid = android;
    addTearDown(() => isAndroid = Platform.isAndroid);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    addTearDown(tester.view.reset);
    final state = make();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(UiTokens.light, Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showAddDialog(context, state),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  Future<void> add(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
  }

  testWidgets('each line gets its outcome row above the folder hint', (
    tester,
  ) async {
    await open(tester, const Size(900, 900));
    await add(
      tester,
      'github.com/acme/pixelforge\nnonsense\ngithub.com/acme/missing',
    );
    expect(find.text('pixelforge'), findsOneWidget);
    expect(find.text('Added'), findsOneWidget);
    expect(find.text('nonsense'), findsWidgets, reason: 'row and field');
    expect(find.text('Not a repository link'), findsOneWidget);
    expect(
      find.text('Repository not found. It may be private, renamed or removed.'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'nonsense\ngithub.com/acme/missing');
    expect(
      tester.getTopLeft(find.text('Added')).dy,
      lessThan(tester.getTopLeft(find.textContaining('becomes a folder')).dy),
    );
    expect(
      tester.getTopLeft(find.text('Added')).dy,
      greaterThan(tester.getBottomLeft(find.byType(TextField)).dy),
    );
  });

  testWidgets('a duplicate says it is already in the library', (tester) async {
    await open(tester, const Size(900, 900));
    await add(tester, 'github.com/acme/nonsense1 github.com/acme/nonsense1');
    expect(find.text('Already in library'), findsOneWidget);
  });

  for (final android in [false, true]) {
    testWidgets('on a short phone with the keyboard up the result is in view '
        '(${android ? 'Android sheet' : 'dialog'})', (tester) async {
      await open(tester, const Size(400, 500), keyboard: 150, android: android);
      await add(tester, 'nonsense');
      final viewport = tester.getRect(
        find
            .descendant(
              of: find.byType(android ? BottomSheet : AlertDialog),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      final row = tester.getRect(find.text('Not a repository link'));
      expect(viewport.top, lessThanOrEqualTo(row.top));
      expect(row.bottom, lessThanOrEqualTo(viewport.bottom));
      expect(row.bottom, lessThanOrEqualTo(500 - 150), reason: 'above keys');
    });
  }

  testWidgets('desktop opens a dialog', (tester) async {
    await open(tester, const Size(900, 900));
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('Android opens a bottom sheet with the same content', (
    tester,
  ) async {
    await open(tester, const Size(400, 800), android: true);
    expect(find.byType(AlertDialog), findsNothing);
    final sheet = find.byType(BottomSheet);
    expect(sheet, findsOneWidget);
    expect(tester.widget<BottomSheet>(sheet).showDragHandle, isTrue);
    for (final text in ['Add repositories', 'Close', 'Add']) {
      expect(
        find.descendant(of: sheet, matching: find.text(text)),
        findsOneWidget,
      );
    }
    expect(
      find.descendant(of: sheet, matching: find.byType(TextField)),
      findsOneWidget,
    );
  });

  testWidgets('the field is not autocorrected or capitalised', (tester) async {
    await open(tester, const Size(900, 900));
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.keyboardType, TextInputType.url);
    expect(field.textInputAction, TextInputAction.newline);
    expect(field.autocorrect, isFalse);
    expect(field.enableSuggestions, isFalse);
    expect(field.textCapitalization, TextCapitalization.none);
  });
}
