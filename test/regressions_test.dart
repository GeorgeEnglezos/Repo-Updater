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
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/widgets/status.dart';

import 'fixtures.dart';
import 'pump.dart';

const _desktop = Size(1280, 900);

AppState _adder({SlowHost? host, Map<String, List<String>>? groups}) =>
    stateWith(
      host:
          host ??
          FakeHost({
            for (final n in ['one', 'two', 'three'])
              n: repoInfo([rel('v1', const Duration(days: 3))]),
          }, groups: groups ?? const {}),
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
      await openWith(tester, (context) => showAddDialog(context, state));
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

  testWidgets('grid cards in Updates line their buttons up', (tester) async {
    final release = Release(
      tag: 'v2',
      publishedAt: fixedNow.subtract(const Duration(days: 3)),
      assets: const [
        Asset(fileName: 'a.zip', sizeBytes: 1, url: 'https://dl/a.zip'),
      ],
    );
    final state = stateWith(
      data: LibraryData(
        settings: const Settings(gridView: true),
        projects: [
          fixtureProject(
            'tool',
            state: ProjectState.updateAvailable,
            release: release,
            seen: 'v1',
          ),
        ],
      ),
    );
    await pumpApp(tester, _desktop, state: state);
    await tapNav(tester, 'Updates');
    final skip = tester.getRect(find.byTooltip('Skip this release'));
    final main = tester.getRect(find.widgetWithText(FilledButton, 'Download'));
    expect(main.right, lessThan(skip.left));
    expect(main.center.dy, skip.center.dy);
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
    AppState failing() => stateWith(
      data: LibraryData(
        projects: [
          fixtureProject(
            'tunebox',
            state: ProjectState.updateAvailable,
            release: rel('v2', const Duration(days: 3)),
            downloaded: 'v2',
          ),
        ],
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
      await tapNav(tester, 'Updates');
      expect(find.textContaining('Needs attention'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^Ready\s+\d')), findsNothing);
      expect(find.text('Install failed'), findsWidgets);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Show details'));
      await settle(tester);
      // The way forward is the main button.
      expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Close'));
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
    await tester.pump();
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

  test(
    'projects with a failing one among them still say when they were checked',
    () async {
      final state = stateWith(
        host: FakeHost(
          {
            'one': repoInfo([rel('v1', const Duration(days: 3))]),
          },
          fail: const {'two': HostError(HostErrorKind.notFound, 'gone')},
        ),
        data: LibraryData(
          projects: [fixtureProject('one'), fixtureProject('two')],
        ),
      );
      expect(checkedTime(state, state.projects), isNull);
      await state.checkSome([for (final p in state.projects) p.id]);
      expect(state.byId('github:acme/two')!.state, ProjectState.error);
      expect(checkedTime(state, state.projects), fixedNow);
    },
  );

  test('a group that cannot be listed says why as a sentence', () async {
    final report = await _adder().addLinks('github.com/nobody');
    expect(report.failed.values.single, "Can't see this group.");
  });

  test('quitting removes a half-finished download', () async {
    final dir = Directory.systemTemp.createTempSync('quit');
    addTearDown(() => deleteWhenFree(dir));
    final body = StreamController<List<int>>();
    addTearDown(body.close);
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
    final part = File('$file$partSuffix');
    await until(part.existsSync);

    await downloads.stopForQuit();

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
