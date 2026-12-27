import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/services/background.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';

import '../fixtures.dart';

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

  test('a maximized window survives a save and a load', () {
    final json = const Settings(windowMaximized: true).toJson();
    expect(Settings.fromJson(json).windowMaximized, isTrue);
  });

  group('a window closed maximized', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('window_manager');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    setUp(() {
      calls.clear();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method.startsWith('is') ? false : null;
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const saved = Settings(windowMaximized: true);

    test('opens maximized', () async {
      await restoreWindow(saved, hidden: false);
      expect(calls, contains('maximize'));
    });

    test('started in the tray, waits until it is first shown', () async {
      await restoreWindow(saved, hidden: true);
      expect(calls, isNot(contains('maximize')));
      await showWindow();
      expect(calls, contains('maximize'));
      calls.clear();
      await showWindow();
      expect(calls, isNot(contains('maximize')), reason: 'only the first time');
    });
  });

  test('flush waits for the save under way', () async {
    final dir = Directory.systemTemp.createTempSync('flush');
    addTearDown(() => deleteWhenFree(dir));
    final file = File('${dir.path}/library.json');
    final store = LibraryStore(file);
    var done = false;
    unawaited(store.save(const LibraryData()).then((_) => done = true));
    await store.flush();
    expect(done, isTrue);
    expect(file.existsSync(), isTrue);
  });
}
