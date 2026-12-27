// Helpers for widget tests. Test data and fakes are in fixtures.dart.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/main.dart';
import 'package:repo_updater/screens/settings_screen.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';

import 'fixtures.dart';

/// Shows the whole app in a window of [size], with [fullLibrary] unless
/// [state] holds something else.
Future<AppState> pumpApp(
  WidgetTester tester,
  Size size, {
  AppState? state,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final s = state ?? stateWith(data: fullLibrary);
  await tester.pumpWidget(RepoUpdaterApp(state: s));
  await tester.pump();
  return s;
}

/// The app's own font, as the test one is too wide to say what fits.
Future<void> loadAppFont() async {
  final font = FontLoader('FiraSans');
  for (final file in Directory('assets/fonts').listSync().whereType<File>()) {
    if (file.path.contains('FiraSans')) {
      font.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
    }
  }
  await font.load();
}

/// Shows a page with one button, 'open', that calls [open]: for dialogs and
/// sheets, which need a context to open from.
Future<void> pumpOpener(
  WidgetTester tester,
  void Function(BuildContext context) open,
) => tester.pumpWidget(
  MaterialApp(
    theme: buildTheme(UiTokens.light, Brightness.light),
    home: Builder(
      builder: (context) => Scaffold(
        body: TextButton(
          onPressed: () => open(context),
          child: const Text('open'),
        ),
      ),
    ),
  ),
);

/// [pumpOpener], then presses its button and waits for what opens.
Future<void> openWith(
  WidgetTester tester,
  void Function(BuildContext context) open,
) async {
  await pumpOpener(tester, open);
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

/// The open dialog's buttons are one height, and none is a bare text button:
/// a secondary action is outlined in every dialog.
void expectDialogButtonsMatch(WidgetTester tester) {
  final buttons = find.descendant(
    of: find.byType(AlertDialog),
    matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
  );
  expect(buttons, findsAtLeast(2));
  expect({for (final b in buttons.evaluate()) b.size!.height}, hasLength(1));
  expect(
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextButton),
    ),
    findsNothing,
  );
}

/// A project of owner `acme` in a list or grid.
Finder card(String name) => find.byKey(ValueKey('github:acme/$name'));

/// A tap whose handler reads files, followed until [done].
Future<void> tapReally(
  WidgetTester tester,
  Finder target,
  bool Function() done,
) async {
  await tester.runAsync(() => tester.tap(target));
  await pumpUntil(tester, done);
  await settle(tester);
}

/// A pushed route is offstage for its first frame; pump twice.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

/// Hidden screens keep their titles in the tree, so tap the sidebar item or,
/// without a sidebar, the nav icon.
Future<void> tapNav(WidgetTester tester, String label) async {
  final sidebar = find.byKey(ValueKey('nav-$label'));
  await tester.tap(
    sidebar.evaluate().isEmpty ? find.byIcon(_navIcons[label]!) : sidebar,
  );
  await settle(tester);
}

/// The test font is wide enough to push things out of the panel's view.
Future<void> tapVisible(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await settle(tester);
  await tester.tap(target);
  await settle(tester);
}

Future<void> tapSettingsPage(WidgetTester tester, SettingsPage page) async {
  await tapNav(tester, 'Settings');
  await tester.tap(find.byKey(ValueKey('settings-${page.name}')));
  await settle(tester);
}

/// On a phone the table is wider than the screen, so its middle is off screen.
Future<void> openProject(WidgetTester tester, String name) async {
  await tester.tapAt(tester.getTopLeft(card(name)) + const Offset(8, 8));
  await settle(tester);
}

const _navIcons = {
  'Library': Icons.grid_view_outlined,
  'Updates': Icons.notifications_none,
  'Settings': Icons.settings_outlined,
};
