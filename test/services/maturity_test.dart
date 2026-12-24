import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/maturity.dart';

final now = DateTime.utc(2026, 11, 3, 12);
const window = Duration(hours: 24);

Release rel(String tag, Duration age, {bool pre = false}) =>
    Release(tag: tag, publishedAt: now.subtract(age), isPrerelease: pre);

void main() {
  group('maturity', () {
    test('a release younger than the window waits', () {
      final r = evaluateMaturity(
        [rel('v1', const Duration(hours: 3))],
        now: now,
        window: window,
      );
      expect(r.offer, isNull);
      expect(r.waiting?.tag, 'v1');
      expect(
        maturesIn(r.waiting!, now: now, window: window),
        const Duration(hours: 21),
      );
    });

    test('exactly at the window boundary the release is mature', () {
      final r = evaluateMaturity([rel('v1', window)], now: now, window: window);
      expect(r.offer?.tag, 'v1');
      expect(r.waiting, isNull);
    });

    // The worked example: v2.9.0 matured, hotfix v2.9.1 still waiting.
    final hotfix = [
      rel('v2.9.0', const Duration(hours: 25)),
      rel('v2.9.1', const Duration(hours: 20)),
    ];

    test('offers the newest mature release and reports the newer one', () {
      final r = evaluateMaturity(hotfix, now: now, window: window);
      expect(r.offer?.tag, 'v2.9.0');
      expect(r.waiting?.tag, 'v2.9.1');
    });

    test('pre-releases are ignored unless asked', () {
      final list = [
        rel('v1', const Duration(days: 3)),
        rel('v2-rc1', const Duration(days: 2), pre: true),
      ];
      expect(evaluateMaturity(list, now: now, window: window).offer?.tag, 'v1');
      expect(
        evaluateMaturity(
          list,
          now: now,
          window: window,
          includePrereleases: true,
        ).offer?.tag,
        'v2-rc1',
      );
    });

    test('a zero window makes every release mature on discovery', () {
      final r = evaluateMaturity(
        [rel('v1', Duration.zero)],
        now: now,
        window: Duration.zero,
      );
      expect(r.offer?.tag, 'v1');
    });
  });

  test('the later date wins, whatever the tags are called', () {
    final r = evaluateMaturity(
      [
        rel('Leonidas', const Duration(days: 30)),
        rel('Hercules', const Duration(days: 2)),
        rel('alpha', const Duration(days: 9)),
      ],
      now: now,
      window: window,
    );
    expect(r.offer?.tag, 'Hercules');
  });

  test('only releases published after the held one count', () {
    final held = now.subtract(const Duration(days: 5));
    final r = evaluateMaturity(
      [
        rel('v9.9', const Duration(days: 7)),
        rel('v1.0', const Duration(days: 5)),
      ],
      now: now,
      window: window,
      since: held,
    );
    expect(r.offer, isNull);
    expect(r.waiting, isNull);
  });

  group('Project.isNewer', () {
    final at = DateTime.utc(2026, 11, 1);
    final p = Project(
      id: 'github:a/b',
      host: Host.github,
      owner: 'a',
      name: 'b',
      stars: 0,
      state: ProjectState.upToDate,
      latestRelease: Release(tag: 'Hercules', publishedAt: at),
      releaseDates: {
        'Leonidas': at.subtract(const Duration(days: 1)),
        'Twin': at,
        'Hercules': at.subtract(const Duration(days: 9)),
      },
    );

    test('goes by date, whatever the tags are called', () {
      expect(p.isNewer('Hercules', 'Leonidas'), isTrue);
      expect(p.isNewer('Leonidas', 'Hercules'), isFalse);
    });

    test('the card release wins over a saved date', () {
      expect(p.dateOf('Hercules'), at);
    });

    test('a tie or an unknown date is never newer', () {
      expect(p.isNewer('Twin', 'Hercules'), isFalse);
      expect(p.isNewer('Hercules', 'Twin'), isFalse);
      expect(p.isNewer('Hercules', 'Nobody'), isFalse);
      expect(p.isNewer('Nobody', 'Hercules'), isFalse);
    });
  });

  test('releases out at the same moment keep the host order', () {
    final at = DateTime.utc(2026, 11, 1);
    final list = [
      for (final t in ['b', 'a', 'c']) Release(tag: t, publishedAt: at),
    ];
    for (var i = 0; i < 5; i++) {
      expect(newestFirst(list).map((r) => r.tag), ['b', 'a', 'c']);
    }
  });
}
