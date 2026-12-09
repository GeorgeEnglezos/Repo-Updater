import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/cleanup.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/cleanup_dialog.dart';

import '../fixtures.dart';

void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('ru-clean-ui'));
  tearDown(() => root.deleteSync(recursive: true));

  Future<Future<List<Leftover>?> Function()> open(
    WidgetTester tester,
    AppState state,
  ) async {
    List<Leftover>? answer;
    var done = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(UiTokens.light, Brightness.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              answer = await pickLeftovers(context, state);
              done = true;
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    return () async {
      expect(done, isTrue);
      return answer;
    };
  }

  Future<void> scan(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await tester.pump();
    // The scan reads the disk one step at a time, and fake time never
    // reaches the disk: let each step land, then draw it.
    await pumpUntil(
      tester,
      () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
    );
    await tester.pumpAndSettle();
  }

  Finder tile(Key key) => find.descendant(
    of: find.byKey(key),
    matching: find.byType(CheckboxListTile),
  );

  AppState stateAt() => AppState(
    checkerFor: (_) => throw UnimplementedError(),
    defaultDownloadRoot: root.path,
    downloads: DownloadService(),
    initial: const LibraryData(),
  );

  testWidgets('old files start ticked, folders never do', (tester) async {
    await tester.runAsync(() async {
      await File(
        p.join(root.path, 'tool', 'tool-1.zip'),
      ).create(recursive: true);
      await File(
        p.join(root.path, 'tool', 'app', 'x.exe'),
      ).create(recursive: true);
    });
    final state = stateAt();
    final answer = await open(tester, state);
    await tester.pump();
    await scan(tester);

    expect(find.text('Clean up downloads'), findsOneWidget);
    expect(find.text('tool'), findsOneWidget);
    expect(find.text('app (folder)'), findsOneWidget);
    final file = tester.widget<CheckboxListTile>(
      tile(ValueKey(p.join(root.path, 'tool', 'tool-1.zip'))),
    );
    final folder = tester.widget<CheckboxListTile>(
      tile(ValueKey(p.join(root.path, 'tool', 'app'))),
    );
    expect(file.value, isTrue);
    expect(folder.value, isFalse);
    // Half the group is picked.
    expect(
      tester.widget<CheckboxListTile>(tile(const ValueKey('group:tool'))).value,
      isNull,
    );

    await tester.tap(find.text('app (folder)'));
    await tester.pump();
    await tester.tap(find.textContaining('Move to'));
    await tester.pumpAndSettle();
    expect((await answer())!.map((l) => l.path).toSet(), {
      p.join(root.path, 'tool', 'tool-1.zip'),
      p.join(root.path, 'tool', 'app'),
    });
  });

  testWidgets('unticking a group empties the pick and blocks the button', (
    tester,
  ) async {
    await tester.runAsync(
      () => File(p.join(root.path, 'tool', 'old.zip')).create(recursive: true),
    );
    final answer = await open(tester, stateAt());
    await tester.pump();
    await scan(tester);

    await tester.tap(find.byKey(const ValueKey('group:tool')));
    await tester.pump();
    final button = tester.widget<OutlinedButton>(
      find
              .widgetWithText(OutlinedButton, 'Move to Recycle Bin')
              .evaluate()
              .isEmpty
          ? find.widgetWithText(OutlinedButton, 'Move to Trash')
          : find.widgetWithText(OutlinedButton, 'Move to Recycle Bin'),
    );
    expect(button.onPressed, isNull);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await answer(), isNull);
  });

  testWidgets('an empty folder says so, and OK is not a cancel', (
    tester,
  ) async {
    final answer = await open(tester, stateAt());
    await tester.pump();
    await scan(tester);
    expect(find.text('Nothing to clean up'), findsOneWidget);

    // Empty rather than null, so a blocked move is offered again.
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(await answer(), isEmpty);
  });
}
