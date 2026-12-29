import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/asset_picker.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/services/update_checker.dart';

import '../fixtures.dart';

const _sum = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

Project _project(
  Directory dir, {
  InstalledApp? app,
  bool auto = true,
  ProjectState state = ProjectState.updateAvailable,
  List<Asset>? assets,
  String? downloaded,
  String? sha,
}) {
  final base = fixtureProject('app');
  final file = currentTarget().os == 'windows' ? 'app.msi' : 'app.AppImage';
  return Project(
    id: base.id,
    host: base.host,
    owner: base.owner,
    name: base.name,
    stars: base.stars,
    state: state,
    app: app,
    autoDownload: auto,
    autoInstall: auto,
    downloadFolder: dir.path,
    downloadedFile: downloaded,
    downloadedTag: downloaded == null ? null : 'v2',
    downloadedSha256: sha,
    releaseDates: {
      'v1': fixedNow.subtract(const Duration(days: 60)),
      'v1.5': fixedNow.subtract(const Duration(days: 30)),
    },
    latestRelease: Release(
      tag: 'v2',
      publishedAt: fixedNow,
      assets:
          assets ??
          [Asset(fileName: file, sizeBytes: 3, url: 'https://dl/$file')],
    ),
  );
}

const _msi = InstalledApp(
  kind: AppKind.installer,
  type: InstallerType.msi,
  version: 'v1',
);

void main() {
  late Directory dir;
  late List<Map<String, String>?> launched;
  var listed = 0;
  var running = '';
  var now = fixedNow;

  setUp(() {
    now = fixedNow;
    dir = Directory.systemTemp.createTempSync('auto_install');
    launched = [];
    listed = 0;
    running = '';
  });
  tearDown(() => deleteWhenFree(dir));

  AppState stateFor(
    Project project, {
    List<Release>? releases,
    bool background = false,
  }) => stateWith(
    background: background,
    hosts: () => releases == null
        ? throw UnimplementedError()
        : {
            Host.github: FakeHost({project.name: repoInfo(releases)}),
          },
    checkClock: () => now,
    downloads: DownloadService(
      newClient: () => MockClient.streaming(
        (_, _) async => http.StreamedResponse(Stream.value([97, 98, 99]), 200),
      ),
    ),
    installs: InstallService(
      os: 'windows',
      run: (exe, args, {environment}) async {
        if (environment?['RU_FILE'] != null) launched.add(environment);
        if (args.contains('-tf')) listed++;
        if (args.contains('-xf')) {
          File(p.join(args.last, 'app.exe')).createSync();
        }
        return ProcessResult(0, 0, exe.endsWith('reg.exe') ? '' : running, '');
      },
    ),
    data: LibraryData(projects: [project]),
  );

  /// Waits for an install to start and end, so no job outlives its
  /// test.
  Future<void> ranInstall(AppState state, String id) => until(() {
    final job = state.installs.of(id);
    return launched.isNotEmpty &&
        (job == null ||
            job.status == InstallStatus.done ||
            job.status == InstallStatus.failed);
  });

  String file(String name) =>
      (File(p.join(dir.path, name))..writeAsStringSync('abc')).path;

  test('deleting after install covers an APK as well as an archive', () async {
    for (final (name, kind, type, gone) in [
      ('a.apk', AppKind.installer, InstallerType.apk, true),
      ('a.zip', AppKind.portable, null, true),
      ('a.msi', AppKind.installer, InstallerType.msi, false),
    ]) {
      final path = file(name);
      final project = _project(dir, auto: false, downloaded: path);
      final state = stateFor(project);
      await state.updateSettings(
        state.settings.copyWith(deleteAfterInstall: true),
      );

      state.installs.onInstalled!(
        InstallRequest(
          projectId: project.id,
          projectName: 'app',
          file: path,
          tag: 'v2',
          folder: dir.path,
          kind: kind,
          type: type,
        ),
        InstalledApp(kind: kind, version: 'v2'),
      );
      await until(() => state.byId(project.id)!.installedVersion == 'v2');

      expect(File(path).existsSync(), !gone, reason: name);
      expect(
        state.byId(project.id)!.downloadedFile,
        gone ? isNull : path,
        reason: name,
      );
    }
  });

  group('download only', () {
    test('a zip with nothing to run turns it on and hides Install', () async {
      final zip = Asset(
        fileName: 'driver_adpkg.zip',
        sizeBytes: 3,
        url: 'https://dl/driver_adpkg.zip',
      );
      final project = _project(dir, auto: false, assets: [zip]);
      final state = stateFor(project);

      state.download(project, project.latestRelease!, zip);
      await until(() => state.byId(project.id)!.downloadOnly);

      final p = state.byId(project.id)!;
      expect(p.downloadOnly, isTrue);
      expect(state.installLabel(p), isNull);
    });

    Asset zipAsset() => const Asset(
      fileName: 'driver_adpkg.zip',
      sizeBytes: 3,
      url: 'https://dl/driver_adpkg.zip',
    );

    test('a zip with a program inside stays installable', () async {
      running = 'app/app.exe\napp/readme.txt';
      final project = _project(dir, auto: false, assets: [zipAsset()]);
      final state = stateFor(project);

      state.download(project, project.latestRelease!, zipAsset());
      await until(() => state.byId(project.id)!.checkedFile != null);

      expect(state.byId(project.id)!.downloadOnly, isFalse);
    });

    test(
      'download then install of such a zip opens no install dialog',
      () async {
        final project = _project(dir, auto: false, assets: [zipAsset()]);
        final state = stateFor(project);
        final asked = <String>[];
        state.installReady.listen(asked.add);

        state.downloadThenInstall(project, project.latestRelease!, zipAsset());
        await until(() => state.byId(project.id)!.downloadOnly);
        await pumpEventQueue();

        expect(state.byId(project.id)!.downloadOnly, isTrue);
        expect(asked, isEmpty);
      },
    );

    test(
      'a file downloaded before is sorted at launch, no check needed',
      () async {
        final project = _project(
          dir,
          auto: false,
          downloaded: file('driver_adpkg.zip'),
        );
        final state = stateFor(project);

        await state.checkDownloads();

        expect(state.byId(project.id)!.downloadOnly, isTrue);
      },
    );

    test('switching it off sticks across a restart', () async {
      final project = _project(
        dir,
        auto: false,
        downloaded: file('driver_adpkg.zip'),
      );
      final state = stateFor(project);
      await state.setDownloadOnly(project.id, false);
      await state.runAutomatic();
      final saved = state.byId(project.id)!;
      expect(saved.downloadOnly, isFalse);

      final restarted = stateFor(Project.fromJson(saved.toJson()));
      await restarted.runAutomatic();
      expect(restarted.byId(project.id)!.downloadOnly, isFalse);
    });

    test('the switch hides Install and turns Auto-install off', () async {
      final project = _project(dir, app: _msi, downloaded: file('app.msi'));
      final state = stateFor(project);
      expect(state.canInstall(project), isTrue);

      await state.setDownloadOnly(project.id, true);

      final p = state.byId(project.id)!;
      expect((state.canInstall(p), p.autoInstall), (false, false));
      expect(Project.fromJson(p.toJson()).downloadOnly, isTrue);
    }, skip: windowsOnly);
  });

  group('the switch', () {
    test('is allowed before a first install', () async {
      final project = _project(dir, auto: false, state: ProjectState.upToDate);
      final state = stateFor(project);

      await state.setAutoInstallFor([project.id], true);

      expect(state.byId(project.id)!.autoInstall, isTrue);
    });

    test('is refused for an installer that needs a window', () async {
      final project = _project(
        dir,
        auto: false,
        state: ProjectState.upToDate,
        app: const InstalledApp(
          kind: AppKind.installer,
          type: InstallerType.other,
          version: 'v2',
        ),
      );
      final state = stateFor(project);

      await state.setAutoInstallFor([project.id], true);

      expect(state.byId(project.id)!.autoInstall, isFalse);
    });

    test('is refused for a package, which asks for a password', () async {
      final project = _project(
        dir,
        auto: false,
        state: ProjectState.upToDate,
        app: const InstalledApp(
          kind: AppKind.installer,
          type: InstallerType.deb,
          version: 'v2',
        ),
      );
      final state = stateFor(project);

      await state.setAutoInstallFor([project.id], true);

      expect(state.byId(project.id)!.autoInstall, isFalse);
    });

    test('turns auto-download on and locks it there', () async {
      final project = _project(
        dir,
        auto: false,
        state: ProjectState.upToDate,
        app: _msi,
      );
      final state = stateFor(project);

      await state.setAutoInstallFor([project.id], true);
      expect(state.byId(project.id)!.autoDownload, isTrue);

      await state.setAutoDownload(project.id, false);
      expect(state.byId(project.id)!.autoDownload, isTrue);

      await state.setAutoInstallFor([project.id], false);
      expect(state.byId(project.id)!.autoDownload, isTrue, reason: 'left on');
      await state.setAutoDownload(project.id, false);
      expect(state.byId(project.id)!.autoDownload, isFalse, reason: 'unlocked');
    });
  });

  test(
    'unticking a platform makes the next one\'s file the main one',
    () async {
      final win = file('app.zip');
      final apk = file('app.apk');
      final project =
          _project(
            dir,
            auto: false,
            state: ProjectState.upToDate,
            assets: const [
              Asset(fileName: 'app-win64.zip', sizeBytes: 3, url: 'https://a'),
              Asset(fileName: 'app.apk', sizeBytes: 3, url: 'https://b'),
            ],
          ).copyWith(
            platforms: ['windows', 'android'],
            downloadedFile: win,
            downloadedTag: 'v2',
            extraFiles: {'android': ExtraFile(apk, 'v2')},
          );
      final state = stateFor(project);

      await state.setProjectPlatforms(project.id, ['android']);

      final now = state.byId(project.id)!;
      expect(now.downloadedFile, apk);
      expect(now.downloadedTag, 'v2');
      expect(now.extraFiles, isEmpty);
      expect(state.readyToInstall(now), isFalse);
      expect(File(win).existsSync(), isTrue, reason: 'only forgotten');
    },
  );

  group('auto-download', () {
    test('fetches an offered update and stops there', () async {
      final project = _project(dir).copyWith(autoInstall: false);
      final state = stateFor(project);

      await state.setAutoDownload(project.id, true);
      await until(() => state.byId(project.id)!.downloadedTag == 'v2');

      expect(state.byId(project.id)!.downloadedTag, 'v2');
      await pumpEventQueue();
      expect(state.installs.of(project.id), isNull);
      expect(launched, isEmpty);
    });

    test('waits for the app to open: a background task would die', () async {
      final project = _project(dir).copyWith(autoInstall: false);
      final state = stateFor(project, background: true);

      await state.setAutoDownload(project.id, true);
      expect(state.downloads.of(project.id), isNull);

      expect(state.byId(project.id)!.downloadedTag, isNull);
      expect(
        state.byId(project.id)!.state,
        ProjectState.updateAvailable,
        reason: 'still on offer when the app opens',
      );
    });

    test('leaves a release still inside the wait time alone', () async {
      final project = _project(
        dir,
        state: ProjectState.maturing,
      ).copyWith(autoInstall: false);
      final state = stateFor(project);

      await state.setAutoDownload(project.id, true);
      expect(state.downloads.of(project.id), isNull);

      expect(state.byId(project.id)!.downloadedTag, isNull);
    });

    test('asks once when several files fit, and remembers', () async {
      final project = _project(
        dir,
        assets: const [
          Asset(fileName: 'app-2-a.msi', sizeBytes: 1, url: 'https://a'),
          Asset(fileName: 'app-2-b.msi', sizeBytes: 1, url: 'https://b'),
          Asset(fileName: 'app-2-a.AppImage', sizeBytes: 1, url: 'https://c'),
          Asset(fileName: 'app-2-b.AppImage', sizeBytes: 1, url: 'https://d'),
          Asset(fileName: 'app-2-a.dmg', sizeBytes: 1, url: 'https://e'),
          Asset(fileName: 'app-2-b.dmg', sizeBytes: 1, url: 'https://f'),
        ],
      ).copyWith(autoInstall: false);
      final state = stateFor(project);
      final asked = <String>[];
      state.installReady.listen(asked.add);

      await state.setAutoDownload(project.id, true);
      await state.setAutoDownload(project.id, true);
      await until(() => asked.isNotEmpty);
      await pumpEventQueue();

      expect(asked, [project.id], reason: 'once, however often it runs');
    });
  });

  group('turning auto-download on', () {
    Release release(String tag, Duration age, {List<Asset>? assets}) {
      final ext = currentTarget().os == 'windows' ? 'msi' : 'AppImage';
      return Release(
        tag: tag,
        publishedAt: fixedNow.subtract(age),
        assets:
            assets ??
            [
              Asset(
                fileName: 'app-$tag.$ext',
                sizeBytes: 3,
                url: 'https://dl/app-$tag.$ext',
              ),
            ],
      );
    }

    Project baseline(String seen) => _project(
      dir,
      auto: false,
      state: ProjectState.upToDate,
    ).copyWith(seenVersion: seen);

    test('downloads the newest mature release right away', () async {
      final project = baseline('v3');
      final state = stateFor(
        project,
        releases: [
          release('v2', const Duration(days: 3)),
          release('v3', const Duration(hours: 1)),
        ],
      );

      await state.setAutoDownload(project.id, true);
      await until(() => state.byId(project.id)!.downloadedTag == 'v2');

      expect(state.byId(project.id)!.downloadedTag, 'v2');
    });

    test('with nothing mature, downloads once it matures', () async {
      final project = baseline('v3');
      final state = stateFor(
        project,
        releases: [release('v3', const Duration(hours: 1))],
      );

      await state.setAutoDownload(project.id, true);
      expect(state.downloads.of(project.id), isNull);
      expect(state.byId(project.id)!.downloadedTag, isNull);

      now = fixedNow.add(const Duration(days: 2));
      await state.checkOne(project.id);
      await until(() => state.byId(project.id)!.downloadedTag == 'v3');
      expect(state.byId(project.id)!.downloadedTag, 'v3');
    });

    test('fetches a release even after the user skipped it', () async {
      final project = _project(
        dir,
        auto: false,
        state: ProjectState.updateAvailable,
      ).copyWith(seenVersion: 'v1');
      final state = stateFor(
        project,
        releases: [release('v2', const Duration(days: 3))],
      );

      await state.markSeen(project.id);
      await state.setAutoDownload(project.id, true);
      await until(() => state.byId(project.id)!.downloadedTag == 'v2');

      expect(state.byId(project.id)!.downloadedTag, 'v2');
    });

    // Without a due check, a launch would leave it waiting a whole interval.
    test('a launch checks a project missing its file right away', () async {
      final project = _project(
        dir,
        state: ProjectState.upToDate,
      ).copyWith(autoInstall: false, seenVersion: 'v2');
      final state = stateFor(
        project,
        releases: [release('v2', const Duration(days: 3))],
      );

      await state.checkMissing();
      await until(() => state.byId(project.id)!.downloadedTag == 'v2');

      expect(state.byId(project.id)!.downloadedTag, 'v2');
    });

    test('a downloaded file deleted from disk is fetched again', () async {
      final v2 = release('v2', const Duration(days: 3));
      final project = baseline('v2').copyWith(
        autoDownload: true,
        downloadedFile: p.join(dir.path, 'gone', v2.assets.single.fileName),
        downloadedTag: 'v2',
      );
      final state = stateFor(project, releases: [v2]);

      await state.checkOne(project.id);
      await until(() {
        final f = state.byId(project.id)!.downloadedFile;
        return f != null && File(f).existsSync();
      });

      final now = state.byId(project.id)!;
      expect(now.downloadedTag, 'v2');
      expect(File(now.downloadedFile!).existsSync(), isTrue);
    });

    test('a release with no file for this device is not an update', () async {
      final project = baseline('v2');
      final state = stateFor(
        project,
        releases: [release('v2', const Duration(days: 3), assets: const [])],
      );

      await state.setAutoDownload(project.id, true);
      await until(() => state.byId(project.id)!.state == ProjectState.upToDate);

      expect(state.byId(project.id)!.state, ProjectState.upToDate);
    });

    test('a side release seen last does not hide the app build', () async {
      // Auto-download is on, nothing is held, and the last check picked a
      // newer release that has no file for this device.
      Asset asset(String name) =>
          Asset(fileName: name, sizeBytes: 3, url: 'https://dl/$name');
      final build = release('build-457', const Duration(days: 3));
      final side = [
        release(
          'lichii-tester',
          const Duration(days: 2),
          assets: [asset('lichii-tester.apk')],
        ),
        release(
          'moltenvk-1.4.1-ryujinx',
          const Duration(days: 1),
          assets: [asset('MoltenVK-macOS.tar')],
        ),
      ];
      // This state has the real InstallService: nothing may install.
      final project = _project(
        dir,
        state: ProjectState.upToDate,
      ).copyWith(seenVersion: side.last.tag, autoInstall: false);
      late final AppState state;
      state = AppState(
        checkerFor: (s) => UpdateChecker(
          hosts: {
            Host.github: FakeHost({
              project.name: repoInfo([build, ...side]),
            }),
          },
          clock: () => now,
          window: s.window,
          hasFile: state.hasFileFor,
        ),
        downloads: DownloadService(
          newClient: () => MockClient.streaming(
            (_, _) async =>
                http.StreamedResponse(Stream.value([97, 98, 99]), 200),
          ),
        ),
        initial: LibraryData(
          projects: [project],
          settings: Settings(downloadFolder: dir.path),
        ),
      );

      await state.checkOne(project.id);
      await until(() => state.byId(project.id)!.downloadedTag == 'build-457');

      final after = state.byId(project.id)!;
      expect(after.latestRelease?.tag, 'build-457');
      expect(after.downloadedTag, 'build-457');
    });

    test('a file from beyond the checked list keeps its date', () async {
      final project = baseline('v3');
      final ancient = release('alpha', const Duration(days: 400));
      final state = stateFor(
        project,
        releases: [release('v3', const Duration(days: 3))],
      );
      await state.setAutoDownload(project.id, true);
      await until(() => state.byId(project.id)!.downloadedTag == 'v3');

      state.download(state.byId(project.id)!, ancient, ancient.assets.single);
      await until(() => state.byId(project.id)!.downloadedTag == 'alpha');
      expect(
        state.byId(project.id)!.releaseDates['alpha'],
        ancient.publishedAt,
      );
      await state.checkOne(project.id);
      await until(() => state.byId(project.id)!.downloadedTag == 'v3');

      expect(state.byId(project.id)!.downloadedTag, 'v3');
    });

    test('going back to an older file fetches the latest again', () async {
      final project = baseline('v3');
      final old = release('v2', const Duration(days: 9));
      final state = stateFor(
        project,
        releases: [old, release('v3', const Duration(days: 3))],
      );

      await state.setAutoDownload(project.id, true);
      await until(() => state.byId(project.id)!.downloadedTag == 'v3');
      expect(state.byId(project.id)!.downloadedTag, 'v3');

      state.download(state.byId(project.id)!, old, old.assets.single);
      await until(() => state.byId(project.id)!.downloadedTag == 'v2');
      await state.checkOne(project.id);
      await until(() => state.byId(project.id)!.downloadedTag == 'v3');

      expect(state.byId(project.id)!.downloadedTag, 'v3');
    });

    test('asks again after being switched off and on', () async {
      final project = baseline('v2');
      final state = stateFor(
        project,
        releases: [
          release(
            'v2',
            const Duration(days: 3),
            assets: const [
              Asset(fileName: 'app-2-a.msi', sizeBytes: 1, url: 'https://a'),
              Asset(fileName: 'app-2-b.msi', sizeBytes: 1, url: 'https://b'),
              Asset(
                fileName: 'app-2-a.AppImage',
                sizeBytes: 1,
                url: 'https://c',
              ),
              Asset(
                fileName: 'app-2-b.AppImage',
                sizeBytes: 1,
                url: 'https://d',
              ),
              Asset(fileName: 'app-2-a.dmg', sizeBytes: 1, url: 'https://e'),
              Asset(fileName: 'app-2-b.dmg', sizeBytes: 1, url: 'https://f'),
            ],
          ),
        ],
      );
      final asked = <String>[];
      state.installReady.listen(asked.add);

      await state.setAutoDownload(project.id, true);
      await state.setAutoDownload(project.id, false);
      await state.setAutoDownload(project.id, true);
      await until(() => asked.length == 2);
      await pumpEventQueue();

      expect(asked, [project.id, project.id]);
    });

    test('asks when several files fit', () async {
      final project = baseline('v2');
      final state = stateFor(
        project,
        releases: [
          release(
            'v2',
            const Duration(days: 3),
            assets: const [
              Asset(fileName: 'app-2-a.msi', sizeBytes: 1, url: 'https://a'),
              Asset(fileName: 'app-2-b.msi', sizeBytes: 1, url: 'https://b'),
              Asset(
                fileName: 'app-2-a.AppImage',
                sizeBytes: 1,
                url: 'https://c',
              ),
              Asset(
                fileName: 'app-2-b.AppImage',
                sizeBytes: 1,
                url: 'https://d',
              ),
              Asset(fileName: 'app-2-a.dmg', sizeBytes: 1, url: 'https://e'),
              Asset(fileName: 'app-2-b.dmg', sizeBytes: 1, url: 'https://f'),
            ],
          ),
        ],
      );
      final asked = <String>[];
      state.installReady.listen(asked.add);

      await state.setAutoDownload(project.id, true);
      await until(() => asked.isNotEmpty);
      await pumpEventQueue();

      expect(asked, [project.id]);
    });

    test('turning auto-install on does the same', () async {
      final project = _project(
        dir,
        auto: false,
        state: ProjectState.installed,
        app: _msi,
      );
      final state = stateFor(
        project,
        releases: [release('v2', const Duration(days: 3))],
      );

      await state.setAutoInstallFor([project.id], true);
      // The install follows the download; waiting keeps it in this test.
      await ranInstall(state, project.id);

      expect(state.byId(project.id)!.downloadedTag, 'v2');
    }, skip: windowsOnly);
  });

  group('auto-install', () {
    Project ready({String? sha}) =>
        _project(dir, app: _msi, downloaded: file('app.msi'), sha: sha);

    test('runs silently with no sheet, and cleans up after itself', () async {
      final project = ready(sha: _sum);
      final state = stateFor(project);

      await state.setAutoInstallFor([project.id], true);
      await ranInstall(state, project.id);

      expect(launched.single!['RU_ARGS'], contains('/passive'));
      expect(state.installs.of(project.id), isNull);
      expect(state.byId(project.id)!.installedVersion, 'v2');
    }, skip: windowsOnly);

    test('a first silent installer runs with no sheet', () async {
      final project = _project(dir, downloaded: file('app.msi'), sha: _sum);
      final state = stateFor(project);
      final asked = <String>[];
      state.installReady.listen(asked.add);

      await state.runAutomatic();
      await ranInstall(state, project.id);

      expect(asked, isEmpty);
      expect(launched.single!['RU_ARGS'], contains('/passive'));
      expect(state.byId(project.id)!.installedVersion, 'v2');
      expect(state.byId(project.id)!.autoInstall, isTrue);
    }, skip: windowsOnly);

    test('a pause holds auto-install until it ends', () async {
      final project = _project(dir, downloaded: file('app.msi'), sha: _sum);
      final state = stateFor(project);
      await state.updateSettings(
        state.settings.copyWith(pausedUntil: DateTime(9999)),
      );

      await state.runAutomatic();
      expect(state.installs.of(project.id), isNull);
      expect(launched, isEmpty);

      state.pause(CheckPause.off);
      await state.runAutomatic();
      await ranInstall(state, project.id);
      expect(launched, hasLength(1));
    }, skip: windowsOnly);

    test('a download that ends during a pause waits too', () async {
      const apk = Asset(fileName: 'a.apk', sizeBytes: 3, url: 'https://dl/a');
      const msi = Asset(fileName: 'a.msi', sizeBytes: 3, url: 'https://dl/b');
      final project = _project(
        dir,
        assets: const [msi, apk],
      ).copyWith(platforms: ['windows', 'android']);
      final state = stateFor(project);
      await state.updateSettings(
        state.settings.copyWith(pausedUntil: DateTime(9999)),
      );

      state.download(project, project.latestRelease!, msi);
      // The other platform's file only follows once the install was decided.
      await until(() => state.byId(project.id)!.extraFiles.isNotEmpty);

      expect(state.byId(project.id)!.downloadedTag, 'v2');
      expect(state.installs.of(project.id), isNull);
      expect(launched, isEmpty);
    }, skip: windowsOnly);

    test('not knowing whether the app runs holds the install', () async {
      for (final failure in [
        const ProcessException('powershell', []),
        const InstallFailure('powershell stopped answering.', ''),
        null,
      ]) {
        final project = _project(
          dir,
          app: InstalledApp(
            kind: _msi.kind,
            type: _msi.type,
            version: _msi.version,
            folder: dir.path,
          ),
          downloaded: file('app.msi'),
        );
        final state = stateWith(
          installs: InstallService(
            os: 'windows',
            run: (_, _, {environment}) async =>
                failure == null ? ProcessResult(0, 1, '', '') : throw failure,
          ),
          data: LibraryData(projects: [project]),
        );
        await state.runAutomatic();
        expect(state.installs.of(project.id), isNull);
        expect(state.readyToInstall(state.byId(project.id)!), isTrue);
      }
    }, skip: windowsOnly);

    test(
      'the Settings switch holds every install and keeps project choices',
      () async {
        final project = _project(dir, downloaded: file('app.msi'), sha: _sum);
        final state = stateFor(project);
        final asked = <String>[];
        state.installReady.listen(asked.add);
        await state.updateSettings(state.settings.copyWith(autoInstall: false));

        await state.runAutomatic();
        expect(state.installs.of(project.id), isNull);
        expect(launched, isEmpty);
        expect(asked, isEmpty);
        expect(state.byId(project.id)!.autoInstall, isTrue);

        await state.updateSettings(state.settings.copyWith(autoInstall: true));
        await state.runAutomatic();
        await ranInstall(state, project.id);
        expect(launched, hasLength(1));
      },
      skip: windowsOnly,
    );

    test('a method switched off waits while the others install', () async {
      running = 'app/app.exe\napp/tool.exe';
      final msi = _project(dir, downloaded: file('app.msi'), sha: _sum);
      final off = stateFor(msi);
      await off.updateSettings(
        off.settings.copyWith(autoInstallOff: [AutoMethod.msi]),
      );
      await off.runAutomatic();
      expect(off.installs.of(msi.id), isNull);
      expect(launched, isEmpty);
      expect(off.byId(msi.id)!.autoInstall, isTrue);

      // A first portable app with two programs would open the sheet; off,
      // it waits quietly instead.
      final zip = _project(dir, downloaded: file('app.zip'));
      final quiet = stateFor(zip);
      final asked = <String>[];
      quiet.installReady.listen(asked.add);
      await quiet.updateSettings(
        quiet.settings.copyWith(autoInstallOff: [AutoMethod.portable]),
      );
      await quiet.runAutomatic();
      expect(asked, isEmpty);

      final other = stateFor(msi);
      await other.updateSettings(
        other.settings.copyWith(autoInstallOff: [AutoMethod.portable]),
      );
      await other.runAutomatic();
      await ranInstall(other, msi.id);
      expect(launched, hasLength(1));
    }, skip: windowsOnly);

    test(
      'a bare .exe of a portable app follows the Portable switch',
      () async {
        final project = _project(
          dir,
          app: InstalledApp(
            kind: AppKind.portable,
            version: 'v1',
            folder: p.join(dir.path, 'app'),
            executable: p.join(dir.path, 'app', 'tool.exe'),
          ),
          downloaded: file('tool.exe'),
        );
        final state = stateFor(project);
        await state.updateSettings(
          state.settings.copyWith(autoInstallOff: [AutoMethod.portable]),
        );
        await state.runAutomatic();
        expect(state.installs.of(project.id), isNull);
        expect(state.byId(project.id)!.installedVersion, 'v1');
      },
      skip: windowsOnly,
    );

    test('switching auto-install back on installs at once', () async {
      final project = _project(dir, downloaded: file('app.msi'), sha: _sum);
      final state = stateFor(project);
      await state.updateSettings(state.settings.copyWith(autoInstall: false));
      await state.runAutomatic();
      expect(state.installs.of(project.id), isNull);
      expect(launched, isEmpty);

      await state.updateSettings(state.settings.copyWith(autoInstall: true));
      await ranInstall(state, project.id);
      expect(launched, hasLength(1));
    }, skip: windowsOnly);

    test('a first install with questions opens the sheet', () async {
      final project = _project(dir, downloaded: file('plain-setup.exe'));
      final state = stateFor(project);
      final asked = <String>[];
      state.installReady.listen(asked.add);

      await state.runAutomatic();
      await until(() => asked.isNotEmpty);

      expect(asked, [project.id]);
      expect(launched, isEmpty);
    }, skip: windowsOnly);

    test('a first portable app takes the Desktop shortcut setting', () async {
      running = 'app/app.exe\napp/readme.txt';
      final project = _project(dir, downloaded: file('app.zip'));
      final state = stateFor(project);
      await state.updateSettings(
        state.settings.copyWith(desktopShortcut: true),
      );
      final asked = <String>[];
      state.installReady.listen(asked.add);

      await state.runAutomatic();
      await until(() => state.byId(project.id)!.app != null);

      expect(asked, isEmpty);
      expect(state.byId(project.id)!.app?.desktop, isTrue);
    }, skip: windowsOnly);

    test('a window installer turns it off once installed by hand', () async {
      final project = _project(dir, downloaded: file('plain-setup.exe'));
      final state = stateFor(project);

      state.install(
        project,
        kind: AppKind.installer,
        type: InstallerType.other,
      );
      await until(
        () => state.installs.of(project.id)?.status == InstallStatus.unsure,
      );
      state.installs.answer(project.id, installed: true);
      await until(() => state.byId(project.id)!.app != null);

      final p2 = state.byId(project.id)!;
      expect(p2.app, isNotNull);
      expect(p2.autoInstall, isFalse);
    });

    test('passes started together run one after another', () async {
      running = 'app/app.exe';
      final project = _project(
        dir,
        app: const InstalledApp(kind: AppKind.portable, version: 'v1'),
        downloaded: file('app.zip'),
        sha: 'different',
      );
      final state = stateFor(project);

      await Future.wait([for (var i = 0; i < 5; i++) state.runAutomatic()]);

      expect(listed, 2, reason: 'one pass, then one more for the rest');
    }, skip: windowsOnly);

    test('a bad checksum stops it and leaves it ready', () async {
      final project = ready(sha: 'different');
      final state = stateFor(project);

      await state.setAutoInstallFor([project.id], true);

      expect(launched, isEmpty);
      expect(state.readyToInstall(state.byId(project.id)!), isTrue);
    }, skip: windowsOnly);

    test('a running app is left alone until a later run', () async {
      final folder = p.join(dir.path, 'installed');
      running = p.join(folder, 'app.exe');
      const base = _msi;
      final project = _project(
        dir,
        app: InstalledApp(
          kind: base.kind,
          type: base.type,
          version: base.version,
          folder: folder,
        ),
        downloaded: file('app.msi'),
      );
      final state = stateFor(project);

      await state.setAutoInstallFor([project.id], true);
      expect(launched, isEmpty);
      expect(state.installs.of(project.id), isNull, reason: 'no red card');

      running = '';
      await state.setAutoInstallFor([project.id], true);
      await ranInstall(state, project.id);
      expect(launched, hasLength(1));
    }, skip: windowsOnly);

    test('an installer that became unknown stays ready', () async {
      final project = _project(
        dir,
        app: _msi,
        downloaded: file('plain-setup.exe'),
      );
      final state = stateFor(project);

      await state.setAutoInstallFor([project.id], true);

      expect(state.installs.of(project.id), isNull);
      expect(launched, isEmpty);
    }, skip: windowsOnly);

    test('a pause takes back an installer still waiting its turn', () async {
      final gate = Completer<void>();
      final projects = [
        for (final name in ['running', 'queued', 'asked-for'])
          fixtureProject(
            name,
          ).copyWith(downloadedFile: file('$name.msi'), downloadedTag: 'v2'),
      ];
      final started = <String>[];
      final state = stateWith(
        installs: InstallService(
          os: 'windows',
          run: (exe, args, {environment}) async {
            if (environment?['RU_ARGS'] case final arguments?) {
              started.add(arguments);
              await gate.future;
            }
            return ProcessResult(0, 0, '', '');
          },
        ),
        data: LibraryData(projects: projects),
      );
      for (final project in projects) {
        state.install(
          project,
          kind: AppKind.installer,
          type: InstallerType.msi,
          silent: true,
          watched: project.name == 'asked-for',
        );
      }
      await until(() => started.isNotEmpty);
      state.pause(CheckPause.always);
      expect(
        [for (final x in projects) state.installs.of(x.id) != null],
        [true, false, true],
      );

      gate.complete();
      await until(
        () =>
            state.installs.of(projects.last.id)!.status == InstallStatus.unsure,
      );
      expect(started, hasLength(2));
    });

    group('a switch flipped while the installed app is looked for', () {
      late Completer<void> gate;
      late AppState state;
      late Future<void> pass;
      final id = fixtureProject('app').id;

      /// Holds an auto-install pass where it asks whether the app is running.
      Future<void> hold({
        List<Project> others = const [],
        List<Asset>? assets,
        List<String>? platforms,
      }) async {
        gate = Completer<void>();
        var asked = false;
        final project = _project(
          dir,
          app: InstalledApp(
            kind: _msi.kind,
            type: _msi.type,
            version: _msi.version,
            folder: p.join(dir.path, 'installed'),
          ),
          downloaded: file('app.msi'),
          assets: assets,
        ).copyWith(platforms: platforms);
        state = stateWith(
          downloads: DownloadService(
            newClient: () => MockClient((_) async => http.Response('abc', 200)),
          ),
          installs: InstallService(
            os: 'windows',
            run: (exe, args, {environment}) async {
              // Only the first look finds nothing running.
              final first = !asked;
              asked = true;
              await gate.future;
              final exe = p.join(dir.path, 'installed', 'app.exe');
              return ProcessResult(0, 0, first ? '' : exe, '');
            },
          ),
          data: LibraryData(projects: [project, ...others]),
        );
        pass = state.runAutomatic();
        await until(() => asked);
      }

      test('its own auto-install: nothing installs', () async {
        await hold();
        final off = state.setAutoInstallFor([id], false);
        gate.complete();
        await Future.wait([pass, off]);
        expect(state.installs.of(id), isNull);
        expect(state.byId(id)!.installedVersion, 'v1');
      }, skip: windowsOnly);

      test(
        'a newer file in the same place is not installed unseen',
        () async {
          await hold();
          const asset = Asset(
            fileName: 'app.msi',
            sizeBytes: 3,
            url: 'https://dl/app.msi',
          );
          state.download(state.byId(id)!, rel('v3', Duration.zero), asset);
          await until(() => state.byId(id)!.downloadedTag == 'v3');
          expect(state.byId(id)!.downloadedFile, file('app.msi'));
          gate.complete();
          await pass;
          await pumpEventQueue();
          expect(state.installs.of(id), isNull);
        },
        skip: windowsOnly,
      );

      test('a pause: the other platform\'s file waits too', () async {
        const assets = [
          Asset(fileName: 'app.msi', sizeBytes: 3, url: 'https://dl/app.msi'),
          Asset(fileName: 'a.apk', sizeBytes: 3, url: 'https://dl/a.apk'),
        ];
        await hold(assets: assets, platforms: ['windows', 'android']);
        expect(state.hasMissing(state.byId(id)!), isTrue);
        state.pause(CheckPause.always);
        gate.complete();
        await pass;
        expect(state.downloads.of(id), isNull);
        expect(state.installs.of(id), isNull);
      }, skip: windowsOnly);

      test('auto-download of the next project: nothing downloads', () async {
        const asset = Asset(
          fileName: 'b.msi',
          sizeBytes: 1,
          url: 'http://dl/b.msi',
        );
        final other = fixtureProject(
          'other',
          state: ProjectState.updateAvailable,
          release: Release(
            tag: 'v2',
            publishedAt: fixedNow,
            assets: const [asset],
          ),
          auto: true,
        );
        await hold(others: [other]);
        final off = [
          state.setAutoInstallFor([id], false),
          state.setAutoDownload(other.id, false),
        ];
        gate.complete();
        await Future.wait([pass, ...off]);
        expect(state.downloads.of(other.id), isNull);
      }, skip: windowsOnly);
    });
  });

  group('a file older than the offered release', () {
    Project stale({InstalledApp? app, String tag = 'v1'}) => _project(
      dir,
      app: app,
      downloaded: file('app.zip'),
    ).copyWith(autoDownload: false, autoInstall: false, downloadedTag: tag);

    test('a first install fetches the offered release first', () async {
      final project = stale();
      final state = stateFor(project);
      final opened = <String>[];
      state.installReady.listen(opened.add);

      expect(state.readyToInstall(project), isFalse);
      expect(state.updateNeedsDownload(project), isTrue);
      expect(state.installLabel(project), 'Install');

      final release = project.latestRelease!;
      state.downloadThenInstall(
        project,
        release,
        state.pickFor(project).asset!,
      );
      await until(() => opened.isNotEmpty);

      final after = state.byId(project.id)!;
      expect(after.downloadedTag, release.tag);
      expect(state.readyToInstall(after), isTrue);
      expect(opened, [project.id]);
    });

    test('an update skips a file between installed and offered', () {
      final project = stale(app: _msi, tag: 'v1.5');
      final state = stateFor(project);

      expect(state.readyToInstall(project), isFalse);
      expect(state.updateNeedsDownload(project), isTrue);
      expect(state.installLabel(project), 'Update');
    });

    test('a release inside the wait time is not fetched', () {
      final project = stale().copyWith(state: ProjectState.maturing);
      final state = stateFor(project);

      expect(state.readyToInstall(project), isTrue);
      expect(state.updateNeedsDownload(project), isFalse);
    }, skip: windowsOnly);

    test('with no file there is still no install button', () {
      final project = _project(dir);
      final state = stateFor(project);

      expect(state.installLabel(project), isNull);
    });
  });

  test('a saved file choice survives a new version', () {
    expect(filePattern('app-1.2.3-win.zip', 'v1.2.3'), 'app-*-win.zip');
    expect(filePattern('app-win.zip', 'v1.2.3'), 'app-win.zip');
  });

  group('chosen platforms', () {
    Asset asset(String name) =>
        Asset(fileName: name, sizeBytes: 3, url: 'https://dl/$name');

    Project both(List<String> platforms) => _project(
      dir,
      auto: false,
      assets: [asset('app-x64-setup.exe'), asset('416.apk')],
    ).copyWith(platforms: platforms);

    test('the other platform downloads after the main file', () async {
      final project = both(['windows', 'android']);
      final state = stateFor(project);
      expect(state.hasMissing(project), isTrue);

      state.downloadMissing(project);
      await until(() => state.byId(project.id)!.extraFiles['android'] != null);

      final p2 = state.byId(project.id)!;
      expect(p.basename(p2.downloadedFile!), 'app-x64-setup.exe');
      expect(p.basename(p2.extraFiles['android']!.file), '416.apk');
      expect(p2.extraFiles['android']!.tag, 'v2');
      expect(File(p2.extraFiles['android']!.file).existsSync(), isTrue);
      expect(state.hasMissing(p2), isFalse);
    });

    test(
      'auto-download fetches a missing platform for a file it has',
      () async {
        final project = _project(
          dir,
          auto: false,
          state: ProjectState.upToDate,
          downloaded: file('app-x64-setup.exe'),
          assets: [asset('app-x64-setup.exe'), asset('416.apk')],
        ).copyWith(platforms: ['windows', 'android'], autoDownload: true);
        final state = stateFor(project);

        await state.runAutomatic();
        await until(
          () => state.byId(project.id)!.extraFiles['android'] != null,
        );

        final p2 = state.byId(project.id)!;
        expect(p.basename(p2.extraFiles['android']!.file), '416.apk');
      },
    );

    test('a file for an unchosen platform is not offered', () {
      final project = _project(
        dir,
        auto: false,
        assets: [asset('416.apk')],
      ).copyWith(platforms: [currentTarget().os]);
      final state = stateFor(project);

      expect(state.hasMissing(project), isFalse);
      state.downloadMissing(project);
      expect(state.downloads.of(project.id), isNull);
    });

    test('unticking this device never offers its file', () {
      final project = _project(
        dir,
        auto: false,
        assets: [asset('app-x64-setup.exe')],
      ).copyWith(platforms: ['android']);
      final state = stateFor(project);

      expect(state.hasMissing(project), isFalse);
    });

    test('an Android only release downloads but never installs', () async {
      final project = _project(
        dir,
        auto: false,
        assets: [asset('416.apk')],
      ).copyWith(platforms: [currentTarget().os, 'android']);
      final state = stateFor(project);
      expect(state.hasMissing(project), isTrue);

      state.downloadMissing(project);
      await until(() => state.byId(project.id)!.downloadedFile != null);

      final p2 = state.byId(project.id)!;
      expect(p.basename(p2.downloadedFile!), '416.apk');
      expect(state.hasMissing(p2), isFalse);
      if (currentTarget().os != 'android') {
        expect(state.canInstall(p2), isFalse);
      }
    });
  });

  group('on Android', () {
    const apk = Asset(fileName: 'app.apk', sizeBytes: 3, url: 'https://dl/a');
    const mine = InstalledApp(
      kind: AppKind.installer,
      type: InstallerType.apk,
      version: 'v1',
      systemName: 'org.app',
    );
    late List<String> calls;

    /// [silent] is whether Android would update without asking, and [answer]
    /// what it then says: the package, or null when it wanted to ask.
    AppState phone(
      Project project, {
      bool silent = true,
      Object? answer = 'org.app',
      bool background = false,
    }) {
      asAndroid();
      calls = [];
      return stateWith(
        background: background,
        downloads: DownloadService(
          newClient: () => MockClient.streaming(
            (_, _) async =>
                http.StreamedResponse(Stream.value([97, 98, 99]), 200),
          ),
        ),
        installs: InstallService(
          os: 'android',
          android: (method, [argument]) async {
            calls.add(method);
            return switch (method) {
              'silent' => silent,
              'install' => answer,
              _ => true,
            };
          },
        ),
        data: LibraryData(projects: [project]),
      );
    }

    Project downloaded({InstalledApp? app = mine}) => _project(
      dir,
      app: app,
      assets: const [apk],
      downloaded: file('app.apk'),
    );

    test('an update Android takes without asking installs on its own, and '
        'Auto-install stays on', () async {
      final project = downloaded();
      final state = phone(project);
      final asked = <String>[];
      state.installReady.listen(asked.add);

      await state.runAutomatic();
      await until(() => state.byId(project.id)!.installedVersion == 'v2');

      final now = state.byId(project.id)!;
      expect(calls, ['silent', 'install'], reason: 'no permission screen');
      expect(now.app!.systemName, 'org.app');
      expect(now.autoInstall, isTrue);
      expect(asked, isEmpty);
    });

    test('one Android would ask about waits for Install, with no dialog '
        'and no error', () async {
      for (final app in [mine, null]) {
        final project = downloaded(app: app);
        final state = phone(project, silent: false);
        final asked = <String>[];
        state.installReady.listen(asked.add);

        await state.runAutomatic();
        await pumpEventQueue();

        final now = state.byId(project.id)!;
        expect(calls, ['silent']);
        expect(state.readyToInstall(now), isTrue);
        expect(state.installFailed(now.id), isNull);
        expect(now.autoInstall, isTrue);
        expect(asked, isEmpty);
      }
    });

    test('when Android asks after all, the update waits and is not tried '
        'again after every check', () async {
      final project = downloaded();
      final state = phone(project, answer: null);

      await state.runAutomatic();
      await until(() => calls.contains('install'));
      await until(() => state.installs.of(project.id) == null);
      await state.runAutomatic();
      await pumpEventQueue();

      final now = state.byId(project.id)!;
      expect(calls.where((c) => c == 'install'), hasLength(1));
      expect(now.installedVersion, 'v1');
      expect(state.readyToInstall(now), isTrue);
      expect(state.installFailed(now.id), isNull);
    });

    test('its switch in Settings holds it', () async {
      final project = downloaded();
      final state = phone(project);
      await state.updateSettings(
        state.settings.copyWith(autoInstallOff: const [AutoMethod.apk]),
      );

      await state.runAutomatic();
      await pumpEventQueue();

      expect(calls, isEmpty);
      expect(state.byId(project.id)!.installedVersion, 'v1');
    });

    test('the background check fetches and installs what needs no one, and '
        'waits for it', () async {
      final project = _project(dir, app: mine, assets: const [apk]);
      final state = phone(project, background: true);

      await state.runAutomatic();
      await state.settle(waitLimit);

      final now = state.byId(project.id)!;
      expect(calls, ['silent', 'silent', 'install']);
      expect(now.installedVersion, 'v2');
    });

    test('the background check leaves alone what Android would ask about, '
        'and apps it never installed', () async {
      for (final (app, silent) in [(mine, false), (null, true)]) {
        final project = _project(dir, app: app, assets: const [apk]);
        final state = phone(project, silent: silent, background: true);

        await state.runAutomatic();
        await state.settle(waitLimit);

        final now = state.byId(project.id)!;
        expect(now.downloadedTag, isNull, reason: 'left for the app to open');
        expect(now.state, ProjectState.updateAvailable);
        expect(calls, isNot(contains('install')));
      }
    });
  });
}
