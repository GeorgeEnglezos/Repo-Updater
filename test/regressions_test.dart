import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/screens/add_dialog.dart';
import 'package:repo_updater/screens/project_detail_screen.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/update_checker.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';

import 'fixtures.dart';
import 'screens_test.dart' show openProject, settle, tapNav;
import 'widget_test.dart' show card, fullLibrary, pumpApp, stateWith;

const _desktop = Size(1280, 900);

AppState _adder({SlowHost? host, Map<String, List<String>>? groups}) =>
    AppState(
      checkerFor: (s) => UpdateChecker(
        hosts: {
          Host.github:
              host ??
              FakeHost({
                for (final n in ['one', 'two', 'three'])
                  n: repoInfo([rel('v1', const Duration(days: 3))]),
              }, groups: groups ?? const {}),
        },
        clock: () => fixedNow,
        window: s.window,
      ),
    );

const _three = 'github.com/acme/one github.com/acme/two github.com/acme/three';

/// Ends its answer when closed, as the real client does.
class _Closing extends http.BaseClient {
  _Closing(this.body);

  final StreamController<List<int>> body;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(body.stream, 200);

  @override
  void close() {
    if (body.isClosed) return;
    body.addError(http.ClientException('closed'));
    unawaited(body.close());
  }
}

void main() {
  group('Stop keeps the links not tried', () {
    test('addLinks reports them', () async {
      var asked = 0;
      final report = await _adder().addLinks(_three, stop: () => asked++ > 0);
      expect(report.added, ['one']);
      expect(report.untried, ['github.com/acme/two', 'github.com/acme/three']);
    });

    test('a group stopped part way stays to be added again', () async {
      var asked = 0;
      final state = _adder(
        groups: {
          'acme': ['github.com/acme/one', 'github.com/acme/two'],
        },
      );
      final report = await state.addLinks(
        'github.com/acme github.com/acme/three',
        stop: () => asked++ > 1,
      );
      expect(report.untried, ['github.com/acme', 'github.com/acme/three']);
    });

    testWidgets('the window stays, with the links back in the box', (
      tester,
    ) async {
      // 12 go out at once, so Stop keeps back the last 2 of 14.
      final names = [for (var i = 0; i < 14; i++) 'r$i'];
      final gate = Completer<void>();
      final state = _adder(
        host: SlowHost(gate, {
          for (final n in names)
            n: repoInfo([rel('v1', const Duration(days: 3))]),
        }),
      );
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
      await tester.enterText(
        find.byType(TextField),
        names.map((n) => 'github.com/acme/$n').join(' '),
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pump();
      await tester.tap(find.text('Stop'));
      await tester.pump();
      gate.complete();
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(find.byType(TextField));
      expect(
        field.controller!.text,
        'github.com/acme/r12\ngithub.com/acme/r13',
      );
      expect(find.text('Stopped. 2 links were not tried.'), findsOneWidget);
    });
  });

  group('menus take the keyboard', () {
    for (final (name, target) in [
      ('project', () => card('tunebox')),
      ('folder', () => find.byKey(const ValueKey('folder-tools'))),
    ]) {
      testWidgets('Escape closes the $name menu', (tester) async {
        await pumpApp(tester, _desktop, state: stateWith(data: fullLibrary));
        await tester.tap(target(), buttons: kSecondaryButton);
        await settle(tester);
        expect(find.text('Check now'), findsWidgets);
        final before = find.byType(MenuItemButton).evaluate().length;
        expect(before, greaterThan(0));

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle(tester);
        expect(find.byType(MenuItemButton), findsNothing);
      });

      testWidgets('arrows move through the $name menu', (tester) async {
        await pumpApp(tester, _desktop, state: stateWith(data: fullLibrary));
        await tester.tap(target(), buttons: kSecondaryButton);
        await settle(tester);
        final first = FocusManager.instance.primaryFocus;
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await settle(tester);
        expect(FocusManager.instance.primaryFocus, isNot(first));
        expect(find.byType(MenuItemButton), findsWidgets);
      });
    }
  });

  testWidgets('grid cards in Notifications line their buttons up', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    await state.updateSettings(state.settings.copyWith(gridView: true));
    await tapNav(tester, 'Notifications');
    final skip = find.widgetWithText(OutlinedButton, 'Skip this release');
    final main = find
        .descendant(
          of: find.ancestor(of: skip.first, matching: find.byType(Wrap)).first,
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        )
        .first;
    expect(tester.getTopLeft(main).dx, tester.getTopLeft(skip.first).dx);
  });

  for (final width in [650.0, 800.0, 1250.0]) {
    testWidgets('every filter stays in view at $width wide', (tester) async {
      await pumpApp(tester, Size(width, 900));
      if (width > 1200) await openProject(tester, 'tunebox');
      for (final tip in ['Windows', 'Linux', 'macOS', 'Android', 'iOS']) {
        final at = tester.getRect(find.byTooltip(tip).first);
        final list = tester.getRect(find.byType(CustomScrollView).first);
        expect(at.right, lessThanOrEqualTo(list.right), reason: tip);
      }
    });
  }

  testWidgets('a narrow project page names the project once', (tester) async {
    await pumpApp(tester, const Size(800, 900));
    await openProject(tester, 'tunebox');
    expect(find.text('tunebox').hitTestable(), findsOneWidget);
  });

  testWidgets('a wide panel keeps the name in its heading', (tester) async {
    await pumpApp(tester, const Size(1400, 900));
    await openProject(tester, 'tunebox');
    expect(
      find.descendant(
        of: find.byType(ProjectDetails),
        matching: find.text('tunebox'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('only one button on the status box is filled', (tester) async {
    final two = rel('v2', const Duration(days: 3), [
      'a-x64-setup.exe',
      'b-x64-setup.exe',
    ]);
    final state = stateWith(
      data: LibraryData(
        projects: [
          fixtureProject(
            'tunebox',
            state: ProjectState.updateAvailable,
            installed: 'v1',
            release: two,
          ),
        ],
      ),
    );
    await pumpApp(tester, const Size(1400, 900), state: state);
    await openProject(tester, 'tunebox');
    expect(find.widgetWithText(OutlinedButton, 'Choose file'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Update'), findsOneWidget);
  }, skip: windowsOnly != null);

  group('a failed install', () {
    AppState failing() => AppState(
      initial: LibraryData(
        projects: [
          fixtureProject(
            'tunebox',
            state: ProjectState.updateAvailable,
            release: rel('v2', const Duration(days: 3)),
            downloaded: 'v2',
          ),
        ],
      ),
      checkerFor: (s) => UpdateChecker(
        hosts: {Host.github: FakeHost({})},
        clock: () => fixedNow,
        window: s.window,
      ),
      installs: InstallService(
        os: 'windows',
        run: (exe, args, {environment}) async =>
            throw const InstallFailure('A file is in use.', 'Close the app.'),
      ),
    );

    Future<void> fail(WidgetTester tester, AppState state) async {
      state.installs.start(
        InstallRequest(
          projectId: 'github:acme/tunebox',
          projectName: 'tunebox',
          tag: 'v2',
          file: 'C:/missing/tunebox.msi',
          folder: 'C:/missing',
          kind: AppKind.installer,
          type: InstallerType.msi,
        ),
      );
      await tester.runAsync(
        () => until(
          () =>
              state.installs.of('github:acme/tunebox')?.status ==
              InstallStatus.failed,
        ),
      );
      await settle(tester);
      expect(
        state.installs.of('github:acme/tunebox')?.status,
        InstallStatus.failed,
      );
    }

    testWidgets('sits under Needs attention with Show details', (tester) async {
      final state = failing();
      await pumpApp(tester, _desktop, state: state);
      await fail(tester, state);
      await tapNav(tester, 'Notifications');
      expect(find.textContaining('Needs attention'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^Ready\s+\d')), findsNothing);
      expect(find.text('Install failed'), findsWidgets);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Show details'));
      await settle(tester);
      expect(find.text('Try again'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Close'));
      await settle(tester);
      expect(
        state.installs.of('github:acme/tunebox')?.status,
        InstallStatus.failed,
        reason: 'looking at it does not forget it',
      );
    });

    testWidgets('keeps the file ready to install again', (tester) async {
      final state = failing();
      await pumpApp(tester, _desktop, state: state);
      await fail(tester, state);
      final p = state.projects.single;
      expect(state.canInstall(p), isTrue);
      expect(state.updateNeedsDownload(p), isFalse);
    }, skip: windowsOnly != null);

    testWidgets('goes with its project', (tester) async {
      final state = failing();
      await pumpApp(tester, _desktop, state: state);
      await fail(tester, state);
      await state.remove('github:acme/tunebox');
      await settle(tester);
      expect(state.installs.of('github:acme/tunebox'), isNull);
    });
  });

  testWidgets('a folder says when its own projects were checked', (
    tester,
  ) async {
    final state = stateWith(
      data: fullLibrary,
      host: FakeHost({
        for (final n in ['agentdeck', 'emuhub'])
          n: repoInfo([rel('v1', const Duration(days: 3))]),
      }),
    );
    await pumpApp(tester, _desktop, state: state);
    await state.checkSome(['github:acme/agentdeck', 'github:acme/emuhub']);
    await settle(tester);
    expect(find.text('Not checked yet'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('folder-tools')));
    await settle(tester);
    expect(find.textContaining('Checked at').hitTestable(), findsOneWidget);
  });

  test('a link that cannot be added says why in plain words', () async {
    final report = await _adder().addLinks('github.com/acme/missing');
    expect(
      report.failed.values.single,
      'Repository not found. It may be private, renamed or removed.',
    );
  });

  testWidgets('the Library keeps its search across pages', (tester) async {
    await pumpApp(tester, _desktop);
    await tester.enterText(find.byType(TextField).first, 'tune');
    await settle(tester);
    await tapNav(tester, 'Settings');
    await tapNav(tester, 'Library');
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller!.text,
      'tune',
    );
  });

  testWidgets('Escape on a menu leaves the picked projects picked', (
    tester,
  ) async {
    await pumpApp(tester, _desktop);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(card('tunebox'));
    await tester.tap(card('agentdeck'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(find.textContaining('2 selected'), findsOneWidget);

    await tester.tap(card('tunebox'), buttons: kSecondaryButton);
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byType(MenuItemButton), findsNothing);
    expect(find.textContaining('2 selected'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.textContaining('2 selected'), findsNothing);
  });

  test('a folder with a failing project still says it was checked', () async {
    final state = _adder();
    await state.addLinks('github.com/acme/one');
    expect(state.askedAt('github:acme/one'), isNotNull);
  });

  test('a group that cannot be listed says why as a sentence', () async {
    final report = await _adder().addLinks('github.com/nobody');
    expect(report.failed.values.single, "Can't see this group.");
  });

  test('quitting removes a half-finished download', () async {
    final dir = Directory.systemTemp.createTempSync('quit');
    addTearDown(() => dir.deleteSync(recursive: true));
    final body = StreamController<List<int>>();
    final downloads = DownloadService(newClient: () => _Closing(body));
    final file = p.join(dir.path, 'app.exe');
    downloads.start(
      projectId: 'a',
      tag: 'v1',
      asset: const Asset(
        fileName: 'app.exe',
        sizeBytes: 10,
        url: 'https://dl/app.exe',
      ),
      file: file,
      previousFile: null,
    );
    body.add([1, 2, 3]);
    final part = File('$file.part');
    await until(part.existsSync);

    await downloads.discardUnfinished();

    expect(part.existsSync(), isFalse);
    expect(downloads.of('a'), isNull);

    downloads.start(
      projectId: 'b',
      tag: 'v1',
      asset: const Asset(fileName: 'b.exe', sizeBytes: 1, url: 'https://dl/b'),
      file: p.join(dir.path, 'b.exe'),
      previousFile: null,
    );
    expect(downloads.of('b'), isNull, reason: 'nothing starts while quitting');
  });
}
