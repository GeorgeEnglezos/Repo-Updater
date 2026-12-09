import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/repo_ref.dart';
import 'package:repo_updater/services/update_checker.dart';

import '../fixtures.dart';

/// Holds the answer for [held] until [gate] completes.
class _HoldOne extends FakeHost {
  _HoldOne(this.held, this.gate, super.byName);

  final String held;
  final Completer<void> gate;

  @override
  Future<FetchResult> fetch(RepoRef ref, {bool allReleases = false}) async {
    if (ref.name == held) await gate.future;
    return super.fetch(ref, allReleases: allReleases);
  }
}

void main() {
  final names = ['one', 'two', 'three'];
  final info = {
    for (final n in names) n: repoInfo([rel('v1', Duration.zero)]),
  };
  late DateTime now;

  AppState make(FakeHost host, [List<String>? only]) => AppState(
    checkerFor: (s) => UpdateChecker(
      hosts: {Host.github: host},
      clock: () => fixedNow,
      window: s.window,
    ),
    clock: () => now,
    initial: LibraryData(
      projects: [for (final n in only ?? names) fixtureProject(n)],
    ),
  );

  setUp(() => now = fixedNow);

  test('a full round shows each result as it arrives', () async {
    final gate = Completer<void>();
    final state = make(_HoldOne('two', gate, info));
    final round = state.checkAll(announce: false);
    await pumpEventQueue();
    final [one, two, _] = state.projects;
    expect(state.checkedAt(one.id), isNotNull);
    expect(state.checkedAt(two.id), isNull);
    gate.complete();
    await round;
    expect(state.checkedAt(two.id), isNotNull);
  });

  test(
    'projects a rate limit skipped are checked again once it lifts',
    () async {
      final reset = fixedNow.add(const Duration(hours: 1));
      final fail = {
        'r0': HostError(HostErrorKind.rateLimited, 'limit', resetAt: reset),
      };
      // 12 go out at once, so the limit on r0 stops the last two of 14.
      final many = [for (var i = 0; i < 14; i++) 'r$i'];
      final host = FakeHost({
        for (final n in many) n: repoInfo([rel('v1', Duration.zero)]),
      }, fail: fail);
      final state = make(host, many);
      await state.checkAll(announce: false);
      final ids = [for (final p in state.projects) p.id];
      expect(state.errorFor(ids.last)?.kind, HostErrorKind.rateLimited);
      expect(state.errorFor(ids[1]), isNull);

      fail.clear();
      host.asked.clear();
      await state.resumeLimited();
      expect(host.asked, isEmpty, reason: 'the limit has not lifted yet');

      now = reset;
      await state.resumeLimited();
      expect(host.asked, ['r0', 'r12', 'r13']);
      for (final id in ids) {
        expect(state.errorFor(id), isNull);
      }
    },
  );

  test(
    'a host that still refuses after its reset is not asked every minute',
    () async {
      final reset = fixedNow.add(const Duration(hours: 1));
      final host = FakeHost(
        info,
        fail: {
          'two': HostError(HostErrorKind.rateLimited, 'limit', resetAt: reset),
        },
      );
      final state = make(host);
      await state.checkAll(announce: false);
      now = reset.add(const Duration(minutes: 1));
      host.asked.clear();
      await state.resumeLimited();
      // Refused again, so the rest of this host waits too.
      expect(host.asked, ['two']);

      now = now.add(const Duration(minutes: 1));
      host.asked.clear();
      await state.resumeLimited();
      expect(host.asked, isEmpty);
    },
  );
}
