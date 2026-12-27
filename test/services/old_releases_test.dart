import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';

import '../fixtures.dart';

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('old_releases_test'));
  tearDown(() => deleteWhenFree(root));

  AppState make({
    OldReleases all = OldReleases.delete,
    OldReleases? own,
    bool deleteAfterInstall = false,
  }) => stateWith(
    data: LibraryData(
      settings: Settings(
        oldReleases: all,
        deleteAfterInstall: deleteAfterInstall,
        // Nothing else may start a download.
        pausedUntil: DateTime(9999),
      ),
      projects: [fixtureProject('driver').copyWith(oldReleases: own)],
    ),
    defaultDownloadRoot: root.path,
    // Each file holds its own address, so no two releases' are the same.
    downloads: DownloadService(
      newClient: () => MockClient((r) async => http.Response('${r.url}', 200)),
    ),
  );

  Project project(AppState state) => state.projects.single;

  /// Downloads release [tag], whose file is called [name].
  Future<void> fetch(AppState state, String tag, [String? name]) async {
    final age = Duration(days: 20 - int.parse(tag.substring(1)));
    state.download(
      project(state),
      rel(tag, age),
      Asset(
        fileName: name ?? 'driver-$tag.zip',
        sizeBytes: 0,
        url: 'https://dl/$tag',
      ),
    );
    await until(() => state.downloads.of(project(state).id) == null);
    await until(() => project(state).downloadedTag == tag);
    // Deleting what it replaced comes after.
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }

  List<String> onDisk() => [
    for (final f in root.listSync(recursive: true).whereType<File>())
      p.basename(f.path),
  ]..sort();

  List<String> tracked(AppState state) => [
    for (final f in project(state).oldFiles) f.tag,
  ];

  test('Delete leaves only the newest file', () async {
    final state = make();
    for (final tag in ['v1', 'v2', 'v3']) {
      await fetch(state, tag);
    }
    expect(onDisk(), ['driver-v3.zip']);
    expect(tracked(state), isEmpty);
  });

  test('Keep the last one leaves two', () async {
    final state = make(all: OldReleases.keepLast);
    for (final tag in ['v1', 'v2', 'v3']) {
      await fetch(state, tag);
    }
    expect(onDisk(), ['driver-v2.zip', 'driver-v3.zip']);
    expect(tracked(state), ['v2']);
  });

  test('Keep all leaves every one, and Clean up never offers them', () async {
    final state = make(all: OldReleases.keepAll);
    for (final tag in ['v1', 'v2', 'v3']) {
      await fetch(state, tag);
    }
    expect(onDisk(), ['driver-v1.zip', 'driver-v2.zip', 'driver-v3.zip']);
    expect(tracked(state), ['v2', 'v1']);
    expect(project(state).savedTags, {'v1', 'v2', 'v3'});
    expect(await state.leftovers(), isEmpty);
  });

  test("a project's own choice wins over the main one", () async {
    final keeps = make(own: OldReleases.keepAll);
    await fetch(keeps, 'v1');
    await fetch(keeps, 'v2');
    expect(tracked(keeps), ['v1']);

    final deletes = make(all: OldReleases.keepAll, own: OldReleases.delete);
    expect(deletes.oldReleasesFor(project(deletes)), OldReleases.delete);
    await deletes.setOldReleases(project(deletes).id, null);
    expect(deletes.oldReleasesFor(project(deletes)), OldReleases.keepAll);
  });

  test('files of one name in every release are all kept', () async {
    final state = make(all: OldReleases.keepAll);
    await fetch(state, 'v1', 'driver.zip');
    await fetch(state, 'v2', 'driver.zip');
    expect(onDisk(), hasLength(2));
    final old = File(project(state).oldFiles.single.file);
    expect(old.readAsStringSync(), 'https://dl/v1');
    expect(
      File(project(state).downloadedFile!).readAsStringSync(),
      'https://dl/v2',
    );
  });

  test('going back to an old release keeps the newer one', () async {
    final state = make(own: OldReleases.keepLast);
    await fetch(state, 'v1');
    await fetch(state, 'v2');
    await fetch(state, 'v1');
    expect(onDisk(), ['driver-v1.zip', 'driver-v2.zip']);
    expect(tracked(state), ['v2']);
  });

  test('changing to Delete touches nothing, and Clean up offers it', () async {
    final state = make(own: OldReleases.keepAll);
    await fetch(state, 'v1');
    await fetch(state, 'v2');
    await state.setOldReleases(project(state).id, OldReleases.delete);
    expect(onDisk(), hasLength(2));
    expect(
      [for (final l in await state.leftovers()) p.basename(l.path)],
      ['driver-v1.zip'],
    );
    await fetch(state, 'v3');
    expect(onDisk(), ['driver-v1.zip', 'driver-v3.zip']);
  });

  test('removing the project with its files takes the old ones', () async {
    final state = make(all: OldReleases.keepAll);
    await fetch(state, 'v1');
    await fetch(state, 'v2');
    await state.remove(project(state).id, deleteFiles: true);
    expect(onDisk(), isEmpty);
  });

  test('old files move with the project', () async {
    final state = make(all: OldReleases.keepAll);
    await fetch(state, 'v1');
    await fetch(state, 'v2');
    final to = p.join(root.path, 'elsewhere');
    await state.setDownloadFolder(project(state).id, to);
    await state.moveDownloads();
    expect(p.dirname(project(state).oldFiles.single.file), to);
    expect(File(project(state).oldFiles.single.file).existsSync(), isTrue);
  });

  test('an old file deleted by hand is forgotten', () async {
    final state = make(all: OldReleases.keepAll);
    await fetch(state, 'v1');
    await fetch(state, 'v2');
    File(project(state).oldFiles.single.file).deleteSync();
    await state.checkMissing();
    expect(tracked(state), isEmpty);
    expect(project(state).downloadedTag, 'v2');
  });

  test('a library without the project deletes nothing', () async {
    final state = make();
    await fetch(state, 'v1');
    final p1 = project(state);
    state.download(
      p1,
      rel('v2', const Duration(days: 1)),
      const Asset(fileName: 'driver-v2.zip', sizeBytes: 0, url: 'https://dl/2'),
    );
    final job = state.downloads.of(p1.id)!;
    expect(state.downloads.keepsPrevious!(job), isFalse);
    expect(stateWith().downloads.keepsPrevious!(job), isTrue);
    await until(() => state.downloads.of(p1.id) == null);
  });

  test('each platform keeps its own last one', () async {
    String saved(String name) => (File(
      p.join(root.path, 'driver', name),
    )..createSync(recursive: true)).path;
    final state = stateWith(
      data: LibraryData(
        settings: Settings(
          oldReleases: OldReleases.keepLast,
          platforms: const [Os.windows, Os.android],
          pausedUntil: DateTime(9999),
        ),
        projects: [
          fixtureProject(
            'driver',
            release: rel('v2', const Duration(days: 1), ['d.exe', 'd.apk']),
          ).copyWith(
            downloadedFile: saved('d2.exe'),
            downloadedTag: 'v2',
            extraFiles: {Os.android: ExtraFile(saved('d2.apk'), 'v2')},
            oldFiles: [
              OldFile(saved('d1.apk'), 'v1', os: Os.android),
              OldFile(saved('d1.exe'), 'v1'),
              OldFile(saved('d0.exe'), 'v0'),
            ],
          ),
        ],
      ),
      defaultDownloadRoot: root.path,
    );
    // Only what an earlier Keep all left is Clean up's.
    expect(
      [for (final l in await state.leftovers()) p.basename(l.path)],
      ['d0.exe'],
    );
    // Android's files take the main place; Windows' go under its own name.
    await state.setProjectPlatforms(project(state).id, [Os.android]);
    expect(
      [for (final f in project(state).oldFiles) (p.basename(f.file), f.os)],
      [('d1.apk', null), ('d1.exe', Os.windows), ('d0.exe', Os.windows)],
    );
  }, skip: windowsOnly);

  test('old files left behind are still offered to move', () async {
    final state = make(all: OldReleases.keepAll);
    await fetch(state, 'v1');
    final to = p.join(root.path, 'elsewhere');
    await state.setDownloadFolder(project(state).id, to);
    await fetch(state, 'v2');
    expect(state.misplaced, hasLength(1));
    await state.moveDownloads();
    expect(p.dirname(project(state).oldFiles.single.file), to);
    expect(state.misplaced, isEmpty);
  });

  test('Android keeps none', () async {
    asAndroid();
    final state = make(all: OldReleases.keepAll);
    expect(state.oldReleasesFor(project(state)), OldReleases.delete);
  });

  test('the choices and the old files are saved', () {
    const s = Settings(oldReleases: OldReleases.keepLast);
    expect(Settings.fromJson(s.toJson()).oldReleases, OldReleases.keepLast);
    final saved = Project.fromJson(
      fixtureProject('driver')
          .copyWith(
            oldReleases: OldReleases.keepAll,
            oldFiles: const [OldFile('a.apk', 'v1', os: Os.android)],
          )
          .toJson(),
    );
    expect(saved.oldReleases, OldReleases.keepAll);
    expect(saved.oldFiles.single.toJson(), {
      'file': 'a.apk',
      'tag': 'v1',
      'os': 'android',
    });
  });
}
