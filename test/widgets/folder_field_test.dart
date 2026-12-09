import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/widgets/folder_field.dart';

import '../fixtures.dart';

void main() {
  testWidgets('a path typed just before the page closes is still saved', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('folder_field');
    addTearDown(() => dir.deleteSync(recursive: true));
    String? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FolderField(value: '', hint: '', onChanged: (f) => saved = f),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), dir.path);
    // Real file calls only finish outside the test's fake clock.
    await tester.runAsync(() async {
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpWidget(const SizedBox());
      await until(() => saved == dir.path);
    });
    expect(saved, dir.path);
  });
}
