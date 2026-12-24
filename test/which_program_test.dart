import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/screens/project_detail_screen.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';

import 'fixtures.dart';
import 'pump.dart';

const _forge = InstalledProgram(name: 'PixelForge', version: '2.9.0');
const _runtime = InstalledProgram(name: 'Visual C++ Runtime', version: '14.4');
const _tools = InstalledProgram(name: 'Tools', version: '1');

AppState _asking(List<InstalledProgram> candidates, {HostApi? host}) =>
    stateWith(
      host: host,
      installs: InstallService(
        os: 'windows',
        run: (_, _, {environment}) async => ProcessResult(0, 0, '', ''),
      ),
      data: LibraryData(
        projects: [
          fixtureProject(
            'pixelforge',
            state: ProjectState.installed,
            release: rel('v2.9.0', const Duration(days: 2)),
          ).copyWith(
            app: InstalledApp(
              kind: AppKind.installer,
              version: 'v2.9.0',
              candidates: candidates,
            ),
          ),
        ],
      ),
    );

void main() {
  const desktop = Size(1280, 900);
  final confirm = find.widgetWithText(FilledButton, 'Confirm');
  bool enabled(WidgetTester tester) =>
      tester.widget<FilledButton>(confirm).onPressed != null;
  InstalledApp app(AppState state) => state.projects.single.app!;

  testWidgets('the status box asks, and links the program picked', (
    tester,
  ) async {
    final state = await pumpApp(
      tester,
      desktop,
      state: _asking([_forge, _runtime]),
    );
    await openProject(tester, 'pixelforge');

    for (final text in [
      'Installed v2.9.0',
      'Two programs changed during the install.',
      'Which one is pixelforge?',
      'PixelForge 2.9.0',
      'Visual C++ Runtime 14.4',
      'Neither',
    ]) {
      expect(
        find.descendant(
          of: find.byType(ProjectDetails),
          matching: find.text(text, findRichText: true),
        ),
        findsOneWidget,
        reason: text,
      );
    }
    expect(enabled(tester), isFalse);

    await tapVisible(tester, find.text('PixelForge 2.9.0'));
    expect(enabled(tester), isTrue);
    await tapVisible(tester, confirm);

    expect(app(state).systemName, 'PixelForge');
    expect(confirm, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Neither stops the question and links nothing', (tester) async {
    final state = await pumpApp(
      tester,
      desktop,
      state: _asking([_forge, _runtime]),
    );
    await openProject(tester, 'pixelforge');

    await tapVisible(tester, find.text('Neither'));
    await tapVisible(tester, confirm);

    expect(app(state).systemName, isNull);
    expect(app(state).version, 'v2.9.0');
    expect(find.text('Which one is pixelforge?'), findsNothing);

    // The way back, in the same place.
    expect(find.text('Not linked to an installed program.'), findsOneWidget);
    await tapVisible(
      tester,
      find.widgetWithText(OutlinedButton, 'Choose program'),
    );
    expect(enabled(tester), isFalse);
    await tapVisible(tester, find.text('PixelForge 2.9.0'));
    await tapVisible(tester, confirm);
    expect(app(state).systemName, 'PixelForge');
    expect(find.text('Not linked to an installed program.'), findsNothing);
  });

  testWidgets('one program is asked about with yes or no', (tester) async {
    final state = await pumpApp(tester, desktop, state: _asking([_forge]));
    await openProject(tester, 'pixelforge');
    expect(
      find.text('One program changed during the install.'),
      findsOneWidget,
    );
    expect(find.text('Is it pixelforge?'), findsOneWidget);
    expect(find.text('No'), findsOneWidget);

    await tapVisible(tester, find.text('Yes, it is PixelForge 2.9.0'));
    await tapVisible(tester, confirm);
    expect(app(state).systemName, 'PixelForge');
  });

  testWidgets('a long list scrolls on its own, with the last answer below', (
    tester,
  ) async {
    final state = await pumpApp(
      tester,
      desktop,
      state: _asking([
        _forge,
        for (var i = 0; i < 60; i++) InstalledProgram(name: 'lib$i'),
      ]),
    );
    await openProject(tester, 'pixelforge');

    final list = find.descendant(
      of: find.byType(RadioGroup<InstalledProgram>),
      matching: find.byType(ListView),
    );
    expect(tester.getSize(list).height, lessThan(300));
    expect(find.text('lib59'), findsNothing, reason: 'not built yet');
    expect(
      tester.getTopLeft(find.text('None of these')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(list).dy),
    );
    await tester.scrollUntilVisible(
      find.text('lib59'),
      200,
      scrollable: find.descendant(of: list, matching: find.byType(Scrollable)),
    );
    await tapVisible(tester, find.text('lib59'));
    await tapVisible(tester, confirm);
    expect(app(state).systemName, 'lib59');
    expect(tester.takeException(), isNull);
  });

  testWidgets('with three programs the last answer is not Neither', (
    tester,
  ) async {
    await pumpApp(tester, desktop, state: _asking([_forge, _runtime, _tools]));
    await openProject(tester, 'pixelforge');
    expect(
      find.text('Three programs changed during the install.'),
      findsOneWidget,
    );
    expect(find.text('None of these'), findsOneWidget);
    expect(find.text('Neither'), findsNothing);
  });

  testWidgets('Updates has one line for it, which opens the question', (
    tester,
  ) async {
    await pumpApp(tester, desktop, state: _asking([_forge, _runtime]));
    await tapNav(tester, 'Updates');
    expect(find.textContaining('Needs attention'), findsOneWidget);
    expect(find.text('You are up to date.'), findsNothing);
    expect(card('pixelforge'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(find.text('Which one is pixelforge?'), findsNothing);

    await tester.tap(find.widgetWithText(OutlinedButton, 'Choose program'));
    await settle(tester);

    expect(find.text('Which one is pixelforge?'), findsOneWidget);
  });

  testWidgets('a failed check comes first, still as one line', (tester) async {
    final state = _asking(
      [_forge, _runtime],
      host: FakeHost(
        {},
        fail: {'pixelforge': const HostError(HostErrorKind.network, 'offline')},
      ),
    );
    await tester.runAsync(() => state.checkOne('github:acme/pixelforge'));
    await pumpApp(tester, desktop, state: state);
    await tapNav(tester, 'Updates');
    expect(card('pixelforge'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Retry'), findsOneWidget);
  });
}
