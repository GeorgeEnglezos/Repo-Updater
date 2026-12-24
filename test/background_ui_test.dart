import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';

import 'fixtures.dart';
import 'pump.dart';

final now = DateTime(2026, 11, 5, 10);

AppState withSettings(
  Settings s, {
  bool hasTray = true,
  Future<bool> Function(bool)? setLoginItem,
}) => stateWith(
  setLoginItem: setLoginItem,
  data: LibraryData(settings: s),
  hasTray: hasTray,
  clock: () => now,
);

Future<void> pump(WidgetTester tester, AppState state) =>
    pumpApp(tester, const Size(1280, 2000), state: state);

void main() {
  testWidgets('first run asks, and the answer is kept', (tester) async {
    final state = withSettings(const Settings());
    await pump(tester, state);
    await tester.pumpAndSettle();
    expectDialogButtonsMatch(tester);
    await tester.tap(find.text('Keep running'));
    await tester.pumpAndSettle();
    expect(state.settings.keepRunning, isTrue);
    expect(find.text('Keep running'), findsNothing);
  });

  testWidgets('the question waits for a tray to be there', (tester) async {
    final state = withSettings(const Settings(), hasTray: false);
    await pump(tester, state);
    await tester.pumpAndSettle();
    expect(find.text('Keep running'), findsNothing);
    state.hasTray = true;
    await tester.pumpAndSettle();
    expect(find.text('Keep running'), findsOneWidget);
  });

  testWidgets('it is not asked while the answer cannot be saved', (
    tester,
  ) async {
    final state = AppState(
      checkerFor: (_) => throw UnimplementedError(),
      libraryLost: true,
      hasTray: true,
    );
    await pump(tester, state);
    await tester.pumpAndSettle();
    expect(find.text('Keep running'), findsNothing);
  });

  testWidgets('an answered question is not asked again', (tester) async {
    await pump(tester, withSettings(const Settings(keepRunning: false)));
    await tester.pumpAndSettle();
    expect(find.text('Keep running'), findsNothing);
  });

  testWidgets('quitting with work running asks first', (tester) async {
    final state = withSettings(const Settings(keepRunning: false));
    await pump(tester, state);
    await tester.pumpAndSettle();
    for (final (button, quit) in [('Keep running', false), ('Quit', true)]) {
      bool? answer;
      unawaited(state.confirmQuit!().then((v) => answer = v));
      await tester.pumpAndSettle();
      expect(find.text('Quit and stop them?'), findsOneWidget);
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(answer, quit);
    }
  });

  testWidgets('a paused app says so and can resume', (tester) async {
    final state = withSettings(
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
    final state = withSettings(const Settings(keepRunning: true));
    await openSettings(tester, state);

    await pick(tester, '1 h', '15 min');
    expect(state.settings.checkMinutes, 15);

    await pick(tester, 'Off', 'Until tomorrow');
    expect(state.paused, isTrue);
  });

  testWidgets('Launch at login shows what the system really does', (
    tester,
  ) async {
    Future<bool> Function(bool) system = (_) async => throw StateError('no');
    final state = withSettings(
      const Settings(keepRunning: true),
      setLoginItem: (on) => system(on),
    );
    await openSettings(tester, state);
    final row = find.widgetWithText(SwitchListTile, 'Launch at login');
    bool shown() => tester.widget<SwitchListTile>(row).value;
    Future<void> flip() async {
      await tester.tap(row);
      await tester.pumpAndSettle();
    }

    await flip();
    expect(shown(), isFalse);
    expect(state.settings.launchAtLogin, isFalse);
    expect(find.textContaining("Couldn't turn this on"), findsOneWidget);

    system = (on) async => on;
    await flip();
    expect(shown(), isTrue);
    expect(find.textContaining("Couldn't turn this"), findsNothing);

    // Blocked by the system without an error.
    system = (_) async => true;
    await flip();
    expect(shown(), isTrue);
    expect(find.textContaining("Couldn't turn this off"), findsOneWidget);
  });

  testWidgets('tray options only show where there is a tray', (tester) async {
    await openSettings(tester, withSettings(const Settings(keepRunning: true)));
    expect(find.text('Launch at login'), findsOneWidget);

    await openSettings(tester, withSettings(const Settings(), hasTray: false));
    expect(find.text('Launch at login'), findsNothing);
    expect(find.text('Keep running in background'), findsNothing);
  });
}
