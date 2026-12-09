import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/services/update_checker.dart';

import '../fixtures.dart';

AppState make(
  HostApi host, {
  LibraryStore? store,
  LibraryData initial = const LibraryData(),
}) => AppState(
  store: store,
  initial: initial,
  checkerFor: (s) => UpdateChecker(
    hosts: {Host.github: host},
    clock: () => fixedNow,
    window: s.window,
  ),
);

void main() {
  test('a release has a file when any chosen platform has one', () {
    final state = make(
      FakeHost({}),
      initial: const LibraryData(
        settings: Settings(platforms: ['windows', 'android']),
      ),
    );
    final p = fixtureProject('a');
    const age = Duration(days: 2);
    expect(state.hasFileFor(p, rel('v1', age, ['lib-macOS.tar'])), isFalse);
    expect(state.hasFileFor(p, rel('v1', age, ['app-arm64.apk'])), isTrue);
  });

  test('pasted links are asked 12 at once and kept in paste order', () async {
    final names = [for (var i = 0; i < 30; i++) 'r$i'];
    final host = CountingHost({for (final n in names) n: repoInfo([])});
    final state = make(host);
    final report = await state.addLinks(names.map((n) => 'me/$n').join('\n'));
    expect(host.peak, 12);
    expect(report.added, names);
    expect([for (final p in state.projects) p.name], names);
  });

  test('links before a group link are added before its repos', () async {
    final info = repoInfo([]);
    final state = make(
      FakeHost(
        {'solo': info, 'grouped': info},
        groups: {
          'acme': ['github.com/acme/grouped'],
        },
      ),
    );
    await state.addLinks('me/solo github.com/acme');
    expect([for (final p in state.projects) p.name], ['solo', 'grouped']);
  });

  test(
    'a self-hosted link is added with its server, a non-forge one is not',
    () async {
      final client = MockClient(
        (req) async => req.url.host == 'git.fern-lab.dev'
            ? http.Response(
                req.url.path.endsWith('/releases')
                    ? '[]'
                    : '{"stars_count": 3}',
                200,
              )
            : req.url.host == 'down.example.com'
            ? throw http.ClientException('refused')
            : http.Response('<html>', 404),
      );
      final state = AppState(
        checkerFor: (s) => UpdateChecker(
          hosts: {Host.forgejo: ForgejoApi(client)},
          clock: () => fixedNow,
        ),
      );
      final report = await state.addLinks(
        'https://git.fern-lab.dev/fern-lab/eden https://blog.example.com/a/b '
        'https://down.example.com/a/b',
      );
      expect(report.added, ['eden']);
      expect(state.projects.single.server, 'git.fern-lab.dev');
      expect(
        report.failed['https://blog.example.com/a/b'],
        contains('Forgejo or Gitea'),
      );
      // Unreachable unknown server: likely a typo, so not kept.
      expect(report.failed, contains('https://down.example.com/a/b'));
    },
  );

  test('search keeps projects with any chosen OS, inside the folder', () {
    const age = Duration(days: 1);
    final state = make(
      FakeHost({}),
      initial: LibraryData(
        projects: [
          fixtureProject('win', release: rel('v1', age, ['a.exe'])),
          fixtureProject('droid', release: rel('v1', age, ['a.apk'])),
          fixtureProject(
            'both',
            folderIds: ['tools'],
            release: rel('v1', age, ['a.exe', 'a.apk']),
          ),
          fixtureProject('none'),
        ],
      ),
    );
    List<String> names(Set<String> oses, {String? folderId}) => [
      for (final p in state.search('', oses: oses, folderId: folderId)) p.name,
    ];
    expect(names({'android'}), ['droid', 'both']);
    expect(names({'android', 'windows'}), ['win', 'droid', 'both']);
    expect(names({'windows'}, folderId: 'tools'), ['both']);
    expect(names({'macos'}), isEmpty);
    expect(names({}), hasLength(4));
  });

  test(
    'adding links: valid, duplicate, invalid and missing are each reported',
    () async {
      final host = FakeHost({
        'pixelforge': repoInfo([rel('v2.9.0', const Duration(days: 2))]),
      });
      final state = make(host);
      final report = await state.addLinks(
        'https://github.com/nova-labs/pixelforge\n'
        'nova-labs/pixelforge\n'
        'notalink, github.com/ghost/gone',
      );
      expect(report.added, ['pixelforge']);
      expect(report.duplicates, ['nova-labs/pixelforge']);
      expect(report.invalid, ['notalink']);
      expect(report.failed.keys, ['github.com/ghost/gone']);
      final added = state.projects.single;
      expect(added.id, 'github:nova-labs/pixelforge');
      expect(
        added.state,
        ProjectState.upToDate,
        reason: 'first sight is a baseline',
      );
    },
  );

  test(
    'a link typed in the wrong case is stored as the host spells it',
    () async {
      final host = FakeHost({
        'droidshelf': repoInfo([
          rel('v1.0', const Duration(days: 2)),
        ], owner: 'fern'),
      });
      final state = make(host);
      await state.addLinks('Fern/droidshelf');
      expect(state.projects.single.owner, 'fern');
      // The same repo typed in any case is still a duplicate.
      final again = await state.addLinks('FERN/DROIDSHELF');
      expect(again.duplicates, ['FERN/DROIDSHELF']);
      expect(state.projects, hasLength(1));
    },
  );

  test('an unreachable repo is still added and keeps its error', () async {
    final host = FakeHost(
      {},
      fail: {'later': const HostError(HostErrorKind.network, 'offline')},
    );
    final state = make(host);
    final report = await state.addLinks('acme/later', folderId: 'tools');
    expect(report.added, ['later']);
    expect(state.projects.single.folderIds, ['tools']);
    expect(state.errorFor('github:acme/later')?.kind, HostErrorKind.network);
  });

  test(
    'a check turns a newer mature release into an update, and seen clears it',
    () async {
      final host = FakeHost({
        'tunebox': repoInfo([rel('v1.0.0', const Duration(days: 3))]),
      });
      final state = make(
        host,
        initial: LibraryData(
          projects: [fixtureProject('tunebox', seen: 'v0.9.3')],
        ),
      );
      await state.checkAll();
      expect(
        state.byId('github:acme/tunebox')?.state,
        ProjectState.updateAvailable,
      );
      expect(state.updatesCount, 1);
      await state.markSeen('github:acme/tunebox');
      expect(state.byId('github:acme/tunebox')?.state, ProjectState.upToDate);
      expect(state.updatesCount, 0);
    },
  );

  test('the maturity window comes from settings', () async {
    final host = FakeHost({
      'tunebox': repoInfo([rel('v1.0.0', const Duration(hours: 5))]),
    });
    final state = make(
      host,
      initial: LibraryData(projects: [fixtureProject('tunebox', seen: 'v0.9')]),
    );
    await state.checkAll();
    expect(state.byId('github:acme/tunebox')?.state, ProjectState.maturing);
    expect(
      state.waitingFor('github:acme/tunebox')?.left,
      const Duration(hours: 19),
    );

    await state.updateSettings(state.settings.copyWith(maturityHours: 0));
    await state.checkAll();
    expect(
      state.byId('github:acme/tunebox')?.state,
      ProjectState.updateAvailable,
    );
  });

  test('changes made while a check runs are not overwritten by it', () async {
    final gate = Completer<void>();
    final host = SlowHost(gate, {
      'tunebox': repoInfo([rel('v1.0.0', const Duration(days: 3))]),
    });
    final state = make(
      host,
      initial: LibraryData(projects: [fixtureProject('tunebox', seen: 'v0.9')]),
    );
    final check = state.checkAll();
    final toggle = state.setAutoDownload('github:acme/tunebox', true);
    gate.complete();
    await Future.wait([check, toggle]);
    final p = state.byId('github:acme/tunebox')!;
    expect(p.autoDownload, isTrue, reason: 'the toggle survives the check');
    expect(p.stars, 5, reason: 'fresh host data still lands');
  });

  test('a project removed during a check stays removed', () async {
    final gate = Completer<void>();
    final host = SlowHost(gate, {
      'tunebox': repoInfo([rel('v1.0.0', const Duration(days: 3))]),
    });
    final state = make(
      host,
      initial: LibraryData(projects: [fixtureProject('tunebox', seen: 'v0.9')]),
    );
    final check = state.checkAll();
    await state.remove('github:acme/tunebox');
    gate.complete();
    await check;
    expect(state.projects, isEmpty);
    expect(state.errorFor('github:acme/tunebox'), isNull);
  });

  test('remove ignores the case of the id, like byId', () async {
    final state = make(
      FakeHost({}),
      initial: LibraryData(projects: [fixtureProject('tunebox')]),
    );
    await state.remove('GitHub:Acme/TuneBox');
    expect(state.projects, isEmpty);
  });

  test('settings missing from the file load as the defaults', () {
    expect(Settings.fromJson({}).toJson(), const Settings().toJson());
  });

  test('a check that blows up ends cleanly with a notice', () async {
    final state = make(
      ThrowingHost(),
      initial: LibraryData(projects: [fixtureProject('tunebox')]),
    );
    await state.checkAll();
    expect(state.checking, isFalse);
    expect(state.notice, contains('stopped unexpectedly'));
  });

  test('a failed save becomes a notice and later saves still work', () async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_fail');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File(p.join(dir.path, 'library.json'));
    final blocker = Directory('${file.path}.tmp')..createSync();
    final state = make(FakeHost({}), store: LibraryStore(file));

    await state.createFolder('First');
    expect(state.notice, contains('Could not save'));

    blocker.deleteSync();
    await state.createFolder('Second');
    final back = await LibraryStore(file).load();
    expect(back.folders.map((f) => f.name), ['First', 'Second']);
  });

  group('library in the download folder', () {
    late Directory dir;
    late File pointer;
    late String a;
    late String b;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('repo_updater_follow');
      pointer = File(p.join(dir.path, 'library-folder.txt'));
      a = p.join(dir.path, 'a');
      b = p.join(dir.path, 'b');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    File libraryIn(String root) => File(p.join(root, LibraryStore.fileName));

    AppState inA({String chosen = ''}) => AppState(
      store: LibraryStore(libraryIn(a), pointer: pointer, chosen: chosen),
      defaultDownloadRoot: a,
      initial: LibraryData(projects: [fixtureProject('mine')]),
      checkerFor: (s) => UpdateChecker(
        hosts: {Host.github: FakeHost({})},
        clock: () => fixedNow,
        window: s.window,
      ),
    );

    test('a new download folder takes the library with it', () async {
      final state = inA();
      await state.finishSetup();
      await state.updateSettings(state.settings.copyWith(downloadFolder: b));
      expect(
        (await LibraryStore(libraryIn(b)).load()).projects.map((x) => x.name),
        ['mine'],
      );
      expect(pointer.readAsStringSync(), b);
    });

    test("using a folder's library replaces this one, untouched", () async {
      await LibraryStore(
        libraryIn(b),
      ).save(LibraryData(projects: fixtureProjects));
      final before = libraryIn(b).readAsStringSync();
      final state = inA();
      await state.finishSetup();

      expect(await state.libraryIn(b), fixtureProjects.length);
      expect(await state.libraryIn(''), isNull, reason: 'its own library');
      await state.useLibraryIn(b);
      expect(state.projects, hasLength(fixtureProjects.length));
      expect(state.settings.downloadFolder, b);
      await state.flush();
      expect(libraryIn(b).readAsStringSync(), before);
      expect(libraryIn(a).existsSync(), isTrue, reason: 'the old one stays');
    });

    test('a library missing at start is never saved over', () async {
      final state = AppState(
        store: LibraryStore(libraryIn(b), pointer: pointer, chosen: b),
        defaultDownloadRoot: a,
        checkerFor: (s) => UpdateChecker(
          hosts: {Host.github: FakeHost({})},
          clock: () => fixedNow,
          window: s.window,
        ),
      );
      await state.load();
      expect(state.firstRun, isFalse);
      expect(state.notice, contains('No library found'));

      // The drive comes back while the app runs.
      await LibraryStore(
        libraryIn(b),
      ).save(LibraryData(projects: fixtureProjects));
      final before = libraryIn(b).readAsStringSync();
      await state.createFolder('New');
      await state.flush();
      expect(libraryIn(b).readAsStringSync(), before);
      expect(await state.libraryIn(b), fixtureProjects.length);
    });
  });

  test('unreadable saved entries are backed up and reported', () async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_skip');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File(p.join(dir.path, 'library.json'))
      ..writeAsStringSync(
        '{"projects":[{"id":"x","host":"github","owner":"o","name":"x"},'
        '{"id":"y","host":"sourcehut","owner":"o","name":"y"}]}',
      );
    final state = make(FakeHost({}), store: LibraryStore(file));
    await state.load();
    expect(state.notice, contains('could not be read'));
    final backup = dir.listSync().whereType<File>().where(
      (f) => f.path.contains('.backup-'),
    );
    expect(backup.single.readAsStringSync(), contains('sourcehut'));
  });

  test('deleting a folder removes the projects only it holds', () async {
    final state = make(
      FakeHost({}),
      initial: LibraryData(folders: fixtureFolders, projects: fixtureProjects),
    );
    await state.deleteFolder('tools');
    expect(state.folders.map((f) => f.id), ['games']);
    expect(state.byId('github:acme/agentdeck'), isNull);
    expect(state.byId('github:acme/emuhub')?.folderIds, ['games']);
  });

  test('removing a project leaves the other one in its folder', () async {
    final dir = Directory.systemTemp.createTempSync('pin_folder');
    addTearDown(() => dir.deleteSync(recursive: true));
    final first = fixtureProject('app', owner: 'one');
    final second = fixtureProject(
      'app',
      owner: 'two',
      downloaded: 'v1',
      release: rel('v1', const Duration(days: 2)),
    );
    final state = make(
      FakeHost({}),
      initial: LibraryData(
        projects: [first, second],
        settings: Settings(downloadFolder: dir.path),
      ),
    );
    final before = state.defaultFolderFor(second);
    final part = File(
      p.join(state.defaultFolderFor(first), 'app-x64-setup.exe.part'),
    )..createSync(recursive: true);
    final withFile = state.byId(first.id)!;
    await state.remove(withFile.id);

    expect(state.folderFor(state.byId(second.id)!), before);
    expect(part.existsSync(), isTrue, reason: 'no release, so not its part');
  });

  test('removing a project drops its half-downloaded files', () async {
    final dir = Directory.systemTemp.createTempSync('parts');
    addTearDown(() => dir.deleteSync(recursive: true));
    final project = fixtureProject(
      'app',
      release: rel('v1', const Duration(days: 2)),
    );
    final state = make(
      FakeHost({}),
      initial: LibraryData(
        projects: [project],
        settings: Settings(downloadFolder: dir.path),
      ),
    );
    final part = File(
      p.join(state.folderFor(project), 'app-x64-setup.exe.part'),
    )..createSync(recursive: true);
    await state.remove(project.id);
    expect(part.existsSync(), isFalse);
  });

  test('new folders get unique ids', () async {
    final state = make(FakeHost({}));
    expect(await state.createFolder('My Tools'), 'my-tools');
    expect(await state.createFolder('My Tools'), 'my-tools-2');
    // A name with no Latin letters still gets a usable id.
    expect(await state.createFolder('Παιχνίδια'), 'folder');
    expect(await state.createFolder('Εργαλεία'), 'folder-2');
  });

  test('every change is saved and survives a restart', () async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_state');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File(p.join(dir.path, 'library.json'));
    final host = FakeHost({
      'pixelforge': repoInfo([rel('v1', const Duration(days: 2))]),
    });

    final first = make(host, store: LibraryStore(file));
    await first.addLinks('acme/pixelforge');
    await first.setAutoDownload('github:acme/pixelforge', true);

    final again = make(host, store: LibraryStore(file));
    await again.load();
    expect(again.byId('github:acme/pixelforge')?.autoDownload, isTrue);
  });

  test('a group link becomes one folder holding all its repos', () async {
    final host = FakeHost(
      {
        'fresh': repoInfo([rel('v1.0.0', const Duration(days: 2))]),
      },
      groups: {
        'acme': [
          'https://github.com/acme/tunebox',
          'https://github.com/acme/fresh',
        ],
      },
    );
    final state = make(
      host,
      initial: LibraryData(projects: [fixtureProject('tunebox')]),
    );

    final report = await state.addLinks('https://github.com/acme');

    expect(report.added, ['fresh']);
    final folder = state.folders.single;
    expect(folder.name, 'acme');
    expect(folder.source, FolderSource.githubList);
    expect(
      state.inFolder(folder.id).map((p) => p.name),
      unorderedEquals(['tunebox', 'fresh']),
      reason: 'a repo already in the library joins the folder too',
    );
    expect(state.projects.where((p) => p.folderIds.isEmpty), isEmpty);

    await state.addLinks('https://github.com/acme');
    expect(state.folders, hasLength(1), reason: 're-import reuses the folder');
    expect(state.inFolder(folder.id), hasLength(2));
  });

  test('group folders survive a save and load', () async {
    final dir = Directory.systemTemp.createTempSync('group');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = LibraryStore(File(p.join(dir.path, 'library.json')));
    final host = FakeHost(
      {
        'fresh': repoInfo([rel('v1.0.0', const Duration(days: 2))]),
      },
      groups: {
        'acme': ['https://github.com/acme/fresh'],
      },
    );
    await make(host, store: store).addLinks('https://github.com/acme');

    final loaded = await store.load();
    expect(loaded.folders.single.source, FolderSource.githubList);
    expect(loaded.projects.single.folderIds, [loaded.folders.single.id]);
  });

  test('a group that cannot be listed or is empty makes no folder', () async {
    final state = make(FakeHost({}, groups: {'empty': []}));
    final report = await state.addLinks(
      'https://github.com/ghost https://github.com/empty',
    );
    expect(report.failed.keys, [
      'https://github.com/ghost',
      'https://github.com/empty',
    ]);
    expect(state.folders, isEmpty);
  });

  test('auto-install settings survive a save, and old files leave it on', () {
    const s = Settings(
      autoInstall: false,
      autoInstallOff: [AutoMethod.nsis, AutoMethod.portable],
    );
    final back = Settings.fromJson(s.toJson());
    expect(back.autoInstall, isFalse);
    expect(back.autoInstallOff, [AutoMethod.nsis, AutoMethod.portable]);

    // Saved before these settings existed: every install keeps running.
    final old = Settings.fromJson({'maxDownloads': 2});
    expect(old.autoInstall, isTrue);
    expect(AutoMethod.values.every(old.autoInstalls), isTrue);
    // An unknown name from a newer build is dropped, not a crash.
    expect(
      Settings.fromJson({
        'autoInstallOff': ['msi', 'later'],
      }).autoInstallOff,
      [AutoMethod.msi],
    );
  });

  test('the GitHub source survives a save, and old files default to API', () {
    const s = Settings(githubSource: GitHubSource.cliBackup);
    expect(Settings.fromJson(s.toJson()).githubSource, GitHubSource.cliBackup);
    expect(Settings.fromJson({}).githubSource, GitHubSource.api);
  });

  test('CLI status follows whether a token can be read', () async {
    String? token;
    final state = AppState(
      checkerFor: (_) => throw StateError('not used'),
      readCliToken: () async => token,
    );
    expect(state.cliReady, isNull);
    await state.refreshCliStatus();
    expect(state.cliReady, isFalse);
    token = 'cli-token';
    await state.updateSettings(const Settings(githubSource: GitHubSource.cli));
    expect(state.cliReady, isTrue);
  });

  test(
    'group links differing only in case are the same repos and folder',
    () async {
      final host = FakeHost(
        {},
        groups: {
          'Acme': ['https://github.com/Acme/TuneBox'],
          'acme': ['https://github.com/acme/tunebox'],
        },
      );
      final state = make(
        host,
        initial: LibraryData(projects: [fixtureProject('tunebox')]),
      );
      await state.addLinks('https://github.com/Acme');
      await state.addLinks('https://github.com/acme');
      expect(state.projects, hasLength(1));
      expect(state.folders, hasLength(1));
      expect(state.projects.single.folderIds, [state.folders.single.id]);
    },
  );

  group('syncing an imported folder', () {
    const link = 'https://github.com/acme';
    final one = repoInfo([rel('v1.0.0', const Duration(days: 2))]);

    FakeHost hostWith(List<String> names) => FakeHost(
      {
        for (final n in ['a', 'b', 'c']) n: one,
      },
      groups: {
        'acme': [for (final n in names) 'https://github.com/acme/$n'],
      },
    );

    test('adds what the group gained, and only that', () async {
      final host = hostWith(['a']);
      var current = host;
      final state = AppState(
        checkerFor: (s) => UpdateChecker(
          hosts: {Host.github: current},
          clock: DateTime.now,
          window: s.window,
        ),
      );
      await state.addLinks(link);
      final id = state.folders.single.id;
      expect(await state.syncFolder(id), 'Already up to date');

      current = hostWith(['a', 'b', 'c']);
      expect(await state.syncFolder(id), '2 repos added');
      expect(state.inFolder(id).map((p) => p.name), ['a', 'b', 'c']);
      expect(state.folders, hasLength(1));
    });

    test('one repo reads as singular', () async {
      var current = hostWith(['a']);
      final state = AppState(
        checkerFor: (s) => UpdateChecker(
          hosts: {Host.github: current},
          clock: DateTime.now,
          window: s.window,
        ),
      );
      await state.addLinks(link);
      current = hostWith(['a', 'b']);
      expect(await state.syncFolder(state.folders.single.id), '1 repo added');
    });

    test('a repo already in the library joins instead of doubling', () async {
      var current = hostWith(['a']);
      final state = AppState(
        checkerFor: (s) => UpdateChecker(
          hosts: {Host.github: current},
          clock: DateTime.now,
          window: s.window,
        ),
      );
      await state.addLinks('$link https://github.com/acme/b');
      final id = state.folders.single.id;
      expect(state.inFolder(id), hasLength(1));

      current = hostWith(['a', 'b']);
      expect(await state.syncFolder(id), '1 repo added');
      expect(state.projects, hasLength(2));
      expect(state.inFolder(id), hasLength(2));
    });

    test('a repo gone from the group stays in the folder', () async {
      var current = hostWith(['a', 'b']);
      final state = AppState(
        checkerFor: (s) => UpdateChecker(
          hosts: {Host.github: current},
          clock: DateTime.now,
          window: s.window,
        ),
      );
      await state.addLinks(link);
      current = hostWith(['a']);
      final id = state.folders.single.id;
      expect(await state.syncFolder(id), 'Already up to date');
      expect(state.inFolder(id), hasLength(2));
    });

    test('a repo taken out stays out, until it is put back', () async {
      final state = make(hostWith(['a', 'b']));
      await state.addLinks(link);
      final id = state.folders.single.id;
      final b = state.inFolder(id).last.id;

      await state.setInFolder(b, id, false);
      expect(await state.syncFolder(id), 'Already up to date');
      expect(state.inFolder(id), hasLength(1));

      await state.setInFolder(b, id, true);
      expect(state.folderById(id)?.removed, isEmpty);
    });

    test(
      'a repo taken out stays out when the host spells it differently',
      () async {
        final host = FakeHost(
          {'a': one},
          groups: {
            'acme': ['https://github.com/Acme/A'],
          },
        );
        final state = make(host);
        await state.addLinks('https://github.com/acme/a');
        await state.addLinks(link);
        final id = state.folders.single.id;
        await state.setInFolder(state.projects.single.id, id, false);

        expect(await state.syncFolder(id), 'Already up to date');
        expect(state.inFolder(id), isEmpty);
      },
    );

    test('a group that emptied is up to date, not an error', () async {
      var current = hostWith(['a']);
      final state = AppState(
        checkerFor: (s) => UpdateChecker(
          hosts: {Host.github: current},
          clock: DateTime.now,
          window: s.window,
        ),
      );
      await state.addLinks(link);
      current = hostWith([]);
      final id = state.folders.single.id;
      expect(await state.syncFolder(id), 'Already up to date');
      expect(state.inFolder(id), hasLength(1));
    });

    test('another group with the same name leaves the link alone', () async {
      const other = 'https://github.com/other';
      final state = make(
        FakeHost(
          {'a': one},
          groups: {
            'acme': ['https://github.com/acme/a'],
          },
          groupName: 'Tools',
        ),
        initial: const LibraryData(
          folders: [
            Folder(
              id: 'f',
              name: 'Tools',
              source: FolderSource.githubList,
              linkedRef: other,
            ),
          ],
        ),
      );
      await state.addLinks(link);
      expect(state.folderById('f')?.linkedRef, other);
    });

    test('a repo removed from the library is not brought back', () async {
      final state = make(hostWith(['a', 'b']));
      await state.addLinks(link);
      final id = state.folders.single.id;
      await state.remove(state.inFolder(id).last.id);

      expect(await state.syncFolder(id), 'Already up to date');
      expect(state.projects, hasLength(1));
    });

    test('adding a removed repo back into its folder forgets it was taken '
        'out', () async {
      final state = make(hostWith(['a', 'b']));
      await state.addLinks(link);
      final id = state.folders.single.id;
      await state.remove(state.inFolder(id).last.id);

      await state.addLinks('https://github.com/acme/b', folderId: id);
      expect(state.folderById(id)?.removed, isEmpty);
      expect(state.inFolder(id), hasLength(2));
    });

    test('a group it can not read changes nothing and says why', () async {
      var current = hostWith(['a']);
      final state = AppState(
        checkerFor: (s) => UpdateChecker(
          hosts: {Host.github: current},
          clock: DateTime.now,
          window: s.window,
        ),
      );
      await state.addLinks(link);
      current = FakeHost({});
      final result = await state.syncFolder(state.folders.single.id);
      expect(result, startsWith("Couldn't sync"));
      expect(state.projects, hasLength(1));
    });

    test('a folder from before links were kept explains itself', () async {
      final state = make(
        hostWith(['a']),
        initial: const LibraryData(
          folders: [
            Folder(id: 'old', name: 'acme', source: FolderSource.githubList),
          ],
        ),
      );
      expect(await state.syncFolder('old'), contains('Add the group'));

      await state.addLinks(link);
      expect(state.folderById('old')?.linkedRef, link);
      expect(await state.syncFolder('old'), 'Already up to date');
    });

    test('the link and the taken-out repos survive a restart', () {
      const folder = Folder(
        id: 'f',
        name: 'n',
        source: FolderSource.gitlabGroup,
        linkedRef: link,
        removed: ['x'],
      );
      final back = Folder.fromJson(folder.toJson());
      expect(back.linkedRef, link);
      expect(back.removed, ['x']);
    });

    test('a saved folder from an older version still loads', () {
      final old = Folder.fromJson({'id': 'f', 'name': 'n', 'source': 'local'});
      expect(old.linkedRef, isNull);
      expect(old.removed, isEmpty);
    });
  });

  test('a star list link makes a folder with the list name', () async {
    final host = FakeHost(
      {
        'fresh': repoInfo([rel('v1.0.0', const Duration(days: 2))]),
      },
      groups: {
        'acme': ['https://github.com/someone/fresh'],
      },
      groupName: 'Emu Android',
    );
    final state = make(host);
    await state.addLinks('https://github.com/stars/acme/lists/emu-android');
    expect(state.folders.single.name, 'Emu Android');
    expect(state.inFolder(state.folders.single.id).single.name, 'fresh');
  });

  group('downloads', () {
    Project named(String owner, String name, {String folder = ''}) => Project(
      id: 'github:$owner/$name',
      host: Host.github,
      owner: owner,
      name: name,
      stars: 0,
      state: ProjectState.updateAvailable,
      downloadFolder: folder,
      latestRelease: rel('v2', Duration.zero),
    );

    AppState withRoot(List<Project> projects, DownloadService downloads) =>
        AppState(
          checkerFor: (_) => throw UnimplementedError(),
          defaultDownloadRoot: 'root',
          downloads: downloads,
          initial: LibraryData(projects: projects),
        );

    test('folders use the name, and the owner only on a clash', () {
      final first = named('alice', 'tool');
      final clash = named('bob', 'Tool');
      final other = named('carol', 'other');
      final state = withRoot([first, clash, other], DownloadService());

      expect(state.folderFor(first), p.join('root', 'tool'));
      expect(state.folderFor(clash), p.join('root', 'bob-Tool'));
      expect(state.folderFor(other), p.join('root', 'other'));
    });

    test(
      'a project folder beats the global one, which beats the default',
      () async {
        final own = named('a', 'own', folder: 'mine');
        final plain = named('a', 'plain');
        final state = withRoot([own, plain], DownloadService());
        await state.updateSettings(
          state.settings.copyWith(downloadFolder: 'global'),
        );

        expect(state.folderFor(own), 'mine');
        expect(state.folderFor(plain), p.join('global', 'plain'));
      },
    );

    group('grouped by library folder', () {
      Future<(AppState, Project, Project)> grouped() async {
        final state = withRoot([named('a', 'tool')], DownloadService());
        final emu = await state.createFolder('emu/android');
        final other = await state.createFolder('other');
        await state.updateSettings(
          state.settings.copyWith(groupByFolder: true),
        );
        final inOne = named('a', 'tool').copyWith(folderIds: [emu]);
        final inTwo = named('a', 'tool').copyWith(folderIds: [other, emu]);
        return (state, inOne, inTwo);
      }

      test('a repo in a folder saves under its safe name', () async {
        final (state, inOne, _) = await grouped();
        expect(state.folderFor(inOne), p.join('root', 'emu_android', 'tool'));
      });

      test('a repo in several folders uses the first', () async {
        final (state, _, inTwo) = await grouped();
        expect(state.folderFor(inTwo), p.join('root', 'other', 'tool'));
      });

      test('a repo in no folder stays at the root', () async {
        final (state, _, _) = await grouped();
        expect(state.folderFor(named('a', 'tool')), p.join('root', 'tool'));
      });

      test('a per-project folder still wins', () async {
        final (state, inOne, _) = await grouped();
        final own = inOne.copyWith(downloadFolder: 'mine');
        expect(state.folderFor(own), 'mine');
      });

      test('a name clash still adds the owner', () async {
        final (state, inOne, _) = await grouped();
        final clash = named('b', 'Tool').copyWith(folderIds: inOne.folderIds);
        expect(state.folderFor(clash), p.join('root', 'emu_android', 'b-Tool'));
      });

      test('off, folders are ignored', () async {
        final (state, inOne, _) = await grouped();
        await state.updateSettings(
          state.settings.copyWith(groupByFolder: false),
        );
        expect(state.folderFor(inOne), p.join('root', 'tool'));
      });

      test('turning it on moves saved files', () async {
        final root = await Directory.systemTemp.createTemp('ru-move');
        addTearDown(() => root.delete(recursive: true));
        final old = p.join(root.path, 'tool');
        final file = File(p.join(old, 'tool.exe'));
        await file.create(recursive: true);
        await file.writeAsString('v2');
        final project = named(
          'a',
          'tool',
        ).copyWith(downloadedFile: file.path, downloadedTag: 'v2');
        final state = AppState(
          checkerFor: (_) => throw UnimplementedError(),
          defaultDownloadRoot: root.path,
          downloads: DownloadService(),
          initial: LibraryData(projects: [project]),
        );
        final emu = await state.createFolder('emu');
        await state.setInFolder(project.id, emu, true);
        expect(state.misplaced, isEmpty);

        await state.updateSettings(
          state.settings.copyWith(groupByFolder: true),
        );
        expect(state.misplaced, hasLength(1));
        expect(await state.moveDownloads(), (held: 0, blocked: 0));

        final to = p.join(root.path, 'emu', 'tool');
        expect(state.byId(project.id)!.downloadedFile, p.join(to, 'tool.exe'));
        expect(await File(p.join(to, 'tool.exe')).readAsString(), 'v2');
        expect(Directory(old).existsSync(), isFalse);
        expect(state.misplaced, isEmpty);

        // Back to the root: the emptied library folder goes, one still
        // holding the user's own file stays.
        await state.createFolder('kept');
        final mine = File(p.join(root.path, 'kept', 'mine.txt'));
        await mine.create(recursive: true);
        await state.updateSettings(
          state.settings.copyWith(groupByFolder: false),
        );
        expect(await state.moveDownloads(), (held: 0, blocked: 0));
        expect(
          state.byId(project.id)!.downloadedFile,
          p.join(root.path, 'tool', 'tool.exe'),
        );
        expect(Directory(p.join(root.path, 'emu')).existsSync(), isFalse);
        expect(mine.existsSync(), isTrue);
      });

      group('a portable app', () {
        late Directory root;
        late Directory app;
        late File link;
        late AppState state;
        late String emu;
        final repointed = <String, String>{};
        var failRepoint = false;
        var running = false;
        final project = named('a', 'tool');

        setUp(() async {
          root = await Directory.systemTemp.createTemp('ru-app-move');
          app = Directory(p.join(root.path, 'tool', 'app'))
            ..createSync(recursive: true);
          File(p.join(app.path, 'bin', 'tool.exe'))
            ..createSync(recursive: true)
            ..writeAsStringSync('x');
          Directory(
            p.join(root.path, 'tool', 'repo-updater-backups', 'v1'),
          ).createSync(recursive: true);
          link = File(p.join(root.path, 'Desktop', 'Tool.lnk'))
            ..createSync(recursive: true)
            ..writeAsStringSync('l');
          repointed.clear();
          failRepoint = false;
          running = false;
          state = AppState(
            checkerFor: (_) => throw UnimplementedError(),
            defaultDownloadRoot: root.path,
            downloads: DownloadService(),
            installs: InstallService(
              os: 'windows',
              run: (exe, args, {environment}) async {
                final link = environment?['RU_LINK'];
                if (link == null) {
                  // The running-programs query.
                  final exe = p.join(app.path, 'bin', 'tool.exe');
                  return ProcessResult(0, 0, running ? exe : '', '');
                }
                if (failRepoint) throw const ProcessException('ps', []);
                repointed[link] = environment!['RU_TARGET']!;
                // As the shell: saving into a folder that has gone fails.
                if (File(link).parent.existsSync()) {
                  File(link).writeAsStringSync('l');
                }
                return ProcessResult(0, 0, '', '');
              },
            ),
            initial: LibraryData(
              projects: [
                project.copyWith(
                  app: InstalledApp(
                    kind: AppKind.portable,
                    version: 'v1',
                    folder: app.path,
                    executable: p.join(app.path, 'bin', 'tool.exe'),
                    shortcuts: [link.path],
                  ),
                ),
              ],
            ),
          );
          emu = await state.createFolder('emu');
          await state.setInFolder(project.id, emu, true);
        });
        tearDown(() => root.delete(recursive: true));

        test('moves with its backups and shortcuts', () async {
          await state.updateSettings(
            state.settings.copyWith(groupByFolder: true),
          );
          expect(state.misplaced, hasLength(1));
          expect(await state.moveDownloads(), (held: 0, blocked: 0));

          final to = p.join(root.path, 'emu', 'tool');
          final moved = state.byId(project.id)!.app!;
          expect(moved.folder, p.join(to, 'app'));
          expect(moved.executable, p.join(to, 'app', 'bin', 'tool.exe'));
          expect(File(moved.executable!).existsSync(), isTrue);
          expect(
            Directory(p.join(to, 'repo-updater-backups', 'v1')).existsSync(),
            isTrue,
          );
          expect(repointed, {link.path: moved.executable});
          expect(moved.shortcuts, [link.path]);
          expect(Directory(p.join(root.path, 'tool')).existsSync(), isFalse);
          expect(state.misplaced, isEmpty);
        });

        test(
          'a shortcut moved or deleted is made again in its place',
          () async {
            link.deleteSync();
            await state.updateSettings(
              state.settings.copyWith(groupByFolder: true),
            );
            await state.moveDownloads();
            final moved = state.byId(project.id)!.app!;
            expect(repointed, {link.path: moved.executable});
            expect(moved.shortcuts, [link.path]);
            expect(link.existsSync(), isTrue);
          },
        );

        test('one whose folder has gone is not made again', () async {
          link.parent.deleteSync(recursive: true);
          await state.updateSettings(
            state.settings.copyWith(groupByFolder: true),
          );
          await state.moveDownloads();
          expect(state.byId(project.id)!.app!.shortcuts, isEmpty);
          expect(link.parent.existsSync(), isFalse);
        });

        test('an older copy in its new place keeps it where it is', () async {
          final stale = Directory(p.join(root.path, 'emu', 'tool', 'app'))
            ..createSync(recursive: true);
          await state.updateSettings(
            state.settings.copyWith(groupByFolder: true),
          );
          expect(await state.moveDownloads(), (held: 0, blocked: 1));
          expect(state.byId(project.id)!.app!.folder, app.path);
          expect(app.existsSync(), isTrue);
          expect(stale.listSync(), isEmpty);
          expect(repointed, isEmpty);
        });

        test(
          'a shortcut that fails to update still records the move',
          () async {
            failRepoint = true;
            await state.updateSettings(
              state.settings.copyWith(groupByFolder: true),
            );
            expect(await state.moveDownloads(), (held: 0, blocked: 0));
            final moved = state.byId(project.id)!.app!;
            expect(moved.folder, p.join(root.path, 'emu', 'tool', 'app'));
            expect(File(moved.executable!).existsSync(), isTrue);
            expect(state.misplaced, isEmpty);
          },
        );

        test('one that is running stays', () async {
          running = true;
          await state.updateSettings(
            state.settings.copyWith(groupByFolder: true),
          );
          expect(await state.moveDownloads(), (held: 1, blocked: 0));
          expect(state.byId(project.id)!.app!.folder, app.path);
          expect(app.existsSync(), isTrue);
        });

        test('one in a folder the user chose stays', () async {
          await state.setDownloadFolder(project.id, p.join(root.path, 'mine'));
          await state.updateSettings(
            state.settings.copyWith(groupByFolder: true),
          );
          expect(state.misplaced, isEmpty);
        });
      });

      test('the choice survives a restart', () {
        const on = Settings(groupByFolder: true);
        expect(Settings.fromJson(on.toJson()).groupByFolder, isTrue);
      });
    });

    group('unticking a platform', () {
      late Directory root;
      late File zip;
      late File apk;
      late AppState state;
      const id = 'github:a/tool';

      setUp(() async {
        root = await Directory.systemTemp.createTemp('ru-drop');
        zip = File(p.join(root.path, 'tool.zip'))..writeAsStringSync('w');
        apk = File(p.join(root.path, 'tool.apk'))..writeAsStringSync('a');
        state = AppState(
          checkerFor: (_) => throw UnimplementedError(),
          defaultDownloadRoot: root.path,
          downloads: DownloadService(),
          // Stands in for the Recycle Bin: whatever it is handed goes.
          installs: InstallService(
            os: 'windows',
            run: (exe, args, {environment}) async {
              for (final f in environment!['RU_PATHS']!.split('\n')) {
                File(f).deleteSync();
              }
              return ProcessResult(0, 0, '', '');
            },
          ),
          initial: LibraryData(
            projects: [
              Project(
                id: id,
                host: Host.github,
                owner: 'a',
                name: 'tool',
                stars: 0,
                state: ProjectState.upToDate,
                platforms: const ['windows', 'android'],
                downloadedFile: zip.path,
                downloadedTag: 'v1',
                extraFiles: {'android': ExtraFile(apk.path, 'v1')},
              ),
            ],
          ),
        );
      });
      tearDown(() => root.delete(recursive: true));

      test('removing a project keeps a file another one tracks', () async {
        final other = Project(
          id: 'github:b/tool',
          host: Host.github,
          owner: 'b',
          name: 'tool',
          stars: 0,
          state: ProjectState.upToDate,
          downloadedFile: zip.path,
          downloadedTag: 'v1',
        );
        final shared = AppState(
          checkerFor: (_) => throw UnimplementedError(),
          defaultDownloadRoot: root.path,
          downloads: DownloadService(),
          initial: LibraryData(projects: [state.byId(id)!, other]),
        );
        await shared.remove(id, deleteFiles: true);
        expect(zip.existsSync(), isTrue);
        expect(apk.existsSync(), isFalse);
      });

      test('names the files it would stop tracking', () {
        final p = state.byId(id)!;
        expect(state.droppedFiles(p, ['windows']), [apk.path]);
        expect(state.droppedFiles(p, ['android']), [zip.path]);
        expect(state.droppedFiles(p, ['windows', 'android']), isEmpty);
      });

      test('leaves the file on disk unless asked', () async {
        await state.setProjectPlatforms(id, ['windows']);
        expect(state.byId(id)!.extraFiles, isEmpty);
        expect(apk.existsSync(), isTrue);
      });

      test('deletes only the dropped file when asked', () async {
        expect(
          await state.setProjectPlatforms(id, ['windows'], deleteDropped: true),
          isEmpty,
        );
        expect(apk.existsSync(), isFalse);
        expect(zip.existsSync(), isTrue);
        expect(state.byId(id)!.downloadedFile, zip.path);
      });

      test('Clean up offers what nothing tracks and deletes it', () async {
        final old = File(p.join(root.path, 'old', 'tool-0.zip'))
          ..createSync(recursive: true)
          ..writeAsStringSync('old');
        final found = await state.leftovers();
        expect(found.map((l) => l.path), [old.path]);

        // A tracked file slipped into the list is refused, and said so.
        expect(await state.deleteLeftovers([old.path, zip.path]), [zip.path]);
        expect(old.existsSync(), isFalse);
        expect(Directory(p.join(root.path, 'old')).existsSync(), isFalse);
        expect(zip.existsSync(), isTrue);
      });

      test('the default list drops files only for projects on it', () async {
        await state.setPlatforms(['windows', 'android']);
        await state.setProjectPlatforms(id, null);
        expect(state.droppedByDefault(['windows']), [apk.path]);

        await state.setPlatforms(['windows'], deleteDropped: true);
        expect(apk.existsSync(), isFalse);
        expect(zip.existsSync(), isTrue);
      });
    });

    test('a portable app keeps updating where it was unpacked', () async {
      final old = p.join('root', 'tool');
      final installed = named('a', 'tool').copyWith(
        app: InstalledApp(
          kind: AppKind.portable,
          version: 'v1',
          folder: p.join(old, 'app'),
        ),
      );
      final state = withRoot([installed], DownloadService());
      await state.updateSettings(
        state.settings.copyWith(downloadFolder: 'moved'),
      );

      expect(state.folderFor(installed), p.join('moved', 'tool'));
      expect(state.installFolderFor(installed), old);
    });

    test(
      'a portable app that has gone reinstalls in the download folder',
      () async {
        final gone = named('a', 'tool').copyWith(
          app: const InstalledApp(
            kind: AppKind.portable,
            version: 'v1',
            folder: 'no-such-drive/tool/app',
          ),
        );
        final state = make(
          FakeHost({
            'tool': repoInfo([rel('v2', const Duration(days: 2))]),
          }),
          initial: LibraryData(projects: [gone]),
        );
        await state.checkAll();

        expect(state.appMissing(gone.id), isTrue);
        expect(state.installFolderFor(gone), state.folderFor(gone));
      },
    );

    test('Open folder goes to the file, not where the next one would go', () {
      final kept = p.join('old', 'tool', 'x.zip');
      final saved = named('a', 'tool').copyWith(downloadedFile: kept);
      final empty = named('a', 'other');
      final state = withRoot([saved, empty], DownloadService());

      expect(state.openFolderFor(saved), p.dirname(kept));
      expect(state.openFolderFor(empty), state.folderFor(empty));
    });

    test('an installer app and a new install use the download folder', () {
      final fresh = named('a', 'tool');
      final installer = named('a', 'other').copyWith(
        app: const InstalledApp(
          kind: AppKind.installer,
          version: 'v1',
          folder: 'C:/Program Files/Other',
        ),
      );
      final state = withRoot([fresh, installer], DownloadService());

      expect(state.installFolderFor(fresh), state.folderFor(fresh));
      expect(state.installFolderFor(installer), state.folderFor(installer));
    });

    test(
      'a finished latest release is recorded and clears the update',
      () async {
        final dir = Directory.systemTemp.createTempSync('app_state_download');
        addTearDown(() => dir.deleteSync(recursive: true));
        final project = named('a', 'app', folder: dir.path);
        final state = withRoot(
          [project],
          DownloadService(
            newClient: () =>
                MockClient((_) async => http.Response('data', 200)),
          ),
        );

        state.download(
          project,
          project.latestRelease!,
          const Asset(fileName: 'app.exe', sizeBytes: 4, url: 'https://dl/app'),
        );
        await until(() => state.downloads.of(project.id) == null);

        final saved = state.byId(project.id)!;
        expect(saved.downloadedFile, p.join(dir.path, 'app.exe'));
        expect(saved.downloadedTag, 'v2');
        expect(saved.seenVersion, 'v2');
        expect(saved.state, ProjectState.upToDate);
      },
    );

    test(
      'an older release is recorded but leaves the update waiting',
      () async {
        final dir = Directory.systemTemp.createTempSync('app_state_download');
        addTearDown(() => dir.deleteSync(recursive: true));
        final project = named('a', 'app', folder: dir.path);
        final state = withRoot(
          [project],
          DownloadService(
            newClient: () =>
                MockClient((_) async => http.Response('data', 200)),
          ),
        );

        state.download(
          project,
          rel('v1', const Duration(days: 9)),
          const Asset(fileName: 'app.exe', sizeBytes: 4, url: 'https://dl/app'),
        );
        await until(() => state.downloads.of(project.id) == null);

        final saved = state.byId(project.id)!;
        expect(saved.downloadedTag, 'v1');
        expect(saved.state, ProjectState.updateAvailable);
      },
    );

    test('what was downloaded survives a save, and a check', () {
      final project = named(
        'a',
        'app',
        folder: 'mine',
      ).copyWith(downloadedFile: 'file', downloadedTag: 'v1');

      final loaded = Project.fromJson(project.toJson());
      final checked = loaded.refreshed(
        stars: 1,
        description: null,
        topics: const [],
        isArchived: false,
        state: ProjectState.upToDate,
        latestRelease: null,
        seenVersion: null,
        releaseDates: const {},
      );

      for (final x in [loaded, checked]) {
        expect(x.downloadFolder, 'mine');
        expect(x.downloadedFile, 'file');
        expect(x.downloadedTag, 'v1');
      }
    });

    test('download settings survive a save', () {
      const settings = Settings(downloadFolder: 'x', maxDownloads: 5);

      expect(Settings.fromJson(settings.toJson()).toJson(), settings.toJson());
    });
  });

  test('only a change of GitHub source asks the CLI again', () async {
    var reads = 0;
    final state = AppState(
      checkerFor: (_) => throw UnimplementedError(),
      readCliToken: () async {
        reads++;
        return null;
      },
    );
    await state.updateSettings(state.settings.copyWith(gridView: true));
    expect(reads, 0);
    await state.updateSettings(
      state.settings.copyWith(githubSource: GitHubSource.cli),
    );
    expect(reads, 1);
  });

  test('the setup wizard is due until the library is first saved', () async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_first');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File(p.join(dir.path, 'library.json'));
    final state = make(FakeHost({}), store: LibraryStore(file));
    await state.load();
    expect(state.firstRun, isTrue);

    await state.finishSetup();
    expect(state.firstRun, isFalse);
    final again = make(FakeHost({}), store: LibraryStore(file));
    await again.load();
    expect(again.firstRun, isFalse);
  });

  test('the GitHub CLI token signs in, or says why not', () async {
    var cli = <String?>[null];
    final state = AppState(
      readCliToken: () async => cli.first,
      checkToken: (_, token) async => (login: 'me', error: null),
      checkerFor: (_) => throw UnimplementedError(),
    );
    expect(await state.connectCli(), contains('not signed in'));
    expect(state.accounts.of(Host.github), isNull);

    cli = ['t'];
    expect(await state.connectCli(), isNull);
    expect(state.accounts.of(Host.github)?.login, 'me');
  });

  group('deleting downloads', () {
    late Directory root;
    late String folder;
    late File main;
    late File mine;
    late AppState state;
    late Project project;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('ru-delete');
      folder = p.join(root.path, 'tool');
      main = File(p.join(folder, 'tool.exe'));
      mine = File(p.join(folder, 'notes.txt'));
      await main.create(recursive: true);
      await main.writeAsString('v2');
      project = fixtureProject(
        'tool',
      ).copyWith(downloadedFile: main.path, downloadedTag: 'v2');
      state = AppState(
        checkerFor: (_) => throw UnimplementedError(),
        defaultDownloadRoot: root.path,
        downloads: DownloadService(),
        initial: LibraryData(projects: [project]),
      );
    });
    tearDown(() => root.delete(recursive: true));

    group('its app', () {
      late Directory app;
      late Directory backups;
      late File link;
      late AppState withApp;

      setUp(() {
        app = Directory(p.join(folder, 'app'))..createSync();
        File(p.join(app.path, 'tool.exe')).writeAsStringSync('x');
        backups = Directory(p.join(folder, 'repo-updater-backups'))
          ..createSync();
        link = File(p.join(root.path, 'Tool.lnk'))..writeAsStringSync('l');
        withApp = AppState(
          checkerFor: (_) => throw UnimplementedError(),
          defaultDownloadRoot: root.path,
          downloads: DownloadService(),
          installs: InstallService(
            os: 'windows',
            run: (exe, args, {environment}) async {
              for (final f in environment!['RU_PATHS']!.split('\n')) {
                if (FileSystemEntity.isDirectorySync(f)) {
                  Directory(f).deleteSync(recursive: true);
                } else if (File(f).existsSync()) {
                  File(f).deleteSync();
                }
              }
              return ProcessResult(0, 0, '', '');
            },
          ),
          initial: LibraryData(
            projects: [
              project.copyWith(
                app: InstalledApp(
                  kind: AppKind.portable,
                  version: 'v2',
                  folder: app.path,
                  shortcuts: [link.path],
                ),
              ),
            ],
          ),
        );
      });

      test('stays unless asked', () async {
        await withApp.remove(project.id, deleteFiles: true);
        expect(app.existsSync(), isTrue);
        expect(link.existsSync(), isTrue);
      });

      test('goes with its backups, shortcuts and emptied folder', () async {
        expect(withApp.ownApp(withApp.byId(project.id)!), app.path);
        expect(
          await withApp.remove(project.id, deleteFiles: true, deleteApp: true),
          isEmpty,
        );
        expect(app.existsSync(), isFalse);
        expect(backups.existsSync(), isFalse);
        expect(link.existsSync(), isFalse);
        expect(Directory(folder).existsSync(), isFalse);
      });

      test('one outside the download folder is never touched', () {
        final elsewhere = project.copyWith(
          app: const InstalledApp(
            kind: AppKind.portable,
            version: 'v2',
            folder: r'C:\Games\tool\app',
          ),
        );
        expect(withApp.ownApp(elsewhere), isNull);
      });
    });

    test('removing keeps files unless asked to delete them', () async {
      await state.remove(project.id);
      expect(main.existsSync(), isTrue);
    });

    test('removing with files deletes them and their emptied folder', () async {
      expect(state.hasFiles(project), isTrue);
      await state.remove(project.id, deleteFiles: true);
      expect(state.projects, isEmpty);
      expect(Directory(folder).existsSync(), isFalse);
    });

    test("the user's own files in that folder stay", () async {
      await mine.writeAsString('mine');
      await state.remove(project.id, deleteFiles: true);
      expect(main.existsSync(), isFalse);
      expect(mine.existsSync(), isTrue);
    });

    test("the user's own folder stays even when emptied", () async {
      final custom = AppState(
        checkerFor: (_) => throw UnimplementedError(),
        defaultDownloadRoot: root.path,
        downloads: DownloadService(),
        initial: LibraryData(
          projects: [project.copyWith(downloadFolder: folder)],
        ),
      );
      await custom.remove(project.id, deleteFiles: true);
      expect(main.existsSync(), isFalse);
      expect(Directory(folder).existsSync(), isTrue);
    });
  });

  group('adding a removed project again', () {
    late Directory root;
    late Directory app;
    late LibraryStore store;
    final project = fixtureProject('tool');

    AppState open(LibraryData initial) => AppState(
      store: store,
      initial: initial,
      defaultDownloadRoot: root.path,
      downloads: DownloadService(),
      checkerFor: (s) => UpdateChecker(
        hosts: {
          Host.github: FakeHost({
            'tool': repoInfo([
              rel('v3', const Duration(days: 10)),
              rel('v2', const Duration(days: 40)),
            ]),
          }),
        },
        clock: () => fixedNow,
        window: s.window,
      ),
    );

    setUp(() async {
      root = await Directory.systemTemp.createTemp('ru-readd');
      app = Directory(p.join(root.path, 'tool', 'app'))
        ..createSync(recursive: true);
      File(p.join(app.path, 'tool.exe')).writeAsStringSync('x');
      store = LibraryStore(File(p.join(root.path, LibraryStore.fileName)));
      final state = open(
        LibraryData(
          projects: [
            project.copyWith(
              app: InstalledApp(
                kind: AppKind.portable,
                version: 'v2',
                folder: app.path,
                executable: p.join(app.path, 'tool.exe'),
                shortcuts: [p.join(root.path, 'Tool.lnk')],
              ),
            ),
          ],
        ),
      );
      await state.remove(project.id);
      await store.flush();
    });
    tearDown(() => root.delete(recursive: true));

    test('picks up the app it left behind, after a restart too', () async {
      final state = open(await store.load());
      await state.addLinks('github.com/acme/tool');
      final back = state.byId(project.id)!;
      expect(back.app?.folder, app.path);
      expect(back.app?.executable, p.join(app.path, 'tool.exe'));
      expect(back.app?.shortcuts, [p.join(root.path, 'Tool.lnk')]);
      // Checked as the app it has, so the newer release is an update.
      expect(back.installedVersion, 'v2');
      expect(back.state, ProjectState.updateAvailable);
    });

    test('never takes a folder another project has taken since', () async {
      final other = fixtureProject('tool', owner: 'other').copyWith(
        app: InstalledApp(
          kind: AppKind.portable,
          version: 'v1',
          folder: app.path,
        ),
      );
      final loaded = await store.load();
      final state = open(
        LibraryData(
          projects: [other],
          keptApps: loaded.keptApps,
          settings: loaded.settings,
        ),
      );
      await state.addLinks('github.com/acme/tool');
      expect(state.byId(project.id)!.app, isNull);
    });

    test('deleting its folder keeps the app too', () async {
      final state = open(await store.load());
      final folder = await state.createFolder('games');
      await state.addLinks('github.com/acme/tool', folderId: folder);
      expect(state.byId(project.id)!.app?.folder, app.path);
      await state.deleteFolder(folder);
      expect(state.byId(project.id), isNull);
      await state.addLinks('github.com/acme/tool');
      expect(state.byId(project.id)!.app?.folder, app.path);
    });

    test('starts fresh when that app has gone', () async {
      app.deleteSync(recursive: true);
      final state = open(await store.load());
      await state.addLinks('github.com/acme/tool');
      expect(state.byId(project.id)!.app, isNull);
    });
  });

  group('checkAppUpdate', () {
    final release = rel('v99.0.0', const Duration(days: 1), [
      'repo-updater-setup.exe',
      'repo-updater-macos.zip',
      'repo-updater-linux-x64.tar.gz',
      'repo-updater-android.apk',
    ]);

    test('a failed ask keeps the last answer', () async {
      FetchResult answer = Fetched(repoInfo([release]));
      final state = AppState(
        checkerFor: (_) => throw UnimplementedError(),
        fetchSelf: () async => answer,
      );
      await state.checkAppUpdate();
      expect(state.appUpdate?.tag, 'v99.0.0');
      answer = const FetchFailed(HostError(HostErrorKind.network, 'offline'));
      await state.checkAppUpdate();
      expect(state.appUpdate?.tag, 'v99.0.0');
      answer = Fetched(repoInfo([]));
      await state.checkAppUpdate();
      expect(state.appUpdate, isNull, reason: 'the release was pulled');
    });

    test('every check round asks again', () async {
      var asked = 0;
      final state = AppState(
        checkerFor: (_) =>
            UpdateChecker(hosts: const {}, clock: () => fixedNow),
        fetchSelf: () async {
          asked++;
          return Fetched(repoInfo([release]));
        },
      );
      await state.checkAll();
      await state.checkAll();
      expect(asked, 2);
      expect(state.appUpdate?.tag, 'v99.0.0');
    });

    test('background runs never ask', () async {
      var asked = false;
      final state = AppState(
        checkerFor: (_) => throw UnimplementedError(),
        background: true,
        fetchSelf: () async {
          asked = true;
          return Fetched(repoInfo([release]));
        },
      );
      await state.checkAppUpdate();
      expect(asked, isFalse);
    });
  });
}
