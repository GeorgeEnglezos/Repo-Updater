import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/asset_picker.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/notifications.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/services/system_notifications.dart';
import 'package:repo_updater/services/update_checker.dart';

import '../fixtures.dart';

RepoInfo released(String tag) =>
    RepoInfo(stars: 1, releases: [rel(tag, const Duration(days: 2))]);

/// A mature release with files this device can fetch.
Release fetchable(String tag, [List<String> names = const ['a']]) {
  final ext = currentTarget().os == 'windows' ? 'msi' : 'AppImage';
  return Release(
    tag: tag,
    publishedAt: fixedNow.subtract(const Duration(days: 2)),
    assets: [
      for (final n in names)
        Asset(fileName: '$n.$ext', sizeBytes: 3, url: 'https://dl/$n.$ext'),
    ],
  );
}

void main() {
  test('Windows blocks notes with its switch for the app or for all', () {
    // Where Windows Settings keeps its two switches; a missing value is on.
    const app =
        r'Software\Microsoft\Windows\CurrentVersion\Notifications\Settings'
        r'\RepoUpdater.RepoUpdater';
    const all = r'Software\Microsoft\Windows\CurrentVersion\PushNotifications';
    bool allows(Map<(String, String), int> values) =>
        windowsAllows((path, name) => values[(path, name)]);

    expect(allows({}), isTrue);
    expect(allows({(app, 'Enabled'): 1, (all, 'ToastEnabled'): 1}), isTrue);
    expect(allows({(app, 'Enabled'): 0}), isFalse);
    expect(allows({(all, 'ToastEnabled'): 0}), isFalse);
  });

  group('readTap', () {
    test('a Windows button keeps its project', () {
      const raw = 'download|github/a/b';
      expect(readTap(raw, raw), (NoteAction.download, 'github/a/b', null));
    });

    test('a Windows button without a project has no id', () {
      const raw = 'updateInstalled|';
      expect(readTap(raw, raw), (NoteAction.updateInstalled, null, null));
    });

    test('other systems send the action and project apart', () {
      expect(readTap('skip', 'a'), (NoteAction.skip, 'a', null));
    });

    test('a body tap opens the project, or the inbox without one', () {
      expect(readTap('a', 'a'), (NoteAction.open, 'a', null));
      expect(readTap(null, ''), (NoteAction.openUpdates, null, null));
    });

    test('the release a note was about comes back with the tap', () {
      const windows = 'skip|github/a/b|v2';
      expect(readTap(windows, windows), (NoteAction.skip, 'github/a/b', 'v2'));
      expect(readTap('skip', 'github/a/b|v2'), (
        NoteAction.skip,
        'github/a/b',
        'v2',
      ));
      expect(readTap(null, 'github/a/b|v2'), (
        NoteAction.open,
        'github/a/b',
        'v2',
      ));
    });
  });

  test("a project's update note keeps one id across runs", () {
    // Fixed numbers: a note posted by one run must be found by the next.
    expect(updateNoteId('github:a/b'), isNot(updateNoteId('github:a/c')));
    expect(updateNoteId(''), 0x011c9dc5);
  });

  test('marking a release seen takes its notification back', () async {
    final taken = <String>[];
    final state = AppState(
      checkerFor: (_) => throw UnimplementedError(),
      unnotify: (id) async => taken.add(id),
      initial: LibraryData(
        projects: [
          fixtureProject(
            'a',
            state: ProjectState.updateAvailable,
            release: rel('v2', const Duration(days: 2)),
          ),
        ],
      ),
    );
    await state.markSeen(state.projects.single.id);
    expect(taken, [state.projects.single.id]);
  });

  test('removing a project leaves none of its notifications', () async {
    final taken = <String>[];
    final sent = <String>[];
    final gate = Completer<void>();
    final project = fixtureProject('a', release: fetchable('v2'));
    final state = stateWith(
      host: SlowHost(gate, {'b': released('v1')}),
      data: LibraryData(projects: [project, fixtureProject('b')]),
      unnotify: (id) async => taken.add(id),
      notify: (note) async => sent.add(note.title),
    );
    // Held until the check of the other project ends.
    final check = state.checkOne(fixtureProject('b').id);
    state.installs.onUnwatchedFailure!(
      InstallRequest(
        projectId: project.id,
        projectName: 'a',
        file: 'a.zip',
        tag: 'v2',
        folder: 'a',
        kind: AppKind.portable,
      ),
      const InstallFailure('no', 'yes'),
    );
    await state.remove(project.id);
    expect(taken, [project.id]);
    gate.complete();
    await check;
    expect(sent, isEmpty);
  });

  test('a project added again starts with no leftover wishes', () async {
    final dir = Directory.systemTemp.createTempSync('readded');
    addTearDown(() => deleteWhenFree(dir));
    final release = fetchable('v2');
    final project = fixtureProject(
      'a',
      release: release,
    ).copyWith(downloadFolder: dir.path);
    final sent = <String>[];
    final state = stateWith(
      host: FakeHost({
        'a': repoInfo([release]),
      }),
      data: LibraryData(projects: [project]),
      notify: (note) async => sent.add(note.title),
      downloads: DownloadService(
        newClient: () => MockClient((_) async => http.Response('abc', 200)),
      ),
    );
    final opened = <String>[];
    state.installReady.listen(opened.add);
    for (final start in [
      () => state.downloadThenInstall(
        state.projects.single,
        release,
        release.assets.single,
      ),
      () => state.handleNote(NoteAction.download, project.id),
    ]) {
      start();
      await state.remove(project.id);
      await until(() => state.downloads.of(project.id) == null);
      await state.downloads.dropped;
      await state.addLinks('acme/a');
      await state.setDownloadFolder(project.id, dir.path);

      // Started straight at the service, which wishes for nothing itself.
      state.downloads.start(
        projectId: project.id,
        tag: 'v2',
        asset: release.assets.single,
        file: '${dir.path}/${release.assets.single.fileName}',
        previousFile: null,
      );
      await until(() => state.byId(project.id)!.downloadedTag == 'v2');
      await pumpEventQueue();
      expect(opened, isEmpty);
      expect(sent, isEmpty);
    }
  });

  test('settings round-trip keeps notification choices', () {
    final s = Settings.fromJson(
      const Settings(notificationsOn: false).toJson(),
    );
    expect(s.notificationsOn, isFalse);
  });

  test('the announced release survives a save', () {
    final p = Project.fromJson(
      fixtureProject('a').copyWith(notifiedTag: 'v2').toJson(),
    );
    expect(p.notifiedTag, 'v2');
  });

  group('digestNote', () {
    final five = [
      for (final n in ['a', 'b', 'c', 'd', 'e']) fixtureProject(n),
    ];

    test('asks about the installed ones', () {
      final note = digestNote(five, installed: 2);
      expect(note.title, '5 updates ready');
      expect(note.body, 'Do you want to update the 2 installed ones?');
      expect(note.actions, contains(NoteAction.updateInstalled));
    });

    test('says one, not 1 ones', () {
      expect(
        digestNote(five, installed: 1).body,
        'Do you want to update the installed one?',
      );
    });

    test('with none installed it names projects and offers no update', () {
      final note = digestNote(five, installed: 0);
      expect(note.body, 'a, b, c, +2');
      expect(note.actions, [NoteAction.openUpdates]);
    });
  });

  group('delivery', () {
    late List<Note> sent;
    late DateTime now;
    late Map<String, RepoInfo> repos;

    AppState stateFor(List<Project> projects, Settings settings) => stateWith(
      hosts: () => {Host.github: FakeHost(repos)},
      clock: () => now,
      notify: (n) async => sent.add(n),
      data: LibraryData(projects: projects, settings: settings),
    );

    Project tracked(String name) => fixtureProject(name, seen: 'v1.0.0');

    setUp(() {
      sent = [];
      now = DateTime(2026, 11, 5, 12);
      repos = {'a': released('v2.0.0')};
    });

    test('a mature update notifies once, however many checks follow', () async {
      final state = stateFor([tracked('a')], const Settings());
      await state.checkAll();
      await state.checkAll();
      expect(sent.map((n) => n.title), ['a v2.0.0 is ready']);
    });

    test(
      'an update found while blocked is told once allowed, newest only',
      () async {
        var allowed = false;
        final state = stateWith(
          hosts: () => {Host.github: FakeHost(repos)},
          clock: () => now,
          notify: (n) async => sent.add(n),
          notificationsAllowed: () async => allowed,
          data: LibraryData(projects: [tracked('a')]),
        );
        await state.refreshNotificationStatus();
        await state.checkAll();
        expect(sent, isEmpty);

        // Superseded while held: only the newest is told.
        repos = {'a': released('v2.1.0')};
        allowed = true;
        await state.allowNotifications();
        await state.checkAll();
        expect(sent.map((n) => n.title), ['a v2.1.0 is ready']);
      },
    );

    test('a release still maturing never notifies', () async {
      final state = stateFor([tracked('a')], const Settings(maturityHours: 72));
      await state.checkAll();
      expect(sent, isEmpty);
    });

    test('several updates from one check become one digest', () async {
      repos = {'a': released('v2.0.0'), 'b': released('v3.0.0')};
      final state = stateFor([tracked('a'), tracked('b')], const Settings());
      await state.checkAll();
      expect(sent.map((n) => n.title), ['2 updates ready']);
    });

    test('the digest counts only projects you have a copy of', () async {
      repos = {
        'a': RepoInfo(stars: 1, releases: [fetchable('v2.0.0')]),
        'b': RepoInfo(stars: 1, releases: [fetchable('v3.0.0')]),
      };
      final state = stateFor([
        fixtureProject('a', installed: 'v1.0.0'),
        tracked('b'),
      ], const Settings());
      await state.checkAll();
      expect(sent.single.body, 'Do you want to update the installed one?');
    });

    test(
      'the digest skips an installed project with nothing to fetch',
      () async {
        repos = {
          'a': RepoInfo(stars: 1, releases: [fetchable('v2.0.0')]),
          'b': released('v3.0.0'),
        };
        final state = stateFor([
          fixtureProject('a', installed: 'v1.0.0'),
          fixtureProject('b', installed: 'v1.0.0'),
        ], const Settings());
        await state.checkAll();
        expect(sent.single.body, 'Do you want to update the installed one?');
      },
    );

    test('the digest counts all that Update installed will touch', () async {
      repos = {
        'a': RepoInfo(stars: 1, releases: [fetchable('v2.0.0')]),
        'b': RepoInfo(stars: 1, releases: [fetchable('v3.0.0')]),
        'told': RepoInfo(stars: 1, releases: [fetchable('v2.0.0')]),
      };
      final state = stateFor([
        fixtureProject('a', installed: 'v1.0.0'),
        tracked('b'),
        fixtureProject(
          'told',
          installed: 'v1.0.0',
        ).copyWith(notifiedTag: 'v2.0.0'),
      ], const Settings());
      await state.checkAll();
      expect(sent.single.title, '2 updates ready');
      expect(sent.single.body, 'Do you want to update the 2 installed ones?');
    });

    test('Update installed leaves never-downloaded projects alone', () {
      Project update(String name, {String? installed, String? downloaded}) =>
          fixtureProject(
            name,
            state: ProjectState.updateAvailable,
            release: fetchable('v2'),
            installed: installed,
            downloaded: downloaded,
          );
      final linked = update('linked', installed: 'v1');
      final kept = update('kept', downloaded: 'v1');
      final fresh = update('fresh');
      final dir = Directory.systemTemp.createTempSync('update_installed');
      addTearDown(() => deleteWhenFree(dir));
      final state = AppState(
        checkerFor: (_) => throw UnimplementedError(),
        // Never answers, so the jobs stay running.
        downloads: DownloadService(
          newClient: () => MockClient.streaming(
            (_, _) => Completer<http.StreamedResponse>().future,
          ),
        ),
        initial: LibraryData(
          projects: [linked, kept, fresh],
          settings: Settings(downloadFolder: dir.path),
        ),
      );

      state.handleNote(NoteAction.updateInstalled, null);

      expect(state.downloads.of(linked.id), isNotNull);
      expect(state.downloads.of(kept.id), isNotNull);
      expect(state.downloads.of(fresh.id), isNull);
    });

    group('Update installed and the install dialog', () {
      late Directory dir;

      setUp(
        () => dir = Directory.systemTemp.createTempSync('update_installed'),
      );
      tearDown(() => deleteWhenFree(dir));

      AppState answering(List<Project> projects) => AppState(
        checkerFor: (_) => throw UnimplementedError(),
        downloads: DownloadService(
          newClient: () => MockClient.streaming(
            (_, _) async =>
                http.StreamedResponse(Stream.value([97, 98, 99]), 200),
          ),
        ),
        initial: LibraryData(
          projects: projects,
          settings: Settings(downloadFolder: dir.path),
        ),
      );

      Project update(
        Release release, {
        String name = 'a',
        String? installed,
        String? downloaded,
      }) => fixtureProject(
        name,
        state: ProjectState.updateAvailable,
        release: release,
        installed: installed,
        downloaded: downloaded,
      );

      test('opens after the download for linked apps only', () async {
        final linked = update(fetchable('v2'), name: 'linked', installed: 'v1');
        final kept = update(fetchable('v2'), name: 'kept', downloaded: 'v1');
        final state = answering([linked, kept]);
        final opened = <String>[];
        state.installReady.listen(opened.add);

        state.handleNote(NoteAction.updateInstalled, null);
        await until(
          () => opened.isNotEmpty && state.byId(kept.id)!.downloadedTag == 'v2',
        );
        await pumpEventQueue();

        expect(opened, [linked.id]);
      });

      test('opens at once when the file is already here', () async {
        final release = fetchable('v2');
        final p = update(release, installed: 'v1').copyWith(
          downloadedFile: release.assets.single.fileName,
          downloadedTag: 'v2',
        );
        final state = answering([p]);
        final opened = <String>[];
        state.installReady.listen(opened.add);

        state.handleNote(NoteAction.updateInstalled, null);
        await pumpEventQueue();

        expect(opened, [p.id]);
        expect(state.downloads.of(p.id), isNull);
      });

      test('still opens after asking which file', () async {
        final release = fetchable('v2', ['a', 'b']);
        final p = update(release, installed: 'v1');
        final state = answering([p]);
        expect(state.needsFileChoice(p), isTrue);
        final opened = <String>[];
        state.installReady.listen(opened.add);

        state.handleNote(NoteAction.updateInstalled, null);
        await pumpEventQueue();
        expect(opened, [p.id]);

        await state.rememberFile(p, release, release.assets.first);
        await until(() => opened.length == 2);
        expect(opened, [p.id, p.id]);
      });
    });

    test('switched off, updates stay silent', () async {
      await stateFor([
        tracked('a'),
      ], const Settings(notificationsOn: false)).checkAll();
      expect(sent, isEmpty);
    });

    test('Skip on a notification stops the update counting', () async {
      final state = stateFor([tracked('a')], const Settings());
      await state.checkAll();
      state.handleNote(NoteAction.skip, sent.single.projectId, sent.single.tag);
      await pumpEventQueue();
      expect(state.updatesCount, 0);
    });

    test('Skip on an old notification leaves the newer release', () async {
      final state = stateFor([tracked('a')], const Settings());
      await state.checkAll();
      final old = sent.single;
      repos = {'a': released('v3.0.0')};
      await state.checkAll();
      state.handleNote(NoteAction.skip, old.projectId, old.tag);
      await pumpEventQueue();
      expect(state.updatesCount, 1);
    });

    test(
      'a refused token during a check leaves the summary to its end',
      () async {
        repos = {'a': released('v2.0.0'), 'b': released('v3.0.0')};
        late AppState state;
        state = AppState(
          clock: () => now,
          notify: (n) async => sent.add(n),
          initial: LibraryData(projects: [tracked('a'), tracked('b')]),
          checkerFor: (s) {
            state.accounts.tokenRejected(Host.github);
            return UpdateChecker(
              hosts: {Host.github: FakeHost(repos)},
              clock: () => fixedNow,
              window: s.window,
            );
          },
        );
        await state.checkAll();
        expect(sent.map((n) => n.title), [
          'GitHub token expired',
          '2 updates ready',
        ]);
      },
    );

    test(
      'a refused token warns once, an anonymous refusal not at all',
      () async {
        final state = stateWith(
          host: FakeHost(
            repos,
            fail: const {
              'a': HostError(HostErrorKind.unauthorized, 'access denied'),
            },
          ),
          clock: () => now,
          notify: (n) async => sent.add(n),
          data: LibraryData(projects: [tracked('a')]),
        );
        await state.checkAll();
        expect(sent, isEmpty);

        state.accounts.tokenRejected(Host.github);
        state.accounts.tokenRejected(Host.github);
        await pumpEventQueue();
        expect(sent.map((n) => n.title), ['GitHub token expired']);
        expect(sent.single.actions, [NoteAction.fixSettings]);
      },
    );

    test('taps that need a screen reach the shell', () async {
      final state = stateFor([tracked('a')], const Settings());
      final opened = expectLater(
        state.noteOpens,
        emits((NoteAction.open, 'x', null)),
      );
      state.handleNote(NoteAction.open, 'x');
      await opened;
    });

    group('with files', () {
      late Directory dir;

      setUp(() => dir = Directory.systemTemp.createTempSync('note_taps'));
      tearDown(() => deleteWhenFree(dir));

      /// What the server answers; a test can change it between tries.
      late int answer;

      AppState filesState(Project p, {int status = 200}) {
        answer = status;
        return AppState(
          clock: () => now,
          notify: (n) async => sent.add(n),
          checkerFor: (_) => throw UnimplementedError(),
          downloads: DownloadService(
            newClient: () => MockClient.streaming(
              (_, _) async =>
                  http.StreamedResponse(Stream.value([97, 98, 99]), answer),
            ),
          ),
          initial: LibraryData(
            projects: [p],
            settings: Settings(downloadFolder: dir.path),
          ),
        );
      }

      Project update(String tag) => fixtureProject(
        'a',
        state: ProjectState.updateAvailable,
        release: fetchable(tag),
      );

      test('downloading an older release keeps the latest announced', () async {
        final p = update('v2').copyWith(notifiedTag: 'v2');
        final state = filesState(p);
        final older = fetchable('v1');
        state.download(p, older, older.assets.single);
        await until(() => state.byId(p.id)!.downloadedTag == 'v1');
        expect(state.byId(p.id)!.notifiedTag, 'v2');
      });

      test('only a download nobody watched says it is done', () async {
        final p = update('v2');
        final state = filesState(p);
        state.download(p, p.latestRelease!, p.latestRelease!.assets.single);
        await until(() => state.byId(p.id)!.downloadedTag == 'v2');
        await pumpEventQueue();
        expect(sent, isEmpty, reason: 'started in the app, seen there');

        state.handleNote(NoteAction.download, p.id, 'v2');
        await until(() => sent.isNotEmpty);
        expect(sent.map((n) => n.title), ['a v2 downloaded']);
      });

      test(
        'Retry from a note says when it is done; Retry in the app does not',
        () async {
          final p = update('v2');
          final state = filesState(p, status: 404);
          state.download(p, p.latestRelease!, p.latestRelease!.assets.single);
          await until(() => sent.isNotEmpty);
          sent.clear();

          answer = 200;
          state.handleNote(NoteAction.retry, p.id);
          await until(() => sent.isNotEmpty);
          expect(sent.map((n) => n.title), ['a v2 downloaded']);

          final q = update('v3');
          final other = filesState(q, status: 404);
          other.handleNote(NoteAction.download, q.id, 'v3');
          await until(() => sent.length == 2);
          sent.clear();
          answer = 200;
          other.resumeDownload(q.id);
          await until(() => other.byId(q.id)!.downloadedTag == 'v3');
          await pumpEventQueue();
          expect(sent, isEmpty, reason: 'pressed in the app, seen there');
        },
      );

      test('a failed download offers Retry, which works with no job', () async {
        final p = update('v2');
        final state = filesState(p, status: 404);
        state.download(p, p.latestRelease!, p.latestRelease!.assets.single);
        await until(() => sent.isNotEmpty);
        expect(sent.single.title, "Couldn't download a");
        expect(sent.single.actions, [NoteAction.retry, NoteAction.details]);

        state.downloads.cancel(p.id);
        expect(state.downloads.of(p.id), isNull);
        state.handleNote(NoteAction.retry, p.id);
        expect(state.downloads.of(p.id), isNotNull);
        // Let the retry fail here: left running, it would read the next
        // test's answer and announce a download into that test's notes.
        await until(
          () => state.downloads.of(p.id)?.status == DownloadStatus.failed,
        );
      });

      test('Retry on a note whose download since worked opens it', () async {
        final p = update('v2').copyWith(downloadedTag: 'v2');
        final state = filesState(p);
        final opened = expectLater(
          state.noteOpens,
          emits((NoteAction.open, p.id, null)),
        );
        state.handleNote(NoteAction.retry, p.id);
        await opened;
        expect(state.downloads.of(p.id), isNull);
      });

      test('Install on a note whose file is gone opens the project', () async {
        final p = update('v2');
        final state = filesState(p);
        final sheets = <String>[];
        state.installReady.listen(sheets.add);
        final opened = expectLater(
          state.noteOpens,
          emits((NoteAction.open, p.id, null)),
        );
        state.handleNote(NoteAction.install, p.id);
        await opened;
        expect(sheets, isEmpty);
      });

      test('Install with the file here opens its sheet', () async {
        final name = fetchable('v2').assets.single.fileName;
        final p = update(
          'v2',
        ).copyWith(downloadedFile: '${dir.path}/$name', downloadedTag: 'v2');
        final state = filesState(p);
        final sheet = expectLater(state.installReady, emits(p.id));
        state.handleNote(NoteAction.install, p.id);
        await sheet;
      });

      test('install results reach the right channels', () async {
        final p = update('v2').copyWith(notifiedTag: 'v2');
        final state = filesState(p);
        final request = InstallRequest(
          projectId: p.id,
          projectName: p.name,
          file: 'a.msi',
          tag: 'v2',
          folder: dir.path,
          kind: AppKind.installer,
        );
        state.installs.onInstalled!(
          request,
          const InstalledApp(kind: AppKind.installer, version: 'v2'),
        );
        state.installs.onUnwatchedFailure!(
          request,
          const InstallFailure('disk full', 'free some space'),
        );
        await until(() => sent.length == 2);
        await pumpEventQueue();
        expect(sent.map((n) => (n.title, n.channel)), [
          ('a v2 installed', NoteChannel.downloads),
          ("Couldn't install a", NoteChannel.problems),
        ]);
      });
    });

    test('a prompt that fails still reads the answer', () async {
      final state = AppState(
        notificationsAllowed: () async => false,
        askNotifications: () async => throw Exception('no window'),
        checkerFor: (_) => throw UnimplementedError(),
      );
      await state.allowNotifications();
      expect(state.notificationsBlocked, isTrue);
    });

    test('blocked status follows the system, quietly when unchanged', () async {
      var allowed = true;
      final state = AppState(
        notificationsAllowed: () async => allowed,
        checkerFor: (_) => throw UnimplementedError(),
      );
      var changes = 0;
      state.addListener(() => changes++);
      await state.refreshNotificationStatus();
      expect(changes, 0);
      allowed = false;
      await state.refreshNotificationStatus();
      expect((state.notificationsBlocked, changes), (true, 1));
    });
  });
}
