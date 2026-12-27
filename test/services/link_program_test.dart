import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';

import '../fixtures.dart';

const _forge = InstalledProgram(
  name: 'PixelForge',
  version: '2.9.0',
  folder: r'C:\PixelForge',
  executable: r'C:\PixelForge\forge.exe',
);
const _runtime = InstalledProgram(name: 'Runtime', version: '14.4');

void main() {
  /// A project whose install changed both programs, over a system that lists
  /// the names in [listed].
  (AppState, Project) asking(List<String> Function() listed) {
    final p =
        fixtureProject(
          'pixelforge',
          state: ProjectState.installed,
          release: rel('v2.9.0', const Duration(days: 2)),
        ).copyWith(
          app: const InstalledApp(
            kind: AppKind.installer,
            type: InstallerType.inno,
            version: 'v2.9.0',
            candidates: [_forge, _runtime],
          ),
        );
    final state = stateWith(
      data: LibraryData(projects: [p]),
      host: FakeHost({
        'pixelforge': repoInfo([p.latestRelease!]),
      }),
      installs: InstallService(
        os: 'windows',
        run: (exe, args, {environment}) async => ProcessResult(
          0,
          0,
          exe.endsWith('reg.exe') && args[1].startsWith('HKCU')
              ? [
                  for (final name in listed())
                    'HKEY_LOCAL\n    DisplayName    REG_SZ    $name\n',
                ].join()
              : '',
          '',
        ),
      ),
    );
    return (state, p);
  }

  InstalledApp appOf(AppState state, Project p) => state.byId(p.id)!.app!;

  test(
    'the chosen program is linked as the only one changed would be',
    () async {
      final (state, p) = asking(() => []);
      expect(state.onUpdates(p), isTrue);

      await state.linkProgram(p.id, appOf(state, p).candidates.first);

      final app = appOf(state, p);
      expect(app.version, 'v2.9.0');
      expect(app.type, InstallerType.inno);
      expect(app.systemName, _forge.name);
      // Without it the next check would take the system's version for news.
      expect(app.systemVersion, _forge.version);
      expect((app.folder, app.executable), (_forge.folder, _forge.executable));
      expect(app.candidates, isEmpty);
      expect(state.onUpdates(state.byId(p.id)!), isFalse);
    },
  );

  test('neither leaves it installed and unlinked, and asks no more', () async {
    final (state, p) = asking(() => []);

    await state.linkProgram(p.id, null);

    final app = appOf(state, p);
    expect((app.version, app.systemName), ('v2.9.0', null));
    expect(state.asksWhichProgram(state.byId(p.id)!), isFalse);
    expect(state.onUpdates(state.byId(p.id)!), isFalse);
    final json = jsonDecode(jsonEncode(app.toJson())) as Map;
    expect(InstalledApp.fromJson(json.cast()).unlinked, isTrue);
  });

  test('neither can still be changed to one of the programs', () async {
    final (state, p) = asking(() => []);
    await state.linkProgram(p.id, null);

    await state.linkProgram(p.id, _forge);

    expect(appOf(state, p).systemName, _forge.name);
    expect(appOf(state, p).unlinked, isFalse);
    expect(appOf(state, p).candidates, isEmpty);
  });

  test('an answer to a question that has changed is dropped', () async {
    final (state, p) = asking(() => []);

    await state.linkProgram(p.id, const InstalledProgram(name: 'Else'));

    expect(appOf(state, p).systemName, isNull);
    expect(appOf(state, p).candidates, hasLength(2));
  });

  test('the question survives a restart', () {
    final (_, p) = asking(() => []);
    final json = jsonDecode(jsonEncode(p.toJson())) as Map<String, Object?>;
    final back = Project.fromJson(json).app!.candidates;

    expect(
      [for (final c in back) c.label],
      ['PixelForge 2.9.0', 'Runtime 14.4'],
    );
    expect(
      (back.first.folder, back.first.executable),
      (_forge.folder, _forge.executable),
    );
  });

  test('a check drops the candidates that have gone', () async {
    var listed = ['PixelForge', 'Runtime'];
    final (state, p) = asking(() => listed);
    List<String> left() => [for (final c in appOf(state, p).candidates) c.name];

    await state.checkOne(p.id);
    expect(left(), ['PixelForge', 'Runtime']);

    // An empty list means the system can't say.
    listed = [];
    await state.checkOne(p.id);
    expect(left(), ['PixelForge', 'Runtime']);

    listed = ['Runtime', 'Other'];
    await state.checkOne(p.id);
    expect(left(), ['Runtime']);

    listed = ['Other'];
    await state.checkOne(p.id);
    expect(left(), isEmpty);
    expect(state.onUpdates(state.byId(p.id)!), isFalse);
  });

  test('an answer still counts after the library was read again', () async {
    final (state, p) = asking(() => []);
    final json = jsonDecode(jsonEncode(_forge.toJson())) as Map;

    await state.linkProgram(p.id, InstalledProgram.fromJson(json.cast()));

    expect(appOf(state, p).systemName, _forge.name);
  });

  test('dropping a candidate keeps what the same check found', () async {
    final (state, p) = asking(() => ['PixelForge 3.0']);
    await state.linkProgram(p.id, _forge);
    final linked = state
        .byId(p.id)!
        .copyWith(app: appOf(state, p).copyWith(candidates: [_runtime]));
    final again = stateWith(
      data: LibraryData(projects: [linked]),
      installs: state.installs,
      host: FakeHost({
        'pixelforge': repoInfo([p.latestRelease!]),
      }),
    );

    await again.checkOne(p.id);

    expect(appOf(again, p).candidates, isEmpty);
    expect(appOf(again, p).systemName, 'PixelForge 3.0');
  });

  test('a label names the version once', () {
    expect(
      const InstalledProgram(name: 'Git 2.41.0', version: '2.41.0').label,
      'Git 2.41.0',
    );
    expect(const InstalledProgram(name: 'Git').label, 'Git');
  });
}
