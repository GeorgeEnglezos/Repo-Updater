import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/background.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/services/update_checker.dart';

import '../fixtures.dart';

final now = DateTime(2026, 11, 5, 10, 30);

void main() {
  group('checkDue', () {
    const s = Settings(checkMinutes: 60);

    test('a library never checked is due', () {
      expect(checkDue(now, s, null), isTrue);
    });

    test('waits a full interval since the last check', () {
      const minute = Duration(minutes: 1);
      const hour = Duration(hours: 1);
      expect(checkDue(now, s, now.subtract(hour - minute)), isFalse);
      expect(checkDue(now, s, now.subtract(hour)), isTrue);
    });
  });

  group('launch', () {
    AppState launchedAfter(Duration sinceLastCheck) => stateWith(
      clock: () => now,
      data: LibraryData(
        projects: const [],
        settings: Settings(
          checkMinutes: 60,
          lastCheck: now.subtract(sinceLastCheck),
        ),
      ),
    );

    test('skips the check when the last one is recent', () {
      final state = launchedAfter(const Duration(minutes: 5));
      expect(state.checkIsDue(now), isFalse);
    });

    test('checks once a full interval has passed', () {
      final state = launchedAfter(const Duration(hours: 1));
      expect(state.checkIsDue(now), isTrue);
    });
  });

  group('no answer from any host', () {
    const down = HostError(HostErrorKind.network, 'network error: down');
    var clock = now;
    late FakeHost host;

    AppState make() => stateWith(
      hosts: () => {Host.github: host},
      clock: () => clock,
      checkClock: () => clock,
      data: LibraryData(
        projects: [fixtureProject('tunebox'), fixtureProject('emuhub')],
        settings: Settings(lastCheck: now.subtract(const Duration(hours: 2))),
      ),
    );

    setUp(() {
      clock = now;
      host = FakeHost({}, fail: {'tunebox': down, 'emuhub': down});
    });

    test('a round that reached nothing is not the last check', () async {
      final state = make();
      final before = state.lastChecked;
      await state.checkAll();
      expect(state.noAnswer, isTrue);
      expect(state.lastChecked, before);
      expect(state.projects.first.state, isNot(ProjectState.error));
    });

    test('one host answering means online', () async {
      host = FakeHost({'emuhub': repoInfo([])}, fail: {'tunebox': down});
      final state = make();
      await state.checkAll();
      expect(state.noAnswer, isFalse);
      expect(state.lastChecked, now);
    });

    test('is tried again soon, not after a full interval', () async {
      final state = make();
      await state.checkAll();
      expect(state.checkIsDue(now), isFalse);

      clock = now.add(AppState.noAnswerRetry - const Duration(minutes: 1));
      expect(state.checkIsDue(now), isFalse);
      clock = now.add(AppState.noAnswerRetry);
      expect(state.checkIsDue(now), isTrue);
    });

    test('coming back online catches up and clears it', () async {
      final state = make();
      await state.checkAll();

      host = FakeHost({'tunebox': repoInfo([]), 'emuhub': repoInfo([])});
      state.backOnline();
      await pumpEventQueue();
      expect(state.noAnswer, isFalse);
      expect(state.lastChecked, now);
    });

    test('a network that returns during a round is not lost', () async {
      final state = make();
      final round = state.checkAll();
      state.backOnline();
      await round;
      await pumpEventQueue();
      expect(host.asked, hasLength(4), reason: 'two rounds of two projects');
    });

    test('needs a failure to answer, and nothing else', () {
      final p = fixtureProject('tunebox');
      final paused = p.copyWith(state: ProjectState.paused);
      final network = CheckResult(p, error: down);
      final outage = CheckResult(
        p,
        error: const HostError(HostErrorKind.outage, '503'),
      );
      final limited = CheckResult(
        p,
        error: const HostError(HostErrorKind.rateLimited, 'limit'),
      );

      expect(gotNoAnswer([network, CheckResult(paused)]), isTrue);
      expect(gotNoAnswer([outage, CheckResult(paused)]), isTrue);
      expect(gotNoAnswer([network, limited]), isFalse);
      expect(gotNoAnswer([network, CheckResult(p)]), isFalse);
      expect(gotNoAnswer([CheckResult(paused)]), isFalse);
      expect(gotNoAnswer([]), isFalse);
    });

    test('a network while online does not start a check', () async {
      host = FakeHost({'tunebox': repoInfo([]), 'emuhub': repoInfo([])});
      final state = make();
      state.backOnline();
      await pumpEventQueue();
      expect(host.asked, isEmpty);
    });
  });

  group('pause', () {
    test('every choice reads back as itself', () {
      for (final c in CheckPause.values) {
        expect(pauseChoice(pauseEnd(c, now), now), c);
      }
    });

    test('only an exact midnight reads as until tomorrow', () {
      final end = DateTime(2026, 11, 4, 0, 0, 12);
      expect(
        pauseChoice(end, end.subtract(const Duration(minutes: 30))),
        CheckPause.hour,
      );
    });

    test('a pause that ran out reads as off', () {
      final end = pauseEnd(CheckPause.hour, now);
      expect(
        pauseChoice(end, end.add(const Duration(minutes: 1))),
        CheckPause.off,
      );
      expect(pauseChoice(null, now), CheckPause.off);
    });

    test('tomorrow ends at the next midnight, even across a month', () {
      final end = pauseEnd(CheckPause.tomorrow, DateTime(2026, 11, 30, 23));
      expect(end, DateTime(2026, 12));
    });
  });

  test('the check settings survive a save and load', () {
    final s = Settings.fromJson(
      Settings(
        checkMinutes: 15,
        checkOnStart: false,
        unmeteredOnly: true,
        keepRunning: true,
        launchAtLogin: true,
        pausedUntil: now,
        lastCheck: now,
      ).toJson(),
    );
    expect(s.checkMinutes, 15);
    expect(s.checkOnStart, isFalse);
    expect(s.unmeteredOnly, isTrue);
    expect(s.keepRunning, isTrue);
    expect(s.launchAtLogin, isTrue);
    expect(s.pausedUntil, now);
    expect(s.lastCheck, now);
  });

  test('a phone checks less often until told otherwise', () {
    const chosen = Settings(checkMinutes: 15);
    final desktop = const Settings().checkEvery;
    final chosenOnDesktop = chosen.checkEvery;
    asAndroid();
    expect(const Settings().checkEvery, greaterThan(desktop));
    expect(chosen.checkEvery, chosenOnDesktop);
  });

  test('a library from before these settings has not been asked', () {
    final s = Settings.fromJson(const {});
    expect(s.keepRunning, isNull);
    expect(s.checkOnStart, isTrue);
  });

  test('only the first copy of the app holds the port', () async {
    // A port that was free a moment ago, so no other run or program has it.
    final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = free.port;
    await free.close();
    var relaunched = 0;
    expect(await claimInstance(() => relaunched++, port: port), isTrue);
    expect(await claimInstance(() {}, port: port), isFalse);
    await pumpEventQueue();
    expect(relaunched, 1);
  });

  test('another program on the port does not stop the app', () async {
    final stranger = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(stranger.close);
    stranger.listen((c) => c.write('hello'));
    expect(await claimInstance(() {}, port: stranger.port), isTrue);
  });

  test('the tooltip says what is ready and when it was checked', () {
    expect(trayTooltip(0, null, now), 'Repo Updater: No updates ready');
    expect(
      trayTooltip(3, now.subtract(const Duration(minutes: 4)), now),
      'Repo Updater: 3 updates ready, checked 4 min ago',
    );
  });

  group('autoCheck', () {
    late FakeHost host;

    AppState withSettings(Settings s, {bool metered = false}) {
      host = FakeHost({});
      return stateWith(
        host: host,
        data: LibraryData(projects: [fixtureProject('a')], settings: s),
        clock: () => now,
        checkClock: () => now,
        isMetered: () async => metered,
      );
    }

    test('runs and remembers when', () async {
      final state = withSettings(const Settings());
      await state.autoCheck();
      expect(host.asked, hasLength(1));
      expect(state.settings.lastCheck, now);
    });

    test('pausing from the menu stops it, and resuming starts it', () async {
      final state = withSettings(const Settings());
      state.pause(CheckPause.hour);
      await state.autoCheck();
      expect(host.asked, isEmpty);
      state.pause(CheckPause.off);
      await state.autoCheck();
      expect(host.asked, hasLength(1));
    });

    test('does nothing while paused, but Check now still works', () async {
      final state = withSettings(
        Settings(pausedUntil: now.add(const Duration(minutes: 1))),
      );
      expect(state.paused, isTrue);
      await state.autoCheck();
      expect(host.asked, isEmpty);
      await state.checkAll();
      expect(host.asked, hasLength(1));
    });

    test('a metered network only stops it when the setting is on', () async {
      final strict = withSettings(
        const Settings(unmeteredOnly: true),
        metered: true,
      );
      await strict.autoCheck();
      expect(host.asked, isEmpty);

      final relaxed = withSettings(const Settings(), metered: true);
      await relaxed.autoCheck();
      expect(host.asked, hasLength(1));
    });
  });
}
