import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/screens/add_dialog.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/library_store.dart';

import 'fixtures.dart';
import 'pump.dart';

void main() {
  AppState make() => stateWith(
    host: FakeHost({
      'pixelforge': repoInfo([rel('v1', const Duration(days: 3))]),
    }),
  );

  Future<void> open(
    WidgetTester tester,
    Size size, {
    double keyboard = 0,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
    addTearDown(tester.view.reset);
    final state = make();
    await openWith(tester, (context) => showAddDialog(context, state));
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

  testWidgets('a group link goes, though one of its repositories failed', (
    tester,
  ) async {
    final state = stateWith(
      host: FakeHost(
        {
          'solo': repoInfo([rel('v1', const Duration(days: 3))]),
        },
        groups: {
          'acme': ['github.com/acme/solo', 'github.com/acme/missing'],
        },
      ),
    );
    await openWith(tester, (context) => showAddDialog(context, state));
    await add(tester, 'github.com/acme');
    expect(find.text('github.com/acme/missing'), findsOneWidget);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, isEmpty);
    expect(find.textContaining('left above to fix'), findsNothing);
  });

  testWidgets('a group link says it makes its own folder, unless the open one '
      'still waits for its link', (tester) async {
    final state = stateWith(
      data: const LibraryData(
        folders: [
          Folder(id: 'mine', name: 'Mine', source: FolderSource.local),
          Folder(id: 'old', name: 'Old', source: FolderSource.githubList),
        ],
      ),
    );
    for (final (id, warns) in [('mine', true), ('old', false)]) {
      await openWith(
        tester,
        (context) => showAddDialog(context, state, folderId: id),
      );
      await tester.enterText(find.byType(TextField), 'github.com/acme');
      await tester.pump();
      expect(
        find.textContaining('makes its own folder'),
        warns ? findsOneWidget : findsNothing,
        reason: id,
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('a duplicate says it is already in the library', (tester) async {
    await open(tester, const Size(900, 900));
    await add(tester, 'github.com/acme/nonsense1 github.com/acme/nonsense1');
    expect(find.text('Already in library'), findsOneWidget);
  });

  for (final (width, frame) in [(400.0, BottomSheet), (700.0, AlertDialog)]) {
    testWidgets('on a short screen with the keyboard up the result is in view '
        '($frame)', (tester) async {
      await open(tester, Size(width, 500), keyboard: 150);
      await add(tester, 'nonsense');
      final viewport = tester.getRect(
        find
            .descendant(
              of: find.byType(frame),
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

  testWidgets('closing the window mid-add still adds every link', (
    tester,
  ) async {
    // More than go out at once, so some start after the window has gone.
    final names = [for (var i = 0; i < 14; i++) 'r$i'];
    final gate = Completer<void>();
    final state = stateWith(
      host: SlowHost(gate, {
        for (final n in names)
          n: repoInfo([rel('v1', const Duration(days: 3))]),
      }),
    );
    await openWith(tester, (context) => showAddDialog(context, state));
    await tester.enterText(
      find.byType(TextField),
      names.map((n) => 'github.com/acme/$n').join('\n'),
    );
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pump();
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(state.projects.map((p) => p.name), unorderedEquals(names));
  });

  testWidgets('a wide window opens a dialog', (tester) async {
    await open(tester, const Size(900, 900));
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('a phone\'s width opens a bottom sheet with the same content', (
    tester,
  ) async {
    await open(tester, const Size(400, 800));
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

  testWidgets(
    'the field takes several lines, not autocorrected or capitalised',
    (tester) async {
      await open(tester, const Size(900, 900));
      final field = tester.widget<TextField>(find.byType(TextField));
      // Android gives Enter a new line only for this type.
      expect(field.keyboardType, TextInputType.multiline);
      expect(field.textInputAction, TextInputAction.newline);
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
      expect(field.textCapitalization, TextCapitalization.none);
    },
  );
}
