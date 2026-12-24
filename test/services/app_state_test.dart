import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/paused_download.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/notifications.dart';
import 'package:repo_updater/services/repo_ref.dart';
import 'package:repo_updater/services/settings.dart';

import '../fixtures.dart';

/// Can't copy a library before entries are left out of it.
class _NoCopyStore extends LibraryStore {
  _NoCopyStore(super.file, {super.pointer});

  @override
  Future<LibraryData> keep(File file, LibraryData found) async => found;
}

class _BrokenStore extends LibraryStore {
  _BrokenStore(super.file, {super.pointer, super.chosen});

  @override
  Future<LibraryData> peek(File file) async => throw StateError('boom');
}

class _FullStore extends LibraryStore {
  _FullStore() : super(File('library.json'));

  @override
  Future<bool> save(LibraryData data) async => throw const FileSystemException(
    'write failed',
    'library.json',
    OSError('No space left on device', 28),
  );
}

/// Holds every save until [open] completes.
class _GatedStore extends LibraryStore {
  _GatedStore(this.open) : super(File('unused'));

  final Future<void> open;

  @override
  Future<bool> save(LibraryData data) => open.then((_) => true);
}

void main() {
  test('a release has a file when any chosen platform has one', () {
    final state = stateWith(
      data: const LibraryData(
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
    final state = stateWith(host: host);
    final report = await state.addLinks(names.map((n) => 'me/$n').join('\n'));
    expect(host.peak, 12);
    expect(report.added, names);
    expect([for (final p in state.projects) p.name], names);
  });

  test('links before a group link are added before its repos', () async {
    final info = repoInfo([]);
    final state = stateWith(
      host: FakeHost(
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
      final state = stateWith(hosts: () => {Host.forgejo: ForgejoApi(client)});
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
      expect(
        report.failed['https://down.example.com/a/b'],
        startsWith("Couldn't reach the host."),
      );
    },
  );

  test('search keeps projects with any chosen OS, inside the folder', () {
    const age = Duration(days: 1);
    final state = stateWith(
      data: LibraryData(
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
      final state = stateWith(host: host);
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
      final state = stateWith(host: host);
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
    final state = stateWith(host: host);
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
      final state = stateWith(
        host: host,
        data: LibraryData(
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
    final state = stateWith(
      host: host,
      data: LibraryData(projects: [fixtureProject('tunebox', seen: 'v0.9')]),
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

  test('a wait goes on counting down after the check', () async {
    var now = fixedNow;
    final state = stateWith(
      clock: () => now,
      host: FakeHost({
        'tool': repoInfo([
          rel('v2', const Duration(hours: 5)),
          rel('v1', const Duration(days: 9)),
        ]),
      }),
      data: LibraryData(projects: [fixtureProject('tool', seen: 'v0')]),
    );
    await state.checkAll();
    final id = state.projects.single.id;
    expect(state.waitingFor(id)!.note, 'v2 is newer, ready in 19 h');
    now = now.add(const Duration(hours: 9));
    expect(state.waitingFor(id)!.note, 'v2 is newer, ready in 10 h');
    now = now.add(const Duration(days: 1));
    expect(state.waitingFor(id)!.note, 'v2 is newer, ready at next check');
  });

  test('changes made while a check runs are not overwritten by it', () async {
    final gate = Completer<void>();
    final host = SlowHost(gate, {
      'tunebox': repoInfo([rel('v1.0.0', const Duration(days: 3))]),
    });
    final state = stateWith(
      host: host,
      data: LibraryData(projects: [fixtureProject('tunebox', seen: 'v0.9')]),
    );
    final check = state.checkAll();
    final toggle = state.setAutoDownload('github:acme/tunebox', true);
    gate.complete();
    await Future.wait([check, toggle]);
    final p = state.byId('github:acme/tunebox')!;
    expect(p.autoDownload, isTrue, reason: 'the toggle survives the check');
    expect(p.stars, 5, reason: 'fresh host data still lands');
  });

  test('a release found for a project that changed meanwhile counts', () async {
    final gate = Completer<void>();
    final info = repoInfo([
      rel('v1.0.0', const Duration(days: 3)),
      rel('v1.1.0', const Duration(hours: 5)),
    ]);
    final state = stateWith(
      host: SlowHost(gate, {
        for (final n in ['moved', 'off', 'on']) n: info,
      }),
      data: LibraryData(
        projects: [
          fixtureProject('moved', seen: 'v0.9'),
          fixtureProject('off', seen: 'v0.9'),
          fixtureProject('on', seen: 'v0.9').copyWith(checksEnabled: false),
        ],
      ),
    );
    final check = state.checkAll();
    await pumpEventQueue(); // The host has been asked.
    final changes = [
      state.setDownloadFolder('github:acme/moved', 'mine'),
      state.setChecksEnabled('github:acme/off', false),
      state.setChecksEnabled('github:acme/on', true),
    ];
    gate.complete();
    await Future.wait([check, ...changes]);

    final moved = state.byId('github:acme/moved')!;
    expect(moved.downloadFolder, 'mine');
    expect(moved.state, ProjectState.updateAvailable);
    expect(moved.latestRelease?.tag, 'v1.0.0');
    expect(state.waitingFor(moved.id)?.release.tag, 'v1.1.0');
    expect(state.byId('github:acme/off')!.state, ProjectState.paused);
    expect(state.waitingFor('github:acme/off'), isNull);
    expect(
      state.byId('github:acme/on')!.state,
      ProjectState.updateAvailable,
      reason: 'asked again, not left as it was when paused',
    );
  });

  test('a project removed during a check stays removed', () async {
    final gate = Completer<void>();
    final host = SlowHost(gate, {
      'tunebox': repoInfo([rel('v1.0.0', const Duration(days: 3))]),
    });
    final state = stateWith(
      host: host,
      data: LibraryData(projects: [fixtureProject('tunebox', seen: 'v0.9')]),
    );
    final check = state.checkAll();
    await state.remove('github:acme/tunebox');
    gate.complete();
    await check;
    expect(state.projects, isEmpty);
    expect(state.errorFor('github:acme/tunebox'), isNull);
  });

  test('remove ignores the case of the id, like byId', () async {
    final state = stateWith(
      data: LibraryData(projects: [fixtureProject('tunebox')]),
    );
    await state.remove('GitHub:Acme/TuneBox');
    expect(state.projects, isEmpty);
  });

  test('settings missing from the file load as the defaults', () {
    expect(Settings.fromJson({}).toJson(), const Settings().toJson());
  });

  test(
    'a README is kept until a check; one that failed is asked again',
    () async {
      final fail = {
        'tunebox': const HostError(
          HostErrorKind.network,
          'network error: down',
        ),
      };
      final state = stateWith(
        host: FakeHost({}, fail: fail, readmes: {'tunebox': '# Tunebox'}),
        data: LibraryData(projects: [fixtureProject('tunebox')]),
      );
      final p = state.projects.single;
      await expectLater(state.readmeFor(p), throwsA(isA<HostError>()));

      fail.clear();
      expect(await state.readmeFor(p), '# Tunebox');
      expect(state.readmeFor(p), same(state.readmeFor(p)));
    },
  );

  group('a host that is down', () {
    const outage = HostError(HostErrorKind.outage, 'host answered 503');
    late Map<String, HostError> fail;
    late AppState state;

    setUp(() {
      fail = {'one': outage, 'two': outage};
      final info = repoInfo([rel('v1', const Duration(days: 2))]);
      state = stateWith(
        host: FakeHost({'one': info, 'two': info}, fail: fail),
        data: LibraryData(
          projects: [
            fixtureProject('one', state: ProjectState.updateAvailable),
            fixtureProject('two', state: ProjectState.installed),
          ],
        ),
      );
    });

    test('is said once, with every project left as it was', () async {
      await state.checkAll();
      expect(state.projects.map((p) => p.state), [
        ProjectState.updateAvailable,
        ProjectState.installed,
      ]);
      expect(state.notice, contains('no answer from GitHub.'));
      expect(state.lastReport?.checked, 0);

      fail.clear();
      await state.checkAll();
      expect(state.notice, isNull);
    });

    test('is not said when it answered for another project', () async {
      fail.remove('two');
      await state.checkAll();
      expect(state.errorFor('github:acme/one')?.kind, HostErrorKind.outage);
      expect(state.notice, isNull);
    });

    test('stays dismissed until it has answered in between', () async {
      await state.checkAll();
      state.dismissNotice();
      expect(state.notice, isNull);
      await state.checkAll();
      expect(state.notice, isNull);

      fail.clear();
      await state.checkOne('github:acme/one');
      fail.addAll({'one': outage, 'two': outage});
      await state.checkAll();
      expect(state.notice, isNotNull);
    });

    test('is not said for one project checked on its own', () async {
      await state.checkOne('github:acme/one');
      expect(state.errorFor('github:acme/one')?.kind, HostErrorKind.outage);
      expect(state.notice, isNull);
    });

    test('is no news once it answers one project', () async {
      await state.checkAll();
      fail.clear();
      await state.checkOne('github:acme/one');
      expect(state.notice, isNull);
    });

    test('is not said while none of its projects are checked', () async {
      await state.checkAll();
      await state.setChecksEnabled('github:acme/one', false);
      expect(state.notice, isNotNull);
      await state.remove('github:acme/two');
      expect(state.notice, isNull);

      // A round without it leaves nothing to say when it is back.
      await state.checkAll();
      await state.addLinks('https://github.com/acme/two');
      expect(state.notice, isNull);
    });

    test('is no longer said once it answered for a new project', () async {
      await state.checkAll();
      await state.remove('github:acme/two');
      fail.remove('two');
      await state.addLinks('https://github.com/acme/two');
      expect(state.notice, isNull);
    });
  });

  test('hosts are named down together, but not when offline', () async {
    const names = ['one', 'two', 'three', 'four'];
    const servers = ['a.dev', 'b.dev', 'c.dev', null];
    final fail = {
      for (final n in names) n: const HostError(HostErrorKind.network, 'gone'),
    };
    final host = FakeHost({
      'four': repoInfo([rel('v1', const Duration(days: 2))]),
    }, fail: fail);
    final state = stateWith(
      hosts: () => {Host.github: host, Host.forgejo: host},
      data: LibraryData(
        projects: [
          for (final (i, n) in names.indexed)
            if (servers[i] case final server?)
              Project(
                id: 'forgejo:$server/acme/$n',
                host: Host.forgejo,
                server: server,
                owner: 'acme',
                name: n,
                stars: 0,
                state: ProjectState.upToDate,
              )
            else
              fixtureProject(n),
        ],
      ),
    );

    await state.checkAll();
    expect(state.notice, isNull, reason: 'nothing at all was reached');

    fail.remove('four');
    await state.checkAll();
    expect(state.notice, contains('from a.dev, b.dev and c.dev. '));
  });

  test('a check that blows up ends cleanly with a notice', () async {
    final state = stateWith(
      host: ThrowingHost(),
      data: LibraryData(projects: [fixtureProject('tunebox')]),
    );
    await state.checkAll();
    expect(state.checking, isFalse);
    expect(state.notice, startsWith('The check stopped unexpectedly. '));
  });

  test('a save that finds the disk full says so', () async {
    final state = stateWith(store: _FullStore());
    await state.createFolder('First');
    expect(state.notice, contains('Not enough free space'));
    expect(state.notice, isNot(contains('Exception')));
  });

  test('a failed save becomes a notice and later saves still work', () async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_fail');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, 'library.json'));
    final blocker = Directory('${file.path}.tmp')..createSync();
    final state = stateWith(store: LibraryStore(file));

    await state.createFolder('First');
    expect(
      state.notice,
      startsWith('Could not save the library in ${dir.path}. '),
    );
    expect(state.notice, isNot(contains('Exception')));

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
    tearDown(() => deleteWhenFree(dir));

    File libraryIn(String root) => File(p.join(root, LibraryStore.fileName));

    AppState inA({String chosen = ''}) => stateWith(
      store: LibraryStore(libraryIn(a), pointer: pointer, chosen: chosen),
      defaultDownloadRoot: a,
      data: LibraryData(projects: [fixtureProject('mine')]),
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

    test('a move that fails is finished by a later save', () async {
      final state = inA();
      await state.finishSetup();
      final before = libraryIn(a).readAsStringSync();
      // The library can't be written, then only its place can't be noted.
      final blocker = Directory('${libraryIn(b).path}.tmp')
        ..createSync(recursive: true);
      await Future.wait([
        state.updateSettings(state.settings.copyWith(downloadFolder: b)),
        state.createFolder('One'),
      ]);
      expect(state.notice, contains('Could not save'));
      expect(pointer.existsSync(), isFalse);
      expect(libraryIn(a).readAsStringSync(), before);

      blocker.deleteSync();
      final inTheWay = Directory(pointer.path)..createSync();
      await state.createFolder('Two');
      expect(state.notice, contains('could not be remembered'));
      expect(state.notice, isNot(contains('Could not save')));
      inTheWay.deleteSync();

      await state.createFolder('Three');
      expect(pointer.readAsStringSync(), b);
      expect(
        (await LibraryStore(libraryIn(b)).load()).folders.map((f) => f.name),
        ['One', 'Two', 'Three'],
      );
      expect(
        Directory(b).listSync(),
        hasLength(1),
        reason: 'its own library is not backed up as another one',
      );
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

    test('each library keeps its own paused download of a project', () async {
      PausedDownload pausedIn(String root) {
        final file = p.join(root, 'mine', 'a.zip');
        File('$file$partSuffix')
          ..createSync(recursive: true)
          ..writeAsStringSync('12');
        return PausedDownload(
          projectId: fixtureProject('mine').id,
          tag: 'v1',
          asset: const Asset(fileName: 'a.zip', sizeBytes: 4),
          file: file,
        );
      }

      for (final root in [a, b]) {
        await LibraryStore(libraryIn(root)).save(
          LibraryData(
            projects: [fixtureProject('mine')],
            downloads: [pausedIn(root)],
          ),
        );
      }
      final before = libraryIn(a).readAsStringSync();
      final loginItem = <bool>[];
      final state = stateWith(
        store: LibraryStore(libraryIn(a), pointer: pointer),
        defaultDownloadRoot: a,
        setLoginItem: (on) async {
          loginItem.add(on);
          return on;
        },
      );
      await state.load();
      expect(await state.useLibraryIn(b), isTrue);
      expect(loginItem, isEmpty, reason: "a library is not the user's switch");
      await state.createFolder('New');
      final saved = (await LibraryStore(libraryIn(b)).load()).downloads;
      expect(saved.map((d) => d.file), [p.join(b, 'mine', 'a.zip')]);
      expect(libraryIn(a).readAsStringSync(), before);
    });

    test('a library missing at start is never saved over', () async {
      final state = stateWith(
        store: LibraryStore(libraryIn(b), pointer: pointer, chosen: b),
        defaultDownloadRoot: a,
      );
      await state.load();
      expect(state.firstRun, isFalse);
      expect(state.savingHeld, contains('No library was found'));

      // The drive comes back while the app runs.
      await LibraryStore(
        libraryIn(b),
      ).save(LibraryData(projects: fixtureProjects));
      final before = libraryIn(b).readAsStringSync();
      await state.createFolder('New');
      await state.flush();
      expect(libraryIn(b).readAsStringSync(), before);
      expect(await state.libraryIn(b), fixtureProjects.length);
      expect(libraryIn(a).existsSync(), isFalse, reason: 'nor moved');
      expect(state.settings.downloadFolder, b);
      expect(state.savingHeld, isNotNull);

      final c = p.join(dir.path, 'c');
      await state.updateSettings(state.settings.copyWith(downloadFolder: c));
      expect(state.savingHeld, isNull, reason: 'saved there from now on');
      expect(libraryIn(c).existsSync(), isTrue);
    });

    test('looking for a library in a folder changes nothing there', () async {
      final state = inA();
      for (final (content, count) in [
        ('{not json', null),
        ('{"projects":[{"id":"x"}]}', 0),
      ]) {
        final file = libraryIn(b)
          ..createSync(recursive: true)
          ..writeAsStringSync(content);
        expect(await state.libraryIn(b), count);
        expect(Directory(b).listSync().map((f) => f.path), [file.path]);
        expect(file.readAsStringSync(), content);
      }
    });

    test('a save right after a switch keeps what could not be read', () async {
      const content = '{"projects":[{"id":"x"}]}';
      libraryIn(b)
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
      final state = stateWith(
        store: _NoCopyStore(libraryIn(a), pointer: pointer),
        defaultDownloadRoot: a,
      );
      await state.finishSetup();
      late final Future<void> save;
      var asked = false;
      state.addListener(() {
        if (asked) return;
        asked = true;
        save = state.createFolder('Early');
      });
      expect(await state.useLibraryIn(b), isTrue);
      await save;
      await state.flush();
      expect(libraryIn(b).readAsStringSync(), content);
    });

    test('a switch that cannot be remembered is told plainly', () async {
      final state = inA();
      await state.finishSetup();
      await LibraryStore(libraryIn(b)).save(fullLibrary);
      final inTheWay = Directory(pointer.path)..createSync();
      expect(await state.useLibraryIn(b), isTrue);
      expect(state.notice, contains('could not be remembered'));
      expect(state.notice, isNot(contains('Exception')));

      inTheWay.deleteSync();
      await state.createFolder('Next');
      expect(pointer.readAsStringSync(), b);
    });

    test('a library that cannot be opened is not switched to', () async {
      final state = inA();
      await state.finishSetup();
      final file = libraryIn(b)
        ..createSync(recursive: true)
        ..writeAsStringSync('{not json');
      expect(await state.useLibraryIn(b), isFalse);
      expect(state.projects.map((x) => x.name), ['mine']);
      expect(state.settings.downloadFolder, '');
      expect(state.notice, contains('damaged'));
      expect(state.notice, contains('Your current library stays open.'));
      expect(Directory(b).listSync().single.path, file.path);
      expect(file.readAsStringSync(), '{not json');

      // Gone between the question and the answer.
      file.deleteSync();
      expect(await state.useLibraryIn(b), isFalse);
      expect(state.projects.map((x) => x.name), ['mine']);
      expect(state.notice, contains('no longer there'));
    });

    test('one whose drive was off at start is copied and told', () async {
      final state = inA();
      await state.load();
      expect(state.firstRun, isTrue);

      await LibraryStore(libraryIn(a)).save(fullLibrary);
      final before = libraryIn(a).readAsStringSync();
      await state.finishSetup();
      final copy = Directory(a).listSync().whereType<File>().singleWhere(
        (f) => f.path.contains('.backup-'),
      );
      expect(copy.readAsStringSync(), before);
      expect(state.notice, contains(p.basename(copy.path)));
    });

    test('two things to say about a load are both said', () async {
      final legacy = File(p.join(dir.path, LibraryStore.fileName))
        ..writeAsStringSync('{"projects":[{"id":"x"}]}');
      await LibraryStore(libraryIn(b)).save(fullLibrary);
      final state = stateWith(
        store: await LibraryStore.inDownloadFolder(
          pointer: pointer,
          legacy: legacy,
          defaultRoot: b,
        ),
        defaultDownloadRoot: b,
      );
      await state.load();
      expect(state.notice, contains('could not be read'));
      expect(state.notice, contains('A library was already in $b'));
    });
  });

  group('a library that did not load', () {
    late Directory dir;
    late File file;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('repo_updater_unread');
      file = File(p.join(dir.path, LibraryStore.fileName));
    });
    tearDown(() => deleteWhenFree(dir));

    Future<AppState> opened(File file, {bool background = false}) async {
      final state = stateWith(
        store: LibraryStore(file, retryWait: Duration.zero),
        background: background,
      );
      await state.load();
      expect(state.projects, isEmpty);
      expect(state.firstRun, isFalse);
      return state;
    }

    test('because it is in use is never saved over', () async {
      await LibraryStore(file).save(fullLibrary);
      final before = file.readAsStringSync();
      final state = await opened(HeldFile(file.path));
      expect(state.savingHeld, contains(file.path));
      expect(state.savingHeld, contains('Nothing you change is being saved'));

      await state.createFolder('New');
      await state.checkAll();
      expect(file.readAsStringSync(), before);
    });

    test('because it is damaged is kept, and the user hears where', () async {
      file.writeAsStringSync('{not json');
      final state = await opened(file);
      final kept = dir.listSync().single.path;
      expect(state.notice, contains(kept));
      expect(state.savingHeld, isNull);

      await state.createFolder('New');
      expect(File(kept).readAsStringSync(), '{not json');
      expect((await LibraryStore(file).load()).folders.single.name, 'New');
    });

    test('and could not be set aside is never saved over', () async {
      file.writeAsStringSync('{not json');
      final state = await opened(HeldFile(file.path, refusals: 0));
      expect(state.savingHeld, contains(file.path));
      await state.createFolder('New');
      expect(file.readAsStringSync(), '{not json');
    });

    // Its notice has no screen: the app says it when it opens.
    test('is left for the app by a background check', () async {
      file.writeAsStringSync('{not json');
      final state = await opened(file, background: true);
      await state.checkAll();
      expect(file.readAsStringSync(), '{not json');
      expect(dir.listSync(), hasLength(1));
    });
  });

  test('background checks tell nothing while the library is held', () async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_quiet');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, LibraryStore.fileName));
    final v2 = rel('v2', const Duration(days: 9));
    await LibraryStore(file).save(
      LibraryData(
        projects: [fixtureProject('tool', seen: 'v1', release: v2)],
      ),
    );
    final sent = <String>[];
    Future<void> run() async {
      final state = stateWith(
        store: LibraryStore(file),
        background: true,
        host: FakeHost({
          'tool': repoInfo([v2]),
        }),
        notify: (note) async => sent.add(note.title),
      );
      await state.load();
      expect(state.projects, hasLength(1));
      await state.autoCheck();
    }

    final whole = file.readAsStringSync();
    file.writeAsStringSync(
      whole.replaceFirst('"projects": [', '"projects": [{"id": "x"},'),
    );
    await run();
    await run();
    expect(sent, isEmpty);

    // Once the app has dealt with the file, it is told once.
    file.writeAsStringSync(whole);
    await run();
    await run();
    expect(sent, hasLength(1));
    expect(
      dir.listSync(),
      hasLength(1),
      reason: 'its own library, not one to copy first',
    );
  });

  test('unreadable saved entries are backed up and reported', () async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_skip');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, 'library.json'))
      ..writeAsStringSync(
        '{"projects":[{"id":"x","host":"github","owner":"o","name":"x"},'
        '{"id":"y","host":"sourcehut","owner":"o","name":"y"}]}',
      );
    final state = stateWith(store: LibraryStore(file));
    await state.load();
    expect(state.notice, startsWith('1 saved entry could not be read and was'));
    final backup = dir.listSync().whereType<File>().where(
      (f) => f.path.contains('.backup-'),
    );
    expect(backup.single.readAsStringSync(), contains('sourcehut'));
  });

  test('deleting a folder keeps its projects', () async {
    final state = stateWith(
      data: LibraryData(folders: fixtureFolders, projects: fixtureProjects),
    );
    await state.deleteFolder('tools');
    expect(state.folders.map((f) => f.id), ['games']);
    expect(state.byId('github:acme/agentdeck')?.folderIds, isEmpty);
    expect(state.byId('github:acme/emuhub')?.folderIds, ['games']);
  });

  test('renaming a folder keeps its projects and its place', () async {
    final state = stateWith(data: fullLibrary);
    final before = [for (final p in state.inFolder('tools')) p.id];
    await state.renameFolder('tools', '  Work ');
    expect(state.folders.map((f) => f.name), ['Work', 'Games']);
    expect([for (final p in state.inFolder('tools')) p.id], before);
  });

  test('removing a project leaves the other one in its folder', () async {
    final dir = Directory.systemTemp.createTempSync('pin_folder');
    addTearDown(() => deleteWhenFree(dir));
    final first = fixtureProject('app', owner: 'one');
    final second = fixtureProject(
      'app',
      owner: 'two',
      downloaded: 'v1',
      release: rel('v1', const Duration(days: 2)),
    );
    final state = stateWith(
      data: LibraryData(
        projects: [first, second],
        settings: Settings(downloadFolder: dir.path),
      ),
    );
    final before = state.defaultFolderFor(second);
    final withFile = state.byId(first.id)!;
    await state.remove(withFile.id);

    expect(state.folderFor(state.byId(second.id)!), before);
  });

  test('a portable app with no download left keeps its folder too', () async {
    final root = p.join(Directory.systemTemp.path, 'ru-named');
    final first = fixtureProject('app', owner: 'one');
    final second = fixtureProject('app', owner: 'two').copyWith(
      app: InstalledApp(
        kind: AppKind.portable,
        version: 'v1',
        folder: p.join(root, 'two-app', 'app'),
      ),
    );
    final state = stateWith(
      defaultDownloadRoot: root,
      data: LibraryData(projects: [first, second]),
    );
    final before = state.folderFor(second);
    await state.remove(first.id);
    expect(state.folderFor(state.byId(second.id)!), before);
    expect(state.misplaced, isEmpty);
  });

  test('removing a project empties the folder it had, not a new one', () async {
    final root = Directory.systemTemp.createTempSync('ru-emptied');
    addTearDown(() => deleteWhenFree(root));
    final first = fixtureProject('app', owner: 'one');
    final state = stateWith(
      defaultDownloadRoot: root.path,
      data: LibraryData(
        projects: [
          first,
          fixtureProject('app', owner: 'two'),
        ],
      ),
    );
    final own = Directory(state.folderFor(first))..createSync();
    await state.remove(first.id, deleteFiles: true);
    expect(own.existsSync(), isFalse);
  });

  test(
    'removing a project mid-install leaves its files and app alone',
    () async {
      final root = Directory.systemTemp.createTempSync('ru-mid-install');
      addTearDown(() => deleteWhenFree(root));
      final file = File(p.join(root.path, 'app', 'app.msi'))
        ..createSync(recursive: true);
      final unpacked = Directory(p.join(root.path, 'app', 'app'))..createSync();
      final project = fixtureProject('app').copyWith(
        downloadedFile: file.path,
        downloadedTag: 'v1',
        app: InstalledApp(
          kind: AppKind.portable,
          version: 'v0',
          folder: unpacked.path,
        ),
      );
      final ran = <String>[];
      final state = stateWith(
        data: LibraryData(
          projects: [project],
          settings: Settings(downloadFolder: root.path),
        ),
        installs: InstallService(
          os: 'linux',
          run: (exe, args, {environment}) {
            ran.add(exe);
            return exe == 'gio'
                ? Future.value(ProcessResult(0, 0, '', ''))
                : Completer<ProcessResult>().future;
          },
        ),
      );
      state.installs.start(
        InstallRequest(
          projectId: project.id,
          projectName: 'app',
          tag: 'v1',
          file: file.path,
          folder: file.parent.path,
          kind: AppKind.installer,
          type: InstallerType.deb,
        ),
      );
      expect(state.isInstalling(project), isTrue);
      await state.remove(project.id, deleteFiles: true, deleteApp: true);
      expect(state.projects, isEmpty);
      expect(file.existsSync(), isTrue);
      expect(ran, isNot(contains('gio')));
    },
  );

  for (final (how, exitCode) in [('works', 0), ('fails', 1)]) {
    test('an install that $how after its project left says nothing', () async {
      final ends = Completer<ProcessResult>();
      final notes = <Note>[];
      final project = fixtureProject('app', downloaded: 'v1');
      final state = stateWith(
        data: LibraryData(projects: [project]),
        notify: (n) async => notes.add(n),
        installs: InstallService(
          os: 'linux',
          run: (exe, args, {environment}) => ends.future,
        ),
      );
      state.installs.start(
        InstallRequest(
          projectId: project.id,
          projectName: 'app',
          tag: 'v1',
          file: 'app.deb',
          folder: 'dl',
          kind: AppKind.installer,
          type: InstallerType.deb,
        ),
      );
      await state.remove(project.id);
      ends.complete(ProcessResult(0, exitCode, '', ''));
      await until(() => !state.isInstalling(project));
      await Future<void>.delayed(Duration.zero);
      expect(state.projects, isEmpty);
      expect(notes, isEmpty);
      expect(state.notice, isNull);
    });
  }

  test('half-finished files no download owns go at the start', () async {
    final dir = Directory.systemTemp.createTempSync('orphans');
    addTearDown(() => deleteWhenFree(dir));
    File file(String folder, String name) =>
        File(p.join(dir.path, folder, name))
          ..createSync(recursive: true)
          ..writeAsStringSync('x');
    final own = fixtureProject('app');
    final chosen = fixtureProject(
      'chosen',
    ).copyWith(downloadFolder: p.join(dir.path, 'mine'));
    final orphans = [
      file('app', 'app-1.zip.repo-updater.part'),
      file('mine', 'a.zip.repo-updater.part'),
    ];
    final kept = [
      file('app', 'app-2.zip.repo-updater.part'),
      file('app', 'app-1.zip'),
      // Another program's, like yt-dlp's or a browser's.
      file('app', 'video.mp4.part'),
      file('app', 'app-1.zip.part'),
      file('mine', 'a.zip.part'),
    ];
    final state = stateWith(
      defaultDownloadRoot: dir.path,
      data: LibraryData(
        projects: [own, chosen],
        downloads: [
          PausedDownload(
            projectId: own.id,
            tag: 'v2',
            asset: const Asset(fileName: 'app-2.zip', sizeBytes: 9),
            file: p.join(dir.path, 'app', 'app-2.zip'),
          ),
        ],
      ),
    );
    await state.clearOrphans();
    expect(orphans.where((f) => f.existsSync()), isEmpty);
    expect(kept.where((f) => !f.existsSync()), isEmpty);
  });

  test(
    'Clean up offers half-finished files, but no download of its own',
    () async {
      final dir = Directory.systemTemp.createTempSync('parts-clean');
      addTearDown(() => deleteWhenFree(dir));
      String file(String name) =>
          (File(p.join(dir.path, 'tool', name))
                ..createSync(recursive: true)
                ..writeAsStringSync('x'))
              .path;
      final paused = file('app-2.zip.repo-updater.part');
      final orphan = file('app-1.zip.repo-updater.part');
      final foreign = file('app-1.zip.part');
      final own = fixtureProject('tool');
      final state = stateWith(
        defaultDownloadRoot: dir.path,
        data: LibraryData(
          projects: [own],
          downloads: [
            PausedDownload(
              projectId: own.id,
              tag: 'v2',
              asset: const Asset(fileName: 'app-2.zip', sizeBytes: 9),
              file: p.join(dir.path, 'tool', 'app-2.zip'),
            ),
          ],
        ),
      );
      final found = await state.leftovers();
      expect(found.map((l) => l.path).toSet(), {orphan, foreign});
      expect(await state.deleteLeftovers([paused]), [paused]);
      expect(File(paused).existsSync(), isTrue);
    },
  );

  test('Clean up stops when the library could not be read', () async {
    final state = AppState(
      checkerFor: (_) => throw UnimplementedError(),
      libraryLost: true,
    );
    // Every download would look like no project's.
    await expectLater(state.leftovers(), throwsStateError);
  });

  test('a library that fails to load never stops the app', () async {
    final dir = Directory.systemTemp.createTempSync('load-fails');
    addTearDown(() => deleteWhenFree(dir));
    final chosen = p.join(dir.path, 'chosen');
    final file = File(p.join(chosen, LibraryStore.fileName));
    final state = AppState(
      checkerFor: (_) => throw UnimplementedError(),
      defaultDownloadRoot: p.join(dir.path, 'default'),
      store: _BrokenStore(
        file,
        pointer: File(p.join(dir.path, 'pointer.txt')),
        chosen: chosen,
      ),
    );
    await state.load();
    expect(state.firstRun, isFalse, reason: 'no setup over a real library');
    expect(state.savingHeld, contains(file.path));
    await state.createFolder('New');
    expect(
      dir.listSync(recursive: true),
      isEmpty,
      reason: 'an empty library must not take the place of the real one',
    );
  });

  test('removing a project drops only its own half-finished files', () async {
    final dir = Directory.systemTemp.createTempSync('parts');
    addTearDown(() => deleteWhenFree(dir));
    final project = fixtureProject(
      'app',
      release: rel('v1', const Duration(days: 2)),
    ).copyWith(downloadFolder: dir.path);
    final other = fixtureProject('other').copyWith(downloadFolder: dir.path);
    File file(String name) =>
        File(p.join(dir.path, name))..writeAsStringSync('x');
    final own = file('app-x64-setup.exe.repo-updater.part');
    final foreign = file('app-x64-setup.exe.part');
    final others = file('other.zip.repo-updater.part');
    final state = stateWith(
      data: LibraryData(
        projects: [project, other],
        downloads: [
          PausedDownload(
            projectId: other.id,
            tag: 'v1',
            asset: const Asset(fileName: 'other.zip', sizeBytes: 9),
            file: p.join(dir.path, 'other.zip'),
          ),
        ],
      ),
    );
    await state.remove(project.id);
    await until(() => !own.existsSync());
    expect(foreign.existsSync(), isTrue);
    expect(others.existsSync(), isTrue);
  });

  test('new folders get unique ids', () async {
    final state = stateWith();
    expect(await state.createFolder('My Tools'), 'my-tools');
    expect(await state.createFolder('My Tools'), 'my-tools-2');
    // A name with no Latin letters still gets a usable id.
    expect(await state.createFolder('Παιχνίδια'), 'folder');
    expect(await state.createFolder('Εργαλεία'), 'folder-2');
  });

  test('no two folders share a name, and none is without one', () async {
    final state = stateWith(data: fullLibrary);
    await state.createFolder('tools');
    await state.createFolder(' TOOLS ');
    await state.createFolder('  ');
    expect(
      [for (final f in state.folders.skip(2)) f.name],
      ['tools 2', 'TOOLS 3', 'Folder'],
    );
    for (final bad in ['  ', 'games', ' GAMES ']) {
      await state.renameFolder('tools', bad);
      expect(state.folderById('tools')!.name, 'Tools', reason: bad);
    }
    await state.renameFolder('tools', 'TOOLS');
    expect(state.folderById('tools')!.name, 'TOOLS');
  });

  test('every change is saved and survives a restart', () async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_state');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, 'library.json'));
    final host = FakeHost({
      'pixelforge': repoInfo([rel('v1', const Duration(days: 2))]),
    });

    final first = stateWith(host: host, store: LibraryStore(file));
    await first.addLinks('acme/pixelforge');
    await first.setAutoDownload('github:acme/pixelforge', true);

    final again = stateWith(host: host, store: LibraryStore(file));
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
    final state = stateWith(
      host: host,
      data: LibraryData(projects: [fixtureProject('tunebox')]),
    );

    final report = await state.addLinks('https://github.com/acme');

    expect(report.added, ['fresh']);
    expect(report.joined, 1);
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
    addTearDown(() => deleteWhenFree(dir));
    final store = LibraryStore(File(p.join(dir.path, 'library.json')));
    final host = FakeHost(
      {
        'fresh': repoInfo([rel('v1.0.0', const Duration(days: 2))]),
      },
      groups: {
        'acme': ['https://github.com/acme/fresh'],
      },
    );
    await stateWith(
      host: host,
      store: store,
    ).addLinks('https://github.com/acme');

    final loaded = await store.load();
    expect(loaded.folders.single.source, FolderSource.githubList);
    expect(loaded.projects.single.folderIds, [loaded.folders.single.id]);
  });

  test('a group too large to read whole says so', () async {
    final state = stateWith(
      host: _EndlessGroup({
        'one': repoInfo([rel('v1', const Duration(days: 2))]),
      }),
    );
    final report = await state.addLinks('https://github.com/orgs/acme');
    expect(report.added, ['one']);
    expect(state.notice, contains('acme is too large'));
  });

  test('a group that cannot be listed or is empty makes no folder', () async {
    final state = stateWith(host: FakeHost({}, groups: {'empty': []}));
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
      final state = stateWith(
        host: host,
        data: LibraryData(projects: [fixtureProject('tunebox')]),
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
        'other': ['https://github.com/other/c'],
      },
    );

    test('adds what the group gained, and only that', () async {
      final host = hostWith(['a']);
      var current = host;
      final state = stateWith(hosts: () => {Host.github: current});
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
      final state = stateWith(hosts: () => {Host.github: current});
      await state.addLinks(link);
      current = hostWith(['a', 'b']);
      expect(await state.syncFolder(state.folders.single.id), '1 repo added');
    });

    test('a repo already in the library joins instead of doubling', () async {
      var current = hostWith(['a']);
      final state = stateWith(hosts: () => {Host.github: current});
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
      final state = stateWith(hosts: () => {Host.github: current});
      await state.addLinks(link);
      current = hostWith(['a']);
      final id = state.folders.single.id;
      expect(await state.syncFolder(id), 'Already up to date');
      expect(state.inFolder(id), hasLength(2));
    });

    test('a repo taken out stays out, until it is put back', () async {
      final state = stateWith(host: hostWith(['a', 'b']));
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
        final state = stateWith(host: host);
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
      final state = stateWith(hosts: () => {Host.github: current});
      await state.addLinks(link);
      current = hostWith([]);
      final id = state.folders.single.id;
      expect(await state.syncFolder(id), 'Already up to date');
      expect(state.inFolder(id), hasLength(1));
    });

    test('another group with the same name leaves the link alone', () async {
      const other = 'https://github.com/other';
      final state = stateWith(
        host: FakeHost(
          {'a': one},
          groups: {
            'acme': ['https://github.com/acme/a'],
          },
          groupName: 'Tools',
        ),
        data: const LibraryData(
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
      expect(state.inFolder('f'), isEmpty);
      final own = state.folders.last;
      expect((own.name, own.linkedRef), ('Tools 2', link));
      expect(state.inFolder(own.id), hasLength(1));
    });

    test('a renamed folder is found by any spelling of its link', () async {
      final state = stateWith(host: hostWith(['a']));
      await state.addLinks('github.com/acme');
      final id = state.folders.single.id;
      await state.renameFolder(id, 'Work');
      for (final spelling in [
        'github.com/acme',
        'https://github.com/acme',
        'https://github.com/acme/',
        'https://www.github.com/acme',
        'https://GitHub.com/acme',
        'https://github.com/orgs/acme/repositories',
      ]) {
        await state.addLinks(spelling);
        expect(state.folders.map((f) => f.name), ['Work'], reason: spelling);
      }
      expect(state.projects.single.folderIds, [id]);
    });

    test('its link finds a folder before another one with the name', () async {
      final state = stateWith(
        host: hostWith(['a']),
        data: const LibraryData(
          folders: [
            Folder(id: 'old', name: 'acme', source: FolderSource.githubList),
            Folder(
              id: 'renamed',
              name: 'Mine',
              source: FolderSource.githubList,
              linkedRef: link,
            ),
          ],
        ),
      );
      await state.addLinks(link);
      expect(state.inFolder('old'), isEmpty);
      expect(state.inFolder('renamed'), hasLength(1));
    });

    test('a stars page and its user are two groups', () async {
      final state = stateWith(host: hostWith(['a']));
      await state.addLinks(link);
      await state.renameFolder(state.folders.single.id, 'Work');
      await state.addLinks('https://github.com/acme?tab=stars');
      expect(state.folders.map((f) => f.name), ['Work', 'acme stars']);
    });

    test('a renamed folder without its link is connected by adding the link '
        'inside it', () async {
      final state = stateWith(
        host: hostWith(['a', 'b']),
        data: LibraryData(
          folders: const [
            Folder(id: 'old', name: 'acme', source: FolderSource.githubList),
          ],
          projects: [
            fixtureProject('a', folderIds: ['old']),
          ],
        ),
      );
      await state.renameFolder('old', 'Work');
      expect(await state.syncFolder('old'), contains('link here'));

      // Another group's link pasted there is not its own.
      await state.addLinks('https://github.com/other', folderId: 'old');
      expect(state.folderById('old')?.linkedRef, isNull);

      await state.addLinks(link, folderId: 'old');
      expect(state.folders, hasLength(2));
      expect(state.folderById('old')?.linkedRef, link);
      expect(state.inFolder('old'), hasLength(2));
    });

    test('a repo removed from the library is not brought back', () async {
      final state = stateWith(host: hostWith(['a', 'b']));
      await state.addLinks(link);
      final id = state.folders.single.id;
      await state.remove(state.inFolder(id).last.id);

      expect(await state.syncFolder(id), 'Already up to date');
      expect(state.projects, hasLength(1));
    });

    test('adding a removed repo back into its folder forgets it was taken '
        'out', () async {
      final state = stateWith(host: hostWith(['a', 'b']));
      await state.addLinks(link);
      final id = state.folders.single.id;
      await state.remove(state.inFolder(id).last.id);

      await state.addLinks('https://github.com/acme/b', folderId: id);
      expect(state.folderById(id)?.removed, isEmpty);
      expect(state.inFolder(id), hasLength(2));
    });

    test('a group it can not read changes nothing and says why', () async {
      var current = hostWith(['a']);
      final state = stateWith(hosts: () => {Host.github: current});
      await state.addLinks(link);
      current = FakeHost({});
      final result = await state.syncFolder(state.folders.single.id);
      expect(result, startsWith("Couldn't sync"));
      expect(state.projects, hasLength(1));
    });

    test('a folder from before links were kept explains itself', () async {
      final state = stateWith(
        host: hostWith(['a']),
        data: const LibraryData(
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
    final state = stateWith(host: host);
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
        addTearDown(() => deleteWhenFree(root));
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
        var cannotTell = false;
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
          cannotTell = false;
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
                  if (cannotTell) throw const ProcessException('ps', []);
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
        tearDown(() => deleteWhenFree(root));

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

        test('one that may be running stays', () async {
          cannotTell = true;
          await state.updateSettings(
            state.settings.copyWith(groupByFolder: true),
          );
          expect(await state.moveDownloads(), (held: 1, blocked: 0));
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
      tearDown(() => deleteWhenFree(root));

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
        final state = stateWith(
          host: FakeHost({
            'tool': repoInfo([rel('v2', const Duration(days: 2))]),
          }),
          data: LibraryData(projects: [gone]),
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
        addTearDown(() => deleteWhenFree(dir));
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
        addTearDown(() => deleteWhenFree(dir));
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

  test('nothing is saved, and setup stays due, until it ends', () async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_first');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, 'library.json'));
    final state = stateWith(store: LibraryStore(file));
    await state.load();
    expect(state.firstRun, isTrue);

    // Closing the window during setup, which keeps the window's place.
    await state.updateSettings(
      state.settings.copyWith(windowBounds: [1, 2, 800, 600]),
    );
    await state.addLinks('acme/tool');
    await state.checkAll();
    await state.flush();
    expect(file.existsSync(), isFalse);

    await state.finishSetup();
    expect(state.firstRun, isFalse);
    final again = stateWith(store: LibraryStore(file));
    await again.load();
    expect(again.firstRun, isFalse);
    expect(again.settings.windowBounds, [1, 2, 800, 600]);
  });

  test('a paused download is kept across a restart, and by background '
      'checks', () async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_paused');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, LibraryStore.fileName));
    final v1 = rel('v1', const Duration(days: 9));
    await LibraryStore(file).save(
      LibraryData(
        projects: [fixtureProject('tool', release: v1, seen: 'v1')],
      ),
    );
    final sent = <String>[];
    AppState open({bool background = false, DownloadService? downloads}) =>
        stateWith(
          store: LibraryStore(file),
          defaultDownloadRoot: dir.path,
          background: background,
          downloads: downloads,
          host: FakeHost({
            'tool': repoInfo([rel('v2', const Duration(days: 2)), v1]),
          }),
          notify: (note) async => sent.add(note.title),
        );

    final body = StreamController<List<int>>();
    addTearDown(body.close);
    final state = open(
      downloads: DownloadService(
        newClient: () => MockClient.streaming(
          (_, _) async => http.StreamedResponse(body.stream, 200),
        ),
      ),
    );
    await state.load();
    final p1 = state.projects.single;
    state.download(
      p1,
      v1,
      const Asset(fileName: 'a.zip', sizeBytes: 4, url: 'https://dl/a.zip'),
    );
    body.add([1, 2]);
    await until(() => state.downloads.of(p1.id)!.progress.value > 0);
    state.downloads.pause(p1.id);
    body.add([3]);
    await until(
      () => state.downloads.of(p1.id)!.status == DownloadStatus.paused,
    );
    // No other change follows, as when Android ends the app.
    await state.flush();

    final check = open(background: true);
    await check.load();
    await check.autoCheck();
    expect(check.lastChecked, fixedNow, reason: 'it saved');
    expect(sent, ['tool v2 is ready'], reason: 'the paused one is v1');

    final again = open(
      downloads: DownloadService(
        newClient: () => MockClient.streaming(
          (_, _) => Completer<http.StreamedResponse>().future,
        ),
      ),
    );
    await again.load();
    expect(again.downloads.of(p1.id)!.status, DownloadStatus.paused);
    await until(() => again.downloads.of(p1.id)!.progress.value == 0.5);

    // Replaced by the new release, and the app is killed halfway.
    again.download(
      again.projects.single,
      rel('v2', const Duration(days: 2)),
      const Asset(fileName: 'a.zip', sizeBytes: 4, url: 'https://dl/a.zip'),
    );
    await again.flush();
    expect((await LibraryStore(file).load()).downloads, isEmpty);
  });

  test('half-finished files stay while saving is held', () async {
    final dir = Directory.systemTemp.createTempSync('held_orphans');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, LibraryStore.fileName));
    await LibraryStore(
      file,
    ).save(LibraryData(projects: [fixtureProject('tool')]));
    // A paused download this version can't read, and no copy of the library.
    file.writeAsStringSync(
      file.readAsStringSync().replaceFirst(
        '"downloads": []',
        '"downloads": [{"projectId": "github:acme/tool"}]',
      ),
    );
    final part = File(p.join(dir.path, 'tool', 'a.zip$partSuffix'))
      ..createSync(recursive: true);
    final state = stateWith(
      store: _NoCopyStore(file),
      defaultDownloadRoot: dir.path,
    );
    await state.load();
    expect(state.projects, hasLength(1));
    expect(state.savingHeld, isNotNull);
    await state.clearOrphans();
    expect(part.existsSync(), isTrue);
  });

  test('a download paused on an old release makes way for the new', () async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_old_pause');
    addTearDown(() => deleteWhenFree(dir));
    final project = fixtureProject(
      'tool',
      state: ProjectState.updateAvailable,
      seen: 'v1',
      release: Release(
        tag: 'v2',
        publishedAt: fixedNow.subtract(const Duration(days: 9)),
        assets: const [
          Asset(
            fileName: 'tool-x64.zip',
            sizeBytes: 4,
            url: 'https://dl/tool-x64.zip',
          ),
        ],
      ),
    );
    final part = File(p.join(dir.path, 'tool', 'old.zip.repo-updater.part'))
      ..createSync(recursive: true);
    final state = stateWith(
      defaultDownloadRoot: dir.path,
      downloads: DownloadService(
        newClient: () => MockClient.streaming(
          (_, _) => Completer<http.StreamedResponse>().future,
        ),
      ),
      data: LibraryData(
        projects: [project],
        downloads: [
          PausedDownload(
            projectId: project.id,
            tag: 'v1',
            asset: const Asset(fileName: 'old.zip', sizeBytes: 4),
            file: p.join(dir.path, 'tool', 'old.zip'),
          ),
        ],
      ),
    );
    state.handleNote(NoteAction.download, project.id);
    expect(state.downloads.of(project.id)!.tag, 'v2');
    await until(() => !part.existsSync());
  });

  for (final background in [false, true]) {
    test('an automatic check leaves setup due '
        '(background: $background)', () async {
      final dir = Directory.systemTemp.createTempSync('repo_updater_first');
      addTearDown(() => deleteWhenFree(dir));
      final file = File(p.join(dir.path, 'library.json'));
      final state = stateWith(
        store: LibraryStore(file),
        background: background,
      );
      await state.load();
      await state.autoCheck();
      expect(file.existsSync(), isFalse);

      await state.finishSetup();
      await state.autoCheck();
      expect(state.lastChecked, fixedNow);
    });
  }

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
    tearDown(() => deleteWhenFree(root));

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

    AppState open(LibraryData initial) => stateWith(
      host: FakeHost({
        'tool': repoInfo([
          rel('v3', const Duration(days: 10)),
          rel('v2', const Duration(days: 40)),
        ]),
      }),
      store: store,
      data: initial,
      defaultDownloadRoot: root.path,
      downloads: DownloadService(),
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
    tearDown(() => deleteWhenFree(root));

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
      final state = stateWith(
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

  // Whatever finishes while a job waits on the disk or a tool must survive it.
  group('changes made while a job waits are kept', () {
    late Directory root;
    late Completer<void> gate;
    late String listing;
    late List<List<String>> ran;

    setUp(() {
      root = Directory.systemTemp.createTempSync('ru-waits');
      gate = Completer<void>();
      listing = '';
      ran = [];
    });
    tearDown(() => deleteWhenFree(root));

    /// Every tool answers [listing], once [gate] opens. Every download works.
    AppState make(
      List<Project> projects, {
      HostApi? host,
      LibraryStore? store,
      Settings settings = const Settings(),
    }) => stateWith(
      host: host,
      store: store,
      defaultDownloadRoot: root.path,
      downloads: DownloadService(
        newClient: () => MockClient((_) async => http.Response('abc', 200)),
      ),
      installs: InstallService(
        os: 'windows',
        run: (exe, args, {environment}) async {
          ran.add(args);
          await gate.future;
          return ProcessResult(0, 0, listing, '');
        },
      ),
      data: LibraryData(projects: projects, settings: settings),
    );

    String file(String name) =>
        (File(p.join(root.path, name))
              ..createSync(recursive: true)
              ..writeAsStringSync('abc'))
            .path;

    InstallRequest request(Project project, String file) => InstallRequest(
      projectId: project.id,
      projectName: project.name,
      file: file,
      tag: 'v2',
      folder: root.path,
      kind: AppKind.portable,
    );

    test('an install that ends while installed programs are listed', () async {
      listing =
          'HKEY_CURRENT_USER\\x\n'
          '    DisplayName    REG_SZ    Tool\n'
          '    DisplayVersion    REG_SZ    1.0\n';
      const old = InstalledApp(
        kind: AppKind.installer,
        version: 'v1',
        systemName: 'Tool',
        systemVersion: '1.0',
      );
      final project = fixtureProject('tool').copyWith(app: old);
      final state = make([project]);

      final check = state.checkOne(project.id);
      await until(() => ran.isNotEmpty);
      state.installs.onInstalled!(
        request(project, 'tool.msi'),
        old.copyWith(version: 'v2', systemVersion: '2.0'),
      );
      await until(() => state.byId(project.id)!.installedVersion == 'v2');
      gate.complete();
      await check;

      final now = state.byId(project.id)!;
      expect(now.installedVersion, 'v2');
      expect(now.seenVersion, 'v2');
    });

    test('an install of a project removed meanwhile is not told', () async {
      final sent = <String>[];
      final project = fixtureProject('tool');
      final state = stateWith(
        defaultDownloadRoot: root.path,
        notify: (note) async => sent.add(note.title),
        installs: InstallService(
          os: 'windows',
          run: (exe, args, {environment}) async {
            ran.add(args);
            await gate.future;
            return ProcessResult(0, 1, '', '');
          },
        ),
        data: LibraryData(
          projects: [
            project.copyWith(
              downloadedFile: file('tool.zip'),
              downloadedTag: 'v2',
            ),
          ],
        ),
      );
      state.install(state.projects.single, kind: AppKind.portable);
      await until(() => ran.isNotEmpty);
      await state.remove(project.id);
      gate.complete();
      await until(
        () => state.installs.of(project.id)?.status != InstallStatus.running,
      );
      state.installs.onInstalled!(
        request(project, 'tool.zip'),
        const InstalledApp(kind: AppKind.portable, version: 'v2'),
      );
      await pumpEventQueue();
      expect(sent, isEmpty);
      expect(state.installs.of(project.id), isNull);
    });

    test('a switch flipped while saved files are looked for', () async {
      final project = fixtureProject('tool').copyWith(
        downloadedFile: p.join(root.path, 'gone.zip'),
        downloadedTag: 'v1',
      );
      final state = make([project]);

      final look = state.checkMissing();
      await state.setDownloadOnly(project.id, true);
      await look;

      final now = state.byId(project.id)!;
      expect(now.downloadOnly, isTrue);
      expect(now.downloadedFile, isNull);
    });

    test('a project added while new platforms are saved', () async {
      final store = _GatedStore(gate.future);
      final state = make(
        [fixtureProject('first')],
        host: FakeHost({'second': repoInfo([])}),
        store: store,
      );
      final change = state.setPlatforms(['android']);
      final add = state.addLinks('acme/second');
      await until(() => state.projects.length == 2);
      final added = state.projects.last;
      gate.complete();
      await Future.wait([change, add]);
      expect(state.settings.platforms, ['android']);
      expect(state.projects.map((x) => x.name), ['first', 'second']);
      expect(state.projects.last, same(added));
    });

    test('new platforms and the files they sort show together', () async {
      final project = fixtureProject('tool').copyWith(
        downloadedFile: file('tool.exe'),
        downloadedTag: 'v1',
        extraFiles: {'android': ExtraFile(file('tool.apk'), 'v1')},
      );
      final state = make(
        [project],
        settings: Settings(
          platforms: const ['windows', 'android'],
          // A pause has news of its own, which must not come in between.
          pausedUntil: DateTime(9999),
        ),
      );
      final seen = <String?>[];
      state.addListener(() => seen.add(state.projects.single.downloadedFile));
      await state.setPlatforms(['android']);
      expect(seen, [p.join(root.path, 'tool.apk')]);
    });

    test('a platform dropped while files move stays dropped', () async {
      final project = fixtureProject('tool').copyWith(
        platforms: ['windows', 'android'],
        downloadedFile: file('old/tool.zip'),
        downloadedTag: 'v1',
        extraFiles: {'android': ExtraFile(file('old/tool.apk'), 'v1')},
      );
      final state = make([project]);

      final move = state.moveDownloads();
      await state.setProjectPlatforms(project.id, ['windows']);
      await move;

      final now = state.byId(project.id)!;
      expect(now.extraFiles, isEmpty);
      expect(now.downloadedFile, p.join(root.path, 'tool', 'tool.zip'));
    });

    test('an update installed while its app is about to move', () async {
      final app = p.dirname(file('old/app/tool.exe'));
      final old = InstalledApp(
        kind: AppKind.portable,
        version: 'v1',
        folder: app,
        executable: p.join(app, 'tool.exe'),
      );
      final project = fixtureProject('tool').copyWith(app: old);
      final state = make([project]);

      final move = state.moveDownloads();
      await until(() => ran.isNotEmpty);
      state.installs.onInstalled!(
        request(project, 'tool.zip'),
        old.copyWith(version: 'v2'),
      );
      await until(() => state.byId(project.id)!.installedVersion == 'v2');
      gate.complete();
      expect(await move, (held: 0, blocked: 0));

      final now = state.byId(project.id)!.app!;
      expect(now.version, 'v2');
      expect(now.folder, p.join(root.path, 'tool', 'app'));
      expect(now.executable, p.join(root.path, 'tool', 'app', 'tool.exe'));
    });

    test(
      'a newer file than the one an install used is not forgotten',
      () async {
        final used = file('tool-v2.zip');
        final newer = file('tool-v3.zip');
        final project = fixtureProject(
          'tool',
        ).copyWith(downloadedFile: newer, downloadedTag: 'v3');
        final state = make([
          project,
        ], settings: const Settings(deleteAfterInstall: true));

        state.installs.onInstalled!(
          request(project, used),
          const InstalledApp(kind: AppKind.portable, version: 'v2'),
        );
        await until(() => state.byId(project.id)!.installedVersion == 'v2');

        expect(File(used).existsSync(), isFalse);
        expect(state.byId(project.id)!.downloadedFile, newer);
      },
    );

    test('an update skipped while older notes go out is not told', () async {
      final project = fixtureProject(
        'tool',
        state: ProjectState.updateAvailable,
        release: rel('v2', const Duration(days: 2)),
      );
      final sent = <String>[];
      final state = stateWith(
        data: LibraryData(projects: [project]),
        notify: (note) {
          sent.add(note.title);
          return gate.future;
        },
      );
      state.installs.onUnwatchedFailure!(
        request(project, 'tool.zip'),
        const InstallFailure('no', 'yes'),
      );
      await until(() => sent.isNotEmpty);
      await state.markSeen(project.id);
      gate.complete();
      await pumpEventQueue();
      expect(sent, ["Couldn't install tool"]);
    });

    test('a download started from an old look at the project', () async {
      final shown = fixtureProject(
        'tool',
        release: rel('v2', const Duration(days: 2)),
      );
      final saved = file('tool-v1.zip');
      final state = make([
        shown.copyWith(downloadedFile: saved, downloadedTag: 'v1'),
      ]);
      const asset = Asset(fileName: 'a.zip', sizeBytes: 1, url: 'http://dl/a');

      state.download(shown, shown.latestRelease!, asset);
      expect(state.downloads.of(shown.id)!.previousFile, saved);

      await state.remove(shown.id);
      state.download(shown, shown.latestRelease!, asset);
      expect(state.downloads.of(shown.id), isNull);
    });
  });
}

/// Lists one repository of a group that has more than is read.
class _EndlessGroup extends FakeHost {
  _EndlessGroup(super.byName);

  @override
  Future<GroupResult> listGroup(GroupRef group) async =>
      const GroupResult(links: ['https://github.com/acme/one'], cutShort: true);
}
