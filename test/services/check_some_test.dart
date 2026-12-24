import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/device.dart' show toolTimeout;
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';

import '../fixtures.dart';

class _CountingStore extends LibraryStore {
  _CountingStore() : super(File('unused'));

  var saves = 0;

  @override
  Future<bool> save(LibraryData data) async => ++saves > 0;
}

InstalledApp _linked(String systemName, [String? folder]) => InstalledApp(
  kind: AppKind.installer,
  type: InstallerType.msi,
  version: '1.0',
  systemName: systemName,
  folder: folder,
);

void main() {
  /// How many `reg` runs happened, and what one listing answers with.
  late int queries;
  late String listing;
  late _CountingStore store;
  late FakeHost host;

  setUp(() {
    queries = 0;
    listing = '';
    store = _CountingStore();
    host = FakeHost({
      for (final n in ['one', 'two', 'three'])
        n: repoInfo([rel('v1', const Duration(days: 2))]),
    });
  });

  AppState make(
    List<Project> projects, {
    DateTime Function()? clock,
    InstallService? installs,
  }) => stateWith(
    host: host,
    clock: clock,
    store: store,
    installs:
        installs ??
        InstallService(
          os: 'windows',
          run: (exe, args, {environment}) async {
            if (!exe.endsWith('reg.exe')) return ProcessResult(0, 0, '', '');
            queries++;
            return ProcessResult(
              0,
              0,
              args[1].startsWith('HKCU') ? listing : '',
              '',
            );
          },
        ),
    data: LibraryData(projects: projects),
  );

  Project project(String name, [InstalledApp? app]) =>
      fixtureProject(name).copyWith(app: app);

  test('several checks share one look at the system and one save', () async {
    listing = 'HKEY_CURRENT_USER\\x\n    DisplayName    REG_SZ    One\n';
    final state = make([
      project('one', _linked('One')),
      project('two', _linked('One')),
      project('three'),
    ]);
    await state.checkOne(state.projects.first.id);
    final oneListing = queries;
    expect(oneListing, greaterThan(0));
    queries = 0;
    store.saves = 0;
    host.asked.clear();

    await state.checkSome([for (final p in state.projects) p.id]);

    expect(queries, oneListing);
    expect(store.saves, 1);
    expect(host.asked, ['one', 'two', 'three']);
  });

  testWidgets('a system tool that hangs does not stop the check', (
    tester,
  ) async {
    final state = make(
      [project('one', _linked('One')), project('two')],
      installs: InstallService(
        os: 'macos',
        run: (_, _, {environment}) => Completer<ProcessResult>().future,
      ),
    );
    unawaited(state.checkAll());
    await tester.pump(toolTimeout);
    await tester.pump();
    expect(state.checking, isFalse);
    expect(state.notice, isNull);
    expect(host.asked, ['one', 'two']);
    expect(state.appMissing(state.projects.first.id), isFalse);
  });

  test('checking an unlinked project reads no installed programs', () async {
    final state = make([project('one', _linked('One')), project('two')]);
    await state.checkOne(state.projects.last.id);
    expect(queries, 0);
  });

  test('switching several on does not save once per project', () async {
    final state = make([project('one'), project('two'), project('three')]);
    await state.setAutoDownloadFor([
      for (final p in state.projects) p.id,
    ], true);
    expect(state.projects.every((p) => p.autoDownload), isTrue);
    expect(host.asked, ['one', 'two', 'three']);
    // The switches, the check and what follows it, however many projects.
    expect(store.saves, lessThanOrEqualTo(3));
  });

  test('an app that renamed itself after updating stays linked', () async {
    final dir = Directory.systemTemp.createTempSync('renamed');
    addTearDown(() => deleteWhenFree(dir));
    listing =
        'HKEY_CURRENT_USER\\x\n'
        '    DisplayName    REG_SZ    One 25.00 (x64)\n'
        '    DisplayVersion    REG_SZ    25.00\n'
        '    InstallLocation    REG_SZ    ${dir.path}\n';
    final state = make([project('one', _linked('One 24.08 (x64)', dir.path))]);
    await state.checkOne(state.projects.single.id);
    final p = state.projects.single;
    expect(p.app!.systemName, 'One 25.00 (x64)');
    expect(p.app!.version, '25.00');
    expect(state.appMissing(p.id), isFalse);
  });

  test('a program that merely shares a word is not taken for it', () async {
    listing = 'HKEY_CURRENT_USER\\x\n    DisplayName    REG_SZ    Onedrive\n';
    final state = make([project('one', _linked('One 24.08'))]);
    await state.checkOne(state.projects.single.id);
    expect(state.projects.single.app!.systemName, 'One 24.08');
    expect(state.appMissing(state.projects.single.id), isTrue);
  });

  test('an app that updated itself is dated by when it was seen', () async {
    listing =
        'HKEY_CURRENT_USER\\x\n'
        '    DisplayName    REG_SZ    One\n'
        '    DisplayVersion    REG_SZ    2.0\n';
    // Seen three days ago, so v1 from two days ago came out after it.
    final seen = fixedNow.subtract(const Duration(days: 3));
    final state = make([project('one', _linked('One'))], clock: () => seen);
    await state.checkOne(state.projects.single.id);
    final p = state.projects.single;
    expect(p.installedVersion, '2.0');
    expect(p.releaseDates['2.0'], seen);
    expect(p.state, ProjectState.updateAvailable);
    expect(p.latestRelease?.tag, 'v1');
  });
}
