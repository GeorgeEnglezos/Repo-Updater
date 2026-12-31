import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/install_dialog.dart';

import '../fixtures.dart';

ProcessResult _ok([String out = '']) => ProcessResult(0, 0, out, '');

Project _project(String file, {InstalledApp? app, String? sha}) {
  final base = fixtureProject('app');
  return Project(
    id: base.id,
    host: base.host,
    owner: base.owner,
    name: base.name,
    stars: base.stars,
    state: base.state,
    app: app,
    downloadedFile: file,
    downloadedTag: 'v2',
    downloadedSha256: sha,
    downloadFolder: p.dirname(file),
    // Released in tag order, a month apart.
    releaseDates: {
      for (final (i, tag) in ['v1', 'v2', 'v3'].indexed)
        tag: fixedNow.subtract(Duration(days: 90 - 30 * i)),
    },
  );
}

void main() {
  late Directory dir;
  late List<String> ran;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('install_dialog');
    ran = [];
  });
  tearDown(() => deleteWhenFree(dir));

  AppState stateFor(Project project, {String listing = ''}) => AppState(
    checkerFor: (_) => throw UnimplementedError(),
    installs: InstallService(
      os: 'windows',
      run: (exe, args, {environment}) async {
        ran.add(exe);
        return _ok(args.contains('-tf') ? listing : '');
      },
    ),
    initial: LibraryData(projects: [project]),
  );

  Future<void> open(
    WidgetTester tester,
    AppState state,
    Project project,
  ) async {
    tester.view.physicalSize = const Size(1000, 1200);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(UiTokens.light, Brightness.light),
        home: Scaffold(
          body: InstallDialog(state: state, project: project),
        ),
      ),
    );
    // The dialog reads the file, then its checksum.
    await pumpUntil(
      tester,
      () => find.text('Checking the file...').evaluate().isEmpty,
    );
  }

  String file(String name, [String body = 'xx']) =>
      (File(p.join(dir.path, name))..writeAsStringSync(body)).path;

  testWidgets('a zip always lists its programs, best guess selected', (
    tester,
  ) async {
    final project = _project(file('app.zip'));
    final state = stateFor(project, listing: 'w/\nw/unins.exe\nw/app.exe\n');
    await open(tester, state, project);

    expect(find.text('Install app'), findsOneWidget);
    expect(find.text('Which program is the app?'), findsOneWidget);
    expect(find.text('unins.exe'), findsOneWidget);
    final group = tester.widget<RadioGroup<String>>(
      find.byType(RadioGroup<String>),
    );
    expect(group.groupValue, 'app.exe');
  });

  testWidgets('a zip with no program in it names none', (tester) async {
    final project = _project(file('app.zip'));
    final state = stateFor(project, listing: 'app.jar\n');
    await open(tester, state, project);
    await tester.ensureVisible(find.text('Install'));
    await tester.tap(find.text('Install'));

    expect(state.installs.of(project.id)!.request.executable, isNull);
    await pumpUntil(tester, () => !state.installs.active);
  });

  testWidgets('nothing runs before the button is pressed', (tester) async {
    final project = _project(file('app.zip'));
    final state = stateFor(project, listing: 'app.exe\n');
    await open(tester, state, project);

    expect(ran.where((e) => e.contains('powershell')), isEmpty);
    expect(state.installs.of(project.id), isNull);
  });

  testWidgets('an unclear exe asks, and waits for the answer', (tester) async {
    final project = _project(file('app.exe'));
    await open(tester, stateFor(project), project);

    expect(find.text('Installer or portable app?'), findsOneWidget);
    FilledButton install() =>
        tester.widget<FilledButton>(find.byType(FilledButton));
    expect(install().onPressed, isNull);
    // Nothing looks picked while nothing is, and the wait says why.
    final chips = tester.widgetList<ChoiceChip>(find.byType(ChoiceChip));
    expect(chips.where((c) => c.selected), isEmpty);
    expect(find.text('Pick one to continue.'), findsOneWidget);

    await tester.ensureVisible(find.text('Portable app'));
    await tester.pump();
    await tester.tap(find.text('Portable app'));
    await tester.pump();
    expect(install().onPressed, isNotNull);
    expect(find.text('Pick one to continue.'), findsNothing);
  });

  testWidgets('a known installer offers silent, off by default', (
    tester,
  ) async {
    final project = _project(file('app.exe', 'xx name="JR.Inno.Setup" xx'));
    await open(tester, stateFor(project), project);

    final silent = find.widgetWithText(CheckboxListTile, 'Install silently');
    expect(tester.widget<CheckboxListTile>(silent).value, isFalse);
    expect(find.text('Which program is the app?'), findsNothing);
  });

  testWidgets('auto-install says when an installer needs its window', (
    tester,
  ) async {
    final setup = _project(file('app-setup.exe')).copyWith(autoInstall: true);
    await open(tester, stateFor(setup), setup);
    expect(find.text(windowNote), findsOneWidget);
    expect(find.text(onceNote), findsNothing);
  });

  testWidgets("on Android, auto-install says the question is Android's", (
    tester,
  ) async {
    final apk = _project(file('app.apk')).copyWith(autoInstall: true);
    final state = AppState(
      checkerFor: (_) => throw UnimplementedError(),
      installs: InstallService(os: 'android'),
      initial: LibraryData(projects: [apk]),
    );
    await open(tester, state, apk);
    expect(find.text(androidOnceNote), findsOneWidget);
    expect(find.text(windowNote), findsNothing);
  });

  testWidgets('auto-install asks the rest once', (tester) async {
    final zip = _project(file('app.zip')).copyWith(autoInstall: true);
    await open(tester, stateFor(zip, listing: 'a.exe\nb.exe\n'), zip);
    expect(find.text(onceNote), findsOneWidget);
  });

  testWidgets('with Settings holding it, auto-install asks nothing', (
    tester,
  ) async {
    final zip = _project(file('app.zip')).copyWith(autoInstall: true);
    final held = stateFor(zip, listing: 'a.exe\nb.exe\n');
    await held.updateSettings(held.settings.copyWith(autoInstall: false));
    await open(tester, held, zip);
    expect(find.text(onceNote), findsNothing);
  });

  testWidgets('with Settings holding it, the window warning stays', (
    tester,
  ) async {
    final setup = _project(file('app-setup.exe')).copyWith(autoInstall: true);
    final state = stateFor(setup);
    await state.updateSettings(state.settings.copyWith(autoInstall: false));
    await open(tester, state, setup);
    expect(find.text(windowNote), findsOneWidget);
  });

  testWidgets('the Desktop shortcut starts from the setting', (tester) async {
    final project = _project(file('app.zip'));
    final state = stateFor(project, listing: 'app.exe\n');
    await state.updateSettings(state.settings.copyWith(desktopShortcut: true));
    await open(tester, state, project);

    final desktop = find.widgetWithText(CheckboxListTile, 'Desktop shortcut');
    expect(tester.widget<CheckboxListTile>(desktop).value, isTrue);
  });

  testWidgets('a checksum mismatch asks for Install anyway', (tester) async {
    final project = _project(file('app.msi'), sha: 'different');
    await open(tester, stateFor(project), project);

    expect(find.textContaining("doesn't match"), findsOneWidget);
    // Not the usual button, so a habitual click does not run the file.
    expect(find.byType(FilledButton), findsNothing);
    final anyway = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Install anyway'),
    );
    expect(anyway.onPressed, isNotNull);
  });

  testWidgets('no checksum says so', (tester) async {
    final project = _project(file('app.msi'));
    await open(tester, stateFor(project), project);

    expect(
      find.text('Not verified: the host lists no checksum'),
      findsOneWidget,
    );
  });

  testWidgets('an update names both versions and the backup', (tester) async {
    final project = _project(
      file('app.zip'),
      app: const InstalledApp(kind: AppKind.portable, version: 'v1'),
    );
    await open(tester, stateFor(project, listing: 'app.exe\n'), project);

    expect(find.text('Update app'), findsOneWidget);
    expect(find.text('v1 to v2'), findsOneWidget);
    expect(find.textContaining('Backs up'), findsOneWidget);
  });

  testWidgets('a version that is still kept is said to be put back', (
    tester,
  ) async {
    File(
      p.join(dir.path, backupFolder, 'v2', 'app.exe'),
    ).createSync(recursive: true);
    final project = _project(
      file('app.zip'),
      app: InstalledApp(
        kind: AppKind.portable,
        version: 'v1',
        folder: p.join(dir.path, appFolder),
        kept: const KeptVersion('v2', program: 'app.exe'),
      ),
    );
    await open(tester, stateFor(project, listing: 'app.exe\n'), project);

    expect(find.textContaining('Backs up'), findsNothing);
    expect(
      find.textContaining('saves and settings from when you last used v2'),
      findsOneWidget,
    );
  });

  testWidgets('an update targets where the portable app already is', (
    tester,
  ) async {
    final old = p.join(dir.path, 'old', 'app');
    final project = _project(
      file('app.zip'),
      app: InstalledApp(kind: AppKind.portable, version: 'v1', folder: old),
    );
    final state = stateFor(
      project,
      listing:
          r'app.exe'
          '\n',
    );
    await open(tester, state, project);

    expect(find.textContaining('updates $old'), findsOneWidget);

    state.install(project, kind: AppKind.portable);
    expect(state.installs.of(project.id)!.request.folder, p.dirname(old));
    // Ends the job before the test deletes its files.
    await pumpUntil(
      tester,
      () => const {
        InstallStatus.done,
        InstallStatus.failed,
      }.contains(state.installs.of(project.id)!.status),
    );
  });

  testWidgets('an older release warns', (tester) async {
    final project = _project(
      file('app.msi'),
      app: const InstalledApp(kind: AppKind.installer, version: 'v3'),
    );
    await open(tester, stateFor(project), project);

    expect(find.text('This is older than what you have.'), findsOneWidget);
  });

  testWidgets('a type it cannot install says so, with no Install', (
    tester,
  ) async {
    final project = _project(file('app.iso'));
    await open(tester, stateFor(project), project);

    expect(find.text('Unsupported file type.'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('a folder that will not open says so and keeps its button', (
    tester,
  ) async {
    // Its folder is a file, so there is nothing to open.
    final project = _project(p.join(file('taken'), 'app.zip'));
    await open(tester, stateFor(project), project);
    await tester.tap(find.text('Open download folder'));
    await pumpUntil(
      tester,
      () => find.text("Couldn't open that folder.").evaluate().isNotEmpty,
    );
    expect(find.text('Open download folder'), findsOneWidget);
  });

  testWidgets('an unexpected failure says so, and Retry reads it again', (
    tester,
  ) async {
    final project = _project(file('app.zip'));
    var broken = true;
    final state = AppState(
      checkerFor: (_) => throw UnimplementedError(),
      installs: InstallService(
        os: 'windows',
        run: (exe, args, {environment}) async =>
            broken ? throw StateError('boom') : _ok('app.exe\n'),
      ),
      initial: LibraryData(projects: [project]),
    );
    await open(tester, state, project);
    expect(find.text("Repo Updater couldn't check this file."), findsOneWidget);
    expect(find.textContaining('boom'), findsNothing);
    expect(find.text('Copy details'), findsOneWidget);

    broken = false;
    await tester.tap(find.widgetWithText(OutlinedButton, 'Retry'));
    await tester.pump();
    await pumpUntil(
      tester,
      () => find.text('Checking the file...').evaluate().isEmpty,
    );
    expect(find.text('Which program is the app?'), findsOneWidget);
  });

  group('AppState', () {
    test('a finished install links the app and clears Ready', () async {
      final project = _project(file('app.zip'));
      final state = stateFor(project);

      state.installs.onInstalled!(
        InstallRequest(
          projectId: project.id,
          projectName: 'app',
          file: project.downloadedFile!,
          tag: 'v2',
          folder: dir.path,
          kind: AppKind.portable,
        ),
        const InstalledApp(kind: AppKind.portable, version: 'v2'),
      );
      await Future<void>.delayed(Duration.zero);

      final after = state.byId(project.id)!;
      expect(after.installedVersion, 'v2');
      expect(state.readyToInstall(after), isFalse);
    });

    test(
      'Update needs a download only when the file is not in yet',
      () {
        const app = InstalledApp(kind: AppKind.portable, version: 'v1');
        final project = _project(file('app.zip'), app: app);
        final state = stateFor(project);

        expect(state.updateNeedsDownload(project), isFalse);
        expect(state.installLabel(project), 'Update');
      },
      skip: windowsOnly,
    );

    // A pass here would let auto-install run a file nobody could check.
    test('a download that cannot be read is a failure, not a pass', () async {
      final folder = Directory(p.join(dir.path, 'app.msi'))..createSync();
      final project = _project(folder.path, sha: 'abc');

      await expectLater(
        stateFor(project).checksumOf(project),
        throwsA(isA<InstallFailure>()),
      );
    });

    test('forgetting a download clears its file and hash', () {
      final project = _project(file('app.zip'));
      expect(project.copyWith(forgetDownload: true).downloadedFile, isNull);
      expect(project.copyWith(forgetDownload: true).downloadedSha256, isNull);
    });

    test('a linked app survives a save and load', () {
      const app = InstalledApp(
        kind: AppKind.installer,
        version: 'v3',
        systemName: 'Foo',
        systemVersion: '1.0',
        shortcuts: ['a.lnk'],
        desktop: true,
      );
      final project = _project(file('app.zip'), app: app);

      final back = Project.fromJson(project.toJson()).app!;

      expect(back.kind, AppKind.installer);
      expect(back.systemVersion, '1.0');
      expect(back.shortcuts, ['a.lnk']);
      expect(back.desktop, isTrue);
    });
  });
}
