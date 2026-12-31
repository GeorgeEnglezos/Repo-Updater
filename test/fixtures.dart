// Test data, fakes and the app's state. Helpers that pump widgets are in
// pump.dart.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/asset_picker.dart';
import 'package:repo_updater/services/device.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/notifications.dart';
import 'package:repo_updater/services/quick_finds.dart';
import 'package:repo_updater/services/repo_ref.dart';
import 'package:repo_updater/services/update_checker.dart';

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

/// The library file at [path] while another program holds it: the first
/// [refusals] reads fail, and so does every rename and copy.
class HeldFile extends Fake implements File {
  HeldFile(this.path, {this.refusals = 1000});

  @override
  final String path;
  int refusals;

  late final _real = File(path);
  late final _held = FileSystemException('in use', path);

  @override
  Directory get parent => _real.parent;

  @override
  Future<bool> exists() => _real.exists();

  @override
  Future<Uint8List> readAsBytes() async =>
      refusals-- > 0 ? throw _held : await _real.readAsBytes();

  @override
  Future<File> rename(String newPath) async => throw _held;

  @override
  Future<File> copy(String newPath) async => throw _held;
}

/// Makes the app look like the Android one until the test ends.
void asAndroid() {
  isAndroid = true;
  addTearDown(() => isAndroid = Platform.isAndroid);
}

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

/// A release with one file for each desktop OS, each with an address.
Release downloadableRelease() => Release(
  tag: 'v1.0.0',
  publishedAt: fixedNow.subtract(const Duration(days: 9)),
  assets: [
    for (final f in ['app-x64-setup.exe', 'app-x86_64.AppImage', 'app.dmg'])
      Asset(fileName: f, sizeBytes: 4, url: 'https://dl/$f'),
  ],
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

final fullLibrary = LibraryData(
  folders: fixtureFolders,
  projects: fixtureProjects,
);

/// The app's state over [data], whose checks ask [host] as GitHub. [hosts]
/// takes its place for other hosts, or for a host a test swaps later: it is
/// read again for every check. [clock] is the app's own, [checkClock] what
/// the age of a release is counted from; both stand still at [fixedNow].
AppState stateWith({
  LibraryData data = const LibraryData(),
  HostApi? host,
  Map<Host, HostApi> Function()? hosts,
  DateTime Function()? clock,
  DateTime Function()? checkClock,
  LibraryStore? store,
  String defaultDownloadRoot = '',
  bool hasTray = false,
  bool background = false,
  Future<bool> Function()? loginItemOn,
  Future<bool> Function(bool)? setLoginItem,
  Future<String?> Function()? readCliToken,
  Future<TokenCheck> Function(Host, String)? checkToken,
  Future<void> Function(Note)? notify,
  Future<void> Function(String)? unnotify,
  Future<bool> Function()? notificationsAllowed,
  Future<bool> Function()? isMetered,
  Future<FetchResult> Function()? fetchSelf,
  Future<QuickList> Function()? fetchQuickFinds,
  Future<String?> Function()? takeShared,
  DownloadService? downloads,
  InstallService? installs,
}) {
  final github = host ?? FakeHost({});
  return AppState(
    initial: data,
    checkerFor: (s) => UpdateChecker(
      hosts: hosts?.call() ?? {Host.github: github},
      clock: checkClock ?? () => fixedNow,
      window: s.window,
    ),
    clock: clock ?? () => fixedNow,
    store: store,
    defaultDownloadRoot: defaultDownloadRoot,
    hasTray: hasTray,
    background: background,
    loginItemOn: loginItemOn,
    setLoginItem: setLoginItem,
    readCliToken: readCliToken,
    checkToken: checkToken,
    notify: notify,
    unnotify: unnotify,
    notificationsAllowed: notificationsAllowed,
    isMetered: isMetered,
    fetchSelf: fetchSelf,
    fetchQuickFinds: fetchQuickFinds,
    takeShared: takeShared,
    downloads: downloads,
    installs: installs,
  );
}

/// Two groups for a PC and one for a phone. `both` is in two of them.
final quickGroups = [
  QuickGroup.parse('pc-tools', '''
{"name": "PC tools", "about": "Small helpers", "platforms": ["windows", "linux"],
 "repos": [
  {"repo": "acme/alpha", "about": "Finds files", "platforms": ["windows"]},
  {"repo": "acme/both", "name": "Both Ways", "platforms": ["windows", "linux"]},
  {"repo": "acme/penguin", "about": "Linux only", "platforms": ["linux"]}
 ]}''')!,
  QuickGroup.parse('media', '''
{"name": "Media", "about": "Watch and listen", "platforms": ["windows"],
 "repos": [
  {"repo": "acme/both", "name": "Both Ways", "platforms": ["windows"]},
  {"repo": "acme/player", "about": "Plays music", "platforms": ["windows"]}
 ]}''')!,
  QuickGroup.parse('phone', '''
{"name": "Phone apps", "about": "For your phone", "platforms": ["android"],
 "repos": [
  {"repo": "acme/pocket", "about": "Notes", "platforms": ["android"]}
 ]}''')!,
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

/// Also answers searches, from [found] by what was searched for.
class SearchHost extends FakeHost implements RepoSearch {
  SearchHost(this.found, [super.byName = const {}]);

  /// A [SearchResult], or a future of one.
  final Map<String, FutureOr<SearchResult>> found;
  final searches = <String>[];

  @override
  Future<SearchResult> search(String words) async {
    searches.add(words);
    return await found[words] ?? (hits: const <RepoHit>[], error: null);
  }
}

RepoHit hit(
  String name, {
  String owner = 'acme',
  int stars = 1200,
  List<String>? files = const ['app-setup.exe'],
  bool archived = false,
  Host host = Host.github,
}) => RepoHit(
  ref: RepoRef(host, owner, name),
  stars: stars,
  description: 'About $name',
  archived: archived,
  files: files == null ? null : [files],
);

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
