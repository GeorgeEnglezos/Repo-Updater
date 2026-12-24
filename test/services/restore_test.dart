import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show Response;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';

import '../fixtures.dart';

/// A disk on which the folders at [stuck] can't be renamed, as when an
/// antivirus holds a file in them.
final class _StuckFolders extends IOOverrides {
  _StuckFolders(this.stuck);

  final Set<String> stuck;

  @override
  Directory createDirectory(String path) => stuck.contains(path)
      ? _StuckFolder(super.createDirectory(path))
      : super.createDirectory(path);
}

class _StuckFolder extends Fake implements Directory {
  _StuckFolder(this._real);

  final Directory _real;

  @override
  String get path => _real.path;

  @override
  Directory get parent => _real.parent;

  @override
  Future<bool> exists() => _real.exists();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _real.delete(recursive: recursive);

  @override
  Future<Directory> rename(String newPath) async =>
      throw FileSystemException('in use', path);
}

void main() {
  late Directory dir;
  // What the system says is running, and the shortcuts it was told to change.
  var running = '';
  final repointed = <String?>[];

  setUp(() {
    dir = Directory.systemTemp.createTempSync('restore');
    running = '';
    repointed.clear();
  });
  tearDown(() => deleteWhenFree(dir));

  InstallService service() => InstallService(
    os: 'windows',
    arch: null,
    run: (exe, args, {environment}) async {
      if (environment?['RU_LINK'] != null) {
        repointed.add(environment!['RU_TARGET']);
      }
      if (args.contains('-xf')) {
        File(p.join(args.last, 'foo.exe')).writeAsStringSync('new');
      }
      if (args.contains('-tf')) return ProcessResult(0, 0, 'foo.exe\n', '');
      return ProcessResult(0, 0, running, '');
    },
  );

  File at(String a, [String? b, String? c]) =>
      File(p.join(dir.path, a, b, c))..parent.createSync(recursive: true);
  String app(String file) => p.join(dir.path, appFolder, file);
  File backup(String version, String file) => at(backupFolder, version, file);
  Set<String> backups() => {
    for (final e in Directory(p.join(dir.path, backupFolder)).listSync())
      p.basename(e.path),
  };

  /// v2 is installed and v1 is its backup, each with a save of its own.
  InstalledApp updated({
    KeptVersion? kept = const KeptVersion('v1', program: 'foo.exe'),
    List<String> shortcuts = const [],
  }) {
    at(appFolder, 'foo.exe').writeAsStringSync('two');
    at(appFolder, 'save').writeAsStringSync('late');
    at(appFolder, 'v2.dll').writeAsStringSync('two');
    backup('v1', 'foo.exe').writeAsStringSync('one');
    backup('v1', 'save').writeAsStringSync('early');
    return InstalledApp(
      kind: AppKind.portable,
      version: 'v2',
      folder: p.join(dir.path, appFolder),
      executable: app('foo.exe'),
      shortcuts: shortcuts,
      kept: kept,
    );
  }

  Future<InstallFailure> refused(InstallService s, InstalledApp from) async {
    try {
      await s.restore(
        projectId: 'a',
        projectName: 'Foo',
        app: from,
        to: const KeptVersion('v1', program: 'foo.exe'),
        record: (_) {},
      );
    } on InstallFailure catch (e) {
      expect(s.active, isFalse, reason: 'nothing is held up after it');
      return e;
    }
    fail('it was restored');
  }

  void expectUntouched() {
    expect(File(app('foo.exe')).readAsStringSync(), 'two');
    expect(File(app('save')).readAsStringSync(), 'late');
    expect(backup('v1', 'save').readAsStringSync(), 'early');
    expect(backups(), {'v1'});
  }

  group('the backup on offer', () {
    test('is the version before, once its copy is whole', () async {
      final now = updated();
      expect((await service().backupOf(now))?.version, 'v1');

      final mark = at(backupFolder, 'v1.unfinished')..createSync();
      expect(await service().backupOf(now), isNull);
      mark.deleteSync();

      backup('v1', 'foo.exe').deleteSync();
      expect(await service().backupOf(now), isNull, reason: 'no program');

      Directory(p.join(dir.path, backupFolder)).deleteSync(recursive: true);
      expect(await service().backupOf(now), isNull);
    });

    test('is none for the same version installed again', () async {
      updated();
      expect(
        await service().backupOf(
          InstalledApp(
            kind: AppKind.portable,
            version: 'v1',
            folder: p.join(dir.path, appFolder),
            kept: const KeptVersion('v1'),
          ),
        ),
        isNull,
      );
    });

    test('goes by its folder where the version was never noted', () async {
      final now = updated(kept: null);
      final found = await service().backupOf(now);
      expect((found?.version, found?.program), ('v1', 'foo.exe'));

      // Which of two came before can't be told.
      backup('v0', 'foo.exe').createSync();
      expect(await service().backupOf(now), isNull);
    });

    test('is none when the backup has no known version', () async {
      final now = updated(kept: null);
      Directory(
        p.join(dir.path, backupFolder, 'v1'),
      ).renameSync(p.join(dir.path, backupFolder, 'older'));
      expect(await service().backupOf(now), isNull);
    });

    test('an update notes the version it replaced', () async {
      InstalledApp? installed;
      final s = service()..onInstalled = (_, a) => installed = a;
      s.start(
        InstallRequest(
          projectId: 'a',
          projectName: 'Foo',
          file: (at('b.zip')..createSync()).path,
          tag: 'v3',
          folder: dir.path,
          kind: AppKind.portable,
          executable: 'foo.exe',
          previous: updated(),
        ),
      );
      // Older backups go once the library has the new version.
      await until(() => !s.active);

      expect(installed!.kept?.version, 'v2');
      expect(installed!.kept?.program, 'foo.exe');
      expect(backups(), {'v2'});
      expect((await s.backupOf(installed!))?.version, 'v2');
      final json = jsonDecode(jsonEncode(installed!.toJson())) as Map;
      final read = InstalledApp.fromJson(json.cast());
      expect((read.kept?.version, read.kept?.program), ('v2', 'foo.exe'));
    });
  });

  group('restore', () {
    test('swaps the two versions, and back again', () async {
      final s = service();
      final back = await s.restore(
        projectId: 'a',
        projectName: 'Foo',
        app: updated(),
        to: const KeptVersion('v1', program: 'foo.exe'),
        record: (_) {},
      );

      expect(back.app.version, 'v1');
      expect(back.app.executable, app('foo.exe'));
      expect(File(app('foo.exe')).readAsStringSync(), 'one');
      expect(File(app('save')).readAsStringSync(), 'early');
      expect(File(app('v2.dll')).existsSync(), isFalse);
      expect(backups(), {'v2'});
      expect(s.of('a'), isNull);

      final to = await s.backupOf(back.app);
      final again = await s.restore(
        projectId: 'a',
        projectName: 'Foo',
        app: back.app,
        to: to!,
        record: (_) {},
      );

      expect(again.app.version, 'v2');
      expect(File(app('save')).readAsStringSync(), 'late');
      expect(File(app('v2.dll')).existsSync(), isTrue);
      expect(backups(), {'v1'});
    });

    test('points the shortcuts at a program of another name', () async {
      final link = at('Foo.lnk')..createSync();
      final gone = p.join(dir.path, 'Removed.lnk');
      final now = updated(
        kept: const KeptVersion('v1', program: 'Foo-1.exe'),
        shortcuts: [link.path, gone],
      );
      backup('v1', 'Foo-1.exe').createSync();

      final back = await service().restore(
        projectId: 'a',
        projectName: 'Foo',
        app: now,
        to: now.kept!,
        record: (_) {},
      );

      expect(back.app.executable, app('Foo-1.exe'));
      expect(repointed, [app('Foo-1.exe')]);
      expect(back.app.shortcuts, [link.path], reason: 'none is made again');
      expect(back.app.kept?.program, 'foo.exe');
    });

    test('is refused while the app runs', () async {
      final now = updated();
      running = '${app('foo.exe')}\r\n';
      expect((await refused(service(), now)).reason, 'Close Foo to continue.');
      expectUntouched();
    });

    test('is refused for an app with no folder', () async {
      const nowhere = InstalledApp(kind: AppKind.portable, version: 'v2');
      expect((await refused(service(), nowhere)).tryThis, isNotEmpty);
    });

    test('is refused when it is not known whether the app runs', () async {
      final now = updated();
      final s = InstallService(
        os: 'linux',
        arch: null,
        run: (exe, args, {environment}) async => ProcessResult(0, 1, '', ''),
      );
      expect((await refused(s, now)).tryThis, contains('Close it'));
      expectUntouched();
    });

    test('is refused when the backup went incomplete meanwhile', () async {
      final now = updated();
      final mark = at(backupFolder, 'v1.unfinished')..createSync();
      expect((await refused(service(), now)).tryThis, contains('Download v1'));
      mark.deleteSync();
      expectUntouched();
    });

    test('is refused after an update that stopped half way', () async {
      final now = updated();
      backup('v2', 'foo.exe').writeAsStringSync('two');
      at(backupFolder, 'v2.needed').createSync();

      expect(
        (await refused(service(), now)).tryThis,
        contains('Run that update again'),
      );

      expect(File(app('foo.exe')).readAsStringSync(), 'two');
      expect(backups(), {'v1', 'v2', 'v2.needed'});
    });

    test('a swap that fails half way is taken back', () async {
      final now = updated();
      // Windows won't rename a folder with an open file in it.
      final held = backup('v1', 'save').openSync();
      try {
        expect((await refused(service(), now)).tryThis, isNotEmpty);
      } finally {
        held.closeSync();
      }
      expectUntouched();
    }, testOn: 'windows');

    test('the current version being held changes nothing', () async {
      final now = updated();
      final held = File(app('save')).openSync();
      try {
        await refused(service(), now);
      } finally {
        held.closeSync();
      }
      expectUntouched();
    }, testOn: 'windows');

    test('brings the app back when its folder has gone', () async {
      final now = updated();
      Directory(p.join(dir.path, appFolder)).deleteSync(recursive: true);
      await service().restore(
        projectId: 'a',
        projectName: 'Foo',
        app: now,
        to: now.kept!,
        record: (_) {},
      );
      expect(File(app('foo.exe')).readAsStringSync(), 'one');
    });

    test(
      'an install that failed before is still shown when it fails',
      () async {
        final now = updated();
        final s = service();
        s.start(
          InstallRequest(
            projectId: 'a',
            projectName: 'Foo',
            file: p.join(dir.path, 'gone.exe'),
            tag: 'v3',
            folder: dir.path,
            kind: AppKind.portable,
            previous: now,
          ),
        );
        await until(() => s.of('a')!.status == InstallStatus.failed);
        final failed = s.of('a');
        running = '${app('foo.exe')}\r\n';

        await refused(s, now);
        expect(s.of('a'), same(failed));
      },
    );
  });

  group('a swap cut short', () {
    Directory folder(String a, [String? b]) =>
        Directory(p.join(dir.path, a, b));

    /// What restoring v1 over v2 does to the disk, one step at a time.
    final steps = <void Function()>[
      () => at(backupFolder, 'v2.needed').writeAsStringSync('v1\n'),
      () => folder(appFolder).renameSync(folder(backupFolder, 'v2').path),
      () => folder(backupFolder, 'v1').renameSync(folder(appFolder).path),
    ];

    /// The disk and library after a crash [done] steps into it.
    InstalledApp crashed(int done) {
      if (dir.listSync().isNotEmpty) {
        dir.deleteSync(recursive: true);
        dir.createSync();
      }
      final now = updated();
      for (final step in steps.take(done)) {
        step();
      }
      return now;
    }

    AppState library(InstalledApp app, {InstallService? installs}) => stateWith(
      data: LibraryData(
        projects: [
          fixtureProject(
            'foo',
            state: ProjectState.installed,
            release: rel('v2', const Duration(days: 2), ['foo.zip']),
          ).copyWith(app: app, downloadFolder: dir.path),
        ],
      ),
      installs: installs ?? service(),
    );

    Future<InstallService> install(String tag, InstalledApp from) async {
      final s = service();
      s.start(
        InstallRequest(
          projectId: 'a',
          projectName: 'Foo',
          file: (at('b.zip')..createSync()).path,
          tag: tag,
          folder: dir.path,
          kind: AppKind.portable,
          executable: 'foo.exe',
          previous: from,
        ),
      );
      await until(
        () => const {
          InstallStatus.done,
          InstallStatus.failed,
        }.contains(s.of('a')!.status),
      );
      expect(s.of('a')!.failure, isNull);
      return s;
    }

    test('is put back at the start, after any step', () async {
      for (var done = 0; done <= steps.length; done++) {
        final state = library(crashed(done));
        await state.mendApps();
        expectUntouched();
        expect(
          (await state.backupOf(state.projects.single))?.version,
          'v1',
          reason: 'after step $done',
        );
      }
    });

    test('is put back by a check, which does not call it missing', () async {
      for (var done = 0; done <= steps.length; done++) {
        final state = library(crashed(done));
        final id = state.projects.single.id;
        await state.checkOne(id);
        expect(state.appMissing(id), isFalse, reason: 'after step $done');
        expectUntouched();
      }
    });

    test('is put back before an update, which keeps its saves', () async {
      for (var done = 0; done <= steps.length; done++) {
        await install('v3', crashed(done));
        final why = 'after step $done';
        expect(File(app('foo.exe')).readAsStringSync(), 'new', reason: why);
        expect(File(app('save')).readAsStringSync(), 'late', reason: why);
        expect(backup('v2', 'foo.exe').readAsStringSync(), 'two', reason: why);
        expect(backup('v2', 'save').readAsStringSync(), 'late', reason: why);
        expect(backups(), {'v2'}, reason: why);
      }
    });

    test('can be tried again', () async {
      for (var done = 0; done <= steps.length; done++) {
        final now = crashed(done);
        final state = library(now);
        await state.restore(state.projects.single.id, now.kept!);
        final why = 'after step $done';
        expect(File(app('save')).readAsStringSync(), 'early', reason: why);
        expect(backup('v2', 'save').readAsStringSync(), 'late', reason: why);
        expect(backups(), {'v2'}, reason: why);
      }
    });

    test('the stranded version is found without a mark too', () async {
      final now = crashed(0);
      folder(appFolder).renameSync(folder(backupFolder, 'v2').path);
      await install('v3', now);
      expect(File(app('save')).readAsStringSync(), 'late');
      expect(backup('v2', 'save').readAsStringSync(), 'late');
      expect(backups(), {'v2'});
    });

    test('a half new app whose folder has gone comes back whole', () async {
      final now = crashed(0);
      folder(appFolder).renameSync(folder(backupFolder, 'v2').path);
      at(backupFolder, 'v2.needed').createSync();
      await library(now).mendApps();
      expectUntouched();
    });

    test('a mark cut short moves nothing', () async {
      final now = crashed(0);
      final mark = at(backupFolder, 'v2.needed')..writeAsStringSync('v');
      await library(now).mendApps();
      mark.deleteSync();
      expectUntouched();
    });

    test('with the old folder gone before it, the backup returns', () async {
      final now = crashed(0);
      folder(appFolder).deleteSync(recursive: true);
      steps.first();
      steps.last();
      final state = library(now);
      await state.mendApps();
      expect(folder(appFolder).existsSync(), isFalse);
      expect(backup('v1', 'save').readAsStringSync(), 'early');
      expect((await state.backupOf(state.projects.single))?.version, 'v1');
    });

    test('an incomplete copy is never put back', () async {
      final now = crashed(0);
      folder(appFolder).renameSync(folder(backupFolder, 'v2').path);
      at(backupFolder, 'v2.unfinished').createSync();
      final state = library(now);
      await state.checkOne(state.projects.single.id);
      expect(folder(appFolder).existsSync(), isFalse);
      expect(state.appMissing(state.projects.single.id), isTrue);
    });

    test('says where the version is when it cannot be taken back', () async {
      final now = crashed(0);
      final stuck = {
        folder(backupFolder, 'v1').path,
        folder(backupFolder, 'v2').path,
      };
      final failure = await IOOverrides.runWithIOOverrides(
        () => refused(service(), now),
        _StuckFolders(stuck),
      );

      expect(failure.tryThis, contains(folder(backupFolder, 'v2').path));
      expect(folder(appFolder).existsSync(), isFalse);

      final state = library(now);
      await state.checkOne(state.projects.single.id);
      expectUntouched();
    });

    test('an app that stays stuck is not taken for a missing one', () async {
      final state = library(crashed(2));
      await IOOverrides.runWithIOOverrides(
        () => state.checkOne(state.projects.single.id),
        _StuckFolders({folder(backupFolder, 'v2').path}),
      );
      expect(state.appMissing(state.projects.single.id), isFalse);
    });

    test('an update keeps every copy until the library is saved', () async {
      for (final saved in [true, false]) {
        final now = crashed(0);
        final recorded = Completer<void>();
        InstalledApp? installed;
        final s = service()
          ..onInstalled = (_, a) {
            installed = a;
            return recorded.future;
          }
          ..saveLibrary = () async => saved;
        s.start(
          InstallRequest(
            projectId: 'a',
            projectName: 'Foo',
            file: (at('b.zip')..createSync()).path,
            tag: 'v3',
            folder: dir.path,
            kind: AppKind.portable,
            executable: 'foo.exe',
            previous: now,
          ),
        );
        await until(() => installed != null);
        await pumpEventQueue();
        expect(backups(), {'v1', 'v2', 'v2.needed'});
        expect(s.active, isTrue);

        recorded.complete();
        await until(() => !s.active);
        expect(backups(), saved ? {'v2'} : {'v1', 'v2', 'v2.needed'});
      }
    });

    test('the library knows before the shortcuts are changed', () async {
      final link = at('Foo.lnk');
      final now = crashed(0).copyWith(shortcuts: [link.path]);
      link.createSync();
      late final AppState state;
      String? known;
      Set<String>? left;
      final s = InstallService(
        os: 'windows',
        arch: null,
        run: (exe, args, {environment}) async {
          if (environment?['RU_LINK'] != null) {
            known = state.projects.single.installedVersion;
            left = backups();
          }
          return ProcessResult(0, 0, '', '');
        },
      );
      state = library(now, installs: s);
      // No moment in which neither the job nor the library holds it back.
      var started = false;
      String? knownAtEnd;
      s.addListener(() {
        final id = state.projects.single.id;
        started = started || s.of(id) != null;
        if (started && s.of(id) == null) {
          knownAtEnd ??= state.projects.single.installedVersion;
        }
      });

      await state.restore(state.projects.single.id, now.kept!);

      expect(knownAtEnd, 'v1');
      expect(known, 'v1');
      expect(left, {'v2'});
      expect(state.projects.single.app!.shortcuts, [link.path]);
    });
  });

  group('installing a version', () {
    Future<InstalledApp> install(
      String tag,
      InstalledApp from, {
      String executable = 'foo.exe',
    }) async {
      InstalledApp? installed;
      final s = service()..onInstalled = (_, a) => installed = a;
      s.start(
        InstallRequest(
          projectId: 'a',
          projectName: 'Foo',
          file: (at('b.zip')..createSync()).path,
          tag: tag,
          folder: dir.path,
          kind: AppKind.portable,
          executable: executable,
          previous: from,
        ),
      );
      await until(() => !s.active);
      expect(s.of('a')!.failure, isNull);
      return installed!;
    }

    test('that is still kept brings its own saves back', () async {
      // Named in a way the kept copy does not have.
      final back = await install('v1', updated(), executable: 'new.exe');

      expect(back.version, 'v1');
      expect(back.executable, app('foo.exe'));
      expect(back.kept?.version, 'v2');
      expect(File(app('save')).readAsStringSync(), 'early');
      expect(File(app('foo.exe')).readAsStringSync(), 'one');
      expect(backup('v2', 'save').readAsStringSync(), 'late');
      expect(backups(), {'v2'});
    });

    test('whose kept copy has parts missing is unpacked as usual', () async {
      final now = updated();
      at(backupFolder, 'v1.unfinished').createSync();
      final next = await install('v1', now);

      expect(next.version, 'v1');
      expect(File(app('foo.exe')).readAsStringSync(), 'new');
      expect(File(app('save')).readAsStringSync(), 'late');
      expect(backups(), {'v2'});
    });

    test('again leaves the other one to go back to', () async {
      final again = await install('v2', updated());

      expect(again.kept?.version, 'v1');
      expect((await service().backupOf(again))?.version, 'v1');
      expect(File(app('save')).readAsStringSync(), 'late');
      expect(backup('v1', 'save').readAsStringSync(), 'early');
      expect(backups(), {'v1'});
    });

    test('again keeps its own copy when the other one has gone', () async {
      final now = updated();
      Directory(p.join(dir.path, backupFolder)).deleteSync(recursive: true);
      await install('v2', now);
      expect(backups(), {'v2'});
    });
  });

  group('the project after a restore', () {
    /// v2 installed over v1, with [file] downloaded as [downloaded].
    (AppState, Project) project({
      ProjectState state = ProjectState.installed,
      Release? latest,
      String downloaded = 'v2',
      bool dated = true,
    }) {
      final file = at('foo.zip')..writeAsStringSync('zip');
      final release = latest ?? rel('v2', const Duration(days: 2), ['foo.zip']);
      final made = Project(
        id: 'github:acme/foo',
        host: Host.github,
        owner: 'acme',
        name: 'foo',
        stars: 1,
        state: state,
        latestRelease: release,
        app: updated(),
        autoDownload: true,
        autoInstall: true,
        downloadFolder: dir.path,
        downloadedFile: file.path,
        downloadedTag: downloaded,
        releaseDates: {
          'v2': fixedNow.subtract(const Duration(days: 2)),
          if (dated) 'v1': fixedNow.subtract(const Duration(days: 30)),
        },
      );
      final app = stateWith(
        data: LibraryData(
          projects: [made],
          settings: const Settings(platforms: ['windows']),
        ),
        installs: service(),
        host: FakeHost({
          'foo': repoInfo([release]),
        }),
      );
      return (app, made);
    }

    Project now(AppState s) => s.projects.single;

    test('is on the old version, with the newer one offered again', () async {
      for (final (age, state) in [
        (const Duration(days: 2), ProjectState.updateAvailable),
        (const Duration(hours: 1), ProjectState.maturing),
      ]) {
        final (s, made) = project(latest: rel('v2', age, ['foo.zip']));
        final to = await s.backupOf(made);

        expect(await s.restore(made.id, to!), isNull);

        expect(now(s).installedVersion, 'v1');
        expect(now(s).state, state);
        expect(now(s).notifiedTag, 'v2', reason: 'it is no news to the user');
        Directory(p.join(dir.path, backupFolder)).deleteSync(recursive: true);
      }
    });

    test('is on the latest again when that is restored', () async {
      final (s, made) = project();
      await s.restore(made.id, (await s.backupOf(made))!);
      await s.restore(made.id, (await s.backupOf(now(s)))!);
      expect(now(s).installedVersion, 'v2');
      expect(now(s).state, ProjectState.installed);
    });

    test('a state that is not about versions stays', () async {
      final (s, made) = project(state: ProjectState.paused);
      await s.restore(made.id, (await s.backupOf(made))!);
      expect(now(s).state, ProjectState.paused);
    });

    test('offers the newer one though the old date was not known', () async {
      final (s, made) = project(dated: false);
      await s.restore(
        made.id,
        (await s.backupOf(made))!,
        released: fixedNow.subtract(const Duration(days: 30)),
      );
      expect(now(s).state, ProjectState.updateAvailable);
    });

    test('hears of later releases with no old date known at all', () async {
      for (final listed in [true, false]) {
        final (s, made) = project(dated: false);
        await s.restore(made.id, (await s.backupOf(made))!);
        expect(now(s).state, ProjectState.updateAvailable);
        expect(now(s).isNewer('v2', 'v1'), isTrue);

        final v3 = rel('v3', const Duration(days: 1), ['foo.zip']);
        final v1 = rel('v1', const Duration(days: 30), ['foo.zip']);
        final checked = stateWith(
          data: LibraryData(
            projects: [now(s)],
            settings: const Settings(platforms: ['windows']),
          ),
          installs: service(),
          host: FakeHost({
            'foo': repoInfo([v3, if (listed) v1]),
          }),
        );
        await checked.checkOne(made.id);
        expect(now(checked).state, ProjectState.updateAvailable);
        expect(now(checked).latestRelease?.tag, 'v3');
        if (listed) {
          expect(now(checked).dateOf('v1'), v1.publishedAt);
        }
        Directory(p.join(dir.path, backupFolder)).deleteSync(recursive: true);
      }
    });

    test('auto-install holds back one from in between too', () async {
      final (s, made) = project(downloaded: 'v1.5');
      await s.restore(made.id, (await s.backupOf(made))!);
      final between = now(s).copyWith(
        releaseDates: {
          ...now(s).releaseDates,
          'v1.5': fixedNow.subtract(const Duration(days: 9)),
        },
      );
      // Read from disk, as after a restart.
      final started = stateWith(
        data: LibraryData(
          projects: [
            Project.fromJson(
              (jsonDecode(jsonEncode(between.toJson())) as Map).cast(),
            ),
          ],
          settings: const Settings(platforms: ['windows']),
        ),
        installs: service(),
      );
      await started.runAutomatic();
      expect(now(started).installedVersion, 'v1');
      expect(started.installs.of(made.id), isNull);
    }, skip: windowsOnly);

    test('the version left is not downloaded again by itself', () async {
      for (final dated in [true, false]) {
        final (s, made) = project(
          dated: dated,
          latest: Release(
            tag: 'v2',
            publishedAt: fixedNow.subtract(const Duration(days: 2)),
            assets: const [
              Asset(
                fileName: 'foo.zip',
                sizeBytes: 1,
                url: 'https://example.test/foo.zip',
              ),
            ],
          ),
        );
        await s.restore(made.id, (await s.backupOf(made))!);
        final asked = <Uri>[];
        final after = stateWith(
          downloads: DownloadService(
            newClient: () => MockClient((r) async {
              asked.add(r.url);
              return Response('', 404);
            }),
          ),
          data: LibraryData(
            // Its file went with the install.
            projects: [now(s).copyWith(forgetDownload: true)],
            settings: const Settings(platforms: ['windows']),
          ),
          installs: service(),
        );
        expect(after.canDownload(now(after)), isTrue);
        await after.runAutomatic();
        await pumpEventQueue();
        expect(asked, isEmpty);
        expect(after.downloads.of(made.id), isNull);
        expect(now(after).state, ProjectState.updateAvailable);
        Directory(p.join(dir.path, backupFolder)).deleteSync(recursive: true);
      }
    });

    test('auto-install does not undo it, also after a check', () async {
      final (s, made) = project();
      await s.restore(made.id, (await s.backupOf(made))!);
      expect(s.readyToInstall(now(s)), isTrue, reason: 'only a click away');

      await s.checkOne(made.id);
      await s.runAutomatic();

      expect(now(s).installedVersion, 'v1');
      expect(now(s).state, ProjectState.updateAvailable);
      expect(s.installs.of(made.id), isNull);
      expect(now(s).autoInstall, isTrue);
    }, skip: windowsOnly);

    test('auto-install goes on with a release after that one', () async {
      final (s, made) = project(
        latest: rel('v3', const Duration(days: 1), ['foo.zip']),
        downloaded: 'v3',
        state: ProjectState.updateAvailable,
      );
      await s.restore(made.id, (await s.backupOf(made))!);
      await s.runAutomatic();
      await until(() => now(s).installedVersion == 'v3');
      expect(now(s).app!.kept?.version, 'v1');
    }, skip: windowsOnly);

    test('a check keeps the date of the version it can go back to', () async {
      final (s, made) = project();
      await s.checkOne(made.id);
      expect(now(s).releaseDates, contains('v1'));
      expect(now(s).app!.kept?.version, 'v1');
    });
  });
}
