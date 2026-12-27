import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';

import '../fixtures.dart';

const _asset = Asset(
  fileName: 'app-x64-setup.exe',
  sizeBytes: 0,
  url: 'https://dl/app-x64-setup.exe',
);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('regressions'));
  tearDown(() => deleteWhenFree(dir));

  test(
    'starting a failed download again does not trip over its part',
    () async {
      var fail = true;
      final s = DownloadService(
        retryWait: Duration.zero,
        newClient: () => MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream.value([1]),
            fail ? 404 : 200,
            contentLength: 1,
          ),
        ),
      );
      final file = p.join(dir.path, 'app.exe');
      var saved = 0;
      s.onFinished = (_) => saved++;
      void start() => s.start(
        projectId: 'a',
        tag: 'v1',
        asset: _asset,
        file: file,
        previousFile: null,
      );
      for (var i = 0; i < 30; i++) {
        fail = true;
        start();
        await until(() => s.of('a')?.status == DownloadStatus.failed);
        File('$file$partSuffix').writeAsStringSync('half');
        fail = false;
        start();
        await until(
          () => s.of('a') == null || s.of('a')!.status == DownloadStatus.failed,
        );
        expect(s.of('a')?.error, isNull);
      }
      expect(saved, 30);
    },
  );

  AppState make(List<Project> projects, {InstallService? installs}) => AppState(
    checkerFor: (_) => throw UnimplementedError(),
    installs: installs,
    initial: LibraryData(
      projects: projects,
      settings: Settings(downloadFolder: dir.path),
    ),
  );

  test('removing a project leaves part files in a folder it shares', () async {
    final custom = fixtureProject(
      'app',
      release: rel('v1', const Duration(days: 2)),
    ).copyWith(downloadFolder: dir.path);
    final state = make([custom]);
    final part = File(p.join(dir.path, 'app-x64-setup.exe.part'))
      ..writeAsStringSync('mine');
    await state.remove(custom.id);
    expect(part.existsSync(), isTrue);
  });

  test('the folder kept after a removal still follows the root', () async {
    final first = fixtureProject('app', owner: 'one');
    final second = fixtureProject('app', owner: 'two', downloaded: 'v1');
    final state = make([first, second]);
    await state.remove(first.id);
    final kept = state.byId(second.id)!;
    expect(kept.downloadFolder, isEmpty);
    expect(p.basename(state.folderFor(kept)), 'two-app');
    final other = p.join(dir.path, 'moved');
    await state.updateSettings(state.settings.copyWith(downloadFolder: other));
    expect(state.folderFor(kept), p.join(other, 'two-app'));
    expect(Project.fromJson(kept.toJson()).namedByOwner, isTrue);
  });

  test(
    'deleting a folder leaves its projects to their other one, or to none',
    () async {
      final shared = fixtureProject(
        'solo',
        folderIds: ['tools', 'games'],
        downloaded: 'v1',
      );
      final only = fixtureProject(
        'only',
        folderIds: ['tools'],
        downloaded: 'v1',
      );
      final state = stateWith(
        data: LibraryData(
          folders: fixtureFolders,
          projects: [shared, only],
          settings: Settings(downloadFolder: dir.path, groupByFolder: true),
        ),
      );
      await state.deleteFolder('tools');
      expect(
        state.folderFor(state.byId(shared.id)!),
        p.join(dir.path, 'Games', 'solo'),
      );
      expect(state.folderFor(state.byId(only.id)!), p.join(dir.path, 'only'));
    },
  );

  test('a program that only starts the same way is not taken for it', () {
    InstalledProgram? find(
      String old,
      List<InstalledProgram> programs, [
      String? folder,
    ]) => renamed(
      InstalledApp(
        kind: AppKind.installer,
        version: '1',
        systemName: old,
        folder: folder,
      ),
      programs,
    );
    const lfs = InstalledProgram(name: 'Git LFS', folder: r'C:\Git');
    expect(find('Git', [lfs]), isNull);
    expect(find('Git', [lfs], r'C:\Git'), isNull);
    expect(
      find('Git 2.40.1 (x64)', [
        const InstalledProgram(name: 'Git 2.41.0 (x64)'),
        lfs,
      ])?.name,
      'Git 2.41.0 (x64)',
    );
  });

  test('a failed download of an older release makes way', () async {
    final downloads = DownloadService(
      retryWait: Duration.zero,
      newClient: () => MockClient.streaming(
        (_, _) async => http.StreamedResponse(const Stream.empty(), 404),
      ),
    );
    final project = fixtureProject(
      'app',
      release: Release(
        tag: 'v2',
        publishedAt: fixedNow,
        assets: const [_asset],
      ),
    );
    final state = AppState(
      checkerFor: (_) => throw UnimplementedError(),
      downloads: downloads,
      initial: LibraryData(
        projects: [project],
        settings: Settings(
          downloadFolder: dir.path,
          platforms: const ['windows'],
        ),
      ),
    );
    Future<bool> canDownloadAfterFailing(String tag) async {
      downloads.start(
        projectId: project.id,
        tag: tag,
        asset: _asset,
        file: p.join(dir.path, 'app-$tag.exe'),
        previousFile: null,
      );
      await until(
        () => downloads.of(project.id)?.status == DownloadStatus.failed,
      );
      return state.canDownload(state.projects.single);
    }

    expect(await canDownloadAfterFailing('v1'), isTrue);
    downloads.cancel(project.id);
    expect(await canDownloadAfterFailing('v2'), isFalse);
  });
}
