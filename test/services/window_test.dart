import 'dart:io';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/services/background.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';

void main() {
  const screens = [Rect.fromLTWH(0, 0, 1920, 1040)];

  test('a saved window comes back where it was', () {
    expect(
      restoredBounds([900, 100, 800, 700], screens),
      const Rect.fromLTWH(900, 100, 800, 700),
    );
  });

  test('a window that would be out of reach opens at the default', () {
    // A second screen that is gone, a title bar above the top, a sliver.
    expect(restoredBounds([2500, 100, 800, 700], screens), isNull);
    expect(restoredBounds([100, -200, 800, 700], screens), isNull);
    expect(restoredBounds([1900, 100, 800, 700], screens), isNull);
    expect(restoredBounds([100, 100, 40, 40], screens), isNull);
    expect(restoredBounds(null, screens), isNull);
  });

  test('window bounds survive a save and a load', () {
    const s = Settings(windowBounds: [1, 2, 800, 600]);
    expect(Settings.fromJson(s.toJson()).windowBounds, [1, 2, 800, 600]);
    expect(
      Settings.fromJson({
        'windowBounds': [1, 'x'],
      }).windowBounds,
      isNull,
    );
  });

  test('flush waits for the save under way', () async {
    final dir = Directory.systemTemp.createTempSync('flush');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/library.json');
    final store = LibraryStore(file);
    var done = false;
    store.save(const LibraryData()).then((_) => done = true);
    await store.flush();
    expect(done, isTrue);
    expect(file.existsSync(), isTrue);
  });
}
