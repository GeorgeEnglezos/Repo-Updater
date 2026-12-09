import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/repo_ref.dart';
import 'package:repo_updater/services/update_checker.dart';

import '../fixtures.dart';

UpdateChecker checker(FakeHost host) =>
    UpdateChecker(hosts: {Host.github: host}, clock: () => fixedNow);

Future<CheckResult> run(Project p, RepoInfo i) =>
    checker(FakeHost({p.name: i})).check(p);

Project p({String? installed, String? seen, bool checks = true}) =>
    fixtureProject(
      'a',
      installed: installed,
      seen: seen,
      state: ProjectState.checking,
    ).copyWith(checksEnabled: checks);

void main() {
  test('a mature newer release is an update', () async {
    final r = await run(
      p(seen: 'v1.0'),
      repoInfo([rel('v1.1', const Duration(days: 2))]),
    );
    expect(r.project.state, ProjectState.updateAvailable);
    expect(r.project.latestRelease?.tag, 'v1.1');
    expect(r.project.stars, 5);
  });

  test(
    'a newer release inside the window is maturing, not an update',
    () async {
      final r = await run(
        p(seen: 'v1.0'),
        repoInfo([rel('v1.1', const Duration(hours: 2))]),
      );
      expect(r.project.state, ProjectState.maturing);
      expect(r.waitLeft, const Duration(hours: 22));
    },
  );

  test('reports the newer waiting release next to the offer', () async {
    final r = await run(
      p(seen: 'v2.8.0'),
      repoInfo([
        rel('v2.9.0', const Duration(hours: 30)),
        rel('v2.9.1', const Duration(hours: 5)),
      ]),
    );
    expect(r.project.latestRelease?.tag, 'v2.9.0');
    expect(r.waiting?.tag, 'v2.9.1');
  });

  test(
    'the first check sets a baseline instead of reporting old news',
    () async {
      final r = await run(
        p(),
        repoInfo([rel('v3.0', const Duration(days: 9))]),
      );
      expect(r.project.state, ProjectState.upToDate);
      expect(r.project.seenVersion, 'v3.0');
    },
  );

  test('an owner that only differs in case takes the host spelling', () async {
    final typed = p();
    final cases = {
      'ACME': 'ACME',
      // Not a case difference (a moved repo): the stored owner stays.
      'other': typed.owner,
      null: typed.owner,
    };
    for (final MapEntry(key: reported, value: kept) in cases.entries) {
      final r = await run(
        typed,
        repoInfo([rel('v1', const Duration(days: 2))], owner: reported),
      );
      expect(r.project.owner, kept, reason: '$reported');
      expect(r.project.id, typed.id, reason: 'the key never changes');
    }
  });

  test('an installed current version reads as installed', () async {
    final r = await run(
      p(installed: 'v2.0'),
      repoInfo([rel('v2.0', const Duration(days: 3))]),
    );
    expect(r.project.state, ProjectState.installed);
  });

  test('a new release is an update whatever files it ships', () async {
    final r = await run(
      p(seen: 'v1'),
      repoInfo([
        rel('v2', const Duration(days: 2), ['app.dmg']),
      ]),
    );
    expect(r.project.state, ProjectState.updateAvailable);
  });

  test('releases deleted on the host disappear from the card', () async {
    final had = fixtureProject(
      'a',
      description: 'old',
      release: rel('v1', const Duration(days: 3)),
      seen: 'v1',
    );
    final r = await run(had, repoInfo([]));
    expect(r.project.state, ProjectState.noReleases);
    expect(r.project.latestRelease, isNull);
    expect(r.project.description, isNull);
  });

  test(
    'pre-releases count by default, and stay visible when switched off',
    () async {
      final preOnly = repoInfo([
        Release(
          tag: 'build-163',
          publishedAt: fixedNow.subtract(const Duration(days: 2)),
          isPrerelease: true,
          assets: const [Asset(fileName: 'app-x64-setup.exe', sizeBytes: 1)],
        ),
      ]);
      final on = await run(p(seen: 'build-158'), preOnly);
      expect(on.project.state, ProjectState.updateAvailable);

      final off = await UpdateChecker(
        hosts: {
          Host.github: FakeHost({'a': preOnly}),
        },
        clock: () => fixedNow,
        includePrereleases: false,
      ).check(p(seen: 'build-158'));
      expect(off.project.state, ProjectState.noReleases);
      expect(
        off.project.latestRelease?.isPrerelease,
        isTrue,
        reason: 'so the card can say "Only pre-releases"',
      );
    },
  );

  test('a round stops asking a host that cannot be reached', () async {
    // 12 go out together, so a few more leave before the third failure.
    final names = [for (var i = 0; i < 30; i++) 'r$i'];
    final host = FakeHost(
      {},
      fail: {
        for (final n in names)
          n: const HostError(HostErrorKind.network, 'down'),
      },
    );
    final results = await checker(
      host,
    ).checkAll([for (final n in names) fixtureProject(n)]);
    expect(host.asked.length, lessThan(20));
    expect(
      results.every((r) => r.error?.kind == HostErrorKind.network),
      isTrue,
    );
  });

  test('every host error has a plain sentence with a next step', () {
    for (final kind in HostErrorKind.values) {
      final plain = HostError(kind, 'raw text 502').plain;
      expect(plain, isNot(contains('raw text')));
      expect(plain, matches(RegExp(r'^[A-Z].*\. .*\.$')));
    }
  });

  test('an archived repo says so from its first check', () async {
    final seen = await run(
      p(),
      repoInfo([rel('v1', const Duration(days: 2))], archived: true),
    );
    expect(seen.project.state, ProjectState.archived);
  });

  test('no releases, archived and paused map to their states', () async {
    expect(
      (await run(p(), repoInfo([]))).project.state,
      ProjectState.noReleases,
    );
    expect(
      (await run(p(), repoInfo([], archived: true))).project.state,
      ProjectState.archived,
    );
    expect(
      (await checker(FakeHost({})).check(p(checks: false))).project.state,
      ProjectState.paused,
    );
  });

  test(
    'offline keeps the last known state; a missing repo is an error',
    () async {
      final known = fixtureProject('a', state: ProjectState.updateAvailable);
      final offline = await checker(
        FakeHost(
          {},
          fail: {'a': const HostError(HostErrorKind.network, 'down')},
        ),
      ).check(known);
      expect(offline.project.state, ProjectState.updateAvailable);
      expect(offline.error?.kind, HostErrorKind.network);

      final gone = await checker(FakeHost({})).check(known);
      expect(gone.project.state, ProjectState.error);
      expect(gone.error?.kind, HostErrorKind.notFound);
    },
  );

  test('a rate limit stops further requests to that host', () async {
    // The first 12 go out together; the limit stops the rest.
    final names = [for (var i = 0; i < 20; i++) 'r$i'];
    final host = FakeHost(
      {
        for (final n in names)
          n: repoInfo([rel('v1', const Duration(days: 2))]),
      },
      fail: {'r0': const HostError(HostErrorKind.rateLimited, 'limit')},
    );
    final results = await checker(
      host,
    ).checkAll([for (final n in names) fixtureProject(n)]);
    expect(host.asked, names.take(12));
    expect(results.first.error?.kind, HostErrorKind.rateLimited);
    // Those already on their way keep their own answers.
    expect(results.skip(1).take(11).map((r) => r.error), everyElement(isNull));
    expect(
      results.skip(12).map((r) => r.error?.kind),
      everyElement(HostErrorKind.rateLimited),
    );
    expect(
      results.last.project.state,
      ProjectState.upToDate,
      reason: 'left as it was',
    );
  });

  group('auto-download', () {
    Project auto({String? seen, String? downloaded}) => fixtureProject(
      'a',
      seen: seen,
      auto: true,
      state: ProjectState.checking,
    ).copyWith(downloadedTag: downloaded);

    test('the first-check baseline does not hold a release back', () async {
      final r = await run(
        auto(seen: 'v1.1'),
        repoInfo([rel('v1.1', const Duration(days: 2))]),
      );
      expect(r.project.state, ProjectState.updateAvailable);
      expect(r.project.latestRelease?.tag, 'v1.1');
    });

    group('with a file check', () {
      Future<CheckResult> runWithFiles(Project p, RepoInfo i) => UpdateChecker(
        hosts: {
          Host.github: FakeHost({p.name: i}),
        },
        clock: () => fixedNow,
        hasFile: (_, r) => r.assets.any((a) => a.fileName.endsWith('.exe')),
      ).check(p);

      test('a newer release with no file for us is skipped', () async {
        final r = await runWithFiles(
          auto(),
          repoInfo([
            rel('v1.1', const Duration(days: 3)),
            rel('v1.2', const Duration(days: 2), ['lib-macOS.tar']),
          ]),
        );
        expect(r.project.latestRelease?.tag, 'v1.1');
        expect(r.project.state, ProjectState.updateAvailable);
      });

      test('side releases with odd tags never stand in for the app', () async {
        // Lichii: tool and tester releases come out after the app's build.
        final r = await runWithFiles(
          auto(),
          repoInfo([
            rel('build-457', const Duration(days: 3)),
            Release(
              tag: 'lichii-tester',
              publishedAt: fixedNow.subtract(const Duration(days: 2)),
              isPrerelease: true,
              assets: const [Asset(fileName: 'tester.apk', sizeBytes: 1)],
            ),
            rel('moltenvk-1.2', const Duration(days: 1), ['moltenvk.zip']),
          ]),
        );
        expect(r.project.latestRelease?.tag, 'build-457');
        expect(r.project.state, ProjectState.updateAvailable);
      });

      test(
        'a repo with no file for us in any release keeps them all',
        () async {
          final r = await runWithFiles(
            auto(),
            repoInfo([
              rel('v1.1', const Duration(days: 3), ['notes.txt']),
            ]),
          );
          expect(r.project.latestRelease?.tag, 'v1.1');
        },
      );
    });

    test('a held release with no known date offers nothing', () async {
      final r = await run(
        auto(downloaded: 'mystery'),
        repoInfo([rel('v1.1', const Duration(days: 2))]),
      );
      expect(r.project.state, ProjectState.upToDate);
    });

    test('a held release no longer listed keeps its saved date', () async {
      final r = await run(
        fixtureProject(
          'a',
          auto: true,
          downloaded: 'gone',
          state: ProjectState.checking,
        ),
        repoInfo([rel('v1.1', const Duration(days: 2))]),
      );
      expect(r.project.state, ProjectState.updateAvailable);
      expect(r.project.releaseDates['gone'], isNotNull);
    });

    test('offers the newest mature release, not the newest', () async {
      final r = await run(
        auto(seen: 'v1.2'),
        repoInfo([
          rel('v1.1', const Duration(days: 2)),
          rel('v1.2', const Duration(hours: 2)),
        ]),
      );
      expect(r.project.latestRelease?.tag, 'v1.1');
      expect(r.waiting?.tag, 'v1.2');
    });

    test('with nothing mature it waits', () async {
      final r = await run(
        auto(seen: 'v1.2'),
        repoInfo([rel('v1.2', const Duration(hours: 2))]),
      );
      expect(r.project.state, ProjectState.maturing);
    });

    test('a downloaded release is not offered again', () async {
      final r = await run(
        auto(seen: 'v1.1', downloaded: 'v1.1'),
        repoInfo([rel('v1.1', const Duration(days: 2))]),
      );
      expect(r.project.state, ProjectState.upToDate);
    });

    test(
      'a linked app stays offered until the download is installed',
      () async {
        final r = await run(
          fixtureProject(
            'a',
            installed: 'v1.0',
            auto: true,
            state: ProjectState.checking,
          ).copyWith(downloadedTag: 'v1.1'),
          repoInfo([rel('v1.1', const Duration(days: 2))]),
        );
        expect(r.project.state, ProjectState.updateAvailable);
      },
    );

    test('the last seen version survives a check', () async {
      final r = await run(
        auto(seen: 'v1.2'),
        repoInfo([rel('v1.1', const Duration(days: 2))]),
      );
      expect(r.project.seenVersion, 'v1.2');
    });
  });

  test('a round reports each position, starting from 1', () async {
    final seen = <int>[];
    await checker(
      FakeHost({}),
    ).checkAll([p(seen: 'v1'), p(seen: 'v1')], onProgress: seen.add);
    expect(seen, [1, 2]);
  });

  test('a round asks 12 at once of a big host and 4 of a self-hosted one, '
      'and answers in order', () async {
    final names = [for (var i = 0; i < 30; i++) 'r$i'];
    final info = {for (final n in names) n: repoInfo([])};
    final github = CountingHost(info);
    final own = CountingHost(info);
    final projects = [
      for (final n in names) ...[
        fixtureProject(n),
        Project(
          id: 'forgejo:git.example.org/me/$n',
          host: Host.forgejo,
          server: 'git.example.org',
          owner: 'me',
          name: n,
          stars: 0,
          state: ProjectState.checking,
        ),
      ],
    ];
    final heard = <String>[];
    final results = await UpdateChecker(
      hosts: {Host.github: github, Host.forgejo: own},
      clock: () => fixedNow,
    ).checkAll(projects, onResult: (r) => heard.add(r.project.id));
    expect(github.peak, 12);
    expect(own.peak, 4);
    expect(
      [for (final r in results) r.project.id],
      [for (final p in projects) p.id],
    );
    expect(heard, [for (final p in projects) p.id]);
  });

  test('a host that throws ends the round without asking more', () async {
    final names = [for (var i = 0; i < 30; i++) 'r$i'];
    final host = _ThrowsOn('r0', {for (final n in names) n: repoInfo([])});
    await expectLater(
      checker(host).checkAll([for (final n in names) fixtureProject(n)]),
      throwsStateError,
    );
    // Only the rest of the first 12, already on their way.
    expect(host.asked, names.skip(1).take(11));
  });

  test('a rate limit does not mark paused projects as failed', () async {
    final host = FakeHost(
      {},
      fail: {'a': const HostError(HostErrorKind.rateLimited, 'limit')},
    );
    final paused = fixtureProject('b').copyWith(checksEnabled: false);
    final results = await checker(host).checkAll([p(seen: 'v1'), paused]);
    expect(results.last.error, isNull);
    expect(results.last.project.state, ProjectState.paused);
  });

  group('the report', () {
    const limit = HostError(HostErrorKind.rateLimited, 'limit reached');
    const offline = HostError(HostErrorKind.network, 'offline');
    const gone = HostError(HostErrorKind.notFound, 'gone');
    final old = p(seen: 'v1');
    Project state(ProjectState s) => old.copyWith(state: s);
    Project offered(String tag, {ProjectState? state}) => fixtureProject(
      'a',
      state: state ?? ProjectState.updateAvailable,
      release: rel(tag, const Duration(days: 2)),
    );
    int fresh(Project before, Project after, {Project? kept}) => CheckReport.of(
      [before],
      [CheckResult(after)],
      [kept ?? after],
    ).newReleases;

    test('a new tag counts, the same offer does not', () {
      expect(fresh(offered('v2'), offered('v3')), 1);
      expect(fresh(offered('v2'), offered('v2')), 0);
    });

    test('a release that finished maturing counts', () {
      expect(
        fresh(offered('v2', state: ProjectState.maturing), offered('v2')),
        1,
      );
    });

    test('recovering from an error is not a new release', () {
      expect(fresh(offered('v2', state: ProjectState.error), offered('v2')), 0);
    });

    test('an offer taken back does not count', () {
      expect(
        fresh(
          old,
          offered('v2'),
          kept: offered('v2', state: ProjectState.upToDate),
        ),
        0,
      );
    });

    test('a project removed during the round is left out', () {
      final report = CheckReport.of(
        [old],
        [CheckResult(offered('v2'), error: gone)],
        [null],
      );
      expect(report.checked, 0);
      expect(report.errors, isEmpty);
    });

    test('projects no host answered for were not checked', () {
      final failed = state(ProjectState.error);
      final paused = state(ProjectState.paused);
      final report = CheckReport.of(
        [old, old, old, old],
        [
          CheckResult(old, error: limit),
          CheckResult(old, error: offline),
          CheckResult(paused),
          CheckResult(failed, error: gone),
        ],
        [old, old, paused, failed],
      );
      expect(report.checked, 1);
      expect(report.errors.length, 3);
    });

    test('the summary counts in words', () {
      expect(
        const CheckReport(checked: 214, newReleases: 3).summary,
        '214 checked: 3 new releases',
      );
      expect(
        const CheckReport(
          checked: 2,
          newReleases: 1,
          errors: [('a', 'b')],
        ).summary,
        '2 checked: 1 new release, 1 error',
      );
      expect(
        const CheckReport(checked: 2, newReleases: 0).summary,
        '2 checked: no new releases',
      );
    });
  });
}

/// Throws for [name], breaking the never-throw contract on purpose.
class _ThrowsOn extends FakeHost {
  _ThrowsOn(this.name, super.byName);

  final String name;

  @override
  Future<FetchResult> fetch(RepoRef ref, {bool allReleases = false}) async {
    if (ref.name == name) throw StateError('boom');
    return super.fetch(ref, allReleases: allReleases);
  }
}
