import 'dart:collection';

import '../models/project.dart';
import 'hosts.dart';
import 'maturity.dart';
import 'repo_ref.dart';

/// Runs [work] on every item, up to 12 requests at once to each big host
/// (GitHub, GitLab, Codeberg) and 4 to each self-hosted server, and hands
/// each answer to [done] in list order, so callers see the same order as
/// one at a time. [work] gets the item's position and the item.
Future<void> byHost<T, R>(
  List<T> items, {
  required RepoRef Function(T item) ref,
  required Future<R> Function(int i, T item) work,
  required void Function(int i, R result) done,
}) async {
  final queues = <String, Queue<int>>{};
  final atOnce = <String, int>{};
  for (final (i, item) in items.indexed) {
    final r = ref(item);
    final key = r.server ?? r.host.name;
    (queues[key] ??= Queue()).add(i);
    atOnce[key] = r.server == null ? 12 : 4;
  }
  final answers = List<(R,)?>.filled(items.length, null);
  var next = 0;
  Future<void> worker(Queue<int> queue) async {
    while (queue.isNotEmpty) {
      final i = queue.removeFirst();
      try {
        answers[i] = (await work(i, items[i]),);
      } on Object {
        // Nothing after this can reach [done], so ask for no more.
        for (final q in queues.values) {
          q.clear();
        }
        rethrow;
      }
      while (next < items.length && answers[next] != null) {
        final n = next++;
        done(n, answers[n]!.$1);
      }
    }
  }

  await Future.wait([
    for (final MapEntry(:key, value: queue) in queues.entries)
      for (var w = 0; w < atOnce[key]!; w++) worker(queue),
  ]);
}

/// One project after a check. [error] is set when the host could not be
/// asked. [waiting] is a newer release still inside the maturity window,
/// shown next to an offered one.
class CheckResult {
  const CheckResult(this.project, {this.error, this.waiting, this.waitLeft});

  final Project project;
  final HostError? error;
  final Release? waiting;
  final Duration? waitLeft;
}

/// No host could be reached, so a round told us nothing. A project that isn't
/// checked proves nothing either way; any other answer means a host replied.
bool wasOffline(List<CheckResult> results) {
  bool network(CheckResult r) => r.error?.kind == HostErrorKind.network;
  return results.any(network) &&
      results.every(
        (r) => network(r) || r.project.state == ProjectState.paused,
      );
}

/// How a full round went.
class CheckReport {
  const CheckReport({
    required this.checked,
    required this.newReleases,
    this.errors = const [],
  });

  /// Works out a round's report. [before], [results] and [after] line up:
  /// the project going in, what the host said, and what the library kept,
  /// which is null for a project removed meanwhile. Only projects a host
  /// really answered for count as checked.
  factory CheckReport.of(
    List<Project> before,
    List<CheckResult> results,
    List<Project?> after,
  ) {
    var checked = 0;
    var fresh = 0;
    final errors = <(String, String)>[];
    for (final (i, r) in results.indexed) {
      final kept = after[i];
      if (kept == null) continue;
      final error = r.error;
      if (error != null) errors.add((kept.name, error.plain));
      if (r.project.state == ProjectState.paused ||
          error?.kind == HostErrorKind.rateLimited ||
          error?.kind == HostErrorKind.network) {
        continue;
      }
      checked++;
      final old = before[i];
      if (kept.state == ProjectState.updateAvailable &&
          (old.state == ProjectState.maturing ||
              old.latestRelease?.tag != kept.latestRelease?.tag)) {
        fresh++;
      }
    }
    return CheckReport(checked: checked, newReleases: fresh, errors: errors);
  }

  final int checked;
  final int newReleases;

  /// Project name and reason, for each project that failed.
  final List<(String, String)> errors;

  String get errorCount =>
      '${errors.length} ${errors.length == 1 ? 'error' : 'errors'}';

  /// "214 checked: 3 new releases, 1 error".
  String get summary {
    final news = switch (newReleases) {
      0 => 'no new releases',
      1 => '1 new release',
      final n => '$n new releases',
    };
    final failed = errors.isEmpty ? '' : ', $errorCount';
    return '$checked checked: $news$failed';
  }
}

/// Turns what a host reports into a card state.
class UpdateChecker {
  UpdateChecker({
    required this.hosts,
    required this.clock,
    this.window = const Duration(hours: 24),
    this.includePrereleases = true,
    this.hasFile,
  });

  final Map<Host, HostApi> hosts;
  final DateTime Function() clock;
  final Duration window;
  final bool includePrereleases;

  /// Whether a release has a file for the project's platforms. Null counts
  /// every release.
  final bool Function(Project, Release)? hasFile;

  Future<CheckResult> check(Project p) async {
    if (!p.checksEnabled) {
      return CheckResult(p.copyWith(state: ProjectState.paused));
    }
    final api = hosts[p.host];
    if (api == null) {
      return CheckResult(
        p.copyWith(state: ProjectState.error),
        error: HostError(
          HostErrorKind.badResponse,
          'no client for ${p.host.name}',
        ),
      );
    }
    final result = await api.fetch(refOf(p));
    return switch (result) {
      // Offline or rate limited: keep the last known data.
      FetchFailed(:final error)
          when error.kind == HostErrorKind.network ||
              error.kind == HostErrorKind.rateLimited =>
        CheckResult(p, error: error),
      FetchFailed(:final error) => CheckResult(
        p.copyWith(state: ProjectState.error),
        error: error,
      ),
      Fetched(:final info) => _apply(p, info),
    };
  }

  /// Checks every project, several at once per host (see [byHost]). Once a
  /// host reports its rate limit, that host's projects not yet asked are
  /// not asked and carry the same error, so the UI can say "not checked".
  /// [onProgress] gets the position of the next answer due, from 1, and
  /// [onResult] each answer, in order.
  Future<List<CheckResult>> checkAll(
    List<Project> projects, {
    void Function(int position)? onProgress,
    void Function(CheckResult result)? onResult,
  }) async {
    // By server: one self-hosted server's limit says nothing about another.
    final stopped = <String, HostError>{};
    // Network failures in a row, so a dead connection doesn't cost every
    // project its own timeout.
    final misses = <String, int>{};
    final out = <CheckResult>[];
    if (projects.isNotEmpty) onProgress?.call(1);
    await byHost(
      projects,
      ref: refOf,
      work: (i, p) async {
        final key = p.server ?? p.host.name;
        final stop = p.checksEnabled ? stopped[key] : null;
        if (stop != null) return CheckResult(p, error: stop);
        final r = await check(p);
        final error = r.error;
        if (error?.kind == HostErrorKind.network) {
          misses[key] = (misses[key] ?? 0) + 1;
        } else if (p.checksEnabled) {
          misses.remove(key);
        }
        if (error != null &&
            (error.kind == HostErrorKind.rateLimited || misses[key] == 3)) {
          stopped[key] = error;
        }
        return r;
      },
      done: (_, r) {
        out.add(r);
        onResult?.call(r);
        if (out.length < projects.length) onProgress?.call(out.length + 1);
      },
    );
    return out;
  }

  CheckResult _apply(Project p, RepoInfo info) {
    // When each release came out: what the host lists now, then what earlier
    // checks saved, for a release this project holds that is no longer listed.
    final dates = {for (final r in info.releases) r.tag: r.publishedAt};
    if (p.latestRelease case final r?) {
      dates.putIfAbsent(r.tag, () => r.publishedAt);
    }
    for (final MapEntry(key: tag, value: date) in p.releaseDates.entries) {
      if (_holds(p, tag)) dates.putIfAbsent(tag, () => date);
    }
    final current = p.autoDownload
        ? _held(p, dates)
        : p.installedVersion ?? p.seenVersion;
    // Only releases with a file for this project's platforms count, so a side
    // release, like a library for another OS, never stands in for the app. A
    // repo where none has one is judged on all of them, as before.
    final hasFile = this.hasFile;
    final withFile = hasFile == null
        ? info.releases
        : info.releases.where((r) => hasFile(p, r)).toList();
    final releases = withFile.isEmpty ? info.releases : withFile;
    final visible = newestFirst(
      releases.where((r) => includePrereleases || !r.isPrerelease),
    );
    final newestOverall = visible.firstOrNull;

    // The host's spelling, when it differs only in case: a phone keyboard
    // capitalises what was typed. Another owner is a moved repo, left alone.
    final spelled = info.owner?.toLowerCase() == p.owner.toLowerCase()
        ? info.owner
        : null;

    Project refreshed(ProjectState state, Release? release, {String? seen}) =>
        p.refreshed(
          owner: spelled,
          stars: info.stars,
          description: info.description,
          topics: info.topics,
          isArchived: info.archived,
          state: state,
          latestRelease: release,
          seenVersion: seen ?? p.seenVersion,
          releaseDates: dates,
        );

    if (newestOverall == null) {
      // Pre-releases switched off: keep the newest one on the card so the
      // UI can say "Only pre-releases" rather than "No releases".
      final newestPre = newestFirst(releases).firstOrNull;
      return CheckResult(
        refreshed(
          info.archived ? ProjectState.archived : ProjectState.noReleases,
          newestPre,
        ),
      );
    }
    // Seen for the first time with nothing installed: what exists now is the
    // baseline, not news. Only later releases notify. Auto-download has no
    // baseline: it wants the newest mature release from the start.
    if (current == null && !p.autoDownload) {
      return CheckResult(
        refreshed(
          info.archived ? ProjectState.archived : ProjectState.upToDate,
          newestOverall,
          seen: newestOverall.tag,
        ),
      );
    }

    final since = current == null ? null : dates[current];
    // A held release whose date isn't known offers nothing, rather than a
    // guess that downloads or installs something.
    final m = current != null && since == null
        ? const MaturityResult()
        : evaluateMaturity(
            releases,
            now: clock(),
            window: window,
            since: since,
            includePrereleases: includePrereleases,
          );
    final offer = m.offer;
    if (offer != null) {
      return CheckResult(
        refreshed(ProjectState.updateAvailable, offer),
        waiting: m.waiting,
        waitLeft: m.waitLeft,
      );
    }
    final waiting = m.waiting;
    if (waiting != null) {
      return CheckResult(
        refreshed(ProjectState.maturing, waiting),
        waiting: waiting,
        waitLeft: m.waitLeft,
      );
    }
    final state = info.archived
        ? ProjectState.archived
        : p.installedVersion != null
        ? ProjectState.installed
        : ProjectState.upToDate;
    return CheckResult(refreshed(state, newestOverall));
  }

  /// The newest release auto-download has nothing left to do for. A linked
  /// app's download doesn't count: until it is installed it is still an update.
  /// Nothing the user dismissed counts either: auto-download always fetches.
  /// One whose date isn't known comes first, so nothing is offered past it.
  String? _held(Project p, Map<String, DateTime> dates) {
    final held = [
      p.installedVersion,
      if (p.app == null) p.downloadedTag,
    ].nonNulls.toList();
    return held.where((t) => dates[t] == null).firstOrNull ??
        (held..sort((a, b) => dates[b]!.compareTo(dates[a]!))).firstOrNull;
  }

  /// Whether [tag] names a release [p] has seen, downloaded or installed.
  bool _holds(Project p, String tag) =>
      tag == p.seenVersion ||
      tag == p.downloadedTag ||
      tag == p.installedVersion ||
      p.extraFiles.values.any((f) => f.tag == tag);
}
