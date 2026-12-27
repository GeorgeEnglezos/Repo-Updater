import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';

import '../fixtures.dart';

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('repo_updater_store');
    file = File(p.join(dir.path, 'library.json'));
  });
  tearDown(() => deleteWhenFree(dir));

  test('a library that cannot be found is not taken for a new one', () async {
    final support = Directory(p.join(dir.path, 'support'))..createSync();
    Future<Directory> documents() async => dir;
    File(
      p.join(support.path, 'library-folder.txt'),
    ).writeAsBytesSync([0xff, 0xfe, 0xff]);

    for (final broken in [
      await findLibrary(support: () async => support, documents: documents),
      await findLibrary(
        support: () => throw const FileSystemException('no'),
        documents: documents,
      ),
      await findLibrary(
        support: () async => support,
        documents: () async => throw const FileSystemException('no'),
      ),
    ]) {
      expect(broken.store, isNull);
      expect(p.isAbsolute(broken.downloads), isTrue);
    }

    final state = AppState(
      checkerFor: (_) => throw UnimplementedError(),
      libraryLost: true,
    );
    await state.load();
    expect(state.firstRun, isFalse, reason: 'no setup over a real library');
    expect(state.savingHeld, contains('could not be found'));
  });

  test('a system without a Documents folder keeps it in its own', () async {
    Future<Directory> none() async =>
        throw MissingPlatformDirectoryException('none');
    final found = await findLibrary(support: () async => dir, documents: none);
    expect(found.store!.file.path, startsWith(dir.path));
    expect(found.downloads, startsWith(dir.path));
  });

  test(
    'Android shares the download folder with its installer, no more',
    () async {
      asAndroid();
      final found = await findLibrary(support: () async => dir);
      final shared = RegExp(r'<external-path [^>]*path="([^"]*)"').allMatches(
        File('android/app/src/main/res/xml/file_paths.xml').readAsStringSync(),
      );
      expect(
        [for (final m in shared) '/storage/emulated/0/${m[1]}'],
        ['${found.downloads}/'],
      );
    },
  );

  test('a missing file is an empty library', () async {
    expect((await LibraryStore(file).load()).projects, isEmpty);
  });

  test('save then load round-trips projects, folders and settings', () async {
    final store = LibraryStore(file);
    const settings = Settings(
      maturityHours: 6,
      darkTheme: true,
      gridView: true,
      includePrereleases: true,
    );
    await store.save(
      LibraryData(
        folders: fixtureFolders,
        projects: fixtureProjects,
        settings: settings,
      ),
    );
    final back = await store.load();
    expect(
      back.folders.map((f) => f.toJson()),
      fixtureFolders.map((f) => f.toJson()),
    );
    expect(
      back.projects.map((x) => x.toJson()),
      fixtureProjects.map((x) => x.toJson()),
    );
    expect(back.settings.toJson(), settings.toJson());
    expect(back.skippedEntries, 0, reason: 'a clean file loses nothing');
  });

  // The next save writes the defaults over them, so keep the file first.
  test('a setting the app cannot use is backed up before it is lost', () async {
    for (final settings in [
      '{"maturityHours":"24"}',
      '{"delivery":"weekly"}',
      '{"fromANewerVersion":true}',
    ]) {
      file.writeAsStringSync('{"settings":$settings}');
      final data = await LibraryStore(file).load();
      expect(data.skippedEntries, 1, reason: settings);
    }
    expect(
      dir.listSync().where((f) => f.path.contains('.backup-')),
      isNotEmpty,
    );
  });

  test(
    'a file that came back since the start is copied before a save',
    () async {
      final store = LibraryStore(file);
      expect((await store.load()).problem, LoadProblem.missing);
      await LibraryStore(file).save(fullLibrary);
      final before = file.readAsStringSync();
      for (var i = 0; i < 2; i++) {
        await store.save(const LibraryData());
      }
      final copy = dir.listSync().whereType<File>().where(
        (f) => f.path.contains('.backup-'),
      );
      expect(copy.single.readAsStringSync(), before);
    },
  );

  test('back-to-back saves both finish and the last one wins', () async {
    final store = LibraryStore(file);
    final first = store.save(LibraryData(projects: fixtureProjects));
    final second = store.save(
      LibraryData(projects: fixtureProjects.take(1).toList()),
    );
    await Future.wait([first, second]);
    expect((await store.load()).projects, hasLength(1));
    expect(dir.listSync().map((e) => p.basename(e.path)), ['library.json']);
  });

  test('a save after a failed save still writes', () async {
    final store = LibraryStore(file);
    final blocker = Directory('${file.path}.tmp')..createSync();
    await expectLater(
      store.save(LibraryData(projects: fixtureProjects)),
      throwsA(isA<FileSystemException>()),
    );
    blocker.deleteSync();
    await store.save(LibraryData(projects: fixtureProjects.take(2).toList()));
    expect((await store.load()).projects, hasLength(2));
  });

  test('a corrupt file is set aside, never overwritten', () async {
    // The last one is not UTF-8, which is damage too, not a failed read.
    for (final bytes in [
      utf8.encode('{not json'),
      utf8.encode('[]'),
      <int>[],
      [0xff, 0xfe, 0x00],
    ]) {
      file.writeAsBytesSync(bytes);
      final data = await LibraryStore(file).load();
      expect(data.projects, isEmpty);
      expect(data.problem, LoadProblem.damaged);
      expect(data.canReplaceFile, isTrue);
      expect(data.keptAs, contains('.corrupt-'));
      expect(File(data.keptAs!).readAsBytesSync(), bytes);
      expect(file.existsSync(), isFalse);
    }
  });

  test('a file in use for a moment is read once it is free', () async {
    await LibraryStore(file).save(fullLibrary);
    final data = await LibraryStore(
      HeldFile(file.path, refusals: 2),
      retryWait: Duration.zero,
    ).load();
    expect(data.problem, isNull);
    expect(data.projects, hasLength(fixtureProjects.length));
  });

  test('a file that stays in use is left alone and said so', () async {
    await LibraryStore(file).save(fullLibrary);
    final data = await LibraryStore(
      HeldFile(file.path),
      retryWait: Duration.zero,
    ).load();
    expect(data.problem, LoadProblem.unreadable);
    expect(data.canReplaceFile, isFalse);
    expect(dir.listSync().map((e) => p.basename(e.path)), ['library.json']);
  });

  test('what could not be kept must not be saved over', () async {
    for (final content in ['{not json', '{"projects":{}}']) {
      file.writeAsStringSync(content);
      final data = await LibraryStore(HeldFile(file.path, refusals: 0)).load();
      expect(data.keptAs, isNull);
      expect(data.canReplaceFile, isFalse, reason: content);
    }
  });

  test(
    'one unreadable entry is skipped, the rest of the library loads',
    () async {
      file.writeAsStringSync(
        '{"version":1,"projects":['
        '{"id":"x","host":"github","owner":"o","name":"x"},'
        '{"id":"y","host":"sourcehut","owner":"o","name":"y"}]}',
      );
      final data = await LibraryStore(file).load();
      expect(data.projects.map((x) => x.id), ['x']);
      expect(data.skippedEntries, 1);
      final x = data.projects.single;
      expect(
        (x.state, x.checksEnabled, x.autoDownload),
        (ProjectState.checking, true, false),
      );
    },
  );

  // A hand edit or another version's file: one bad value must not stop the
  // app from starting.
  test('a setting of the wrong type falls back to its default', () {
    final s = Settings.fromJson(const {
      'maturityHours': '24',
      'darkTheme': 1,
      'panelWidth': 'wide',
      'platforms': 'windows',
      'downloadFolder': 5,
      'lastCheck': 7,
      'gridView': true,
    });
    expect(s.toJson(), const Settings(gridView: true).toJson());
    expect(
      Settings.fromJson(const {
        'platforms': <Object?>[1],
      }).platforms,
      null,
    );
  });

  test('a list of the wrong shape is backed up, and the rest loads', () async {
    file.writeAsStringSync(
      '{"folders":{},'
      '"projects":[{"id":"x","host":"github","owner":"o","name":"x"}]}',
    );
    final data = await LibraryStore(file).load();
    expect(data.projects.single.id, 'x');
    expect(data.folders, isEmpty);
    expect(data.skippedEntries, 1);
    expect(
      dir.listSync().where((f) => f.path.contains('.backup-')),
      hasLength(1),
    );
  });

  // Saves from before the theme and view settings have neither key.
  test('settings saved by an older version load with the defaults', () {
    final s = Settings.fromJson(const {'maturityHours': 6});
    expect(s.darkTheme, isFalse);
    expect(s.gridView, isFalse);
    expect(s.maturityHours, 6);
  });

  // Old library.json files can hold states that no longer exist.
  test('a saved state the app no longer has loads as checking', () {
    final saved = fixtureProject('a').toJson()..['state'] = 'noCompatibleFile';
    expect(Project.fromJson(saved).state, ProjectState.checking);
  });

  // Saved in library.json: renaming these keys loses the user's choices.
  test('platforms and extra files survive a save', () {
    const saved = Settings(platforms: ['windows', 'android']);
    expect(Settings.fromJson(saved.toJson()).platforms, ['windows', 'android']);
    expect(Settings.fromJson(const {}).platforms, isNull);

    final project = fixtureProject('a').copyWith(
      platforms: ['android'],
      extraFiles: {'android': const ExtraFile('C:/dl/a.apk', 'v2')},
    );
    final loaded = Project.fromJson(project.toJson());
    expect(loaded.platforms, ['android']);
    expect(loaded.extraFiles['android']?.file, 'C:/dl/a.apk');
    expect(loaded.extraFiles['android']?.tag, 'v2');
    final dated = fixtureProject('a', seen: 'Leonidas');
    expect(Project.fromJson(dated.toJson()).releaseDates, {
      'Leonidas': fixedNow.subtract(const Duration(days: 30)),
    });
    expect(Project.fromJson(fixtureProject('a').toJson()).platforms, isNull);
    expect(loaded.copyWith(useDefaultPlatforms: true).platforms, isNull);
  });

  group('library in the download folder', () {
    late File pointer;
    late String a;
    late String b;
    setUp(() {
      pointer = File(p.join(dir.path, 'support', 'library-folder.txt'));
      a = p.join(dir.path, 'a');
      b = p.join(dir.path, 'b');
    });

    LibraryData downloaded(String root) => LibraryData(
      projects: [
        fixtureProject('x').copyWith(
          downloadedFile: p.join(root, 'x', 'x.exe'),
          extraFiles: {
            'android': ExtraFile(p.join(root, 'x', 'x.apk'), 'v1'),
            'linux': ExtraFile(p.join(dir.path, 'elsewhere', 'x'), 'v1'),
          },
        ),
      ],
    );

    // As when the folder is copied to another PC, or its drive letter changes.
    test('saved paths inside the folder follow it to another path', () async {
      final at = File(p.join(a, LibraryStore.fileName));
      await LibraryStore(at).save(downloaded(a));
      expect(at.readAsStringSync(), isNot(contains(p.join(a, 'x'))));

      final moved = File(p.join(b, LibraryStore.fileName));
      Directory(b).createSync();
      at.copySync(moved.path);
      final x = (await LibraryStore(moved).load()).projects.single;
      expect(x.downloadedFile, p.join(b, 'x', 'x.exe'));
      expect(x.extraFiles['android']!.file, p.join(b, 'x', 'x.apk'));
      expect(
        x.extraFiles['linux']!.file,
        p.join(dir.path, 'elsewhere', 'x'),
        reason: 'a path outside the folder stays as it was',
      );
    });

    test('a library from before moves into the chosen folder', () async {
      final legacy = File(p.join(dir.path, 'support', 'library.json'));
      await LibraryStore(legacy).save(
        LibraryData(
          projects: fixtureProjects,
          settings: Settings(downloadFolder: a),
        ),
      );
      final store = await LibraryStore.inDownloadFolder(
        pointer: pointer,
        legacy: legacy,
        defaultRoot: b,
      );
      expect(store.file.path, p.join(a, LibraryStore.fileName));
      expect(store.chosen, a);
      expect((await store.load()).projects, hasLength(fixtureProjects.length));
      expect(legacy.existsSync(), isFalse, reason: 'never moved twice');
      expect(pointer.readAsStringSync(), a);
      expect(store.takeNotice(), isNull);

      final again = await LibraryStore.inDownloadFolder(
        pointer: pointer,
        legacy: legacy,
        defaultRoot: b,
      );
      expect(again.file.path, store.file.path);
    });

    test('moving over a library backs it up and says so', () async {
      final legacy = File(p.join(dir.path, 'support', 'library.json'));
      await LibraryStore(legacy).save(LibraryData(projects: fixtureProjects));
      final theirs = File(p.join(b, LibraryStore.fileName));
      await LibraryStore(theirs).save(downloaded(b));
      final before = theirs.readAsStringSync();

      final store = await LibraryStore.inDownloadFolder(
        pointer: pointer,
        legacy: legacy,
        defaultRoot: b,
      );
      expect((await store.load()).projects, hasLength(fixtureProjects.length));
      expect(store.takeNotice(), contains('backed up'));
      final backup = Directory(
        b,
      ).listSync().whereType<File>().where((f) => f.path.contains('.backup-'));
      expect(backup.single.readAsStringSync(), before);
    });

    test('a library from before that is damaged is not moved', () async {
      final legacy = File(p.join(dir.path, 'support', 'library.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{not json');
      final store = await LibraryStore.inDownloadFolder(
        pointer: pointer,
        legacy: legacy,
        defaultRoot: b,
      );
      expect(store.file.path, legacy.path);
      expect(pointer.existsSync(), isFalse);
      expect((await store.load()).problem, LoadProblem.damaged);
    });

    test('a fresh install looks in the default folder', () async {
      final store = await LibraryStore.inDownloadFolder(
        pointer: pointer,
        legacy: File(p.join(dir.path, 'support', 'library.json')),
        defaultRoot: b,
      );
      expect(store.file.path, p.join(b, LibraryStore.fileName));
      expect(store.chosen, '');
    });

    test('moving backs up the library already in the new folder', () async {
      final found = File(p.join(b, LibraryStore.fileName));
      await LibraryStore(found).save(LibraryData(projects: fixtureProjects));
      final before = found.readAsStringSync();
      final store = LibraryStore(
        File(p.join(a, LibraryStore.fileName)),
        pointer: pointer,
      );
      await store.save(downloaded(a));

      await store.saveIn(b, found, downloaded(a));
      expect((await store.load()).projects.map((x) => x.name), ['x']);
      expect(
        File(p.join(a, LibraryStore.fileName)).existsSync(),
        isTrue,
        reason: 'moving never deletes the old one',
      );
      expect(pointer.readAsStringSync(), b);
      final backup = Directory(
        b,
      ).listSync().whereType<File>().where((f) => f.path.contains('.backup-'));
      expect(backup.single.readAsStringSync(), before);
    });

    test('a library that cannot be backed up is not replaced', () async {
      final own = File(p.join(a, LibraryStore.fileName));
      final found = File(p.join(b, LibraryStore.fileName));
      await LibraryStore(found).save(fullLibrary);
      final before = found.readAsStringSync();
      final store = LibraryStore(own, pointer: pointer);
      final to = HeldFile(found.path);
      final data = LibraryData(projects: [fixtureProject('mine')]);
      for (var i = 0; i < 2; i++) {
        await expectLater(
          store.saveIn(b, to, data),
          throwsA(isA<FileSystemException>()),
        );
      }
      expect(found.readAsStringSync(), before);
      expect(store.file.path, own.path);
    });

    test('a move that keeps failing makes one backup', () async {
      final found = File(p.join(b, LibraryStore.fileName));
      await LibraryStore(found).save(fullLibrary);
      final blocker = Directory('${found.path}.tmp')..createSync();
      final store = LibraryStore(
        File(p.join(a, LibraryStore.fileName)),
        pointer: pointer,
      );
      Iterable<File> backups() => Directory(
        b,
      ).listSync().whereType<File>().where((f) => f.path.contains('.backup-'));
      for (var i = 0; i < 2; i++) {
        await expectLater(
          store.saveIn(b, found, downloaded(b)),
          throwsA(isA<FileSystemException>()),
        );
      }
      expect(backups(), hasLength(1));

      blocker.deleteSync();
      await store.saveIn(b, found, downloaded(b));
      expect(backups(), hasLength(1));
    });

    test('a library left behind is backed up when moved over', () async {
      final own = File(p.join(a, LibraryStore.fileName));
      final store = LibraryStore(own, pointer: pointer);
      await store.save(LibraryData(projects: fixtureProjects));
      final before = own.readAsStringSync();
      await store.saveIn(
        b,
        File(p.join(b, LibraryStore.fileName)),
        downloaded(b),
      );
      await store.saveIn(a, own, downloaded(a));
      final backup = Directory(
        a,
      ).listSync().whereType<File>().where((f) => f.path.contains('.backup-'));
      expect(backup.single.readAsStringSync(), before);
    });

    test('switching never writes over the library it switches to', () async {
      final found = File(p.join(b, LibraryStore.fileName));
      await LibraryStore(found).save(LibraryData(projects: fixtureProjects));
      final before = found.readAsStringSync();
      final store = LibraryStore(
        File(p.join(a, LibraryStore.fileName)),
        pointer: pointer,
      );
      // A save still on its way when the switch happens.
      final late = store.save(downloaded(a));
      await store.switchTo(b, found);
      await late;
      expect(found.readAsStringSync(), before);
      expect(store.file.path, found.path);
      expect(pointer.readAsStringSync(), b);
    });
  });

  test('a self-hosted project keeps its server', () {
    const saved = Project(
      id: 'forgejo:git.fern-lab.dev/fern-lab/orchard',
      host: Host.forgejo,
      server: 'git.fern-lab.dev',
      owner: 'fern-lab',
      name: 'orchard',
      stars: 0,
      state: ProjectState.upToDate,
    );
    final back = Project.fromJson(saved.toJson());
    expect(back.server, 'git.fern-lab.dev');
    expect(back.copyWith(autoDownload: true).server, 'git.fern-lab.dev');
    expect(
      () => Project.fromJson(saved.toJson()..remove('server')),
      throwsFormatException,
    );
  });
}
