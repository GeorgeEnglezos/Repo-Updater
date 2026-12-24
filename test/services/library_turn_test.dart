import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/library_turn.dart';

import '../fixtures.dart';

void main() {
  /// Runs [work] with every wait over at once, so no test sits one out.
  Future<T> withoutWaits<T>(Future<T> Function() work) => runZoned(
    work,
    zoneSpecification: ZoneSpecification(
      createTimer: (_, parent, zone, _, done) =>
          parent.createTimer(zone, Duration.zero, done),
    ),
  );

  // Names last as long as the process, so each test starts with none.
  setUp(() {
    IsolateNameServer.removePortNameMapping('repo-updater-ui');
    IsolateNameServer.removePortNameMapping('repo-updater-saving');
  });

  test('the background check gets no turn while the screens run', () async {
    await claimLibrary();
    expect(await LibraryTurn.take(), isNull);
  });

  test('screens that are gone do not stop it, new ones do', () async {
    final closed = ReceivePort();
    IsolateNameServer.registerPortWithName(closed.sendPort, 'repo-updater-ui');
    closed.close();
    final turn = (await withoutWaits(LibraryTurn.take))!;
    addTearDown(turn.end);
    expect(turn.mine, isTrue);

    await claimLibrary();
    expect(turn.mine, isFalse);
    var wrote = false;
    await turn.save(() async => wrote = true);
    expect(wrote, isFalse);
  });

  test('screens that answer late still take the library', () async {
    final slow = ReceivePort();
    addTearDown(slow.close);
    IsolateNameServer.registerPortWithName(slow.sendPort, 'repo-updater-ui');
    final turn = (await withoutWaits(LibraryTurn.take))!;
    addTearDown(turn.end);
    (await slow.first as SendPort).send(true);
    await until(() => !turn.mine);
  });

  test('the screens wait for a save under way before they read', () async {
    final turn = (await LibraryTurn.take())!;
    addTearDown(turn.end);
    final writing = Completer<void>();
    final save = turn.save(() => writing.future);
    var claimed = false;
    final claim = claimLibrary().then((_) => claimed = true);
    await pumpEventQueue();
    expect(claimed, isFalse);
    writing.complete();
    expect(await save, isTrue);
    await claim;
  });

  test('a check killed during a save does not hold the app up', () async {
    final dead = ReceivePort();
    IsolateNameServer.registerPortWithName(
      dead.sendPort,
      'repo-updater-saving',
    );
    dead.close();
    await withoutWaits(claimLibrary);
    expect(
      IsolateNameServer.lookupPortByName('repo-updater-saving'),
      isNull,
      reason: 'the next start need not wait for it again',
    );
  });

  test('an app opened during a check keeps what it saved', () async {
    final dir = Directory.systemTemp.createTempSync('turn');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, LibraryStore.fileName));
    final v2 = rel('v2', const Duration(days: 9));
    await LibraryStore(
      file,
    ).save(LibraryData(projects: [fixtureProject('tool', seen: 'v1')]));
    final gate = Completer<void>();
    final turn = (await LibraryTurn.take())!;
    addTearDown(turn.end);
    final sent = <String>[];
    final background = stateWith(
      store: LibraryStore(file, turn: turn),
      background: true,
      host: SlowHost(gate, {
        'tool': repoInfo([v2]),
      }),
      notify: (note) async => sent.add(note.title),
    );
    await background.load();
    final check = background.autoCheck();

    await claimLibrary();
    final app = stateWith(store: LibraryStore(file));
    await app.load();
    await app.createFolder('Mine');
    gate.complete();
    await check;

    final saved = await LibraryStore(file).load();
    expect(saved.folders.map((f) => f.name), ['Mine']);
    expect(sent, isEmpty, reason: 'the app will tell it, once');
  });

  test('an app opened while the check tells an update stays quiet', () async {
    final dir = Directory.systemTemp.createTempSync('turn');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, LibraryStore.fileName));
    await LibraryStore(
      file,
    ).save(LibraryData(projects: [fixtureProject('tool', seen: 'v1')]));
    final host = FakeHost({
      'tool': repoInfo([rel('v2', const Duration(days: 9))]),
    });
    final turn = (await LibraryTurn.take())!;
    addTearDown(turn.end);
    final sent = <String>[];
    final telling = Completer<void>();
    final background = stateWith(
      store: LibraryStore(file, turn: turn),
      background: true,
      host: host,
      notify: (note) {
        sent.add(note.title);
        return telling.future;
      },
    );
    await background.load();
    final check = background.autoCheck();
    await until(() => sent.isNotEmpty);

    await claimLibrary();
    final app = stateWith(
      store: LibraryStore(file),
      host: host,
      notify: (note) async => sent.add(note.title),
    );
    await app.load();
    expect(app.lastChecked, fixedNow, reason: 'so no check at launch either');
    await app.checkAll();
    telling.complete();
    await check;
    expect(sent, hasLength(1));
  });

  test('a check that cannot save its news does not tell it', () async {
    final dir = Directory.systemTemp.createTempSync('turn');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, LibraryStore.fileName));
    await LibraryStore(
      file,
    ).save(LibraryData(projects: [fixtureProject('tool', seen: 'v1')]));
    Directory('${file.path}.tmp').createSync();
    for (final background in [true, false]) {
      final sent = <String>[];
      final state = stateWith(
        store: LibraryStore(file),
        background: background,
        host: FakeHost({
          'tool': repoInfo([rel('v2', const Duration(days: 9))]),
        }),
        notify: (note) async => sent.add(note.title),
      );
      await state.load();
      await state.autoCheck();
      // The next background check would tell it again. The open app would not.
      expect(sent, hasLength(background ? 0 : 1));
    }
  });

  test('a check that lost its turn asks no more', () async {
    final dir = Directory.systemTemp.createTempSync('turn');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, LibraryStore.fileName));
    await LibraryStore(file).save(
      LibraryData(
        projects: [for (var i = 0; i < 40; i++) fixtureProject('p$i')],
      ),
    );
    final gate = Completer<void>();
    final host = SlowHost(gate, {});
    final turn = (await LibraryTurn.take())!;
    addTearDown(turn.end);
    final background = stateWith(
      store: LibraryStore(file, turn: turn),
      background: true,
      host: host,
    );
    await background.load();
    var started = false;
    background.addListener(() => started |= background.checking);
    final check = background.autoCheck();
    await until(() => started);
    await pumpEventQueue();
    await claimLibrary();
    gate.complete();
    await check;
    expect(host.asked, hasLength(lessThan(40)));
  });

  test('with no app open the check saves and tells as usual', () async {
    final dir = Directory.systemTemp.createTempSync('turn');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, LibraryStore.fileName));
    await LibraryStore(
      file,
    ).save(LibraryData(projects: [fixtureProject('tool', seen: 'v1')]));
    final turn = (await LibraryTurn.take())!;
    addTearDown(turn.end);
    final sent = <String>[];
    final background = stateWith(
      store: LibraryStore(file, turn: turn),
      background: true,
      host: FakeHost({
        'tool': repoInfo([rel('v2', const Duration(days: 9))]),
      }),
      notify: (note) async => sent.add(note.title),
    );
    await background.load();
    await background.autoCheck();
    final saved = await LibraryStore(file).load();
    expect(saved.projects.single.notifiedTag, 'v2');
    expect(sent, hasLength(1));
  });
}
