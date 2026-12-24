import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/screens/add_dialog.dart';
import 'package:repo_updater/screens/app_shell.dart';
import 'package:repo_updater/screens/project_detail_screen.dart';
import 'package:repo_updater/screens/setup_wizard.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/services/update_checker.dart';
import 'package:repo_updater/widgets/check_report.dart';
import 'package:repo_updater/widgets/project_card.dart';

import 'fixtures.dart';
import 'pump.dart';

const _wide = Size(1400, 900);

/// Six projects in one group, a to f.
AppState _six({bool grid = false}) => stateWith(
  data: LibraryData(
    projects: [
      for (final n in ['a', 'b', 'c', 'd', 'e', 'f'])
        fixtureProject(n, release: rel('v1', const Duration(days: 9))),
    ],
    settings: Settings(gridView: grid, sort: LibrarySort.name),
  ),
);

/// The project the keyboard is on, or null when it is on something else.
String? _on() =>
    primaryFocus is ProjectFocusNode ? primaryFocus!.debugLabel : null;

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await settle(tester);
}

Future<void> _tabTo(WidgetTester tester, String name) async {
  for (var i = 0; i < 80 && _on() != name; i++) {
    await _press(tester, LogicalKeyboardKey.tab);
  }
  expect(_on(), name);
}

void main() {
  const up = LogicalKeyboardKey.arrowUp;
  const down = LogicalKeyboardKey.arrowDown;
  const left = LogicalKeyboardKey.arrowLeft;
  const right = LogicalKeyboardKey.arrowRight;
  const enter = LogicalKeyboardKey.enter;
  const escape = LogicalKeyboardKey.escape;
  final ring = find.byKey(const ValueKey('project-focus'));

  testWidgets('arrows go from row to row, and Enter opens the one focused', (
    tester,
  ) async {
    await pumpApp(tester, _wide, state: _six());
    await _tabTo(tester, 'a');
    expect(ring, findsOneWidget);
    await _press(tester, down);
    expect(_on(), 'b');
    await _press(tester, down);
    expect(_on(), 'c');
    await _press(tester, up);
    expect(_on(), 'b');
    expect(find.descendant(of: card('b'), matching: ring), findsOneWidget);
    await _press(tester, enter);
    expect(
      tester.widget<ProjectDetails>(find.byType(ProjectDetails)).projectId,
      'github:acme/b',
    );
  });

  testWidgets('from a button inside a row, down goes to the next project', (
    tester,
  ) async {
    await pumpApp(tester, _wide, state: _six());
    await _tabTo(tester, 'a');
    await _press(tester, LogicalKeyboardKey.tab);
    expect(_on(), isNull);
    await _press(tester, down);
    expect(_on(), 'b');
  });

  testWidgets('in the grid the arrows follow the columns', (tester) async {
    await pumpApp(tester, _wide, state: _six(grid: true));
    final top = tester.getTopLeft(card('a')).dy;
    final columns = [
      for (final n in ['a', 'b', 'c', 'd', 'e', 'f'])
        if (tester.getTopLeft(card(n)).dy == top) n,
    ].length;
    expect(columns, inInclusiveRange(2, 5));
    await _tabTo(tester, 'a');
    await _press(tester, right);
    expect(_on(), 'b');
    await _press(tester, left);
    expect(_on(), 'a');
    await _press(tester, down);
    expect(_on(), String.fromCharCode('a'.codeUnitAt(0) + columns));
    await _press(tester, up);
    expect(_on(), 'a');
  });

  testWidgets('a long list scrolls with the focus', (tester) async {
    await pumpApp(
      tester,
      const Size(1400, 500),
      state: stateWith(
        data: LibraryData(
          projects: [for (var i = 10; i < 50; i++) fixtureProject('p$i')],
          settings: const Settings(sort: LibrarySort.name),
        ),
      ),
    );
    await _tabTo(tester, 'p10');
    for (var i = 0; i < 30; i++) {
      await _press(tester, down);
    }
    expect(_on(), 'p40');
    expect(card('p40').hitTestable(), findsOneWidget);
  });

  testWidgets('a click draws no ring, and the arrows go on from there', (
    tester,
  ) async {
    await pumpApp(tester, _wide, state: _six());
    // A finger would hide the ring by itself.
    await tester.tap(card('c'), kind: PointerDeviceKind.mouse);
    await settle(tester);
    expect(_on(), 'c');
    expect(ring, findsNothing);
    await _press(tester, down);
    expect(_on(), 'd');
    expect(ring, findsOneWidget);
  });

  testWidgets('Escape clears the selection, then closes the panel', (
    tester,
  ) async {
    await pumpApp(tester, _wide, state: _six());
    await openProject(tester, 'a');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(card('b'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(find.textContaining('2 selected'), findsOneWidget);
    // From the panel it still answers.
    await tester.tap(find.widgetWithText(Tab, 'Settings'));
    await settle(tester);

    await _press(tester, escape);
    expect(find.textContaining('2 selected'), findsNothing);
    expect(find.byType(ProjectDetails), findsOneWidget);
    await _press(tester, escape);
    expect(find.byType(ProjectDetails), findsNothing);
  });

  testWidgets('Escape in the search field clears it, then closes the panel', (
    tester,
  ) async {
    await pumpApp(tester, _wide, state: _six());
    await openProject(tester, 'a');
    final field = find.byType(TextField).first;
    await tester.enterText(field, 'a');
    await settle(tester);
    await _press(tester, escape);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(find.byType(ProjectDetails), findsOneWidget);
    await _press(tester, escape);
    expect(find.byType(ProjectDetails), findsNothing);
  });

  group('the find shortcut', () {
    Future<void> pressFind(
      WidgetTester tester, [
      LogicalKeyboardKey modifier = LogicalKeyboardKey.controlLeft,
    ]) async {
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(modifier);
      await settle(tester);
    }

    final field = find.byType(TextField).hitTestable();
    bool searching(WidgetTester tester) =>
        field.evaluate().isNotEmpty &&
        tester.widget<TextField>(field).focusNode!.hasFocus;

    testWidgets('goes to the search field, also from far down the list', (
      tester,
    ) async {
      await pumpApp(tester, const Size(1100, 500), state: _six());
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await settle(tester);
      expect(field, findsNothing);
      await pressFind(tester);
      // The focus comes first, then the scroll to it.
      await settle(tester);
      expect(searching(tester), isTrue);
    });

    testWidgets('opens the Library first, in the folder left there', (
      tester,
    ) async {
      await pumpApp(tester, _wide);
      await tester.tap(find.byKey(const ValueKey('folder-tools')));
      await settle(tester);
      for (final page in ['Updates', 'Settings']) {
        await tapNav(tester, page);
        await pressFind(tester);
        expect(searching(tester), isTrue, reason: page);
        expect(find.text('Search in Tools'), findsOneWidget);
      }
      // Pressed again there, it stays in the folder.
      await pressFind(tester);
      expect(find.text('Search in Tools'), findsOneWidget);
    });

    testWidgets(
      'is Cmd+F on macOS',
      (tester) async {
        await pumpApp(tester, _wide, state: _six());
        await pressFind(tester);
        expect(searching(tester), isFalse);
        await pressFind(tester, LogicalKeyboardKey.metaLeft);
        expect(searching(tester), isTrue);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets('leaves the picks alone in select mode', (tester) async {
      await pumpApp(tester, _wide, state: _six());
      await tester.tap(find.widgetWithText(OutlinedButton, 'Select'));
      await settle(tester);
      await tester.tap(card('b'));
      await settle(tester);
      await pressFind(tester);
      expect(find.text('1 selected'), findsOneWidget);
      expect(_on(), 'b');
    });

    testWidgets('in an empty library does not take the focus later', (
      tester,
    ) async {
      final state = await pumpApp(
        tester,
        _wide,
        state: stateWith(host: FakeHost({'x': repoInfo([])})),
      );
      await pressFind(tester);
      await state.addLinks('github.com/acme/x');
      await settle(tester);
      expect(field, findsOneWidget);
      expect(searching(tester), isFalse);
    });
  });

  testWidgets('Escape closes the panel with no control focused', (
    tester,
  ) async {
    await pumpApp(tester, _wide, state: _six());
    await openProject(tester, 'a');
    primaryFocus!.unfocus();
    await tester.pump();
    await _press(tester, escape);
    expect(find.byType(ProjectDetails), findsNothing);
  });

  testWidgets('Tab goes through the sidebar, the page, then the panel', (
    tester,
  ) async {
    await pumpApp(tester, _wide, state: _six());
    await openProject(tester, 'a');
    final panel = tester.getTopLeft(find.byType(ProjectDetails)).dx;
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    int column() {
      final x = primaryFocus!.rect.center.dx;
      return x < 232
          ? 0
          : x < panel
          ? 1
          : 2;
    }

    final seen = <int>[];
    final nodes = <FocusNode>{};
    while (true) {
      await _press(tester, LogicalKeyboardKey.tab);
      if (!nodes.add(primaryFocus!)) break;
      seen.add(column());
    }
    expect(seen.toSet(), {0, 1, 2});
    // One lap, wherever it started, changes column three times at most.
    final first = seen.indexOf(0);
    final lap = [...seen.skip(first), ...seen.take(first)];
    expect(lap, [...lap]..sort());
  });

  testWidgets('Tab reaches the button of a message at the bottom', (
    tester,
  ) async {
    await pumpApp(tester, _wide, state: _six());
    await _tabTo(tester, 'a');
    var pressed = false;
    ScaffoldMessenger.of(tester.element(card('a'))).showSnackBar(
      SnackBar(
        content: const Text('Message'),
        action: SnackBarAction(label: 'Act', onPressed: () => pressed = true),
      ),
    );
    await settle(tester);
    for (var i = 0; i < 80 && !pressed; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final on = primaryFocus!.context!;
      if (on.findAncestorWidgetOfExactType<SnackBarAction>() != null) {
        await _press(tester, enter);
      }
    }
    expect(pressed, isTrue);
  });

  testWidgets('Enter answers the keep running question', (tester) async {
    final state = await pumpApp(tester, _wide, state: stateWith(hasTray: true));
    await settle(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    await _press(tester, enter);
    expect(find.byType(AlertDialog), findsNothing);
    expect(state.settings.keepRunning, isTrue);
  });

  for (final key in [enter, escape]) {
    testWidgets('${key.keyLabel} closes the check report', (tester) async {
      await openWith(
        tester,
        (context) => showCheckReport(
          context,
          const CheckReport(checked: 0, newReleases: 0),
        ),
      );
      await _press(tester, key);
      expect(find.byType(AlertDialog), findsNothing);
    });
  }

  testWidgets('Enter walks through setup', (tester) async {
    await pumpApp(tester, _wide, state: _six());
    final shell = tester.element(find.byType(AppShell));
    unawaited(showSetupWizard(shell, _six()));
    await settle(tester);
    await _press(tester, enter);
    expect(find.textContaining('Step 2 of'), findsOneWidget);
    await _press(tester, enter);
    expect(find.textContaining('Step 3 of'), findsOneWidget);
  });

  testWidgets('Ctrl+Enter adds; Enter alone starts a line', (tester) async {
    final state = stateWith(
      host: FakeHost({
        'x': repoInfo([rel('v1', const Duration(days: 3))]),
      }),
    );
    await openWith(tester, (context) => showAddDialog(context, state));
    await tester.enterText(find.byType(TextField), 'github.com/acme/x');
    await tester.pump();
    await _press(tester, enter);
    expect(state.projects, isEmpty);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(state.projects.single.name, 'x');
  });

  testWidgets('Enter never removes a project', (tester) async {
    final state = await pumpApp(tester, _wide, state: _six());
    await openProject(tester, 'a');
    await tapVisible(tester, find.widgetWithText(Tab, 'Settings'));
    await tapVisible(tester, find.text('Remove from library'));
    expect(find.byType(AlertDialog), findsOneWidget);
    await _press(tester, enter);
    expect(state.projects, hasLength(6));
    await _press(tester, escape);
    expect(find.byType(AlertDialog), findsNothing);
    expect(state.projects, hasLength(6));
  });
}
