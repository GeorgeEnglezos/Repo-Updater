import '../models/project.dart';

/// The outcome of applying the maturity window to a project's releases.
class MaturityResult {
  const MaturityResult({this.offer, this.waiting, this.waitLeft});

  /// Newest release that may notify and download now.
  final Release? offer;

  /// A newer release still inside the window, if any.
  final Release? waiting;

  /// Time until [waiting] matures.
  final Duration? waitLeft;
}

/// Applies the maturity window. The clock starts at the publish time, so a release
/// discovered after a long offline gap is already mature. The offer is the
/// newest mature release, even while a newer one waits.
///
/// Only releases published after [since] count; null counts every release.
/// Order comes from publish dates alone, never from tag names.
MaturityResult evaluateMaturity(
  List<Release> releases, {
  required DateTime now,
  required Duration window,
  DateTime? since,
  bool includePrereleases = false,
}) {
  final candidates = newestFirst(
    releases
        .where((r) => includePrereleases || !r.isPrerelease)
        .where((r) => since == null || r.publishedAt.isAfter(since)),
  );
  if (candidates.isEmpty) return const MaturityResult();

  bool mature(Release r) => now.difference(r.publishedAt) >= window;
  final newest = candidates.first;
  final waiting = mature(newest) ? null : newest;
  final waitLeft = waiting == null
      ? null
      : maturesIn(waiting, now: now, window: window);

  return MaturityResult(
    offer: candidates.where(mature).firstOrNull,
    waiting: waiting,
    waitLeft: waitLeft,
  );
}

/// [releases] by publish date, the latest first. Ties keep the host's order,
/// so the same list always gives the same answer.
List<Release> newestFirst(Iterable<Release> releases) => [
  for (final (_, r)
      in releases.indexed.toList()..sort(
        (a, b) => switch (b.$2.publishedAt.compareTo(a.$2.publishedAt)) {
          0 => a.$1 - b.$1,
          final c => c,
        },
      ))
    r,
];

/// Time left until [r] matures, never negative.
Duration maturesIn(
  Release r, {
  required DateTime now,
  required Duration window,
}) {
  final left = window - now.difference(r.publishedAt);
  return left.isNegative ? Duration.zero : left;
}

/// [tag] without the `v` many projects put in front of the version.
String bareVersion(String tag) => tag.replaceFirst(RegExp('^[vV]'), '');
