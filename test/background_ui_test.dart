import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/main.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/services/update_checker.dart';

final now = DateTime(2026, 11, 5, 10);

AppState stateWith(Settings s, {bool hasTray = true}) => AppState(
  initial: LibraryData(settings: s),
  hasTray: hasTray,
  clock: () => now,
  checkerFor: (s) =>
      UpdateChecker(hosts: const {}, clock: () => now, window: s.window),
);

Future<void> pump(WidgetTester tester, AppState state) async {
  tester.view.physicalSize = const Size(1280, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(RepoUpdaterApp(state: state));
  await tester.pump();
}

void main() {
  testWidgets('first run asks, and the answer is kept', (tester) async {
    final state = stateWith(const Settings());
    await pump(tester, state);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep running'));
    await tester.pumpAndSettle();
    expect(state.settings.keepRunning, isTrue);
    expect(find.text('Keep running'), findsNothing);
  });

  testWidgets('an answered question is not asked again', (tester) async {
    await pump(tester, stateWith(const Settings(keepRunning: false)));
    await tester.pumpAndSettle();
    expect(find.text('Keep running'), findsNothing);
  });

  testWidgets('quitting with work running asks first', (tester) async {
    final state = stateWith(const Settings(keepRunning: false));
    await pump(tester, state);
    await tester.pumpAndSettle();
    for (final (button, quit) in [('Keep running', false), ('Quit', true)]) {
      bool? answer;
      state.confirmQuit!().then((v) => answer = v);
      await tester.pumpAndSettle();
      expect(find.text('Quit and stop them?'), findsOneWidget);
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(answer, quit);
    }
  });

  testWidgets('a paused app says so and can resume', (tester) async {
    final state = stateWith(
      Settings(keepRunning: true, pausedUntil: DateTime(9999)),
    );
    await pump(tester, state);
    expect(find.textContaining('paused until you resume'), findsOneWidget);
    await tester.tap(find.text('Resume'));
    await tester.pumpAndSettle();
    expect(state.paused, isFalse);
    expect(find.textContaining('paused until you resume'), findsNothing);
  });

  Future<void> openSettings(WidgetTester tester, AppState state) async {
    await pump(tester, state);
    await tester.tap(find.text('Settings').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-checking')));
    await tester.pumpAndSettle();
  }

  Future<void> pick(WidgetTester tester, String from, String to) async {
    await tester.tap(find.text(from));
    await tester.pumpAndSettle();
    await tester.tap(find.text(to).last);
    await tester.pumpAndSettle();
  }

  testWidgets('Settings changes the interval and pauses checks', (
    tester,
  ) async {
    final state = stateWith(const Settings(keepRunning: true));
    await openSettings(tester, state);

    await pick(tester, '1 h', '15 min');
    expect(state.settings.checkMinutes, 15);

    await pick(tester, 'Off', 'Until tomorrow');
    expect(state.paused, isTrue);
  });

  testWidgets('tray options only show where there is a tray', (tester) async {
    await openSettings(tester, stateWith(const Settings(keepRunning: true)));
    expect(find.text('Launch at login'), findsOneWidget);

    await openSettings(tester, stateWith(const Settings(), hasTray: false));
    expect(find.text('Launch at login'), findsNothing);
    expect(find.text('Keep running in background'), findsNothing);
  });
}
