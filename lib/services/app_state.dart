import 'dart:async';
import 'dart:io'
    show
        Directory,
        File,
        FileSystemEntity,
        FileSystemEntityType,
        FileSystemException;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../models/project.dart';
import 'accounts.dart';
import 'asset_picker.dart';
import 'build_info.dart';
import 'cleanup.dart';
import 'downloads.dart';
import 'format.dart';
import 'hosts.dart';
import 'installer.dart';
import 'library_store.dart';
import 'links.dart';
import 'notifications.dart';
import 'repo_ref.dart';
import 'self_update.dart';
import 'settings.dart';
import 'update_checker.dart';

/// What happened to each line pasted into Add.
class AddReport {
  const AddReport({
    this.added = const [],
    this.duplicates = const [],
    this.invalid = const [],
    this.failed = const {},
    this.joined = 0,
    this.untried = const [],
  });

  final List<String> added;

  /// Repositories already in the library that joined the group's folder.
  final int joined;
  final List<String> duplicates;
  final List<String> invalid;

  /// Input text to the reason it could not be added.
  final Map<String, String> failed;

  /// Input text left over when the add was stopped.
  final List<String> untried;
}

/// A newer release still inside the maturity window.
class Waiting {
  const Waiting(this.release, this.left);
  final Release release;
  final Duration left;

  /// Said beside the release on offer, in the list and in its notification.
  String get note =>
      '${release.tag} is newer, ready in ${formatShortDuration(left)}';
}

/// The one source of truth the screens read. It owns the library, saves
/// every change, and runs checks through an [UpdateChecker]. Nothing here
/// throws to the UI: failures land in [notice] or [errorFor].
class AppState extends ChangeNotifier {
  /// How long to wait between tries while offline, for a connection the
  /// system doesn't announce.
  static const offlineRetry = Duration(minutes: 15);

  AppState({
    required this.checkerFor,
    this.store,
    this.readCliToken,
    AccountStore? accountStore,
    Future<TokenCheck> Function(Host, String)? checkToken,
    this.defaultDownloadRoot = '',
    this.notify,
    this.unnotify,
    this.notificationsAllowed,
    this.askNotifications,
    this.isMetered,
    this.fetchSelf,
    this.onSettings,
    this.hasTray = false,
    this.background = false,
    this.clock = DateTime.now,
    DownloadService? downloads,
    InstallService? installs,
    LibraryData initial = const LibraryData(),
  }) : downloads = downloads ?? DownloadService(),
       installs = installs ?? InstallService(),
       _folders = [...initial.folders],
       _projects = [...initial.projects],
       _keptApps = {...initial.keptApps},
       _settings = initial.settings {
    accounts = Accounts(
      store: accountStore,
      checkToken: checkToken,
      onRejected: (host) => _queue(accountNote(host)),
      onProblem: (message) {
        _notice = message;
        notifyListeners();
      },
    )..addListener(notifyListeners);
    this.downloads
      ..maxActive = _settings.maxDownloads
      ..onFinished = _downloaded
      ..addListener(notifyListeners);
    this.downloads.failures.listen(_downloadFailed);
    this.installs
      ..onInstalled = _installed
      ..onUnwatchedFailure = _installFailed
      ..addListener(notifyListeners);
  }

  /// Shows a system notification. Null in tests that do not need them.
  final Future<void> Function(Note)? notify;

  /// Takes back a project's update note.
  final Future<void> Function(String projectId)? unnotify;

  /// Asks the system whether notifications may show.
  final Future<bool> Function()? notificationsAllowed;

  /// Shows the system's notification prompt, where it has one.
  final Future<void> Function()? askNotifications;

  /// Whether setup has a prompt to show.
  bool get canAskNotifications => askNotifications != null;

  /// Asks the system, then reads its answer.
  Future<void> allowNotifications() async {
    try {
      await askNotifications?.call();
    } on Object {
      // A prompt that failed leaves the answer as it was.
    }
    await refreshNotificationStatus();
  }

  /// Whether the current network is charged by use.
  final Future<bool> Function()? isMetered;

  /// Asks GitHub for Repo Updater's own releases. Null in tests that do not
  /// need it.
  final Future<FetchResult> Function()? fetchSelf;

  /// A newer release of Repo Updater itself, from the last time GitHub
  /// answered.
  Release? get appUpdate => _appUpdate;
  Release? _appUpdate;

  /// Looks for a newer Repo Updater. A failed ask keeps what the last one
  /// found. Background runs skip it: nothing there would show it.
  Future<void> checkAppUpdate() async {
    final fetch = fetchSelf;
    if (fetch == null || background) return;
    if (await fetch() case Fetched(:final info)) {
      final found = newerRelease(appVersion, info.releases, currentTarget());
      if (found?.tag == _appUpdate?.tag) return;
      _appUpdate = found;
      notifyListeners();
    }
  }

  /// Tells the platform side about changed settings (schedule, login item).
  final void Function(Settings)? onSettings;

  /// The app can live in a tray or menu bar: desktop, outside tests.
  final bool hasTray;
  final DateTime Function() clock;

  /// Builds a checker for the current settings (wait time, pre-releases).
  final UpdateChecker Function(Settings) checkerFor;

  /// Null in tests that do not need persistence.
  final LibraryStore? store;

  /// Asks the GitHub CLI for its token. Only used here to report its status.
  final Future<String?> Function()? readCliToken;

  /// Sign-ins, one per host.
  late final Accounts accounts;

  /// Android's periodic task, which ends when its check does.
  final bool background;

  /// Where downloads go until the user picks a folder.
  final String defaultDownloadRoot;

  final DownloadService downloads;
  final InstallService installs;

  final List<Folder> _folders;
  final List<Project> _projects;
  final Map<String, KeptApp> _keptApps;
  Settings _settings;
  bool _checking = false;
  final _checkingIds = <String>{};
  final _checkedAt = <String, DateTime>{};
  final _askedAt = <String, DateTime>{};
  String? _notice;
  final _errors = <String, HostError>{};
  final _waiting = <String, Waiting>{};
  final _history = <String, Future<FetchResult>>{};
  final _readmes = <String, Future<String?>>{};
  bool? _cliReady;
  bool _firstRun = false;
  var _picks = Expando<AssetPick>();

  /// The pick for each OS, without a project's own pattern.
  final _osPicks = Expando<Map<String, AssetPick>>();
  final _missing = <String>{};
  final _installAfter = <String>{};

  /// Downloads nobody started from the app: automatic ones and those from a
  /// notification. Only these say when they are done; the app shows the rest.
  final _announced = <String>{};
  final _asked = <String>{};
  final _installReady = StreamController<String>.broadcast();
  final _noteOpens =
      StreamController<(NoteAction, String?, String?)>.broadcast();
  final _checkDone = StreamController<CheckReport>.broadcast();
  CheckReport? _lastReport;

  /// Position in the running round and its size. Null before it starts.
  (int, int)? _progress;

  /// Waiting for a running check to end. Updates aren't here: they are worked
  /// out from the library each time, so a superseded one simply stops being
  /// due.
  final _notes = <Note>[];
  DateTime? _offlineAt;
  final _syncing = <String>{};
  bool _networkBack = false;
  Timer? _noteTimer;
  bool _wasPaused = false;
  bool _notificationsBlocked = false;

  /// The running pass of [runAutomatic], and whether to go round again.
  Future<void>? _automatic;
  var _automaticAgain = false;

  /// The system refuses to show notifications.
  bool get notificationsBlocked => _notificationsBlocked;

  /// Notification taps that need a screen. The shell opens them.
  Stream<(NoteAction, String?, String?)> get noteOpens => _noteOpens.stream;

  /// Runs what comes due while the app sits open: held notes and scheduled
  /// checks.
  void startTimers() {
    final started = clock();
    _noteTimer ??= Timer.periodic(const Duration(minutes: 1), (_) {
      unawaited(refreshNotificationStatus());
      if (_wasPaused && !paused) notifyListeners();
      _wasPaused = paused;
      // A check under way delivers when it ends, once its results are all
      // in; the next tick starts whatever is due.
      if (_checking || _checkingIds.isNotEmpty) return;
      unawaited(_deliver());
      unawaited(checkIsDue(started) ? autoCheck() : resumeLimited());
    });
  }

  /// Whether an automatic check should run, in a session begun at [started].
  /// Offline, it tries again soon rather than waiting a full interval.
  bool checkIsDue(DateTime started) {
    final offlineAt = _offlineAt;
    if (offlineAt != null) {
      return clock().difference(offlineAt) >= offlineRetry;
    }
    final last = _settings.lastCheck;
    // With Check on app start off, a long closed app waits one interval.
    final since = _settings.checkOnStart || last?.isAfter(started) == true
        ? last
        : started;
    return checkDue(clock(), _settings, since);
  }

  /// The last round reached no host. Old data stays until one does.
  bool get offline => _offlineAt != null;

  /// The system found a network: catches up if a round missed out. A round
  /// under way may have failed before it came back, so that one answers later.
  void backOnline() {
    if (_checking) {
      _networkBack = true;
    } else if (offline) {
      unawaited(autoCheck());
    }
  }

  /// Automatic checks, downloads and installs stopped by the user. Check now
  /// and the project buttons still work.
  bool get paused => _settings.pausedUntil?.isAfter(clock()) ?? false;

  void pause(CheckPause choice) => unawaited(
    updateSettings(_settings.copyWith(pausedUntil: pauseEnd(choice, clock()))),
  );

  /// A check nobody asked for: on launch, on a timer, in the background.
  Future<void> autoCheck() async {
    if (await _autoAllowed()) await checkAll(announce: false);
  }

  /// Checks again the projects a rate limit stopped, once it has lifted, so
  /// the end of a long list isn't left for a round that stops at the same
  /// place.
  Future<void> resumeLimited() async {
    if (!await _autoAllowed() || _checking) return;
    final now = clock();
    final due = [
      for (final MapEntry(:key, :value) in _errors.entries)
        if (value.resetAt case final reset?
            when value.kind == HostErrorKind.rateLimited &&
                !reset.isAfter(now) &&
                // Asked once since: a host whose clock is behind keeps
                // refusing, and the next round tries again.
                !(_askedAt[key]?.isAfter(reset) ?? false))
          key,
    ];
    if (due.isNotEmpty) await checkSome(due);
  }

  Future<bool> _autoAllowed() async =>
      !paused && !(_settings.unmeteredOnly && await isMetered?.call() == true);

  @override
  void dispose() {
    _noteTimer?.cancel();
    super.dispose();
  }

  Future<void> refreshNotificationStatus() async {
    final allowed = notificationsAllowed;
    if (allowed == null) return;
    final blocked = !await allowed().catchError((Object _) => true);
    if (blocked == _notificationsBlocked) return;
    _notificationsBlocked = blocked;
    notifyListeners();
  }

  /// An update that hasn't been announced. Nothing to say about one whose
  /// file is on its way or already here: that has its own notification.
  bool _unannounced(Project p) {
    final tag = p.latestRelease?.tag;
    return p.state == ProjectState.updateAvailable &&
        tag != p.notifiedTag &&
        tag != p.downloadedTag &&
        downloads.of(p.id) == null;
  }

  void _queue(Note note) {
    _notes.add(note);
    // A running check delivers when it ends, with its results applied.
    if (!_checking && _checkingIds.isEmpty) unawaited(_deliver());
  }

  Future<void> _send(Note note) async {
    try {
      await notify?.call(note);
    } on Object {
      // The in-app badge and inbox still say the same thing.
    }
  }

  /// Sends whatever is due. Only mature releases ever reach
  /// this, because only those get [ProjectState.updateAvailable].
  Future<void> _deliver() async {
    final now = clock();
    if (!_settings.notificationsOn) return _notes.clear();
    final held = _notes.toList();
    _notes.clear();
    // Blocked, an update can't be told yet: it waits instead of counting as
    // announced.
    final ready = _notificationsBlocked
        ? <Project>[]
        : _projects.where(_unannounced).toList();
    for (final p in ready) {
      _replace(p.copyWith(notifiedTag: p.latestRelease!.tag));
    }
    for (final note in held) {
      await _send(note);
    }
    if (ready.length == 1) {
      final p = ready.single;
      final waiting = waitingFor(p.id);
      await _send(
        updateNote(
          p,
          now: now,
          canDownload: canDownload(p),
          newer: waiting == null ? null : '${waiting.note}.',
        ),
      );
    } else if (ready.isNotEmpty) {
      final installed = _projects.where(_canUpdate).length;
      await _send(digestNote(ready, installed: installed));
    }
    if (ready.isNotEmpty) await _changed();
  }

  /// A notification's button or body was pressed. [tag] is the release it
  /// was about, when it was about one.
  void handleNote(NoteAction action, String? id, [String? tag]) {
    final p = id == null ? null : byId(id);
    switch (action) {
      case NoteAction.download:
        if (p != null) _fetch(p);
      case NoteAction.updateInstalled:
        _projects.where(_canUpdate).toList().forEach(_updateCopy);
      case NoteAction.skip:
        // A note about a superseded release has nothing left to skip.
        if (id != null && (tag == null || tag == p?.latestRelease?.tag)) {
          unawaited(markSeen(id));
        }
      case NoteAction.install:
        if (p == null) return;
        // The file may have gone since the note was sent.
        canInstall(p)
            ? _installReady.add(p.id)
            : _noteOpens.add((NoteAction.open, p.id, null));
      case NoteAction.openFolder:
        if (p != null) unawaited(openFolder(openFolderFor(p)));
      case NoteAction.retry:
        if (p == null) return;
        // Jobs live in memory, so a restart or a cancel leaves none to resume,
        // and so does a retry that already worked from the card.
        if (downloads.of(p.id) != null) {
          _announced.add(p.id);
          downloads.resume(p.id);
        } else if (p.downloadedTag == p.latestRelease?.tag) {
          _noteOpens.add((NoteAction.open, p.id, null));
        } else {
          _fetch(p);
        }
      case NoteAction.open ||
          NoteAction.openUpdates ||
          NoteAction.details ||
          NoteAction.fixSettings ||
          NoteAction.openSettings:
        _noteOpens.add((action, id, tag));
    }
  }

  /// The release that has since replaced [tag] on [id], when a newer one has.
  String? replacedBy(String id, String? tag) {
    final p = byId(id);
    final latest = p?.latestRelease?.tag;
    return tag != null && p != null && p.isNewer(latest, tag) ? latest : null;
  }

  /// Installed, or at least downloaded once.
  bool _hasCopy(Project p) => p.app != null || p.downloadedFile != null;

  /// What Update installed acts on. The digest counts with this too, so its
  /// number matches what the button does.
  bool _canUpdate(Project p) {
    if (p.downloadOnly ||
        p.state != ProjectState.updateAvailable ||
        !_hasCopy(p) ||
        installs.of(p.id) != null) {
      return false;
    }
    return readyToInstall(p) ||
        (p.downloadedTag != p.latestRelease?.tag &&
            (needsFileChoice(p) || canDownload(p)));
  }

  /// Brings [p] up to date: a linked app gets its install sheet once the file
  /// is in, and a file that is already here goes straight to it.
  void _updateCopy(Project p) {
    if (readyToInstall(p)) {
      _installReady.add(p.id);
    } else {
      _fetch(p, thenInstall: p.app != null && !p.downloadOnly);
    }
  }

  /// Fetches [p]'s latest release, asking first if several files fit.
  void _fetch(Project p, {bool thenInstall = false}) {
    final release = p.latestRelease;
    if (release == null) return;
    if (needsFileChoice(p)) {
      if (thenInstall) _installAfter.add(p.id);
      _installReady.add(p.id);
    } else if (canDownload(p)) {
      final asset = pickFor(p).asset;
      if (asset == null) return;
      (thenInstall ? downloadThenInstall : download)(p, release, asset);
      _announced.add(p.id);
    }
  }

  void _downloadFailed(Download job) => _queue(
    problemNote(
      "Couldn't download ${byId(job.projectId)?.name ?? job.asset.fileName}",
      job.error ?? '',
      job.projectId,
      retry: true,
    ),
  );

  void _installFailed(InstallRequest r, InstallFailure failure) => _queue(
    problemNote(
      "Couldn't install ${r.projectName}",
      failure.reason,
      r.projectId,
    ),
  );

  /// Whether the GitHub CLI is installed and signed in. Null until known.
  bool? get cliReady => _cliReady;

  Future<void> refreshCliStatus() async {
    final read = readCliToken;
    if (read == null) return;
    _cliReady = await read() != null;
    notifyListeners();
  }

  static const noCliSignIn = 'GitHub CLI is not installed or not signed in.';

  /// No library was saved yet, so the setup wizard is due.
  bool get firstRun => _firstRun;

  /// Saves the library, so the setup wizard isn't shown again.
  Future<void> finishSetup() async {
    _firstRun = false;
    await _changed();
  }

  /// Whether the GitHub CLI has a sign-in to offer. Nothing is kept.
  Future<bool> hasCliSignIn() async => await readCliToken?.call() != null;

  /// Signs in to GitHub with the GitHub CLI's token. Returns what went wrong,
  /// or null.
  Future<String?> connectCli() async {
    final token = await readCliToken?.call();
    if (token == null) return noCliSignIn;
    return accounts.connect(Host.github, token);
  }

  /// [login]'s GitHub star lists, to pick which to import.
  Future<StarListsResult> starLists(String login) async {
    final api = checkerFor(_settings).hosts[Host.github];
    return api is GitHubApi
        ? api.starLists(login)
        : const StarListsResult(
            error: HostError(HostErrorKind.badResponse, 'GitHub is not set up'),
          );
  }

  List<Folder> get folders => List.unmodifiable(_folders);
  List<Project> get projects => List.unmodifiable(_projects);
  Settings get settings => _settings;
  bool get checking => _checking;

  /// What a Check button runs: nothing while a round is under way or the
  /// library is empty.
  VoidCallback? get checkAllWhenIdle =>
      _checking || _projects.isEmpty ? null : checkAll;

  /// What a running round says about itself.
  String get checkingLabel {
    final progress = _progress;
    return progress == null
        ? 'Checking...'
        : 'Checking ${progress.$1} of ${progress.$2}';
  }

  /// The last full round this run. Reports aren't saved.
  CheckReport? get lastReport => _lastReport;

  /// A check someone asked for has finished.
  Stream<CheckReport> get checkDone => _checkDone.stream;
  bool isChecking(String id) => _checking || _checkingIds.contains(id);
  DateTime? get lastChecked => _settings.lastCheck;

  /// Something the user should know that is not tied to one project
  /// (a failed save, entries that could not be read).
  String? get notice => _notice;

  void dismissNotice() {
    _notice = null;
    notifyListeners();
  }

  /// Why the last check of a project failed, if it did.
  HostError? errorFor(String id) => _errors[id];

  /// When [id] was last answered for in this run, else null.
  DateTime? checkedAt(String id) => _checkedAt[id];

  /// When [id] was last checked in this run, whether or not it worked.
  DateTime? askedAt(String id) => _askedAt[id];

  /// The latest GitHub rate limit from the last checks that hasn't reset yet.
  HostError? get githubRateLimit {
    final now = clock();
    HostError? newest;
    for (final MapEntry(:key, :value) in _errors.entries) {
      final reset = value.resetAt;
      if (value.kind != HostErrorKind.rateLimited ||
          reset == null ||
          !reset.isAfter(now) ||
          byId(key)?.host != Host.github) {
        continue;
      }
      if (newest == null || reset.isAfter(newest.resetAt!)) newest = value;
    }
    return newest;
  }

  Waiting? waitingFor(String id) => _waiting[id];

  /// Whether the Updates page has anything to show for [p].
  bool onUpdates(Project p) =>
      const {
        ProjectState.updateAvailable,
        ProjectState.maturing,
        ProjectState.error,
      }.contains(p.state) ||
      errorFor(p.id) != null ||
      installFailed(p.id) != null;

  /// Why [id]'s last install failed, until it is dismissed or tried again.
  InstallFailure? installFailed(String id) {
    final job = installs.of(id);
    return job?.status == InstallStatus.failed ? job!.failure : null;
  }

  /// Every release, for the Releases tab. Asked once until the next check.
  Future<FetchResult> historyFor(Project p) =>
      _history[p.id] ??= _loadHistory(p);

  Future<FetchResult> _loadHistory(Project p) async {
    final r = await checkerFor(
      _settings,
    ).hosts[p.host]!.fetch(refOf(p), allReleases: true);
    if (r is FetchFailed) _history.remove(p.id);
    return r;
  }

  /// The README, for the README tab. Asked once until the next check; a
  /// failure is asked again next time.
  Future<String?> readmeFor(Project p) => _readmes[p.id] ??=
      (checkerFor(_settings).hosts[p.host]?.readme(refOf(p)) ??
            Future<String?>.value())
        ..catchError((Object _) {
          _readmes.remove(p.id);
          return null;
        });

  List<Project> inFolder(String folderId) =>
      _projects.where((p) => p.folderIds.contains(folderId)).toList();

  /// What a folder's update count shows.
  int updatesIn(String folderId) => _projects
      .where(
        (p) =>
            p.folderIds.contains(folderId) &&
            p.state == ProjectState.updateAvailable,
      )
      .length;

  /// Hosts ignore case in repo paths, so `Acme/App` and `acme/app` are one.
  Project? byId(String id) {
    final wanted = id.toLowerCase();
    return _projects.where((p) => p.id.toLowerCase() == wanted).firstOrNull;
  }

  Folder? folderById(String id) =>
      _folders.where((f) => f.id == id).firstOrNull;

  /// What the Updates badge counts.
  int get updatesCount =>
      _projects.where((p) => p.state == ProjectState.updateAvailable).length;

  Future<void> load() async {
    await accounts.load();
    final store = this.store;
    if (store == null) return;
    final found = await store.file.exists();
    // A chosen folder without its library is more likely an unplugged drive
    // than a new install.
    _lost = !found && store.chosen.isNotEmpty;
    _firstRun = !found && !_lost;
    _take(await store.load());
    if (_lost) {
      _notice =
          'No library found in ${store.chosen}. Connect that drive and '
          'restart, or pick a download folder in Settings.';
    }
    if (store.notice case final note?) _notice = note;
    notifyListeners();
  }

  /// The library wasn't in its folder at start. Saving there could put an
  /// empty library over the real one once the drive is back, so nothing is
  /// saved there until a folder is picked.
  bool _lost = false;

  void _take(LibraryData data) {
    _folders
      ..clear()
      ..addAll(data.folders);
    _projects
      ..clear()
      ..addAll(data.projects);
    _keptApps
      ..clear()
      ..addAll(data.keptApps);
    _settings = data.settings;
    downloads.maxActive = _settings.maxDownloads;
    if (data.skippedEntries > 0) {
      _notice =
          '${data.skippedEntries} saved entries could not be read and were left out. '
          'A backup of the library file was kept next to it.';
    }
  }

  /// The download folder [chosen] stands for: the default when empty.
  String rootOf(String chosen) => chosen.isEmpty ? defaultDownloadRoot : chosen;

  File _libraryIn(String chosen) =>
      File(path.join(rootOf(chosen), LibraryStore.fileName));

  /// How many projects the library in download folder [chosen] holds, when
  /// it has one other than this one, as one synced from another device.
  Future<int?> libraryIn(String chosen) async {
    final s = store;
    final file = _libraryIn(chosen);
    if (s?.pointer == null) return null;
    // A lost library is no longer this one: the drive may be back.
    if (path.equals(file.path, s!.file.path) && !_lost) return null;
    if (!await file.exists()) return null;
    final data = await s.read(file);
    // A file that wasn't a library is set aside by the read.
    return await file.exists() ? data.projects.length : null;
  }

  /// Uses the library in download folder [chosen] in place of this one,
  /// which stays where it is.
  Future<void> useLibraryIn(String chosen) async {
    final s = store!;
    final file = _libraryIn(chosen);
    final data = await s.read(file);
    // Together, so no save in between puts this library over that one.
    final pointed = s.switchTo(chosen, file);
    _take(data);
    _settings = _settings.copyWith(downloadFolder: chosen);
    _firstRun = false;
    _lost = false;
    onSettings?.call(_settings);
    notifyListeners();
    try {
      await pointed;
    } on Object catch (e) {
      _notice = 'Could not remember the library folder: $e';
      notifyListeners();
    }
  }

  /// Every word must match (AND). `tag:x` matches a tag exactly; other words
  /// match name, owner, description or tags as substrings. A project passes
  /// [oses] when its release has a file for any of them.
  List<Project> search(
    String query, {
    bool autoOnly = false,
    bool updatesOnly = false,
    String? folderId,
    Set<String> oses = const {},
  }) {
    final words = query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    return _projects.where((p) {
      if (autoOnly && !p.autoDownload) return false;
      if (updatesOnly && p.state != ProjectState.updateAvailable) return false;
      if (folderId != null && !p.folderIds.contains(folderId)) return false;
      if (oses.isNotEmpty && !releaseOses(p.latestRelease).any(oses.contains)) {
        return false;
      }
      final tags = p.topics.map((t) => t.toLowerCase());
      return words.every((w) {
        if (w.startsWith('tag:')) return tags.contains(w.substring(4));
        return '${p.name} ${p.owner} ${p.description ?? ''} ${tags.join(' ')}'
            .toLowerCase()
            .contains(w);
      });
    }).toList();
  }

  /// Adds every repository link in [text] (one per line, or separated by
  /// spaces or commas). Each is checked against its host first: a repo the
  /// host says does not exist is not added; one that cannot be reached right
  /// now (offline, rate limited) is added and checked again later. A user,
  /// organization or group link goes into its own folder, not [folderId].
  /// [onProgress] hears how far through the links it is, and [stop] ends the
  /// run early: what is in stays in.
  Future<AddReport> addLinks(
    String text, {
    String? folderId,
    void Function(int done, int total)? onProgress,
    bool Function()? stop,
  }) async {
    final checker = checkerFor(_settings);
    final added = <String>[];
    final duplicates = <String>[];
    final invalid = <String>[];
    final failed = <String, String>{};
    final untried = <String>[];
    final seen = <String>{};

    final tokens = text
        .split(RegExp(r'[\s,]+'))
        .where((t) => t.isNotEmpty)
        .toList();
    // Repo links wait here and go out together, several at once. A group
    // link lets the ones before it finish first, so the order holds.
    final pending = <(int, String, RepoRef)>[];
    Future<void> flush() async {
      final batch = pending.toList();
      pending.clear();
      // The position of the next answer due, as one at a time would say.
      void next(int n) {
        if (n < batch.length) onProgress?.call(batch[n].$1 + 1, tokens.length);
      }

      next(0);
      await byHost(
        batch,
        ref: (e) => e.$3,
        work: (_, e) async {
          final (_, _, ref) = e;
          if (stop?.call() ?? false) return null;
          // Removed before with its app kept: checked as having it again.
          final kept = _keptApps[ref.id.toLowerCase()];
          final app = kept != null && await _free(kept.app) ? kept : null;
          return checker.check(
            Project(
              id: ref.id,
              host: ref.host,
              server: ref.server,
              owner: ref.owner,
              name: ref.name,
              stars: 0,
              state: ProjectState.checking,
              folderIds: folderId == null ? const [] : [folderId],
              app: app?.app,
              releaseDates: {if (app != null) app.app.version: ?app.released},
            ),
          );
        },
        done: (n, r) {
          next(n + 1);
          final (_, token, ref) = batch[n];
          if (r == null) {
            untried.add(token);
            return;
          }
          final kind = r.error?.kind;
          // An unknown server that can't be reached is likely a typo or not
          // a forge at all, so it is not kept for a later check.
          if (kind == HostErrorKind.notFound ||
              kind == HostErrorKind.unauthorized ||
              kind == HostErrorKind.badResponse ||
              (kind != null && ref.host == Host.forgejo)) {
            failed[token] = ref.host == Host.forgejo
                ? 'Not a Forgejo or Gitea repository (${r.error!.message}).'
                : r.error!.plain;
            return;
          }
          // Another add may have finished while this one waited on the host.
          if (byId(ref.id) != null) {
            duplicates.add(token);
            return;
          }
          _projects.add(r.project);
          // Put back on purpose, so a sync no longer leaves it out.
          if (folderId != null) _markRemoved(ref.id, folderId, on: false);
          _keptApps.remove(ref.id.toLowerCase());
          _record(r);
          added.add(ref.name);
          notifyListeners();
          // Saved along the way, so closing the app keeps most of a long
          // import.
          if (added.length % 20 == 0) unawaited(_save());
        },
      );
    }

    for (final (i, token) in tokens.indexed) {
      final group = parseGroupRef(token);
      if (group != null) {
        await flush();
        if (stop?.call() ?? false) {
          untried.add(token);
          continue;
        }
        final report = await _addGroup(
          token,
          group,
          checker,
          onProgress: onProgress,
          stop: stop,
        );
        added.addAll(report.added);
        duplicates.addAll(report.duplicates);
        invalid.addAll(report.invalid);
        failed.addAll(report.failed);
        // Stopped part way: adding the link again brings the rest.
        if (report.untried.isNotEmpty) untried.add(token);
        continue;
      }
      final ref = parseRepoRef(token);
      if (ref == null) {
        invalid.add(token);
        continue;
      }
      if (byId(ref.id) != null || !seen.add(ref.id)) {
        duplicates.add(token);
        continue;
      }
      pending.add((i, token, ref));
    }
    await flush();
    if (added.isNotEmpty) await _changed();
    return AddReport(
      added: added,
      duplicates: duplicates,
      invalid: invalid,
      failed: failed,
      untried: untried,
    );
  }

  static String _sentence(String s) =>
      '${s[0].toUpperCase()}${s.substring(1)}${s.endsWith('.') ? '' : '.'}';

  /// Adds a group's repositories to its folder, creating the folder the first
  /// time. Repositories already in the library join it.
  Future<AddReport> _addGroup(
    String token,
    GroupRef group,
    UpdateChecker checker, {
    String? intoFolder,
    void Function(int done, int total)? onProgress,
    bool Function()? stop,
  }) async {
    final listing = await checker.hosts[group.host]?.listGroup(group);
    if (listing == null || listing.error != null) {
      final error = listing?.error;
      final reason = switch (error?.kind) {
        null => 'This host is not supported.',
        HostErrorKind.notFound ||
        HostErrorKind.unauthorized => _sentence(error!.message),
        _ => error!.plain,
      };
      return AddReport(failed: {token: reason});
    }
    if (listing.links.isEmpty && intoFolder == null) {
      return AddReport(failed: {token: 'No public repositories.'});
    }
    final source = switch (group.host) {
      Host.github => FolderSource.githubList,
      Host.gitlab => FolderSource.gitlabGroup,
      Host.codeberg => FolderSource.codebergOrg,
      Host.forgejo => throw StateError('no group import for self-hosted'),
    };
    final name = listing.name ?? group.folderName;
    final folderId =
        intoFolder ??
        _folders
            .where(
              (f) =>
                  f.name.toLowerCase() == name.toLowerCase() &&
                  f.source == source,
            )
            .firstOrNull
            ?.id ??
        await createFolder(name, source: source);
    final folder = folderById(folderId)!;
    // Another group with the same name must not take the link over.
    if (folder.linkedRef == null) {
      _replaceFolder(folder.copyWith(linkedRef: token));
    }
    bool takenOut(RepoRef? ref) =>
        folderById(folderId)?.removed.contains(ref?.id.toLowerCase()) ?? false;
    final report = await addLinks(
      listing.links.where((l) => !takenOut(parseRepoRef(l))).join('\n'),
      folderId: folderId,
      onProgress: onProgress,
      stop: stop,
    );
    var joined = 0;
    for (final link in report.duplicates) {
      final ref = parseRepoRef(link);
      final p = ref == null ? null : byId(ref.id);
      if (p != null && !p.folderIds.contains(folderId) && !takenOut(ref)) {
        _replace(p.copyWith(folderIds: [...p.folderIds, folderId]));
        joined++;
      }
    }
    await _changed();
    return AddReport(
      added: report.added,
      duplicates: report.duplicates,
      invalid: report.invalid,
      failed: report.failed,
      joined: joined,
      untried: report.untried,
    );
  }

  void _replaceFolder(Folder folder) {
    final i = _folders.indexWhere((f) => f.id == folder.id);
    if (i >= 0) _folders[i] = folder;
  }

  bool syncing(String folderId) => _syncing.contains(folderId);

  /// Adds what an imported folder's group has gained, and says how it went.
  /// Read-only on the host, and nothing the group lost leaves the folder.
  Future<String> syncFolder(String id) async {
    final link = folderById(id)?.linkedRef;
    final group = link == null ? null : parseGroupRef(link);
    if (link == null || group == null) {
      return "This folder doesn't know its group yet. Add the group's link "
          'once to connect it.';
    }
    if (!_syncing.add(id)) return 'Already syncing.';
    notifyListeners();
    try {
      final report = await _addGroup(
        link,
        group,
        checkerFor(_settings),
        intoFolder: id,
      );
      final reason = report.failed[link];
      if (reason != null) return "Couldn't sync: $reason";
      final count = report.added.length + report.joined;
      final skipped = report.failed.length;
      final result = count == 0
          ? 'Already up to date'
          : '$count ${count == 1 ? 'repo' : 'repos'} added';
      return skipped == 0 ? result : "$result, $skipped couldn't be added";
    } finally {
      _syncing.remove(id);
      notifyListeners();
    }
  }

  /// Checks every project. A second call while one runs does nothing.
  /// [announce] pops up the result when it ends, for a check someone asked
  /// for; the report is kept either way.
  Future<void> checkAll({bool announce = true}) async {
    if (_checking) return;
    _checking = true;
    _progress = null;
    notifyListeners();
    // Rides along with every round, so an app left open hears of new versions.
    unawaited(checkAppUpdate());
    try {
      await _syncApps();
      final snapshot = _projects.toList();
      var answered = 0;
      final results = await checkerFor(_settings).checkAll(
        snapshot,
        onProgress: (position) {
          _progress = (position, snapshot.length);
          notifyListeners();
        },
        // Shown as it comes, and kept, so quitting midway loses little.
        onResult: (r) {
          _apply(snapshot[answered], r);
          notifyListeners();
          if (++answered % 20 == 0) unawaited(_save());
        },
      );
      _offlineAt = wasOffline(results) ? clock() : null;
      if (!offline) {
        final now = clock();
        _settings = _settings.copyWith(lastCheck: now);
        for (final p in snapshot) {
          if (byId(p.id) != null) _askedAt[p.id] = now;
        }
      }
      try {
        await runAutomatic();
        await _deliver();
      } finally {
        // After those, because they can take an offer back.
        final report = CheckReport.of(snapshot, results, [
          for (final p in snapshot) byId(p.id),
        ]);
        _lastReport = report;
        if (announce) _checkDone.add(report);
      }
    } on Object catch (e) {
      _notice = _stopped(e);
    } finally {
      _checking = false;
      notifyListeners();
    }
    await _save();
    if (_networkBack) {
      _networkBack = false;
      backOnline();
    }
  }

  String _stopped(Object e) => 'The check stopped unexpectedly: $e';

  Future<void> checkOne(String id) => checkSome([id]);

  /// Checks these projects one after another, with one look at the installed
  /// apps and one save. One already being checked is left to that check.
  Future<void> checkSome(Iterable<String> ids) async {
    // Marked first, so every card shows it is being checked.
    final mine = [
      for (final id in ids)
        if (byId(id) != null && _checkingIds.add(id)) id,
    ];
    if (mine.isEmpty) return;
    notifyListeners();
    try {
      await _syncApps([for (final id in mine) ?byId(id)]);
      final asked = [for (final id in mine) ?byId(id)];
      var answered = 0;
      await checkerFor(_settings).checkAll(
        asked,
        // Kept as it comes, so quitting midway loses little.
        onResult: (r) {
          _apply(asked[answered], r);
          notifyListeners();
          if (++answered % 20 == 0) unawaited(_save());
        },
      );
      await runAutomatic();
      await _deliver();
    } on Object catch (e) {
      _notice = _stopped(e);
    } finally {
      _checkingIds.removeAll(mine);
    }
    await _changed();
  }

  /// Drops [id]'s update note, sent or still waiting.
  void _retract(String id) {
    _notes.removeWhere(
      (n) => n.projectId == id && n.channel == NoteChannel.updates,
    );
    unawaited(unnotify?.call(id).catchError((Object _) {}));
  }

  /// Whether quitting now would cut a download or an install short.
  bool get working => downloads.active || installs.active;

  /// Asks the user before work is cut short. Set by the screen that can ask;
  /// true means quit.
  Future<bool> Function()? confirmQuit;

  /// Ends once the library's pending saves are on disk.
  Future<void> flush() async => store?.flush();

  /// An error nothing else caught: said once, instead of vanishing.
  void report(Object error) {
    _notice = 'Something went wrong: $error';
    notifyListeners();
  }

  /// "I know about this release": it stops counting as an update.
  Future<void> markSeen(String id) async {
    final p = byId(id);
    final tag = p?.latestRelease?.tag;
    if (p == null || tag == null) return;
    _replace(p.copyWith(seenVersion: tag, state: ProjectState.upToDate));
    _waiting.remove(p.id);
    _retract(id);
    await _changed();
  }

  /// Whether the latest release has a file to offer and no download of this
  /// project is running.
  bool canDownload(Project p) {
    final pick = pickFor(p);
    final asset = pick.asset;
    final job = downloads.of(p.id);
    // One that failed on an older release makes way for the new one.
    final free =
        job == null ||
        (job.status == DownloadStatus.failed &&
            job.tag != p.latestRelease?.tag);
    return p.latestRelease != null &&
        free &&
        (pick.ambiguous || (asset != null && asset.url.isNotEmpty));
  }

  /// The latest release's files for this device. Every card asks on every
  /// rebuild, and projects are immutable, so each is only worked out once.
  AssetPick pickFor(Project p) => _picks[p] ??= _pick(p);

  AssetPick _pick(Project p) {
    final release = p.latestRelease;
    if (release == null) return const AssetPick();
    return pickAsset(
      release.assets,
      targetFor(_primaryOs(p)),
      pattern: p.assetPattern,
    );
  }

  AssetPick _pickOs(Project p, String os) => (_osPicks[p] ??= {})[os] ??=
      pickAsset(p.latestRelease?.assets ?? const [], targetFor(os));

  /// The OS ids whose files [p] downloads.
  List<String> platformsFor(Project p) => p.platforms ?? defaultPlatforms;

  /// Whether [r] has a file for any of [p]'s platforms.
  bool hasFileFor(Project p, Release r) => platformsFor(p).any(
    (os) => pickAsset(
      r.assets,
      targetFor(os),
      pattern: p.assetPattern,
    ).candidates.isNotEmpty,
  );

  /// The OS ids downloaded for a project with no choice of its own.
  List<String> get defaultPlatforms =>
      _settings.platforms ?? [currentTarget().os];

  /// The OS of [p]'s main file: this device when it is chosen and the release
  /// has a file for it, else the first chosen OS that has one. With none, a
  /// chosen OS anyway, so an unticked platform's file is never offered.
  String _primaryOs(Project p) {
    final device = currentTarget().os;
    final chosen = platformsFor(p);
    bool has(String os) => _pickOs(p, os).candidates.isNotEmpty;
    if (chosen.contains(device) && has(device)) return device;
    return chosen.where(has).firstOrNull ?? chosen.first;
  }

  /// The best file for each chosen OS besides the main one. A file already
  /// picked for another OS, like a zip that fits several, comes once.
  List<(String, Asset)> extrasFor(Project p) {
    final release = p.latestRelease;
    if (release == null) return const [];
    final primary = _primaryOs(p);
    final taken = {pickFor(p).asset?.fileName};
    return [
      for (final os in platformsFor(p))
        if (os != primary)
          if (_pickOs(p, os).recommended case final a?
              when a.url.isNotEmpty && taken.add(a.fileName))
            (os, a),
    ];
  }

  /// The file [p] downloads for each chosen OS, by OS id. One file can serve
  /// several, like a zip for Windows and Linux.
  Map<String, Asset> bestFilesFor(Project p) {
    final release = p.latestRelease;
    if (release == null) return const {};
    final primary = _primaryOs(p);
    return {
      for (final os in platformsFor(p))
        os: ?(os == primary ? pickFor(p).asset : _pickOs(p, os).recommended),
    };
  }

  /// The latest release's main file still has to be fetched.
  bool _primaryMissing(Project p) {
    final release = p.latestRelease;
    if (release == null || p.downloadedTag == release.tag) return false;
    final pick = pickFor(p);
    return pick.ambiguous || (pick.asset?.url.isNotEmpty ?? false);
  }

  /// The first other-platform file not saved for the latest release yet.
  (String, Asset)? _missingExtra(Project p) => extrasFor(
    p,
  ).where((e) => p.extraFiles[e.$1]?.tag != p.latestRelease?.tag).firstOrNull;

  /// Some file of the latest release, for any chosen platform, isn't here.
  bool hasMissing(Project p) => _primaryMissing(p) || _missingExtra(p) != null;

  /// Fetches the main file when it is behind, else the next missing file of
  /// another platform. A main file that needs a choice is left to the UI.
  void downloadMissing(Project p) {
    final release = p.latestRelease;
    final asset = pickFor(p).asset;
    if (!_primaryMissing(p)) return _nextExtra(p);
    if (release != null && asset != null) download(p, release, asset);
  }

  /// Starts the next missing other-platform file, in place of its previous
  /// one.
  void _nextExtra(Project p) {
    final release = p.latestRelease;
    final next = _missingExtra(p);
    if (release == null || next == null) return;
    final (os, asset) = next;
    final old = p.extraFiles[os];
    _start(p, release, asset, oldFile: old?.file, os: os);
  }

  /// Once the main file is in, the other platforms' files follow one by one.
  void _chainExtras(String id) {
    final p = byId(id);
    if (p != null && !_primaryMissing(p)) _nextExtra(p);
  }

  /// `<root>/<project-name>`. The first repo in the library keeps a shared
  /// name; later ones add their owner, so their files can't overwrite it.
  String defaultFolderFor(Project p) {
    final root = _downloadRoot;
    final group = _settings.groupByFolder
        ? p.folderIds.map(folderById).nonNulls.firstOrNull
        : null;
    final name = p.name.toLowerCase();
    final first = _projects.firstWhere(
      (x) => x.name.toLowerCase() == name,
      orElse: () => p,
    );
    return path.join(
      group == null ? root : path.join(root, safeName(group.name)),
      safeName(
        first.id == p.id && !p.namedByOwner ? p.name : '${p.owner}-${p.name}',
      ),
    );
  }

  String get _downloadRoot => rootOf(_settings.downloadFolder);

  String folderFor(Project p) =>
      p.downloadFolder.isEmpty ? defaultFolderFor(p) : p.downloadFolder;

  /// Where [p] unpacks. An installed portable app stays put when the download
  /// folder changes, so an update replaces it instead of adding a second copy.
  /// One that has gone starts over in the download folder.
  String installFolderFor(Project p) {
    final app = p.app;
    final unpacked = app?.kind == AppKind.portable && !appMissing(p.id)
        ? app?.folder
        : null;
    return unpacked == null ? folderFor(p) : path.dirname(unpacked);
  }

  /// Projects with saved files or an [ownApp] outside [folderFor], as after
  /// the download folder or grouping changed.
  List<Project> get misplaced =>
      _projects.where((p) => _needsMove(p) || _appNeedsMove(p)).toList();

  /// Has an [ownApp] outside [folderFor]. Only in the default layout: a
  /// project folder the user chose is theirs.
  bool _appNeedsMove(Project p) {
    final app = ownApp(p);
    return app != null &&
        p.downloadFolder.isEmpty &&
        !appMissing(p.id) &&
        !path.equals(path.dirname(app), folderFor(p));
  }

  /// Moves [p]'s [ownApp], and its backups, into [folderFor] and points its
  /// shortcuts there. False when something is already in the way, which is
  /// never overwritten. A rename only, so an app that is running and holds
  /// its files throws and stays whole.
  Future<bool> _moveApp(Project p) async {
    final app = ownApp(p)!;
    final from = path.dirname(app);
    final to = folderFor(p);
    final appTo = path.join(to, appFolder);
    final backups = Directory(path.join(from, backupFolder));
    final backupsTo = path.join(to, backupFolder);
    final hasBackups = await backups.exists();
    Future<bool> taken(String s) async =>
        await FileSystemEntity.type(s, followLinks: false) !=
        FileSystemEntityType.notFound;
    if (await taken(appTo) || (hasBackups && await taken(backupsTo))) {
      return false;
    }
    await Directory(to).create(recursive: true);
    await Directory(app).rename(appTo);
    if (hasBackups) {
      try {
        await backups.rename(backupsTo);
      } on FileSystemException {
        // The app moved; its backups stay behind for Clean up.
      }
    }
    final old = p.app!;
    final exe = old.executable;
    final moved = exe != null && path.isWithin(app, exe)
        ? path.join(appTo, path.relative(exe, from: app))
        : exe;
    void record(InstalledApp a) {
      if (byId(p.id) case final now?) _replace(now.copyWith(app: a));
    }

    // The folder has moved: track it there before anything else can fail.
    record(old.copyWith(folder: appTo, executable: moved));
    await removeIfEmpty(from);
    if (moved == null) return true;
    try {
      record(
        old.copyWith(
          folder: appTo,
          executable: moved,
          shortcuts: await installs.repointShortcuts(
            old.shortcuts,
            p.name,
            moved,
          ),
        ),
      );
    } on Object {
      // A shortcut still points at the old place; the app itself is fine.
    }
    return true;
  }

  /// Has saved files outside [folderFor].
  bool _needsMove(Project p) {
    final from = p.downloadedFile ?? p.extraFiles.values.firstOrNull?.file;
    return from != null && !path.equals(path.dirname(from), folderFor(p));
  }

  /// Moves each [misplaced] project's files and [ownApp] into [folderFor],
  /// then removes library folders left empty. Returns how many projects kept
  /// something where it was because a program held it ([held]), and how many
  /// apps stayed because something was already in their place ([blocked]).
  Future<({int held, int blocked})> moveDownloads() async {
    var held = 0;
    var blocked = 0;
    try {
      for (final p in misplaced) {
        var failed = false;
        if (_needsMove(p)) failed = !await _moveFiles(p);
        final now = byId(p.id);
        if (now != null && _appNeedsMove(now)) {
          try {
            // Only Windows refuses to rename a running app's folder.
            if (await installs.isRunningFrom(ownApp(now)!)) {
              failed = true;
            } else if (!await _moveApp(now)) {
              blocked++;
            }
          } on FileSystemException {
            failed = true;
          }
        }
        if (failed) held++;
      }
      for (final f in _folders) {
        await removeIfEmpty(path.join(_downloadRoot, safeName(f.name)));
      }
    } finally {
      await _changed();
    }
    return (held: held, blocked: blocked);
  }

  /// Moves [p]'s saved files into [folderFor]. False if one was held.
  Future<bool> _moveFiles(Project p) async {
    final to = folderFor(p);
    final from = path.dirname(
      p.downloadedFile ?? p.extraFiles.values.first.file,
    );
    String? main = p.downloadedFile;
    final extras = {...p.extraFiles};
    var ok = true;
    try {
      if (main != null) main = await moveInto(main, to);
      for (final MapEntry(:key, :value) in p.extraFiles.entries) {
        extras[key] = ExtraFile(await moveInto(value.file, to), value.tag);
      }
      await removeIfEmpty(from);
    } on FileSystemException {
      ok = false;
    }
    // Whatever moved before a failure is recorded where it now is.
    final now = byId(p.id);
    if (now != null) {
      _replace(
        now.copyWith(
          downloadedFile: main,
          checkedFile: now.checkedFile == p.downloadedFile
              ? main
              : now.checkedFile,
          extraFiles: extras,
        ),
      );
    }
    return ok;
  }

  /// Where [p]'s files are now, which is not [folderFor] once that has moved.
  String openFolderFor(Project p) {
    final file = p.downloadedFile;
    return file == null ? installFolderFor(p) : path.dirname(file);
  }

  /// Resume or Retry pressed in the app, which shows when it is done.
  void resumeDownload(String id) {
    _announced.remove(id);
    downloads.resume(id);
  }

  void download(Project p, Release release, Asset asset) {
    _installAfter.remove(p.id);
    _announced.remove(p.id);
    _start(p, release, asset, oldFile: p.downloadedFile);
  }

  /// Fetches [asset] into [p]'s folder, in place of the file it had for
  /// [os]: the main platform when null.
  void _start(
    Project p,
    Release release,
    Asset asset, {
    String? oldFile,
    String? os,
  }) {
    // A failed install was about the main file, which this one replaces.
    if (os == null && installFailed(p.id) != null) installs.dismiss(p.id);
    downloads.start(
      projectId: p.id,
      tag: release.tag,
      asset: asset,
      file: path.join(folderFor(p), safeName(asset.fileName)),
      previousFile: oldFile,
      platform: os,
      publishedAt: release.publishedAt,
    );
  }

  /// Update on a linked app: [installReady] fires once the file is in.
  void downloadThenInstall(Project p, Release release, Asset asset) {
    download(p, release, asset);
    _installAfter.add(p.id);
  }

  /// Projects that need the user now: their install sheet, or a file choice
  /// when [needsFileChoice]. The shell opens them one after another.
  Stream<String> get installReady => _installReady.stream;

  /// A downloaded file this device can install, with nothing else under way.
  /// Another platform's file downloading doesn't touch this one.
  bool canInstall(Project p) {
    final file = p.downloadedFile;
    final job = downloads.of(p.id);
    final install = installs.of(p.id);
    return file != null &&
        !p.downloadOnly &&
        isInstallable(path.basename(file), currentTarget().os) &&
        // A failed install can be run again; one under way can't.
        (install == null || install.status == InstallStatus.failed) &&
        (job == null || job.platform != null);
  }

  /// Downloaded, newer than what is installed, and not behind the offer.
  bool readyToInstall(Project p) =>
      canInstall(p) &&
      !_behindOffer(p) &&
      (p.app == null || p.isNewer(p.downloadedTag, p.installedVersion));

  /// The checker offers a newer release than the file on disk. A release
  /// still inside the wait time doesn't count, so the file stays usable.
  bool _behindOffer(Project p) =>
      p.state == ProjectState.updateAvailable &&
      p.isNewer(p.latestRelease?.tag, p.downloadedTag) &&
      canDownload(p);

  /// True when Install or Update has to fetch the file first.
  bool updateNeedsDownload(Project p) =>
      _hasCopy(p) &&
      p.state == ProjectState.updateAvailable &&
      !readyToInstall(p) &&
      canDownload(p);

  /// What the install button says, or null when there is nothing to offer.
  String? installLabel(Project p) {
    if (p.downloadOnly) return null;
    if (!updateNeedsDownload(p) && !readyToInstall(p)) return null;
    return p.app == null ? 'Install' : 'Update';
  }

  /// False for download only, or when none of [p]'s platforms is this device.
  bool installsHere(Project p) =>
      !p.downloadOnly && platformsFor(p).contains(currentTarget().os);

  /// Before a first install anything goes: that run asks whatever the file
  /// leaves open. After it, auto-install reuses those answers and only runs
  /// what needs no window.
  bool canAutoInstall(Project p) {
    if (!installsHere(p)) return false;
    final app = p.app;
    return app == null ||
        app.kind == AppKind.portable ||
        (app.type?.silent ?? false);
  }

  /// The release's files for the main platform, ignoring a saved pattern.
  AssetPick choicesFor(Project p) =>
      pickAsset(p.latestRelease?.assets ?? const [], targetFor(_primaryOs(p)));

  /// No file can be picked alone: several fit, or a saved choice stopped
  /// matching because the release's builds changed.
  bool needsFileChoice(Project p) =>
      pickFor(p).asset == null && choicesFor(p).candidates.isNotEmpty;

  /// Saves the user's answer for later releases, then carries on.
  Future<void> rememberFile(Project p, Release release, Asset asset) async {
    _asked.remove(p.id);
    final thenInstall = _installAfter.contains(p.id);
    await _update(
      p.id,
      (x) => x.copyWith(assetPattern: filePattern(asset.fileName, release.tag)),
    );
    final fresh = byId(p.id);
    if (fresh == null) return;
    (thenInstall ? downloadThenInstall : download)(fresh, release, asset);
  }

  /// Asks about [id] once per run, even if it stays unanswered.
  void _ask(String id) {
    if (_asked.add(id)) _installReady.add(id);
  }

  /// Runs what auto-download and auto-install have to do. Only updates the
  /// checker has offered are fetched, so nothing skips the maturity window.
  /// One pass at a time: a call during a pass asks for one more after it,
  /// so flipping many projects at once doesn't hash every file many times.
  Future<void> runAutomatic() {
    if (_automatic case final running?) {
      _automaticAgain = true;
      return running;
    }
    return _automatic = () async {
      try {
        do {
          _automaticAgain = false;
          await _automaticPass();
        } while (_automaticAgain);
      } finally {
        _automatic = null;
      }
    }();
  }

  Future<void> _automaticPass() async {
    await checkDownloads();
    // A pause holds automatic downloads and installs too, not just checks.
    if (paused) return;
    for (final p in _projects.toList()) {
      if (!p.autoDownload) continue;
      final release = p.latestRelease;
      final wanted =
          release != null &&
          p.state == ProjectState.updateAvailable &&
          p.isNewer(release.tag, p.downloadedTag);
      if (!wanted) {
        if (!background && p.autoInstall && readyToInstall(p)) {
          await _autoInstall(p);
        }
        // A file that failed waits for Retry instead of being asked for
        // again after every check.
        if (!background &&
            release != null &&
            downloads.of(p.id) == null &&
            !_primaryMissing(p)) {
          _nextExtra(p);
        }
      } else if (pickFor(p).asset == null && !needsFileChoice(p)) {
        // Offered only so it could be fetched, and it can't be: not news.
        if (p.app == null && !p.isNewer(release.tag, p.seenVersion)) {
          _replace(p.copyWith(state: ProjectState.upToDate));
        }
      } else if (background) {
        // A download would be cut off with the task, and no one is there to
        // ask. These wait for the app to open.
        continue;
      } else if (needsFileChoice(p)) {
        _ask(p.id);
      } else {
        _fetch(p);
      }
    }
  }

  /// Installs [p] with no one watching. Anything that needs a person leaves
  /// it Ready to install, and the next check tries again.
  Future<void> _autoInstall(Project p) async {
    if (!_settings.autoInstall ||
        !canAutoInstall(p) ||
        installFailed(p.id) != null) {
      return;
    }
    final Inspection inspection;
    try {
      inspection = await installs.inspect(p.downloadedFile!);
      // Switched off in Settings: waits for Install, with no sheet either. A
      // bare .exe tells nothing about itself, so the installed app's kind
      // decides.
      final method = AutoMethod.of(
        inspection.kind ?? p.app?.kind,
        inspection.type,
      );
      if (!_settings.autoInstalls(method)) return;
      if (await checksumOf(p) == Checksum.differs) return;
    } on InstallFailure {
      return;
    }
    final app = p.app;
    if (app == null) return _firstAutoInstall(p, inspection);
    final folder = app.folder;
    if (folder != null &&
        folder.isNotEmpty &&
        await installs.isRunningFrom(folder)) {
      return;
    }
    final executable = app.executable == null || folder == null
        ? null
        : path
              .relative(app.executable!, from: folder)
              .replaceAll(path.separator, '/');
    final names = inspection.executables;
    final renamed = renamedAppImage(names, executable);
    final sameBuild =
        (inspection.kind == null || inspection.kind == app.kind) &&
        (names.isEmpty || names.contains(executable) || renamed);
    if (!sameBuild) return _ask(p.id);
    if (app.kind == AppKind.installer && !inspection.canRunSilently) return;
    install(
      p,
      kind: app.kind,
      type: inspection.type,
      executable: renamed ? names.single : executable,
      desktop: app.desktop,
      silent: app.kind == AppKind.installer,
      watched: false,
      keepShortcuts: true,
    );
  }

  /// Installs with no sheet when the file answers every question: a silent
  /// installer, or a portable app with at most one program in it. Otherwise
  /// the sheet opens, and its answers are kept for later runs.
  void _firstAutoInstall(Project p, Inspection inspection) {
    final kind = inspection.kind;
    final names = inspection.executables;
    final settled = switch (kind) {
      AppKind.installer => inspection.canRunSilently,
      AppKind.portable => names.length <= 1,
      null => false,
    };
    if (!settled) return _ask(p.id);
    final portable = kind == AppKind.portable;
    install(
      p,
      kind: kind!,
      type: inspection.type,
      executable: portable
          ? names.singleOrNull ?? path.basename(p.downloadedFile!)
          : null,
      desktop: _settings.desktopShortcut,
      silent: !portable,
      watched: false,
    );
  }

  /// The app's system entry or folder has gone.
  bool appMissing(String id) => _missing.contains(id);

  /// Checks [p]'s download against the host's hash, or the `.sha256` file
  /// beside it in the release. A file that can't be read is an
  /// [InstallFailure], never a pass.
  Future<Checksum> checksumOf(Project p) async {
    final file = File(p.downloadedFile!);
    var expected = p.downloadedSha256;
    if (expected == null || expected.isEmpty) {
      final name = '${path.basename(file.path)}.sha256'.toLowerCase();
      final sidecar = p.latestRelease?.tag == p.downloadedTag
          ? p.latestRelease?.assets
                .where((a) => a.fileName.toLowerCase() == name)
                .firstOrNull
          : null;
      final text = sidecar == null
          ? null
          : await downloads.readText(sidecar.url);
      expected = RegExp('[0-9a-fA-F]{64}').firstMatch(text ?? '')?[0];
    }
    try {
      return await verifyChecksum(file, expected);
    } on FileSystemException catch (e) {
      throw unreadableFile(e);
    }
  }

  void install(
    Project p, {
    required AppKind kind,
    InstallerType? type,
    String? executable,
    bool desktop = false,
    bool silent = false,
    bool watched = true,
    bool keepShortcuts = false,
  }) => installs.start(
    watched: watched,
    InstallRequest(
      projectId: p.id,
      projectName: p.name,
      file: p.downloadedFile!,
      tag: p.downloadedTag ?? '',
      folder: installFolderFor(p),
      kind: kind,
      type: type,
      executable: executable,
      desktop: desktop,
      silent: silent,
      keepShortcuts: keepShortcuts,
      previous: p.app,
    ),
  );

  void _installed(InstallRequest r, InstalledApp app) {
    // An installer's file stays for a repair or reinstall. An APK has no such
    // use once Android has taken it.
    final delete =
        _settings.deleteAfterInstall &&
        (r.kind == AppKind.portable || r.type == InstallerType.apk);
    _missing.remove(r.projectId);
    _asked.remove(r.projectId);
    _retract(r.projectId);
    _queue(
      installedNote(
        r.projectName,
        r.tag,
        r.projectId,
        update: r.previous != null,
      ),
    );
    unawaited(() async {
      if (delete) {
        try {
          await File(r.file).delete();
        } on FileSystemException {
          // In use or already gone. The app itself is in place.
        }
      }
      await _update(r.projectId, (p) {
        final next = p.copyWith(
          app: app,
          seenVersion: r.tag,
          state: p.latestRelease?.tag == r.tag ? ProjectState.installed : null,
          forgetDownload: delete,
        );
        // An installer that needed a window can't repeat on its own.
        return canAutoInstall(next) ? next : next.copyWith(autoInstall: false);
      });
    }());
  }

  /// Checks, right away, each auto-download project missing a file of its
  /// latest release. Runs at launch, so nothing waits for the next round.
  Future<void> checkMissing() async {
    await _syncFiles();
    if (paused) return;
    await checkSome([
      for (final p in _projects)
        if (p.autoDownload && hasMissing(p)) p.id,
    ]);
  }

  /// A file deleted from disk is no longer downloaded, so auto-download
  /// fetches it again.
  Future<void> _syncFiles() async {
    for (final p in _projects.toList()) {
      final main = p.downloadedFile;
      final gone = main != null && !await File(main).exists();
      final extras = {
        for (final e in p.extraFiles.entries)
          if (await File(e.value.file).exists()) e.key: e.value,
      };
      if (gone || extras.length != p.extraFiles.length) {
        _replace(p.copyWith(forgetDownload: gone, extraFiles: extras));
      }
      if (gone && installFailed(p.id) != null) installs.dismiss(p.id);
    }
  }

  /// Brings saved files and linked apps up to date with the system, before a
  /// check compares them with the host.
  /// Only [checked] projects' apps are looked up, so a check of an unlinked
  /// project never waits for the system's program list.
  Future<void> _syncApps([List<Project>? checked]) async {
    await _syncFiles();
    final linked = (checked ?? _projects)
        .map((p) => byId(p.id))
        .nonNulls
        .where((p) => p.app != null)
        .toList();
    final programs = linked.any((p) => p.app!.systemName != null)
        ? await installs.listPrograms()
        : const <InstalledProgram>[];
    for (final p in linked) {
      final app = p.app!;
      final name = app.systemName;
      final folder = app.folder;
      bool missing;
      if (name != null) {
        // An empty list means this OS can't say, not that everything left.
        if (programs.isEmpty) continue;
        final program =
            programs.where((x) => x.name == name).firstOrNull ??
            renamed(app, programs);
        missing = program == null;
        if (program != null) {
          final now = reconcile(app, program);
          // Updated outside this app: what it has now came out by today.
          // A release published between that update and today is
          // never offered; the system's version string says nothing about time.
          _replace(
            p.copyWith(
              app: now,
              releaseDates: now.version == app.version
                  ? null
                  : {now.version: clock(), ...p.releaseDates},
            ),
          );
        }
      } else {
        missing = folder != null && !await Directory(folder).exists();
      }
      missing ? _missing.add(p.id) : _missing.remove(p.id);
    }
  }

  /// Having the latest release counts as being told about it. Another
  /// platform's file is only recorded.
  void _downloaded(Download d) {
    final os = d.platform;
    if (os == null) return _downloadedMain(d);
    unawaited(
      _update(
        d.projectId,
        (p) => p.copyWith(
          extraFiles: {...p.extraFiles, os: ExtraFile(d.savedFile, d.tag)},
          releaseDates: _datedBy(p, d),
        ),
      ).then((_) => _chainExtras(d.projectId)),
    );
  }

  /// [p]'s release dates with [d]'s, so an old release from the full list
  /// still has a known place in time.
  Map<String, DateTime> _datedBy(Project p, Download d) => {
    ...p.releaseDates,
    d.tag: ?d.publishedAt,
  };

  void _downloadedMain(Download d) => unawaited(
    _update(d.projectId, (p) {
      final latest = p.latestRelease?.tag == d.tag;
      return p.copyWith(
        downloadedFile: d.savedFile,
        downloadedTag: d.tag,
        releaseDates: _datedBy(p, d),
        // Empty, not null: null would keep the previous file's hash.
        downloadedSha256: d.asset.sha256 ?? '',
        seenVersion: latest ? d.tag : null,
        notifiedTag: latest ? d.tag : null,
        state:
            latest && p.app == null && p.state == ProjectState.updateAvailable
            ? ProjectState.upToDate
            : null,
      );
    }).then((_) async {
      await _checkRunnable(d.projectId);
      final p = byId(d.projectId);
      if (_announced.remove(d.projectId) && p != null) {
        _queue(
          downloadedNote(
            p,
            d.tag,
            sizeBytes: d.asset.sizeBytes,
            folder: path.dirname(d.savedFile),
            canInstall: canInstall(p),
          ),
        );
      }
      if (_installAfter.remove(d.projectId)) {
        if (p != null && canInstall(p)) _installReady.add(d.projectId);
      } else if (p != null && p.autoInstall) {
        await _autoInstall(p);
      }
      _chainExtras(d.projectId);
    }),
  );

  /// With [deleteDropped], the files no longer tracked go to the bin; returns
  /// those that couldn't.
  Future<List<String>> setPlatforms(
    List<String> platforms, {
    bool deleteDropped = false,
  }) async {
    final dropped = deleteDropped ? droppedByDefault(platforms) : <String>[];
    final from = {for (final p in _projects) p.id: _primaryOs(p)};
    await updateSettings(_settings.copyWith(platforms: platforms));
    for (final p in _projects.where((p) => p.platforms == null).toList()) {
      _replace(_regrouped(p, from[p.id]!));
    }
    await _changed();
    return _recycleUntracked(dropped);
  }

  /// Null goes back to the global setting. [deleteDropped] as in
  /// [setPlatforms].
  Future<List<String>> setProjectPlatforms(
    String id,
    List<String>? platforms, {
    bool deleteDropped = false,
  }) async {
    final p = byId(id);
    final dropped = p != null && deleteDropped
        ? droppedFiles(p, platforms)
        : <String>[];
    await _update(
      id,
      (p) => _regrouped(
        p.copyWith(
          platforms: platforms,
          useDefaultPlatforms: platforms == null,
        ),
        _primaryOs(p),
      ),
    );
    return _recycleUntracked(dropped);
  }

  /// [p]'s saved files that stop being tracked once it downloads only for
  /// [platforms] (null: the default), as [_regrouped] decides.
  List<String> droppedFiles(Project p, List<String>? platforms) {
    final chosen = platforms ?? defaultPlatforms;
    return [
      if (!chosen.contains(_primaryOs(p))) ?p.downloadedFile,
      for (final MapEntry(:key, :value) in p.extraFiles.entries)
        if (!chosen.contains(key)) value.file,
    ];
  }

  /// [droppedFiles] of every project on the default, were it [platforms].
  List<String> droppedByDefault(List<String> platforms) => [
    for (final p in _projects)
      if (p.platforms == null) ...droppedFiles(p, platforms),
  ];

  /// Every file a project tracks as saved.
  Set<String> get _trackedFiles => {for (final p in _projects) ..._filesOf(p)};

  /// Recycles those of [files] no project tracks any more.
  Future<List<String>> _recycleUntracked(List<String> files) {
    final tracked = _trackedFiles;
    return installs.recycle([
      for (final f in files)
        if (!tracked.any((t) => path.equals(t, f))) f,
    ]);
  }

  /// Sorts [p]'s saved files again after its platforms changed from a main
  /// OS of [from]: the new main OS's file becomes the main file, and a file
  /// for an OS no longer chosen stops being tracked. It stays on disk.
  Project _regrouped(Project p, String from) {
    final to = _primaryOs(p);
    final files = {
      ...p.extraFiles,
      if (p.downloadedFile case final f?) from: ExtraFile(f, p.downloadedTag!),
    };
    final main = files.remove(to);
    final chosen = platformsFor(p);
    files.removeWhere((os, _) => !chosen.contains(os));
    var rest = p.copyWith(forgetDownload: true, extraFiles: files);
    // Only other platforms left: nothing to install here.
    if (!installsHere(rest)) rest = rest.copyWith(autoInstall: false);
    if (main == null) return rest;
    return rest.copyWith(
      downloadedFile: main.file,
      downloadedTag: main.tag,
      // Empty, not null: an extra file's hash was never kept.
      downloadedSha256: to == from ? p.downloadedSha256 ?? '' : '',
    );
  }

  Future<void> setDownloadFolder(String id, String folder) =>
      _update(id, (p) => p.copyWith(downloadFolder: folder));

  Future<void> setAutoDownload(String id, bool on) =>
      setAutoDownloadFor([id], on);

  /// Locked on while auto-install is on.
  Future<void> setAutoDownloadFor(Iterable<String> ids, bool on) => _setAuto([
    for (final p in _known(ids))
      if (on || !p.autoInstall) p,
  ], (p) => p.copyWith(autoDownload: on));

  /// Turning it off leaves auto-download as it is, unlocked.
  Future<void> setAutoInstallFor(Iterable<String> ids, bool on) => _setAuto([
    for (final p in _known(ids))
      if (!on || canAutoInstall(p)) p,
  ], (p) => p.copyWith(autoInstall: on, autoDownload: on ? true : null));

  List<Project> _known(Iterable<String> ids) => [
    for (final id in ids) ?byId(id),
  ];

  /// Flips every switch, saves once, then checks the projects whose
  /// auto-download is newly on: a project only keeps one release, so a check
  /// picks the one to fetch.
  Future<void> _setAuto(
    List<Project> before,
    Project Function(Project) change,
  ) async {
    if (before.isEmpty) return;
    for (final p in before) {
      _replace(change(byId(p.id)!));
    }
    await _changed();
    final started = [
      for (final p in before)
        if (!p.autoDownload && (byId(p.id)?.autoDownload ?? false)) p.id,
    ];
    if (started.isEmpty) return runAutomatic();
    _asked.removeAll(started);
    await checkSome(started);
  }

  /// Download only also ends auto-install: there is nothing to install.
  /// Marks the current file as decided, so the automatic look never
  /// overrides the user.
  Future<void> setDownloadOnly(String id, bool on) => _update(
    id,
    (p) => p.copyWith(
      downloadOnly: on,
      autoInstall: on ? false : null,
      checkedFile: p.downloadedFile,
    ),
  );

  /// Looks inside downloaded files not looked at yet. Runs at launch, so a
  /// file from before this check existed is sorted without waiting for one.
  Future<void> checkDownloads() async {
    for (final p in _projects.toList()) {
      await _checkRunnable(p.id);
    }
  }

  /// A downloaded archive with no program inside has nothing to install on
  /// this device, so the project turns download only. Each file is looked
  /// at once, ever; nothing in it is unpacked or run.
  Future<void> _checkRunnable(String id) async {
    final p = byId(id);
    final file = p?.downloadedFile;
    if (p == null ||
        file == null ||
        p.app != null ||
        p.downloadOnly ||
        p.checkedFile == file ||
        !archiveTypes.any(file.toLowerCase().endsWith)) {
      return;
    }
    final bool runs;
    try {
      runs = await installs.hasProgram(file);
    } on Object {
      return; // tar missing or the file gone: decide another time.
    }
    // The project may have moved on while the archive was read.
    await _update(id, (x) {
      if (x.downloadedFile != file || x.app != null) return x;
      return x.copyWith(
        checkedFile: file,
        downloadOnly: runs ? null : true,
        autoInstall: runs ? null : false,
      );
    });
  }

  /// Turning checks back on runs one right away.
  Future<void> setChecksEnabled(String id, bool on) async {
    await _update(
      id,
      (p) => p.copyWith(
        checksEnabled: on,
        state: on ? ProjectState.checking : ProjectState.paused,
      ),
    );
    if (on) await checkOne(id);
  }

  Future<void> setInFolder(String id, String folderId, bool on) {
    _markRemoved(id, folderId, on: !on);
    return _update(
      id,
      (p) => p.copyWith(
        folderIds: on
            ? [...p.folderIds, folderId]
            : p.folderIds.where((x) => x != folderId).toList(),
      ),
    );
  }

  /// Remembers a project taken out of an imported folder, so a sync leaves
  /// it out. Putting it back forgets that. Ids are kept in lower case, since
  /// a host's links may not match the case of the id in the library.
  void _markRemoved(String id, String folderId, {required bool on}) {
    final folder = folderById(folderId);
    if (folder == null || folder.source == FolderSource.local) return;
    final key = id.toLowerCase();
    final others = folder.removed.where((x) => x != key);
    _replaceFolder(folder.copyWith(removed: [...others, if (on) key]));
  }

  /// Takes [id] out of the library. With [deleteFiles], its downloads go
  /// too. With [deleteApp], its [ownApp], backups and shortcuts go to the
  /// bin; returns what couldn't, like an app still running.
  Future<List<String>> remove(
    String id, {
    bool deleteFiles = false,
    bool deleteApp = false,
  }) async {
    final p = byId(id);
    if (p == null) return const [];
    for (final folderId in p.folderIds) {
      _markRemoved(p.id, folderId, on: true);
    }
    // Only in the app's own folder for it, and one no other project uses: a
    // chosen folder may hold other people's half-finished files.
    final own = folderFor(p);
    final inUse = _projects.any(
      (o) => o.id != p.id && path.equals(folderFor(o), own),
    );
    final parts = [
      if (p.downloadFolder.isEmpty && !inUse)
        for (final a in p.latestRelease?.assets ?? const <Asset>[])
          File(path.join(own, '${safeName(a.fileName)}.part')),
    ];
    // The first project of a name has the plain folder. Whoever takes its
    // place would start looking there, so they keep the folder they have.
    final before = {
      for (final o in _projects)
        if (o.id != p.id && o.downloadFolder.isEmpty) o.id: folderFor(o),
    };
    _drop(p.id, keepApp: !deleteApp);
    for (final MapEntry(:key, value: folder) in before.entries) {
      final o = byId(key)!;
      if (folderFor(o) != folder && hasFiles(o)) {
        _replace(o.copyWith(namedByOwner: true));
      }
    }
    await _changed();
    for (final part in parts) {
      // Not awaited file calls: removing several in a row must not wait on
      // the disk between them.
      try {
        if (part.existsSync()) part.deleteSync();
      } on FileSystemException {
        // In use: the cancelled download removes it.
      }
    }
    if (deleteFiles) {
      // Only the app's own default folder may go, and only once empty. A
      // file another project tracks too stays.
      final tracked = _trackedFiles;
      await deleteDownloads(
        _filesOf(p).where((f) => !tracked.any((t) => path.equals(t, f))),
        emptied: p.downloadFolder.isEmpty
            ? {for (final f in _filesOf(p)) path.dirname(f), folderFor(p)}
            : const [],
      );
    }
    final app = deleteApp ? ownApp(p) : null;
    if (app == null) return const [];
    final failed = await installs.recycle([
      app,
      path.join(path.dirname(app), backupFolder),
      ...p.app!.shortcuts,
    ]);
    await removeIfEmpty(path.dirname(app));
    return failed;
  }

  /// What [findLeftovers] must never offer: every tracked file, and each
  /// [ownApp] with its backups.
  Set<String> get _kept => {
    for (final p in _projects) ...[
      for (final f in _filesOf(p)) path.canonicalize(f),
      // A first install unpacks before the project knows its app.
      if (installs.of(p.id) != null)
        path.canonicalize(path.join(installFolderFor(p), appFolder)),
      if (ownApp(p) case final app?) ...[
        path.canonicalize(app),
        path.canonicalize(path.join(path.dirname(app), backupFolder)),
      ],
    ],
  };

  /// Old downloads and unused app folders in the download folder. A folder
  /// the user chose for a project is never looked through.
  Future<List<Leftover>> leftovers() => findLeftovers(
    _downloadRoot,
    keep: _kept,
    skip: {
      for (final p in _projects)
        if (p.downloadFolder.isNotEmpty) path.canonicalize(p.downloadFolder),
    },
  );

  /// Recycles [paths] from [leftovers] that are still unused, then folders
  /// they leave empty. Returns those still there, the ones now in use too.
  Future<List<String>> deleteLeftovers(List<String> paths) async {
    final root = _downloadRoot;
    final keep = _kept;
    final sure = [
      for (final p in paths)
        if (stillLeftover(p, root, keep)) p,
    ];
    final failed = [
      for (final p in paths)
        if (!sure.contains(p)) p,
      ...await installs.recycle(sure),
    ];
    for (final p in sure) {
      for (
        var dir = path.dirname(p);
        path.isWithin(root, dir);
        dir = path.dirname(dir)
      ) {
        await removeIfEmpty(dir);
      }
    }
    return failed;
  }

  /// [p]'s unpacked portable app when it is in this app's own layout,
  /// `<project folder>/app` inside the download folder. One anywhere else
  /// was put there by the user.
  String? ownApp(Project p) {
    final folder = p.app?.folder;
    if (p.app?.kind != AppKind.portable || folder == null) return null;
    return path.basename(folder) == appFolder &&
            path.isWithin(_downloadRoot, folder)
        ? folder
        : null;
  }

  /// Whether a remembered [app] is still on disk and no project has taken
  /// its folder since, as a new one of the same name would.
  Future<bool> _free(InstalledApp app) async {
    final folder = app.folder!;
    final exe = app.executable;
    return !_projects.any(
          (o) => o.app?.folder != null && path.equals(o.app!.folder!, folder),
        ) &&
        await Directory(folder).exists() &&
        (exe == null || await File(exe).exists());
  }

  /// [p]'s saved files, every platform's.
  List<String> _filesOf(Project p) => [
    ?p.downloadedFile,
    for (final e in p.extraFiles.values) e.file,
  ];

  /// Has saved files on disk to delete along with it.
  bool hasFiles(Project p) => _filesOf(p).isNotEmpty;

  /// Takes [id] out. With [keepApp], a portable app it leaves on disk is
  /// remembered, so adding it again picks the app up.
  void _drop(String id, {bool keepApp = true}) {
    final app = byId(id)?.app;
    if (keepApp && app?.kind == AppKind.portable && app?.folder != null) {
      // Kept until the project is added again, however long.
      _keptApps[id.toLowerCase()] = (
        app: app!,
        released: byId(id)!.releaseDates[app.version],
      );
    }
    downloads.cancel(id);
    installs.dismiss(id);
    _projects.removeWhere((p) => p.id == id);
    _errors.remove(id);
    _waiting.remove(id);
    _missing.remove(id);
    _asked.remove(id);
    _history.remove(id);
    _readmes.remove(id);
    _checkedAt.remove(id);
    _askedAt.remove(id);
  }

  /// Creates a folder and returns its id.
  Future<String> createFolder(
    String name, {
    FolderSource source = FolderSource.local,
  }) async {
    final slug = name
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    // A name with no Latin letters or digits leaves nothing to build from.
    final base = slug.isEmpty ? 'folder' : slug;
    var id = base;
    for (var n = 2; folderById(id) != null; n++) {
      id = '$base-$n';
    }
    _folders.add(Folder(id: id, name: name.trim(), source: source));
    await _changed();
    return id;
  }

  /// The projects that leave the library when folder [id] is deleted.
  List<Project> onlyInFolder(String id) => [
    for (final p in _projects)
      if (p.folderIds.length == 1 && p.folderIds.single == id) p,
  ];

  /// Deletes a folder and the projects only it holds. One also in another
  /// folder stays there.
  Future<void> deleteFolder(String id) async {
    final gone = {for (final p in onlyInFolder(id)) p.id};
    _folders.removeWhere((f) => f.id == id);
    for (final p in _projects.where((p) => p.folderIds.contains(id)).toList()) {
      if (gone.contains(p.id)) {
        _drop(p.id);
      } else {
        _replace(p.copyWith(folderIds: [...p.folderIds]..remove(id)));
      }
    }
    await _changed();
  }

  /// New settings apply from the next check.
  Future<void> updateSettings(Settings s) async {
    final sourceChanged = s.githubSource != _settings.githubSource;
    // Picks are kept per project, and the platforms change what they are.
    if (!listEquals(s.platforms, _settings.platforms)) _picks = Expando();
    // Anything an install switch was holding can go now, not next check.
    final freed =
        (s.autoInstall && !_settings.autoInstall) ||
        _settings.autoInstallOff.any((m) => !s.autoInstallOff.contains(m));
    _settings = s;
    downloads.maxActive = s.maxDownloads;
    onSettings?.call(s);
    await _changed();
    if (sourceChanged) await refreshCliStatus();
    if (freed) unawaited(runAutomatic());
  }

  /// Applies a check result made from [checked]. A project removed meanwhile
  /// is ignored. One the user changed meanwhile (marked seen, toggled a
  /// setting) keeps those changes and only takes the host's fresh metadata,
  /// because its state was computed from values that no longer hold.
  void _apply(Project checked, CheckResult r) {
    final current = byId(checked.id);
    if (current == null) return;
    final fresh = r.project;
    _history.remove(checked.id);
    _readmes.remove(checked.id);
    _replace(
      identical(current, checked)
          ? fresh
          : current.refreshed(
              owner: fresh.owner,
              stars: fresh.stars,
              description: fresh.description,
              topics: fresh.topics,
              isArchived: fresh.isArchived,
              state: current.state,
              latestRelease: current.latestRelease,
              seenVersion: current.seenVersion,
              // Anything downloaded meanwhile keeps its date too.
              releaseDates: {...current.releaseDates, ...fresh.releaseDates},
            ),
    );
    _record(r);
  }

  Future<void> _update(String id, Project Function(Project) change) async {
    final p = byId(id);
    if (p == null) return;
    _replace(change(p));
    await _changed();
  }

  void _replace(Project p) {
    final i = _projects.indexWhere((x) => x.id == p.id);
    if (i >= 0) _projects[i] = p;
  }

  void _record(CheckResult r) {
    final id = r.project.id;
    if (byId(id) == null) return;
    final error = r.error;
    error == null ? _errors.remove(id) : _errors[id] = error;
    _askedAt[id] = clock();
    if (error == null) _checkedAt[id] = clock();
    final waiting = r.waiting;
    final left = r.waitLeft;
    waiting == null || left == null
        ? _waiting.remove(id)
        : _waiting[id] = Waiting(waiting, left);
  }

  Future<void> _changed() async {
    notifyListeners();
    await _save();
  }

  /// The library follows the download folder, so syncing that folder syncs
  /// it too.
  Future<void> _save() async {
    final s = store;
    if (s == null) return;
    // Copies: a save is written later, and the lists may change meanwhile.
    final data = LibraryData(
      folders: List.of(_folders),
      projects: List.of(_projects),
      keptApps: Map.of(_keptApps),
      settings: _settings,
    );
    final to = _libraryIn(_settings.downloadFolder);
    final moving = s.pointer != null && !path.equals(to.path, s.file.path);
    if (_lost && !moving) return;
    _lost = false;
    try {
      moving
          ? await s.moveTo(_settings.downloadFolder, to, data)
          : await s.save(data);
    } on Object catch (e) {
      _notice = 'Could not save the library: $e';
      notifyListeners();
    }
  }
}
