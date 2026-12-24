import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';

import '../fixtures.dart';
import '../pump.dart';

/// Breaks in a way it does not promise.
class _Broken extends InstallService {
  _Broken() : super(os: 'windows');

  @override
  Future<({InstalledApp app, String? warning})> restore({
    required String projectId,
    required String projectName,
    required InstalledApp app,
    required KeptVersion to,
    required FutureOr<void> Function(InstalledApp) record,
  }) async => throw StateError('boom');
}

/// Never finds out what the backup of [version] is.
class _Unanswered extends InstallService {
  _Unanswered(this.version)
    : super(
        os: 'windows',
        run: (_, _, {environment}) async => ProcessResult(0, 0, '', ''),
      );

  final String version;

  @override
  Future<KeptVersion?> backupOf(InstalledApp app) => app.version == version
      ? Completer<KeptVersion?>().future
      : super.backupOf(app);
}

void main() {
  late Directory dir;
  var running = '';
  Completer<void>? looking;

  setUp(() {
    running = '';
    looking = null;
    dir = Directory.systemTemp.createTempSync('restore_ui');
    for (final (folder, version) in [
      (p.join(dir.path, appFolder), 'v2.9.0'),
      (p.join(dir.path, backupFolder, 'v2.8.1'), 'v2.8.1'),
    ]) {
      File(p.join(folder, 'foo.exe'))
        ..createSync(recursive: true)
        ..writeAsStringSync(version);
    }
  });
  tearDown(() => deleteWhenFree(dir));

  final installed = rel('v2.9.0', const Duration(days: 2));
  final before = rel('v2.8.1', const Duration(days: 35));
  final oldest = rel('v2.8.0', const Duration(days: 60));

  /// The Releases tab of a portable app updated from v2.8.1 to v2.9.0.
  Future<AppState> open(
    WidgetTester tester, {
    List<Release> listed = const [],
    HostError? error,
    Size size = const Size(1280, 900),
    InstallService? installs,
    KeptVersion? kept = const KeptVersion('v2.8.1', program: 'foo.exe'),
  }) async {
    final state = stateWith(
      host: FakeHost({'forge': repoInfo(listed)}, fail: {'forge': ?error}),
      installs:
          installs ??
          InstallService(
            os: 'windows',
            run: (_, _, {environment}) async {
              await looking?.future;
              return ProcessResult(0, 0, running, '');
            },
          ),
      data: LibraryData(
        projects: [
          fixtureProject(
            'forge',
            state: ProjectState.installed,
            release: installed,
          ).copyWith(
            autoInstall: true,
            app: InstalledApp(
              kind: AppKind.portable,
              version: 'v2.9.0',
              folder: p.join(dir.path, appFolder),
              executable: p.join(dir.path, appFolder, 'foo.exe'),
              kept: kept,
            ),
            releaseDates: {'v2.8.1': before.publishedAt},
          ),
        ],
      ),
    );
    await pumpApp(tester, size, state: state);
    await openProject(tester, 'forge');
    await tapVisible(tester, find.widgetWithText(Tab, 'Releases'));
    return state;
  }

  final restore = find.widgetWithText(OutlinedButton, 'Restore');
  Future<void> offered(WidgetTester tester) =>
      pumpUntil(tester, () => restore.evaluate().isNotEmpty);

  testWidgets('the kept version has its badge and button in its own row', (
    tester,
  ) async {
    await open(tester, listed: [installed, before, oldest]);
    await offered(tester);

    double y(Finder f) => tester.getCenter(f).dy;
    expect(find.text('Backup kept'), findsOneWidget);
    expect(restore, findsOneWidget);
    // The test font is wide, so the badge can wrap under the version.
    final rows = [
      y(find.text('v2.8.1')),
      y(find.text('Backup kept')),
      y(restore),
      y(find.text('v2.8.0')),
    ];
    expect(rows, [...rows]..sort());
    // "Installed" stands on the row of the version in use, above.
    final badge = find.descendant(
      of: find.byType(ExpansionTile),
      matching: find.text('Installed'),
    );
    expect(y(badge), lessThan(rows.first));
  });

  testWidgets('restoring asks, then shows the version as installed', (
    tester,
  ) async {
    final state = await open(tester, listed: [installed, before, oldest]);
    await offered(tester);
    await tapVisible(tester, restore);

    expect(find.text('Restore v2.8.1?'), findsOneWidget);
    expect(find.text('v2.9.0 is replaced.'), findsOneWidget);
    expect(find.textContaining('Saves and settings'), findsOneWidget);
    expect(
      find.text('Auto-install waits for a release newer than v2.9.0.'),
      findsOneWidget,
    );
    expectDialogButtonsMatch(tester);
    expect(state.projects.single.installedVersion, 'v2.9.0');

    await tapReally(
      tester,
      find.widgetWithText(FilledButton, 'Restore'),
      () => find.byType(AlertDialog).evaluate().isEmpty,
    );

    expect(state.projects.single.installedVersion, 'v2.8.1');
    expect(find.text('Restored v2.8.1.'), findsOneWidget);
    // Now the other one is the backup.
    await pumpUntil(
      tester,
      () =>
          restore.evaluate().isNotEmpty &&
          tester.getCenter(restore).dy <
              tester.getCenter(find.text('v2.8.1').last).dy,
    );
  });

  testWidgets('Cancel changes nothing', (tester) async {
    final state = await open(tester, listed: [installed, before]);
    await offered(tester);
    await tapVisible(tester, restore);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(state.projects.single.installedVersion, 'v2.9.0');
  });

  testWidgets('a failure says what to do, and can be tried again', (
    tester,
  ) async {
    final state = await open(tester, listed: [installed, before]);
    await offered(tester);
    running = p.join(dir.path, appFolder, 'foo.exe');
    await tapVisible(tester, restore);
    await tapReally(
      tester,
      find.widgetWithText(FilledButton, 'Restore'),
      () => find.text('Close forge to continue.').evaluate().isNotEmpty,
    );
    expect(state.projects.single.installedVersion, 'v2.9.0');
    expectDialogButtonsMatch(tester);

    running = '';
    await tapReally(
      tester,
      find.widgetWithText(FilledButton, 'Retry'),
      () => find.byType(AlertDialog).evaluate().isEmpty,
    );
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('an unexpected error ends it, with details to copy', (
    tester,
  ) async {
    await open(tester, listed: [installed, before], installs: _Broken());
    await offered(tester);
    await tapVisible(tester, restore);
    expect(find.text('Copy details'), findsNothing);
    await tapVisible(tester, find.widgetWithText(FilledButton, 'Restore'));

    expect(find.text('The restore stopped unexpectedly.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Copy details'), findsOneWidget);
    expectDialogButtonsMatch(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Close').last);
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('the project says it is being restored', (tester) async {
    await open(tester, listed: [installed, before]);
    await offered(tester);
    looking = Completer();
    await tapVisible(tester, restore);
    await tapReally(
      tester,
      find.widgetWithText(FilledButton, 'Restore'),
      () => find.text('Restoring').evaluate().isNotEmpty,
    );
    expect(find.text('Installing'), findsNothing);

    looking!.complete();
    await pumpUntil(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
    await settle(tester);
    expect(find.text('Restoring'), findsNothing);
  });

  testWidgets('a restored version is not offered while that is looked up', (
    tester,
  ) async {
    await open(
      tester,
      listed: [installed, before],
      installs: _Unanswered('v2.8.1'),
    );
    await offered(tester);
    await tapVisible(tester, restore);
    await tapReally(
      tester,
      find.widgetWithText(FilledButton, 'Restore'),
      () => find.byType(AlertDialog).evaluate().isEmpty,
    );
    expect(find.text('Backup kept'), findsNothing);
    expect(restore, findsNothing);
  });

  testWidgets('a backup known by its folder finds its release', (tester) async {
    Directory(
      p.join(dir.path, backupFolder, 'v2.8.1'),
    ).renameSync(p.join(dir.path, backupFolder, 'app_2.8.1'));
    final state = await open(
      tester,
      listed: [installed, rel('app/2.8.1', const Duration(days: 35))],
      kept: null,
    );
    await offered(tester);
    expect(find.text('app_2.8.1'), findsNothing);
    await tapVisible(tester, restore);
    await tapReally(
      tester,
      find.widgetWithText(FilledButton, 'Restore'),
      () => find.byType(AlertDialog).evaluate().isEmpty,
    );
    expect(state.projects.single.installedVersion, 'app/2.8.1');
  });

  testWidgets('a kept version the host does not list has a row anyway', (
    tester,
  ) async {
    for (final (listed, error) in [
      ([installed], null),
      (<Release>[], null),
      (<Release>[], const HostError(HostErrorKind.network, 'offline')),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await open(
        tester,
        listed: listed,
        error: error,
        size: const Size(390, 800),
      );
      await offered(tester);
      expect(find.text('v2.8.1'), findsOneWidget);
      expect(find.text('Backup kept'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('an incomplete backup is not offered', (tester) async {
    File(p.join(dir.path, backupFolder, 'v2.8.1.unfinished')).createSync();
    final state = await open(tester, listed: [installed, before]);
    await tester.runAsync(() => state.backupOf(state.projects.single));
    await settle(tester);
    expect(find.text('v2.8.1'), findsOneWidget);
    expect(find.text('Backup kept'), findsNothing);
    expect(restore, findsNothing);
  });
}
