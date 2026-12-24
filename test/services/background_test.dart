import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/background.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:tray_manager/tray_manager.dart';

import '../fixtures.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  test('a second copy that hangs up at once still shows the window', () async {
    final errors = <Object>[];
    var relaunched = 0;
    await runZonedGuarded(
      () => IOOverrides.runZoned(
        () => claimInstance(() => relaunched++),
        serverSocketBind:
            (_, _, {backlog = 0, v6Only = false, shared = false}) async =>
                _Server([_Gone(), _Gone()]),
      ),
      (e, _) => errors.add(e),
    );
    await pumpEventQueue();
    expect(relaunched, 2);
    expect(errors, isEmpty);
  });

  test('Android is asked again for a schedule it did not take', () async {
    final asked = <Duration>[];
    var fails = true;
    final schedule = AndroidSchedule((s) async {
      asked.add(s.checkEvery);
      if (fails) throw StateError('not now');
    });
    const s = Settings(checkMinutes: 240);
    await expectLater(schedule.apply(s), throwsStateError);
    fails = false;
    await schedule.apply(s);
    await schedule.apply(s);
    expect(asked, hasLength(2), reason: 'once it is set, it is left alone');
    await schedule.apply(const Settings(checkMinutes: 360));
    expect(asked, hasLength(3));
  });

  group('the tray', () {
    /// The keys of each menu the tray was given, newest last.
    late List<List<Object?>> menus;
    late bool works;

    setUp(() {
      menus = [];
      works = true;
      messenger
        ..setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          (call) async => call.method.startsWith('is') ? false : null,
        )
        ..setMockMethodCallHandler(const MethodChannel('tray_manager'), (
          call,
        ) async {
          if (!works) throw PlatformException(code: 'no tray');
          if (call.method == 'setContextMenu') {
            final menu = (call.arguments as Map)['menu'] as Map;
            menus.add([
              for (final i in menu['items'] as List) (i as Map)['key'],
            ]);
          }
          return null;
        });
    });

    test('is only there once it has started', () async {
      final state = stateWith();
      expect(state.hasTray, isFalse);

      works = false;
      await expectLater(
        DesktopShell(state).start(hidden: false),
        throwsA(isA<PlatformException>()),
      );
      expect(state.hasTray, isFalse);

      works = true;
      await DesktopShell(state).start(hidden: false);
      expect(state.hasTray, isTrue);
    });

    group('reads the login item and leaves it as it is', () {
      late Directory dir;
      late File file;
      late List<bool> written;
      setUp(() {
        written = [];
        dir = Directory.systemTemp.createTempSync('login');
        file = File(p.join(dir.path, LibraryStore.fileName));
      });
      tearDown(() => deleteWhenFree(dir));

      Future<AppState> started({required bool systemOn}) async {
        final state = stateWith(
          store: LibraryStore(file),
          loginItemOn: () async => systemOn,
          setLoginItem: (on) async {
            written.add(on);
            return on;
          },
        );
        await state.load();
        await DesktopShell(state).start(hidden: false);
        expect(written, isEmpty);
        return state;
      }

      test('when it was turned off in the system settings', () async {
        await LibraryStore(
          file,
        ).save(const LibraryData(settings: Settings(launchAtLogin: true)));
        final state = await started(systemOn: false);
        expect(state.settings.launchAtLogin, isFalse);
        expect(state.loginProblem, isNull);
        final saved = await LibraryStore(file).load();
        expect(saved.settings.launchAtLogin, isFalse);
      });

      test('when a damaged library left only the default settings', () async {
        file.writeAsStringSync('{not json');
        final state = await started(systemOn: true);
        expect(state.savingHeld, isNull);
        expect(state.settings.launchAtLogin, isTrue);
      });

      test('when the system cannot say', () async {
        await LibraryStore(
          file,
        ).save(const LibraryData(settings: Settings(launchAtLogin: true)));
        final state = stateWith(
          store: LibraryStore(file),
          loginItemOn: () async => throw StateError('no'),
        );
        await state.load();
        await DesktopShell(state).start(hidden: false);
        expect(state.settings.launchAtLogin, isTrue);
      });
    });

    test('opens the project it shows, not one named alike before', () async {
      final dir = Directory.systemTemp.createTempSync('tray');
      addTearDown(() => deleteWhenFree(dir));
      LibraryData only(String owner) => LibraryData(
        projects: [
          fixtureProject(
            'tool',
            owner: owner,
            state: ProjectState.updateAvailable,
            release: rel('v2', const Duration(days: 9)),
            seen: 'v1',
          ),
        ],
      );
      final file = File(p.join(dir.path, LibraryStore.fileName));
      await LibraryStore(file).save(only('two'));
      final state = stateWith(data: only('one'), store: LibraryStore(file));
      final shell = DesktopShell(state);
      await shell.start(hidden: false);
      expect(menus.last, contains('project:github:one/tool'));

      await state.load();
      await pumpEventQueue();
      expect(menus.last, contains('project:github:two/tool'));

      final opened = state.noteOpens.first;
      shell.onTrayMenuItemClick(MenuItem(key: 'project:github:two/tool'));
      expect((await opened).$2, 'github:two/tool');
    });
  });
}

class _Server extends StreamView<Socket> implements ServerSocket {
  _Server(List<Socket> callers) : super(Stream.fromIterable(callers));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A connection the other side has reset.
class _Gone extends Fake implements Socket {
  @override
  void add(List<int> data) {}

  @override
  Future<void> close() async => throw const SocketException('reset');

  @override
  void destroy() {}
}
