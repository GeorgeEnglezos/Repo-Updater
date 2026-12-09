import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/asset_picker.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/repo_ref.dart';

/// Test-only data. The app itself starts with an empty library.

final fixedNow = DateTime.utc(2026, 11, 3, 12);

/// How long a wait in [until] or [pumpUntil] may take before the test fails.
/// It only bounds a hang: a passing wait ends as soon as its condition holds.
/// Busy CI runners can stall for many seconds, so this is far above what a
/// PC needs, and dart_test.yaml gives each test room for it.
const waitLimit = Duration(seconds: 60);

/// Waits for real time to make [done] true, for work that runs off the test
/// clock.
Future<void> until(bool Function() done) async {
  final waited = Stopwatch()..start();
  while (!done() && waited.elapsed < waitLimit) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(done(), isTrue, reason: 'timed out waiting');
}

/// [until] for widget tests: file calls only run in real time inside
/// runAsync, and each answer needs a frame to move on.
Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
  final waited = Stopwatch()..start();
  while (!done() && waited.elapsed < waitLimit) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(done(), isTrue, reason: 'timed out waiting');
}

/// Deletes a test's temp folder once work still running after the test, like
/// an install reading its file, lets go of it. Windows refuses to delete an
/// open file.
Future<void> deleteWhenFree(Directory dir) => until(() {
  try {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  } on FileSystemException {
    // Still open: the next try may get it.
  }
  return !dir.existsSync();
});

/// Skip reason for a test that installs Windows files (.msi, .exe, .zip)
/// through AppState, which asks the device's own OS what it can install.
final windowsOnly = currentTarget().os == 'windows'
    ? null
    : 'installs Windows files, which only Windows can';

Release rel(
  String tag,
  Duration age, [
  List<String> files = const ['app-x64-setup.exe'],
]) => Release(
  tag: tag,
  publishedAt: fixedNow.subtract(age),
  assets: [for (final f in files) Asset(fileName: f, sizeBytes: 1000000)],
);

Project fixtureProject(
  String name, {
  String owner = 'acme',
  ProjectState state = ProjectState.upToDate,
  String? description,
  List<String> topics = const [],
  List<String> folderIds = const [],
  Release? release,
  String? installed,
  String? seen,
  bool auto = false,
  String? downloaded,
  List<String>? platforms,
  Duration heldAge = const Duration(days: 30),
}) => Project(
  id: 'github:$owner/$name',
  host: Host.github,
  owner: owner,
  name: name,
  stars: 1200,
  state: state,
  description: description,
  topics: topics,
  folderIds: folderIds,
  latestRelease: release,
  app: installed == null
      ? null
      : InstalledApp(kind: AppKind.portable, version: installed),
  seenVersion: seen,
  autoDownload: auto,
  downloadedTag: downloaded,
  platforms: platforms,
  downloadedFile: downloaded == null ? null : 'C:/dl/app-$downloaded.zip',
  // What the project holds came out [heldAge] ago, unless it is [release].
  releaseDates: {
    for (final tag in {installed, seen, downloaded}.nonNulls)
      if (tag != release?.tag) tag: fixedNow.subtract(heldAge),
  },
);

const fixtureFolders = [
  Folder(id: 'tools', name: 'Tools', source: FolderSource.local),
  Folder(id: 'games', name: 'Games', source: FolderSource.local),
];

final fixtureProjects = [
  fixtureProject(
    'pixelforge',
    state: ProjectState.updateAvailable,
    description: 'Fast, scriptable image editor.',
    topics: ['image', 'editor', 'cli'],
    release: rel('v2.9.0', const Duration(days: 2)),
    seen: 'v2.8.1',
    auto: true,
  ),
  fixtureProject(
    'orbit-notes',
    state: ProjectState.maturing,
    description: 'Local-first notes.',
    release: rel('v1.14.0', const Duration(hours: 18)),
    seen: 'v1.13.0',
  ),
  fixtureProject(
    'tunebox',
    description: 'Minimal music player.',
    release: rel('v0.9.3', const Duration(days: 9)),
  ),
  fixtureProject('tapestry', state: ProjectState.noReleases),
  fixtureProject(
    'agentdeck',
    folderIds: ['tools'],
    topics: ['ai'],
    release: rel('v0.18.0', const Duration(days: 3)),
  ),
  fixtureProject(
    'emuhub',
    folderIds: ['tools', 'games'],
    state: ProjectState.error,
    release: rel('v7.0.2', const Duration(days: 4)),
  ),
];

/// Answers from a fixed table or with an error, and records what it was asked.
class FakeHost implements HostApi {
  FakeHost(
    this.byName, {
    this.fail = const {},
    this.groups = const {},
    this.groupName,
    this.readmes = const {},
  });

  /// Repo name to README text.
  final Map<String, String> readmes;

  @override
  Future<String?> readme(RepoRef ref) async {
    final e = fail[ref.name];
    if (e != null) throw e;
    return readmes[ref.name];
  }

  final Map<String, RepoInfo> byName;
  final Map<String, HostError> fail;

  /// Group name to the repository links it lists.
  final Map<String, List<String>> groups;

  /// The name the host gives a group, as it does for star lists.
  final String? groupName;
  final asked = <String>[];

  @override
  Future<GroupResult> listGroup(GroupRef group) async {
    final links = groups[group.name];
    return links == null
        ? const GroupResult(
            error: HostError(HostErrorKind.notFound, "can't see this group"),
          )
        : GroupResult(links: links, name: groupName);
  }

  @override
  Future<FetchResult> fetch(RepoRef ref, {bool allReleases = false}) async {
    asked.add(ref.name);
    final e = fail[ref.name];
    if (e != null) return FetchFailed(e);
    final info = byName[ref.name];
    if (info == null) {
      return const FetchFailed(
        HostError(HostErrorKind.notFound, "can't see this repository"),
      );
    }
    return Fetched(info);
  }
}

/// Holds every answer until [gate] completes, to test edits made mid-check.
class SlowHost extends FakeHost {
  SlowHost(this.gate, super.byName);

  final Completer<void> gate;

  @override
  Future<FetchResult> fetch(RepoRef ref, {bool allReleases = false}) async {
    await gate.future;
    return super.fetch(ref, allReleases: allReleases);
  }
}

/// Takes a moment over every answer, and keeps the most it was asked at once.
class CountingHost extends FakeHost {
  CountingHost(super.byName);

  var _now = 0;
  var _started = 0;
  var peak = 0;

  @override
  Future<FetchResult> fetch(RepoRef ref, {bool allReleases = false}) async {
    if (++_now > peak) peak = _now;
    // Later requests answer sooner, so order kept on the way out is real.
    final wait = 3000 - 50 * _started++;
    await Future<void>.delayed(Duration(microseconds: wait < 0 ? 0 : wait));
    _now--;
    return super.fetch(ref, allReleases: allReleases);
  }
}

/// Breaks the never-throw contract on purpose, to test that a check still
/// ends cleanly.
class ThrowingHost implements HostApi {
  @override
  Future<FetchResult> fetch(RepoRef ref, {bool allReleases = false}) =>
      throw StateError('boom');

  @override
  Future<GroupResult> listGroup(GroupRef group) => throw StateError('boom');

  @override
  Future<String?> readme(RepoRef ref) => throw StateError('boom');
}

RepoInfo repoInfo(
  List<Release> releases, {
  bool archived = false,
  String? description,
  String? owner,
}) => RepoInfo(
  stars: 5,
  releases: releases,
  archived: archived,
  description: description,
  owner: owner,
);
