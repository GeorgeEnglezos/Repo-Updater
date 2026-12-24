import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/services/cleanup.dart';

import '../fixtures.dart';

void main() {
  late Directory root;
  String at(String rel) => p.joinAll([root.path, ...rel.split('/')]);
  void file(String rel, [String text = 'x']) => File(at(rel))
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  Set<String> keys(List<String> rels) => {
    for (final r in rels) p.canonicalize(at(r)),
  };

  setUp(() => root = Directory.systemTemp.createTempSync('ru-clean'));
  tearDown(() => deleteWhenFree(root));

  test('offers untracked files and unused app folders only', () async {
    file('library.json');
    file('library.json.backup-1');
    file('emu/tool/tool-2.zip');
    file('emu/tool/tool-1.zip', 'older');
    file('emu/tool/tool-3.zip.repo-updater.part');
    file('emu/tool/video.mp4.part');
    file('gone/tool-0.zip.repo-updater.part');
    file('emu/tool/app/tool.exe');
    file('emu/tool/repo-updater-backups/v1/tool.exe');
    file('old/app/game.exe', 'game!');
    file('old/git-updater-history/a.txt');
    file('.repo-updater-staging/x');
    file('mine/notes.txt');

    final found = await findLeftovers(
      root.path,
      keep: keys([
        'emu/tool/tool-2.zip',
        'emu/tool/tool-3.zip.repo-updater.part',
        'emu/tool/app',
        'emu/tool/repo-updater-backups',
      ]),
      skip: keys(['mine']),
    );

    final byPath = {for (final l in found) l.path: l};
    expect(byPath.keys.toSet(), {
      at('emu/tool/tool-1.zip'),
      at('emu/tool/video.mp4.part'),
      at('gone/tool-0.zip.repo-updater.part'),
      at('old/app'),
      at('old/git-updater-history'),
    });
    expect(byPath[at('emu/tool/tool-1.zip')]!.folder, isFalse);
    expect(byPath[at('emu/tool/tool-1.zip')]!.bytes, 5);
    expect(byPath[at('old/app')]!.folder, isTrue);
    expect(byPath[at('old/app')]!.bytes, 5);
  });

  test('an app-named folder holding a kept file is looked through', () async {
    // A library or project folder can be called "app" too.
    file('app/tool/tool-2.zip');
    file('app/tool/tool-1.zip');
    file('desktop.ini');

    final found = await findLeftovers(
      root.path,
      keep: keys(['app/tool/tool-2.zip']),
      skip: {},
    );

    expect(found.map((l) => l.path), [at('app/tool/tool-1.zip')]);
  });

  test('a missing download folder has nothing to offer', () async {
    expect(await findLeftovers(at('gone'), keep: {}, skip: {}), isEmpty);
  });

  test('nothing kept, or holding something kept, may be deleted', () {
    final keep = keys(['emu/tool/app']);
    expect(stillLeftover(at('emu/tool/old.zip'), root.path, keep), isTrue);
    expect(stillLeftover(at('emu/tool/app'), root.path, keep), isFalse);
    expect(stillLeftover(at('emu'), root.path, keep), isFalse);
    expect(
      stillLeftover(p.join(root.parent.path, 'x'), root.path, keep),
      isFalse,
    );
  });
}
