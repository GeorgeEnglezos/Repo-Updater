import 'dart:async';
import 'dart:io'
    show
        Directory,
        File,
        FileSystemEntity,
        FileSystemEntityType,
        FileSystemException,
        ProcessException;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import '../models/project.dart';
import 'accounts.dart';
import 'asset_picker.dart';
import 'build_info.dart';
import 'cleanup.dart';
import 'device.dart';
import 'downloads.dart';
import 'format.dart';
import 'github_sign_in.dart';
import 'hosts.dart';
import 'installer.dart';
import 'library_store.dart';
import 'links.dart';
import 'maturity.dart';
import 'notifications.dart';
import 'quick_finds.dart';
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
  String get note => '${release.tag} is newer, ${readyIn(left)}';
}

/// The one source of truth the screens read. It owns the library, saves
/// every change, and runs checks through an [UpdateChecker]. Nothing here
/// throws to the UI: failures land in [notice] or [errorFor].
class AppState extends ChangeNotifier {
  /// How long to wait between tries while no host answers, for a connection the
  /// system doesn't announce.
  static const noAnswerRetry = Duration(minutes: 15);

  AppState({
    required this.checkerFor,
    this.store,
    this.libraryLost = false,
    this.readCliToken,
    AccountStore? accountStore,
    Future<TokenCheck> Function(Host, String)? checkToken,
    this.githubSignIn,
    this.defaultDownloadRoot = '',
    this.notify,
    this.unnotify,
    this.notificationsAllowed,
    this.askNotifications,
    this.isMetered,
    this.fetchSelf,
    this.fetchQuickFinds,
    this.takeShared,
    this.onSettings,
    this.loginItemOn,
    this.setLoginItem,
    bool hasTray = false,
    this.background = false,
    this.clock = DateTime.now,
    DownloadService? downloads,
    InstallService? installs,
    LibraryData initial = const LibraryData(),
  }) : _hasTray = hasTray,
       downloads = downloads ?? DownloadService(),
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
      ..keepsPrevious = _keepsPrevious
      ..onFinished = _downloaded
      ..onPausedChanged = _save
      ..addListener(notifyListeners);
    unawaited(this.downloads.restore(initial.downloads));
    this.downloads.failures.listen(_downloadFailed);
    this.installs
      ..onInstalled = _installed
      ..saveLibrary = _save
      ..onUnwatchedFailure = _installFailed
      ..addListener(notifyListeners);
  }

  /// Reads the Quick finds lists. Null in tests that do without.
  final Future<QuickList> Function()? fetchQuickFinds;

  /// Quick finds, for its own screen and for setup.
  late final quickFinds = QuickFinds(this, fetchQuickFinds);

  /// Hands over the text another app shared to this one, once. Null where
  /// nothing can be shared to the app.
  final Future<String?> Function()? takeShared;

  /// Signs in to GitHub with a code. Null where only a token will do.
  final GitHubSignIn? githubSignIn;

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

  /// Tells the platform side about changed settings (Android's schedule).
  final void Function(Settings)? onSettings;

  /// Asks the system whether it starts the app at sign-in. Null where that
  /// can't be set.
  final Future<bool> Function()? loginItemOn;

  /// Has the system start the app at sign-in, or no longer. Answers whether
  /// it does now. Null where that can't be set.
  final Future<bool> Function(bool on)? setLoginItem;

  /// Why the last [setLaunchAtLogin] changed nothing, for its row.
  String? get loginProblem => _loginProblem;
  String? _loginProblem;

  /// Takes over what the system does at sign-in, which can be changed there
  /// too. Only the user's switch, [setLaunchAtLogin], changes the system.
  Future<void> refreshLaunchAtLogin() async {
    try {
      final now = await loginItemOn?.call();
      if (now == null || now == _settings.launchAtLogin) return;
      await updateSettings(_settings.copyWith(launchAtLogin: now));
    } on Object catch (e) {
      debugPrint('The login item could not be read: $e');
    }
  }

  /// Turns starting at sign-in on or off. The setting keeps what the system
  /// does, which is not always what was asked.
  Future<void> setLaunchAtLogin(bool on) async {
    var now = _settings.launchAtLogin;
    try {
      now = await setLoginItem?.call(on) ?? now;
    } on Object catch (e) {
      debugPrint('The login item could not be changed: $e');
      // Asked for but not there: a setting left on would claim it is.
      if (on) now = false;
    }
    _loginProblem = now == on
        ? null
        : "Couldn't turn this ${on ? 'on' : 'off'}. Change it in your "
              "system's own startup settings.";
    if (now == _settings.launchAtLogin) return notifyListeners();
    await updateSettings(_settings.copyWith(launchAtLogin: now));
  }

  /// The app is in a tray or menu bar, so it can run without its window. Set
  /// once that is up: not every desktop has one.
  bool get hasTray => _hasTray;
  bool _hasTray;
  set hasTray(bool value) {
    _hasTray = value;
    notifyListeners();
  }

  final DateTime Function() clock;

  /// Builds a checker for the current settings (wait time, pre-releases).
  final UpdateChecker Function(Settings) checkerFor;

  /// Null in tests that do not need persistence.
  final LibraryStore? store;

  /// There is a library, but it could not be found this time.
  final bool libraryLost;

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

  /// Hosts that answered none of their projects in the last full round nor
  /// anything since, and whether to still say so.
  final _down = <String, bool>{};
  final _errors = <String, HostError>{};
  final _waiting = <String, Release>{};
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
  DateTime? _noAnswerAt;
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
  /// After [noAnswer], it tries again soon rather than waiting a full interval.
  bool checkIsDue(DateTime started) {
    final noAnswerAt = _noAnswerAt;
    if (noAnswerAt != null) {
      return clock().difference(noAnswerAt) >= noAnswerRetry;
    }
    final last = _settings.lastCheck;
    // With Check on app start off, a long closed app waits one interval.
    final since = _settings.checkOnStart || last?.isAfter(started) == true
        ? last
        : started;
    return checkDue(clock(), _settings, since);
  }

  /// The last round got no answer from any host. Old data stays until one
  /// does.
  bool get noAnswer => _noAnswerAt != null;

  /// The system found a network: catches up if a round missed out. A round
  /// under way may have failed before it came back, so that one answers later.
  void backOnline() {
    if (_checking) {
      _networkBack = true;
    } else if (noAnswer) {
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
      !paused &&
      // Setup is still up: nothing is there to check yet.
      !_firstRun &&
      !_keepsQuiet &&
      !(_settings.unmeteredOnly && await isMetered?.call() == true);

  /// A background run that can't save tells nothing: the next one, or the app
  /// that has opened since, would tell the same updates again.
  bool get _keepsQuiet =>
      background && (savingHeld != null || !(store?.writable ?? true));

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
  /// file is on its way or already here: that has its own notification. One
  /// paused on an older release says nothing about this one.
  bool _unannounced(Project p) {
    final tag = p.latestRelease?.tag;
    return p.state == ProjectState.updateAvailable &&
        tag != p.notifiedTag &&
        tag != p.downloadedTag &&
        downloads.of(p.id)?.tag != tag;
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
      // The in-app badge and the Updates page still say the same thing.
    }
  }

  /// Sends whatever is due. Only mature releases are announced, because only
  /// those get [ProjectState.updateAvailable].
  Future<void> _deliver() async {
    final now = clock();
    if (!_settings.notificationsOn || _keepsQuiet) return _notes.clear();
    final held = _notes.toList();
    _notes.clear();
    // Blocked, an update can't be told yet: it waits instead of counting as
    // announced.
    final ready = _notificationsBlocked
        ? <Project>[]
        : _projects.where(_unannounced).toList();
    if (held.isEmpty && ready.isEmpty) return;
    for (final p in ready) {
      _edit(p.id, (x) => x.copyWith(notifiedTag: p.latestRelease!.tag));
    }
    // Saved before it is said, so an app that opens meanwhile reads it as told.
    final saved = await _save();
    if (background && !saved) return;
    for (final note in held) {
      await _send(note);
    }
    // One removed, skipped or fetched while those went out is no longer news.
    final offered = [
      for (final p in _known(ready.map((p) => p.id)))
        if (p.state == ProjectState.updateAvailable &&
            p.latestRelease?.tag != p.downloadedTag)
          p,
    ];
    if (offered.length == 1) {
      final p = offered.single;
      final waiting = waitingFor(p.id);
      await _send(
        updateNote(
          p,
          now: now,
          canDownload: canDownload(p),
          newer: waiting == null ? null : '${waiting.note}.',
        ),
      );
    } else if (offered.isNotEmpty) {
      final installed = _projects.where(_canUpdate).length;
      await _send(digestNote(offered, installed: installed));
    }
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
        // None to resume after a restart, which keeps only paused jobs, a
        // cancel, or a retry that already worked from the card.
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

  /// Brings [p] up to date: a linked app gets its install dialog once the file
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

  void _installFailed(InstallRequest r, InstallFailure failure) {
    // Removed meanwhile: there is no card left to show it on.
    if (byId(r.projectId) == null) return installs.dismiss(r.projectId);
    _queue(
      problemNote(
        "Couldn't install ${r.projectName}",
        failure.reason,
        r.projectId,
      ),
    );
  }

  /// Whether the GitHub CLI is installed and signed in. Null until known.
  bool? get cliReady => _cliReady;

  Future<void> refreshCliStatus() async {
    final read = readCliToken;
    if (read == null) return;
    _cliReady = await read() != null;
    notifyListeners();
  }

  static const noCliSignIn = 'GitHub CLI is not installed or not signed in.';

  /// No library was saved yet, so the setup wizard is due. Nothing is saved
  /// until it ends, or it would not show at the next start.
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

  /// The repositories on [host] that match [words].
  Future<SearchResult> searchHost(Host host, String words) async {
    final api = checkerFor(_settings).hosts[host];
    return api is RepoSearch
        ? (api as RepoSearch).search(words)
        : (
            hits: const <RepoHit>[],
            error: const HostError(
              HostErrorKind.badResponse,
              'this host has no search',
            ),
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
  /// (a failed save, entries that could not be read, a host that is down).
  String? get notice => _notice ?? _downNotice;

  String? get _downNotice {
    final checked = {
      for (final p in _projects)
        if (p.checksEnabled) hostLabel(p),
    };
    final hosts = [
      for (final MapEntry(:key, value: show) in _down.entries)
        if (show && checked.contains(key)) key,
    ];
    if (hosts.isEmpty) return null;
    final last = hosts.removeLast();
    final names = hosts.isEmpty ? last : '${hosts.join(', ')} and $last';
    return 'The last check got no answer from $names. Projects there keep '
        'their last known state and are checked again later.';
  }

  void dismissNotice() {
    if (_notice == null) {
      // Not again until the host has answered in between.
      _down.updateAll((_, _) => false);
    }
    _notice = null;
    notifyListeners();
  }

  /// After a full round: one notice for a host that is down, not one per
  /// project. Its next answer takes that back, in [_record].
  void _noteDown(List<CheckResult> results) {
    final asked = results.where((r) => r.project.checksEnabled);
    final silent = {for (final r in asked) hostLabel(r.project)}
      ..removeAll([
        for (final r in asked)
          if (!(r.error?.noAnswer ?? false)) hostLabel(r.project),
      ]);
    _down.removeWhere((host, _) => !silent.contains(host));
    // Nothing reached at all is this device's connection, not the hosts.
    if (asked.every((r) => r.error?.kind == HostErrorKind.network)) return;
    for (final host in silent) {
      _down.putIfAbsent(host, () => true);
    }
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

  /// Counted now, not at the check, so every screen shows the same wait.
  Waiting? waitingFor(String id) {
    final release = _waiting[id];
    return release == null
        ? null
        : Waiting(
            release,
            maturesIn(release, now: clock(), window: _settings.window),
          );
  }

  /// Whether the Updates page has anything to show for [p].
  bool onUpdates(Project p) =>
      const {
        ProjectState.updateAvailable,
        ProjectState.maturing,
        ProjectState.error,
      }.contains(p.state) ||
      errorFor(p.id) != null ||
      installFailed(p.id) != null ||
      asksWhichProgram(p);

  /// Several programs changed during [p]'s install, and the user hasn't said
  /// yet which one it is.
  bool asksWhichProgram(Project p) => canChooseProgram(p) && !p.app!.unlinked;

  /// There are programs [p] could be: it is asked about, or was left unlinked.
  bool canChooseProgram(Project p) => p.app?.candidates.isNotEmpty ?? false;

  /// Whether [id] has an install under way, or its dialog open on the result.
  bool installing(String id) =>
      installs.of(id) != null && installFailed(id) == null;

  /// Why [id]'s last install failed, until it is dismissed or tried again.
  InstallFailure? installFailed(String id) {
    final job = installs.of(id);
    return job?.status == InstallStatus.failed ? job!.failure : null;
  }

  /// Every release, for the Releases tab. Asked once until the next check.
  Future<FetchResult> historyFor(Project p) =>
      _history[p.id] ??= _loadHistory(p);

  Future<FetchResult> _loadHistory(Project p) async {
    try {
      final r = await checkerFor(
        _settings,
      ).hosts[p.host]!.fetch(refOf(p), allReleases: true);
      if (r is FetchFailed) unawaited(_history.remove(p.id));
      return r;
    } on Object {
      unawaited(_history.remove(p.id));
      rethrow;
    }
  }

  /// The README, for the README tab. Asked once until the next check; a
  /// failure is asked again next time.
  Future<String?> readmeFor(Project p) => _readmes[p.id] ??= _loadReadme(p);

  Future<String?> _loadReadme(Project p) async {
    try {
      return await checkerFor(_settings).hosts[p.host]?.readme(refOf(p));
    } on Object {
      unawaited(_readmes.remove(p.id));
      rethrow;
    }
  }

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
    final i = _indexOf(id);
    return i < 0 ? null : _projects[i];
  }

  int _indexOf(String id) {
    final wanted = id.toLowerCase();
    return _projects.indexWhere((p) => p.id.toLowerCase() == wanted);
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
    try {
      await _loadLibrary(store);
    } on Object catch (e, stack) {
      debugPrint('The library could not be loaded: $e\n$stack');
      const nothing = LibraryData(problem: LoadProblem.unreadable);
      _take(nothing, store.file, chosen: store.chosen);
      notifyListeners();
    }
  }

  Future<void> _loadLibrary(LibraryStore store) async {
    final found = await store.peek(store.file);
    final missing = found.problem == LoadProblem.missing;
    _firstRun = missing && store.chosen.isEmpty;
    // A background check has no screen to say that a file was set aside, so
    // it leaves that to the app.
    _take(
      background && !found.canReplaceFile
          ? found
          : await store.keep(store.file, found),
      store.file,
    );
    // A chosen folder without its library is more likely an unplugged drive
    // than a new install.
    if (missing && store.chosen.isNotEmpty) {
      _held = (
        file: store.file.path,
        why:
            'No library was found in ${store.chosen}. Connect that drive, then '
            'quit Repo Updater and open it again, or pick a download folder in '
            'Settings.',
      );
    }
    _sayReplaced(store);
    notifyListeners();
  }

  /// Says that [store] set another library aside, after what [_notice] says.
  void _sayReplaced(LibraryStore store) {
    final said = store.takeNotice();
    if (said == null) return;
    _notice = [?_notice, said].join('\n\n');
    notifyListeners();
  }

  /// The library file that wasn't there or couldn't be read, when no copy of
  /// it was made, and what the user can do about it. Saving could put an
  /// empty library over the real one, so nothing is saved there until another
  /// folder is picked.
  ({String file, String why})? _held;

  /// Why nothing is being saved, for as long as that lasts. Null when changes
  /// are saved as usual.
  String? get savingHeld {
    if (libraryLost) {
      return 'Your library could not be found, and nothing you change is being '
          'saved. Quit Repo Updater and open it again.';
    }
    final held = _held;
    final s = store;
    return s == null || held == null || !path.equals(held.file, _saveTo(s).path)
        ? null
        : 'Nothing you change is being saved. ${held.why}';
  }

  /// The file the next save goes to.
  File _saveTo(LibraryStore s) =>
      s.pointer == null ? s.file : _libraryIn(_settings.downloadFolder);

  /// Uses [data], as read from [file]. [chosen] is the download folder it is
  /// in, when another one than its settings say.
  void _take(LibraryData data, File file, {String? chosen}) {
    final said = _loadNotice(data, file);
    _held = data.canReplaceFile ? null : (file: file.path, why: said!);
    if (_held == null) _notice = said ?? _notice;
    _folders
      ..clear()
      ..addAll(data.folders);
    _projects
      ..clear()
      ..addAll(data.projects);
    _keptApps
      ..clear()
      ..addAll(data.keptApps);
    _settings = data.settings.copyWith(downloadFolder: chosen);
    downloads.maxActive = _settings.maxDownloads;
    unawaited(downloads.restore(data.downloads));
  }

  /// What the user should know about reading [file], or null when all is well.
  /// Without a copy of what could not be used, it is why saving is held.
  static String? _loadNotice(LibraryData data, File file) {
    final kept = data.keptAs;
    final skipped = data.skippedEntries;
    final entries = skipped == 1
        ? '1 saved entry could not be read and was left out.'
        : '$skipped saved entries could not be read and were left out.';
    return switch (data.problem) {
      LoadProblem.unreadable =>
        "Your library couldn't be opened, as another program, such as an "
            'antivirus or backup tool, may be using it. Close that program, '
            'then quit Repo Updater and open it again. The library is still '
            'in ${file.path}, unchanged.',
      LoadProblem.damaged when kept != null =>
        "Your library file is damaged and couldn't be read, so the library "
            'starts empty. The old file is kept as $kept.',
      LoadProblem.damaged =>
        "Your library file is damaged and couldn't be read. It is still in "
            '${file.path}. Move it somewhere else, then quit Repo Updater and '
            'open it again.',
      LoadProblem.missing => null,
      null when skipped == 0 => null,
      null when kept != null =>
        '$entries A backup of the library file was kept next to it.',
      null =>
        "$entries The library file couldn't be backed up. Check that "
            '${file.parent.path} has free space and allows changes, then quit '
            'Repo Updater and open it again.',
    };
  }

  /// The download folder [chosen] stands for: the default when empty.
  String rootOf(String chosen) =>
      LibraryStore.rootOf(chosen, defaultDownloadRoot);

  File _libraryIn(String chosen) =>
      File(path.join(rootOf(chosen), LibraryStore.fileName));

  /// How many projects the library in download folder [chosen] holds, when
  /// it has one other than this one, as one copied from another device.
  Future<int?> libraryIn(String chosen) async {
    final s = store;
    final file = _libraryIn(chosen);
    if (s?.pointer == null) return null;
    // One that didn't load is no longer this one: the drive may be back.
    if (path.equals(file.path, s!.file.path) && _held == null) {
      return null;
    }
    final data = await s.peek(file);
    return data.problem == null ? data.projects.length : null;
  }

  /// Uses the library in download folder [chosen] in place of this one,
  /// which stays where it is. False, with a [notice] and that folder left
  /// alone, when it can't be used.
  Future<bool> useLibraryIn(String chosen) async {
    final s = store!;
    final file = _libraryIn(chosen);
    final found = await s.peek(file);
    if (found.problem case final problem?) {
      final why = switch (problem) {
        LoadProblem.missing => 'is no longer there',
        LoadProblem.unreadable =>
          "can't be opened, as another program may be using it",
        LoadProblem.damaged => "is damaged and can't be used",
      };
      _notice =
          'The library in ${file.parent.path} $why. Your current library '
          'stays open.';
      notifyListeners();
      return false;
    }
    final data = await s.keep(file, found);
    // Together, so no save in between puts this library over that one.
    final pointed = s.switchTo(chosen, file);
    _take(data, file, chosen: chosen);
    _firstRun = false;
    onSettings?.call(_settings);
    notifyListeners();
    unawaited(refreshLaunchAtLogin());
    try {
      await pointed;
    } on FolderNotRemembered catch (e) {
      _sayNotRemembered(e);
    }
    return true;
  }

  void _sayNotRemembered(FolderNotRemembered e) {
    debugPrint('$e');
    _notice =
        'This library is open, but its folder could not be remembered. '
        'Repo Updater tries again with your next change. Until that works, '
        'it opens the old library when it starts.';
    notifyListeners();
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

  /// Adds every repository link in [text], as [splitLinks] finds them. Each is checked against its host first: a repo the
  /// host says does not exist is not added; one that cannot be reached right
  /// now (offline, rate limited) is added and checked again later. A user,
  /// organization or group link goes into its own folder, not [folderId].
  /// [onProgress] hears how far through the links it is, and [stop] ends the
  /// run early: what is in stays in. [limits] carries the servers whose limit is
  /// used up from one call to the next.
  Future<AddReport> addLinks(
    String text, {
    String? folderId,
    void Function(int done, int total)? onProgress,
    bool Function()? stop,
    Map<String, HostError>? limits,
  }) async {
    // Once a server's limit is used up it isn't asked about the rest: they go
    // in as they are, and are checked when it answers again.
    final spent = limits ?? {};
    final checker = checkerFor(_settings);
    final added = <String>[];
    final duplicates = <String>[];
    final invalid = <String>[];
    final failed = <String, String>{};
    final untried = <String>[];
    var joined = 0;
    final seen = <String>{};

    final tokens = splitLinks(text);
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
          final project = Project(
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
          );
          final server = ref.server ?? ref.host.name;
          if (spent[server] case final limit?) {
            return checker.judge(project, FetchFailed(limit));
          }
          final r = await checker.check(project);
          if (r.error case final e? when e.kind == HostErrorKind.rateLimited) {
            spent[server] = e;
          }
          return r;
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
            failed[token] = ref.host == Host.forgejo && !r.error!.temporary
                ? 'No public Forgejo or Gitea repository was found there.'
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
          from: folderId,
          onProgress: onProgress,
          stop: stop,
        );
        added.addAll(report.added);
        duplicates.addAll(report.duplicates);
        invalid.addAll(report.invalid);
        failed.addAll(report.failed);
        joined += report.joined;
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
      joined: joined,
      untried: untried,
    );
  }

  static String _sentence(String s) =>
      '${s[0].toUpperCase()}${s.substring(1)}${s.endsWith('.') ? '' : '.'}';

  /// An imported folder that does not know its group: it is from before links
  /// were kept.
  bool isUnlinked(Folder f) =>
      f.source != FolderSource.local && f.linkedRef == null;

  /// The folder a pasted [group] belongs to: the one linked to it. Without
  /// one, a folder [isUnlinked] from the same [source] that has the group's
  /// [name], or that the link was added [from] and holds one of its [repos].
  Folder? _folderOf(
    GroupRef group, {
    required FolderSource source,
    required String name,
    required List<String> repos,
    String? from,
  }) {
    bool holdsOne(Folder f) => repos
        .map(parseRepoRef)
        .nonNulls
        .any((r) => byId(r.id)?.folderIds.contains(f.id) ?? false);
    return _folders
            .where((f) => parseGroupRef(f.linkedRef ?? '') == group)
            .firstOrNull ??
        _folders
            .where(
              (f) =>
                  isUnlinked(f) &&
                  f.source == source &&
                  (f.name.toLowerCase() == name.toLowerCase() ||
                      f.id == from && holdsOne(f)),
            )
            .firstOrNull;
  }

  /// Adds a group's repositories to its folder, creating the folder the first
  /// time. Repositories already in the library join it. [from] is the folder
  /// open while its link was added.
  Future<AddReport> _addGroup(
    String token,
    GroupRef group,
    UpdateChecker checker, {
    String? intoFolder,
    String? from,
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
    if (listing.cutShort) {
      _notice =
          '$name is too large to import whole: only its first '
          '${listing.links.length} repositories were read. Add any others by '
          'their own links.';
    }
    final folderId =
        intoFolder ??
        _folderOf(
          group,
          source: source,
          name: name,
          repos: listing.links,
          from: from,
        )?.id ??
        await createFolder(name, source: source);
    final folder = folderById(folderId);
    if (folder != null && folder.linkedRef == null) {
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
    final joined = _join(
      report.duplicates.where((l) => !takenOut(parseRepoRef(l))),
      folderId,
    );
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

  /// Puts the library's projects behind [links] into [folderId] as well.
  /// Returns how many were not in it.
  int _join(Iterable<String> links, String folderId) {
    var joined = 0;
    for (final link in links) {
      final ref = parseRepoRef(link);
      final p = ref == null ? null : byId(ref.id);
      if (p == null || p.folderIds.contains(folderId)) continue;
      _markRemoved(p.id, folderId, on: false);
      _edit(
        p.id,
        (now) => now.copyWith(folderIds: [...now.folderIds, folderId]),
      );
      joined++;
    }
    return joined;
  }

  /// Adds repository links to folders, by folder name. One that exists is
  /// used, and a new one that nothing went into is not kept. A link under two
  /// names is added once and goes into both, and one under '' into no folder.
  /// [onProgress] hears how many links
  /// it is through, and [stop] ends the run early: what is in stays in.
  Future<AddReport> addToFolders(
    Map<String, List<String>> picks, {
    void Function(int done)? onProgress,
    bool Function()? stop,
  }) async {
    final added = <String>[];
    final duplicates = <String>[];
    final invalid = <String>[];
    final failed = <String, String>{};
    final untried = <String>[];
    var joined = 0;
    final limits = <String, HostError>{};
    // Each repo once: the rest only join a folder.
    final seen = <String>{};
    String key(String link) => parseRepoRef(link)?.id ?? link;
    for (final MapEntry(key: name, value: links) in picks.entries) {
      final before = seen.length;
      final again = links.where((l) => seen.contains(key(l))).toList();
      final fresh = links.where((l) => seen.add(key(l))).toList();
      final wanted = name.trim().toLowerCase();
      final old = _folders
          .where((f) => f.name.toLowerCase() == wanted)
          .firstOrNull;
      final id = wanted.isEmpty ? null : old?.id ?? await createFolder(name);
      final report = await addLinks(
        fresh.join('\n'),
        folderId: id,
        onProgress: (done, _) => onProgress?.call(before + done),
        stop: stop,
        limits: limits,
      );
      added.addAll(report.added);
      duplicates.addAll(report.duplicates);
      invalid.addAll(report.invalid);
      failed.addAll(report.failed);
      untried.addAll(report.untried);
      if (id == null) continue;
      joined += _join([...report.duplicates, ...again], id);
      if (old == null && inFolder(id).isEmpty) await deleteFolder(id);
    }
    await _changed();
    return AddReport(
      added: added,
      duplicates: duplicates,
      invalid: invalid,
      failed: failed,
      joined: joined,
      untried: untried,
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
          'here once to connect it.';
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
          : '${plural(count, 'repo')} added';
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
      final checker = checkerFor(_settings);
      final results = await checker.checkAll(
        snapshot,
        onProgress: (position) {
          _progress = (position, snapshot.length);
          notifyListeners();
        },
        // Shown as it comes, and kept, so quitting midway loses little.
        onResult: (r) {
          _apply(checker, snapshot[answered], r);
          notifyListeners();
          if (++answered % 20 == 0) unawaited(_save());
        },
        // The app has opened since, and asks for itself.
        stop: () => _keepsQuiet,
      );
      _noteDown(results);
      _noAnswerAt = gotNoAnswer(results) ? clock() : null;
      if (!noAnswer) {
        _settings = _settings.copyWith(lastCheck: clock());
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

  String _stopped(Object e) {
    debugPrint('$e');
    return 'The check stopped unexpectedly. Check again in a moment.';
  }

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
      await _syncApps(mine);
      final asked = [for (final id in mine) ?byId(id)];
      var answered = 0;
      final checker = checkerFor(_settings);
      await checker.checkAll(
        asked,
        // Kept as it comes, so quitting midway loses little.
        onResult: (r) {
          _apply(checker, asked[answered], r);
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

  /// An error nothing else caught: said once, instead of vanishing. The
  /// caller logs it.
  void report() {
    _notice =
        'Something went wrong. If the app misbehaves, quit it and open it '
        'again.';
    notifyListeners();
  }

  /// "I know about this release": it stops counting as an update.
  Future<void> markSeen(String id) async {
    final p = byId(id);
    final tag = p?.latestRelease?.tag;
    if (p == null || tag == null) return;
    _edit(
      p.id,
      (now) => now.copyWith(seenVersion: tag, state: ProjectState.upToDate),
    );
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
    // One that failed or was paused on an older release makes way for the
    // new one.
    final free =
        job == null ||
        ((job.status == DownloadStatus.failed ||
                job.status == DownloadStatus.paused) &&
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
    _start(p.id, release, asset, os: os);
  }

  /// Once the main file is in, the other platforms' files follow one by one.
  void _chainExtras(String id) {
    final p = byId(id);
    if (p != null && !_primaryMissing(p)) _nextExtra(p);
  }

  /// `<root>/<project-name>`, see [_folderName].
  String defaultFolderFor(Project p) {
    final root = _downloadRoot;
    final group = _settings.groupByFolder
        ? p.folderIds.map(folderById).nonNulls.firstOrNull
        : null;
    return path.join(
      group == null ? root : path.join(root, safeName(group.name)),
      _folderName(p),
    );
  }

  /// The first repo in the library keeps a shared name; later ones add their
  /// owner, so their files can't overwrite it.
  String _folderName(Project p) {
    final name = p.name.toLowerCase();
    final first = _projects.firstWhere(
      (x) => x.name.toLowerCase() == name,
      orElse: () => p,
    );
    return safeName(
      first.id == p.id && !p.namedByOwner ? p.name : '${p.owner}-${p.name}',
    );
  }

  /// Takes projects out with [drop]. The next one of the same name would get
  /// the plain folder name of the one that left, and look for its files there,
  /// so one that has files or an [ownApp] keeps the name it had.
  void _keepingFolderNames(void Function() drop) {
    final before = {
      for (final p in _projects)
        if (p.downloadFolder.isEmpty && (hasFiles(p) || ownApp(p) != null))
          p.id: _folderName(p),
    };
    drop();
    for (final MapEntry(key: id, value: name) in before.entries) {
      final p = byId(id);
      if (p != null && _folderName(p) != name) {
        _edit(id, (now) => now.copyWith(namedByOwner: true));
      }
    }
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

  /// Moves [id]'s [ownApp], and its backups, into [folderFor] and points its
  /// shortcuts there. False when something is already in the way, which is
  /// never overwritten. A rename only, so an app that is running and holds
  /// its files throws and stays whole.
  Future<bool> _moveApp(String id) async {
    final p = byId(id);
    if (p == null || !_appNeedsMove(p)) return true;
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
    // The folder has moved: track it there before anything else can fail.
    _edit(id, (now) {
      final a = now.app;
      if (a?.folder != app) return now;
      final exe = a!.executable;
      return now.copyWith(
        app: a.copyWith(
          folder: appTo,
          executable: exe != null && path.isWithin(app, exe)
              ? path.join(appTo, path.relative(exe, from: app))
              : exe,
        ),
      );
    });
    await removeIfEmpty(from);
    final moved = byId(id)?.app;
    final exe = moved?.executable;
    if (moved == null || exe == null) return true;
    try {
      final shortcuts = await installs.repointShortcuts(
        moved.shortcuts,
        p.name,
        exe,
      );
      _edit(
        id,
        (now) => identical(now.app, moved)
            ? now.copyWith(app: moved.copyWith(shortcuts: shortcuts))
            : now,
      );
    } on Object {
      // A shortcut still points at the old place; the app itself is fine.
    }
    return true;
  }

  /// Has saved files outside [folderFor].
  bool _needsMove(Project p) {
    final folder = folderFor(p);
    return _filesOf(p).any((f) => !path.equals(path.dirname(f), folder));
  }

  /// Moves each [misplaced] project's files and [ownApp] into [folderFor],
  /// then removes library folders left empty. Returns how many projects kept
  /// something where it was because a program held it ([held]), and how many
  /// apps stayed because something was already in their place ([blocked]).
  Future<({int held, int blocked})> moveDownloads() async {
    var held = 0;
    var blocked = 0;
    final moving = misplaced;
    final groups = {
      for (final f in _folders) path.join(_downloadRoot, safeName(f.name)),
      // One since renamed or deleted, by what it still holds.
      for (final p in moving)
        for (final held in [..._filesOf(p), ?ownApp(p)])
          path.dirname(path.dirname(held)),
    }.where((dir) => path.isWithin(_downloadRoot, dir)).toList();
    try {
      for (final id in [for (final p in moving) p.id]) {
        var failed = !await _moveFiles(id);
        final now = byId(id);
        if (now != null && _appNeedsMove(now)) {
          try {
            // Only Windows refuses to rename a running app's folder.
            if (await _mayBeRunning(ownApp(now)!)) {
              failed = true;
            } else if (!await _moveApp(id)) {
              blocked++;
            }
          } on FileSystemException {
            failed = true;
          }
        }
        if (failed) held++;
      }
      for (final dir in groups) {
        await removeIfEmpty(dir);
      }
    } finally {
      await _changed();
    }
    return (held: held, blocked: blocked);
  }

  /// Whether a program runs from [folder], or that can't be told: either way
  /// its files are left alone.
  Future<bool> _mayBeRunning(String folder) async {
    try {
      return await installs.isRunningFrom(folder) ?? true;
    } on ProcessException {
      return true;
    } on InstallFailure {
      return true;
    }
  }

  /// Moves [id]'s saved files into [folderFor]. False if one was held.
  Future<bool> _moveFiles(String id) async {
    final p = byId(id);
    if (p == null || !_needsMove(p)) return true;
    final to = folderFor(p);
    final files = _filesOf(p);
    try {
      for (final f in files) {
        _pointTo(id, from: f, to: await moveInto(f, to));
      }
      for (final dir in {...files.map(path.dirname)}) {
        await removeIfEmpty(dir);
      }
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Follows one of [id]'s files to its new place. Right after each move, so a
  /// download that ends meanwhile finds the file it takes over from.
  void _pointTo(String id, {required String from, required String to}) {
    String follow(String file) => file == from ? to : file;
    _edit(
      id,
      (now) => now.copyWith(
        downloadedFile: now.downloadedFile == from ? to : null,
        checkedFile: now.checkedFile == from ? to : null,
        extraFiles: {
          for (final MapEntry(:key, :value) in now.extraFiles.entries)
            key: ExtraFile(follow(value.file), value.tag),
        },
        oldFiles: [
          for (final f in now.oldFiles)
            OldFile(follow(f.file), f.tag, os: f.os),
        ],
      ),
    );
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
    _start(p.id, release, asset);
  }

  /// Fetches [asset] into [id]'s folder, in place of the file it has for
  /// [os]: the main platform when null. By id, because a screen may have
  /// waited on a question since it read the project.
  void _start(String id, Release release, Asset asset, {String? os}) {
    final p = byId(id);
    if (p == null) return;
    // A failed install was about the main file, which this one replaces.
    if (os == null && installFailed(p.id) != null) installs.dismiss(p.id);
    downloads.start(
      projectId: p.id,
      tag: release.tag,
      asset: asset,
      file: path.join(folderFor(p), safeName(asset.fileName)),
      previousFile: os == null ? p.downloadedFile : p.extraFiles[os]?.file,
      platform: os,
      publishedAt: release.publishedAt,
    );
  }

  /// Update on a linked app: [installReady] fires once the file is in.
  void downloadThenInstall(Project p, Release release, Asset asset) {
    download(p, release, asset);
    if (byId(p.id) != null) _installAfter.add(p.id);
  }

  /// Projects that need the user now: their install dialog, or a file choice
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
  /// what needs no window. Android says per update whether it needs one.
  bool canAutoInstall(Project p) {
    if (!installsHere(p)) return false;
    final app = p.app;
    return app == null ||
        app.kind == AppKind.portable ||
        app.type == InstallerType.apk ||
        (app.type?.silent ?? false);
  }

  /// The release's files for the main platform, ignoring a saved pattern.
  AssetPick choicesFor(Project p) =>
      pickAsset(p.latestRelease?.assets ?? const [], targetFor(_primaryOs(p)));

  /// No file can be picked alone: several fit, or a saved choice stopped
  /// matching because the release's builds changed.
  bool needsFileChoice(Project p) =>
      pickFor(p).asset == null && choicesFor(p).candidates.isNotEmpty;

  /// Saves the file picked by hand for later releases, then fetches it.
  /// [thenInstall] is what the button said; null for a question the app asked.
  Future<void> rememberFile(
    Project p,
    Release release,
    Asset asset, {
    bool? thenInstall,
  }) async {
    _asked.remove(p.id);
    final install = thenInstall ?? _installAfter.contains(p.id);
    final pattern = filePattern(asset.fileName, release.tag);
    // Saved, another OS's file would match none of the main OS's.
    final fits = pickAsset(
      release.assets,
      targetFor(_primaryOs(p)),
      pattern: pattern,
    ).candidates.contains(asset);
    if (fits) await _update(p.id, (x) => x.copyWith(assetPattern: pattern));
    final fresh = byId(p.id);
    if (fresh == null) return;
    (install ? downloadThenInstall : download)(fresh, release, asset);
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
    for (final id in [for (final p in _projects) p.id]) {
      // A pause holds automatic downloads and installs too, not just checks,
      // also when it starts during the pass.
      if (paused) return;
      final p = byId(id);
      if (p == null || !p.autoDownload) continue;
      final release = p.latestRelease;
      final wanted =
          release != null &&
          p.state == ProjectState.updateAvailable &&
          p.isNewer(release.tag, p.downloadedTag) &&
          !_turnedDown(p, release.tag);
      if (!wanted) {
        if (p.autoInstall && readyToInstall(p)) await _autoInstall(id);
        if (background) continue;
        // A file that failed waits for Retry instead of being asked for
        // again after every check.
        if (!paused && downloads.of(id) == null) _chainExtras(id);
      } else if (pickFor(p).asset == null && !needsFileChoice(p)) {
        // Offered only so it could be fetched, and it can't be: not news.
        if (p.app == null && !p.isNewer(release.tag, p.seenVersion)) {
          _edit(id, (now) => now.copyWith(state: ProjectState.upToDate));
        }
      } else if (background) {
        // No one is there to ask, and Android ends the task within minutes:
        // only an update that then installs on its own is fetched. The rest
        // wait for the app to open.
        if (!needsFileChoice(p) && await _updatesUnseen(p)) _fetch(p);
      } else if (needsFileChoice(p)) {
        _ask(id);
      } else {
        _fetch(p);
      }
    }
  }

  /// Whether Android would take [p]'s next update without asking, going by
  /// the app installed last. False before any install through this app.
  Future<bool> _updatesUnseen(Project p) async {
    final package = p.app?.systemName;
    return package != null &&
        p.app?.type == InstallerType.apk &&
        p.autoInstall &&
        _settings.autoInstalls(AutoMethod.apk) &&
        await installs.updatesSilently(package: package);
  }

  /// Whether [p]'s file may install with no one watching.
  bool _mayAutoInstall(Project p) =>
      !paused &&
      // The app has opened since, and does this itself.
      !_keepsQuiet &&
      _settings.autoInstall &&
      p.autoInstall &&
      canAutoInstall(p) &&
      canInstall(p) &&
      !_turnedDown(p, p.downloadedTag) &&
      installFailed(p.id) == null;

  /// The user went back from a newer version, so [tag], that one or one from
  /// before it, is only fetched and installed when they say so. A later
  /// release is news.
  bool _turnedDown(Project p, String? tag) {
    final left = p.app?.kept?.version;
    return left != null &&
        (tag == left ||
            p.isNewer(left, p.installedVersion) && !p.isNewer(tag, left));
  }

  /// Installs [id] with no one watching. Anything that needs a person leaves
  /// it Ready to install, and the next check tries again.
  Future<void> _autoInstall(String id) async {
    final p = byId(id);
    if (p == null || !_mayAutoInstall(p)) return;
    final Inspection inspection;
    try {
      inspection = await installs.inspect(p.downloadedFile!);
      // Switched off in Settings: waits for Install, with no dialog either. A
      // bare .exe tells nothing about itself, so the installed app's kind
      // decides.
      final method = AutoMethod.of(
        inspection.kind ?? p.app?.kind,
        inspection.type,
      );
      if (!_settings.autoInstalls(method)) return;
      if (await checksumOf(p) == Checksum.differs) return;
      // Android would ask: nothing opens on its own, so it waits for Install.
      if (inspection.type == InstallerType.apk &&
          !await installs.updatesSilently(file: p.downloadedFile)) {
        return;
      }
    } on InstallFailure {
      return;
    }
    final app = p.app;
    final folder = app?.folder;
    if (folder != null && folder.isNotEmpty && await _mayBeRunning(folder)) {
      return;
    }
    // Looking took a while: what it found must still be about this file and
    // this app, and still wanted.
    final now = byId(id);
    if (now == null ||
        now.downloadedFile != p.downloadedFile ||
        // A newer download can take the same path.
        now.downloadedTag != p.downloadedTag ||
        now.downloadedSha256 != p.downloadedSha256 ||
        !identical(now.app, app) ||
        !_mayAutoInstall(now)) {
      return;
    }
    if (inspection.type == InstallerType.apk) {
      return install(
        now,
        kind: AppKind.installer,
        type: InstallerType.apk,
        watched: false,
      );
    }
    if (app == null) return _firstAutoInstall(now, inspection);
    final executable = programOf(app);
    final names = inspection.executables;
    final renamed = renamedAppImage(names, executable);
    final sameBuild =
        (inspection.kind == null || inspection.kind == app.kind) &&
        (names.isEmpty || names.contains(executable) || renamed);
    if (!sameBuild) return _ask(id);
    if (app.kind == AppKind.installer && !inspection.canRunSilently) return;
    install(
      now,
      kind: app.kind,
      type: inspection.type,
      executable: renamed ? names.single : executable,
      desktop: app.desktop,
      silent: app.kind == AppKind.installer,
      watched: false,
      keepShortcuts: true,
    );
  }

  /// Installs with no dialog when the file answers every question: a silent
  /// installer, or a portable app with at most one program in it. Otherwise
  /// the dialog opens, and its answers are kept for later runs.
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
      executable: names.singleOrNull,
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

  Future<void> _installed(InstallRequest r, InstalledApp app) async {
    // Removed meanwhile: nothing here is about it any more.
    if (byId(r.projectId) == null) return;
    // An installer's file stays for a repair or reinstall. An APK has no such
    // use once Android has taken it.
    // It would also be gone from the releases a project keeps.
    final delete =
        _settings.deleteAfterInstall &&
        oldReleasesFor(byId(r.projectId)!) == OldReleases.delete &&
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
        forgetDownload: delete && p.downloadedFile == r.file,
      );
      // An installer that needed a window can't repeat on its own.
      return canAutoInstall(next) ? next : next.copyWith(autoInstall: false);
    });
  }

  /// Puts back every unpacked app whose swap was cut short, as by a crash. For
  /// the start.
  Future<void> mendApps() async {
    for (final p in _projects.toList()) {
      final app = p.app;
      if (app?.folder != null) await installs.present(p.id, p.name, app!);
    }
  }

  /// Whether installing [p]'s file puts back the copy kept of that version.
  Future<bool> putsBack(Project p) async =>
      await installs.keptFor(
        p.downloadedTag ?? '',
        installFolderFor(p),
        p.app,
      ) !=
      null;

  /// The version [restore] can put back for [p], or null.
  Future<KeptVersion?> backupOf(Project p) async => switch (p.app) {
    null => null,
    final app => await installs.backupOf(app),
  };

  /// Puts [to] back, which [backupOf] found; [released] is when it came out,
  /// where known. Returns what to say besides that it worked. What goes wrong
  /// is an [InstallFailure].
  Future<String?> restore(
    String id,
    KeptVersion to, {
    DateTime? released,
  }) async {
    final p = byId(id);
    final app = p?.app;
    if (p == null || app == null) return null;
    final done = await installs.restore(
      projectId: p.id,
      projectName: p.name,
      app: app,
      to: to,
      record: (restored) {
        _missing.remove(p.id);
        _retract(p.id);
        return _update(p.id, (now) {
          final next = now.copyWith(
            app: restored,
            // With no date, no later release would count as newer. All that is
            // sure then is that it came before the version left.
            releaseDates: {
              to.version:
                  released ??
                  (now.dateOf(app.version) ?? clock()).subtract(
                    const Duration(seconds: 1),
                  ),
              ...now.releaseDates,
            },
            // The user has just turned that one down: it is offered, not
            // announced.
            notifiedTag: now.latestRelease?.tag == app.version
                ? app.version
                : null,
          );
          return next.copyWith(state: _stateAfterRestore(next));
        });
      },
    );
    return done.warning;
  }

  /// What a check would say now that the installed version changed. States
  /// that aren't about versions stay.
  ProjectState _stateAfterRestore(Project p) {
    final latest = p.latestRelease;
    if (latest == null ||
        !const {
          ProjectState.updateAvailable,
          ProjectState.maturing,
          ProjectState.archived,
          ProjectState.upToDate,
          ProjectState.installed,
        }.contains(p.state)) {
      return p.state;
    }
    if (p.isNewer(latest.tag, p.installedVersion)) {
      final left = maturesIn(latest, now: clock(), window: _settings.window);
      return left > Duration.zero
          ? ProjectState.maturing
          : ProjectState.updateAvailable;
    }
    return p.isArchived ? ProjectState.archived : ProjectState.installed;
  }

  /// The answer to which program [id] is: links [chosen], one of its app's
  /// candidates, or nothing when null. Either way the question is settled, and
  /// after nothing the candidates stay, to pick one after all.
  Future<void> linkProgram(String id, InstalledProgram? chosen) => _update(id, (
    now,
  ) {
    final app = now.app;
    if (app == null || (chosen != null && !app.candidates.contains(chosen))) {
      return now;
    }
    return now.copyWith(
      app: chosen == null
          ? app.copyWith(unlinked: true)
          : app.copyWith(
              systemName: chosen.name,
              systemVersion: chosen.version,
              folder: chosen.folder,
              executable: chosen.executable,
              candidates: const [],
              unlinked: false,
            ),
    );
  });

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
      final missing = [
        for (final f in _filesOf(p))
          if (!await File(f).exists()) f,
      ];
      if (missing.isEmpty) continue;
      // Looked at once more with nothing in between: a download may have put
      // a new file in the same place since.
      bool gone(String? f) => missing.contains(f) && !File(f!).existsSync();
      final main = gone(byId(p.id)?.downloadedFile);
      _edit(
        p.id,
        (now) => now.copyWith(
          forgetDownload: main,
          extraFiles: {
            for (final MapEntry(:key, :value) in now.extraFiles.entries)
              if (!gone(value.file)) key: value,
          },
          oldFiles: [
            for (final f in now.oldFiles)
              // One on a drive that isn't there now comes back with it.
              if (!gone(f.file) ||
                  !Directory(path.rootPrefix(f.file)).existsSync())
                f,
          ],
        ),
      );
      if (main && installFailed(p.id) != null) installs.dismiss(p.id);
    }
  }

  /// Brings saved files and linked apps up to date with the system, before a
  /// check compares them with the host.
  /// Only [checked] projects' apps are looked up, so a check of an unlinked
  /// project never waits for the system's program list.
  Future<void> _syncApps([List<String>? checked]) async {
    await _syncFiles();
    final apps = {
      for (final p in checked == null ? _projects : _known(checked))
        p.id: ?p.app,
    };
    final programs =
        apps.values.any((a) => a.systemName != null || a.candidates.isNotEmpty)
        ? await installs.listPrograms()
        : const <InstalledProgram>[];
    for (final MapEntry(key: id, value: app) in apps.entries) {
      final name = app.systemName;
      final folder = app.folder;
      // An empty list means this OS can't say, not that everything left.
      if (name != null && programs.isEmpty) continue;
      final program = entryOf(app, programs);
      final missing = name != null
          ? program == null
          : folder != null &&
                !await installs.present(id, byId(id)?.name ?? '', app);
      // Installed or moved meanwhile: the answers are about the app before.
      if (!identical(byId(id)?.app, app)) continue;
      missing ? _missing.add(id) : _missing.remove(id);
      if (program != null) _reconcile(id, app, program);
      if (programs.isNotEmpty) _dropGoneCandidates(id, app, programs);
    }
  }

  /// There is nothing to ask about a program that is no longer installed.
  void _dropGoneCandidates(
    String id,
    InstalledApp app,
    List<InstalledProgram> programs,
  ) {
    if (app.candidates.every((c) => stillListed(c, programs))) return;
    _edit(
      id,
      (now) => now.copyWith(
        app: now.app?.copyWith(
          candidates: [
            for (final c in now.app!.candidates)
              if (stillListed(c, programs)) c,
          ],
        ),
      ),
    );
  }

  /// Takes over what the system says about [id]'s [app], if it is news.
  void _reconcile(String id, InstalledApp app, InstalledProgram program) {
    final found = reconcile(app, program);
    final updated = found.version != app.version;
    if (!updated &&
        found.systemName == app.systemName &&
        found.systemVersion == app.systemVersion) {
      return;
    }
    // Updated outside this app: what it has now came out by today.
    // A release published between that update and today is
    // never offered; the system's version string says nothing about time.
    _edit(
      id,
      (now) => now.copyWith(
        app: found,
        releaseDates: updated
            ? {found.version: clock(), ...now.releaseDates}
            : null,
      ),
    );
  }

  /// Having the latest release counts as being told about it. Another
  /// platform's file is only recorded.
  void _downloaded(Download d) {
    final os = d.platform;
    if (os == null) return _downloadedMain(d);
    var outdated = const <OldFile>[];
    unawaited(
      _update(d.projectId, (p) {
        final (old, out) = _oldAfter(p, d);
        outdated = out;
        return p.copyWith(
          extraFiles: {...p.extraFiles, os: ExtraFile(d.savedFile, d.tag)},
          oldFiles: old,
          releaseDates: _datedBy(p, d),
        );
      }).then((_) async {
        await _deleteOld(outdated);
        _chainExtras(d.projectId);
      }),
    );
  }

  /// What happens to [p]'s older releases. Android keeps none: its files are
  /// where the user can't get to them.
  OldReleases oldReleasesFor(Project p) =>
      isAndroid ? OldReleases.delete : p.oldReleases ?? _settings.oldReleases;

  /// Null goes back to the global setting. Files already kept stay until
  /// Clean up, or for good when the choice still covers them.
  Future<void> setOldReleases(String id, OldReleases? choice) => _update(
    id,
    (p) =>
        p.copyWith(oldReleases: choice, useDefaultOldReleases: choice == null),
  );

  /// The old files [p]'s choice keeps. The rest are ones it no longer covers.
  List<OldFile> _keptOld(Project? p) {
    if (p == null) return const [];
    switch (oldReleasesFor(p)) {
      case OldReleases.delete:
        return const [];
      case OldReleases.keepAll:
        return p.oldFiles;
      case OldReleases.keepLast:
        final seen = <String?>{};
        return [
          for (final f in p.oldFiles)
            if (seen.add(f.os)) f,
        ];
    }
  }

  /// Only a file the open library has for this very slot may go, as another
  /// library's choice isn't known. The same release fetched again takes the
  /// place of its own file whatever the choice.
  bool _keepsPrevious(Download d) {
    final p = byId(d.projectId);
    final last = p == null ? null : _fileFor(p, d.platform);
    final previous = d.previousFile;
    if (last == null || previous == null || !path.equals(last.file, previous)) {
      return true;
    }
    return oldReleasesFor(p!) != OldReleases.delete && last.tag != d.tag;
  }

  /// The file [p] has for [os]: the main one when null.
  ExtraFile? _fileFor(Project p, String? os) => switch (p) {
    _ when os != null => p.extraFiles[os],
    Project(:final downloadedFile?, :final downloadedTag?) => ExtraFile(
      downloadedFile,
      downloadedTag,
    ),
    _ => null,
  };

  /// [p]'s old files once [d] is in, the one it took over from first when that
  /// is still there, and those that pushes out.
  (List<OldFile>, List<OldFile>) _oldAfter(Project p, Download d) {
    bool isNew(String file) => path.equals(file, d.savedFile);
    final last = _fileFor(p, d.platform);
    final all = [
      if (last != null && !isNew(last.file) && File(last.file).existsSync())
        OldFile(last.file, last.tag, os: d.platform),
      for (final f in p.oldFiles)
        if (!isNew(f.file)) f,
    ];
    // What an earlier choice left behind waits for Clean up.
    final still = _keptOld(p.copyWith(oldFiles: all));
    final out = [
      for (final f in _keptOld(p))
        if (all.contains(f) && !still.contains(f)) f,
    ];
    return ([...all.where((f) => !out.contains(f))], out);
  }

  /// Deletes [files] no project has any more. One a program holds open stays
  /// for Clean up.
  Future<void> _deleteOld(List<OldFile> files) {
    final tracked = _trackedFiles;
    return deleteDownloads([
      for (final f in files)
        if (!tracked.any((t) => path.equals(t, f.file))) f.file,
    ]);
  }

  /// [p]'s release dates with [d]'s, so an old release from the full list
  /// still has a known place in time.
  Map<String, DateTime> _datedBy(Project p, Download d) => {
    ...p.releaseDates,
    d.tag: ?d.publishedAt,
  };

  /// Downloads that are in but not yet taken into the library, or handed to
  /// auto-install.
  int _takingIn = 0;

  /// For the background check, which ends with its task: waits until what it
  /// started has downloaded and installed, for at most [limit]. A download
  /// still running then is dropped, and starts over when the app opens or at
  /// the next check.
  // ponytail: starts over, so a file too big for one task never arrives in
  // the background. Resume the partial file if that turns out to matter.
  Future<void> settle(Duration limit) async {
    final watch = Stopwatch()..start();
    while ((working || _takingIn > 0) &&
        watch.elapsed < limit &&
        !_keepsQuiet) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    await downloads.stopForQuit();
    await flush();
  }

  void _downloadedMain(Download d) {
    var outdated = const <OldFile>[];
    _takingIn++;
    unawaited(
      _update(d.projectId, (p) {
            final (old, out) = _oldAfter(p, d);
            outdated = out;
            final latest = p.latestRelease?.tag == d.tag;
            return p.copyWith(
              downloadedFile: d.savedFile,
              downloadedTag: d.tag,
              oldFiles: old,
              releaseDates: _datedBy(p, d),
              // Empty, not null: null would keep the previous file's hash.
              downloadedSha256: d.asset.sha256 ?? '',
              seenVersion: latest ? d.tag : null,
              notifiedTag: latest ? d.tag : null,
              state:
                  latest &&
                      p.app == null &&
                      p.state == ProjectState.updateAvailable
                  ? ProjectState.upToDate
                  : null,
            );
          })
          .then((_) async {
            await _deleteOld(outdated);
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
              await _autoInstall(d.projectId);
            }
            if (!background) _chainExtras(d.projectId);
          })
          .whenComplete(() => _takingIn--),
    );
  }

  /// With [deleteDropped], the files no longer tracked go to the bin; returns
  /// those that couldn't.
  Future<List<String>> setPlatforms(
    List<String> platforms, {
    bool deleteDropped = false,
  }) async {
    final dropped = deleteDropped ? droppedByDefault(platforms) : <String>[];
    final from = {for (final p in _projects) p.id: _primaryOs(p)};
    _applySettings(_settings.copyWith(platforms: platforms));
    for (final MapEntry(key: id, value: os) in from.entries) {
      _edit(id, (p) => p.platforms == null ? _regrouped(p, os) : p);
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
    var rest = p.copyWith(
      forgetDownload: true,
      extraFiles: files,
      oldFiles: [
        for (final f in p.oldFiles)
          OldFile(
            f.file,
            f.tag,
            os: (f.os ?? from) == to ? null : f.os ?? from,
          ),
      ],
    );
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
      _edit(p.id, change);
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

  /// Whether an install of [p] is under way or waits its turn. It can't be
  /// stopped.
  bool isInstalling(Project p) => switch (installs.of(p.id)?.status) {
    InstallStatus.queued ||
    InstallStatus.running ||
    InstallStatus.waiting => true,
    _ => false,
  };

  /// Takes [id] out of the library. With [deleteFiles], its downloads go
  /// too. With [deleteApp], its [ownApp], backups and shortcuts go to the
  /// bin; returns what couldn't, like an app still running. An install that
  /// [isInstalling] goes on after this, so both stay.
  Future<List<String>> remove(
    String id, {
    bool deleteFiles = false,
    bool deleteApp = false,
  }) async {
    final p = byId(id);
    if (p == null) return const [];
    if (isInstalling(p)) deleteFiles = deleteApp = false;
    for (final folderId in p.folderIds) {
      _markRemoved(p.id, folderId, on: true);
    }
    final own = folderFor(p);
    _keepingFolderNames(() => _drop(p.id, keepApp: !deleteApp));
    await _changed();
    final cleared = downloads.clearOrphans(own);
    if (deleteFiles) {
      await cleared;
      // Only the app's own default folder may go, and only once empty. A
      // file another project tracks too stays.
      final tracked = _trackedFiles;
      await deleteDownloads(
        _filesOf(p).where((f) => !tracked.any((t) => path.equals(t, f))),
        emptied: p.downloadFolder.isEmpty
            ? {for (final f in _filesOf(p)) path.dirname(f), own}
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

  /// Deletes the half-finished files of a run that was cut off. For the start,
  /// once the paused downloads are back.
  Future<void> clearOrphans() async {
    // Without the real library, a paused download's would look like no one's.
    if (savingHeld != null) return;
    for (final folder in {
      for (final p in _projects) path.canonicalize(folderFor(p)),
    }) {
      await downloads.clearOrphans(folder);
    }
  }

  /// What [findLeftovers] must never offer: every file in use or kept, what a
  /// download has so far, and each [ownApp] with its backups.
  Set<String> get _kept => {
    for (final f in downloads.partFiles) path.canonicalize(f),
    for (final p in _projects) ...[
      for (final f in [
        ..._currentFiles(p),
        for (final old in _keptOld(p)) old.file,
      ])
        path.canonicalize(f),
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
  /// the user chose for a project is never looked through. Fails without the
  /// real library, as every download would look like no project's.
  Future<List<Leftover>> leftovers() async {
    if (savingHeld != null) throw StateError('The library did not load.');
    return findLeftovers(
      _downloadRoot,
      keep: _kept,
      skip: {
        for (final p in _projects)
          if (p.downloadFolder.isNotEmpty) path.canonicalize(p.downloadFolder),
      },
    );
  }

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

  /// The files of the release [p] has now, every platform's.
  List<String> _currentFiles(Project p) => [
    ?p.downloadedFile,
    for (final e in p.extraFiles.values) e.file,
  ];

  /// [p]'s saved files, its older releases' too.
  List<String> _filesOf(Project p) => [
    ..._currentFiles(p),
    for (final f in p.oldFiles) f.file,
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
    _retract(id);
    _notes.removeWhere((n) => n.projectId == id);
    _announced.remove(id);
    _installAfter.remove(id);
    _errors.remove(id);
    _waiting.remove(id);
    _missing.remove(id);
    _asked.remove(id);
    unawaited(_history.remove(id));
    unawaited(_readmes.remove(id));
    _checkedAt.remove(id);
    _askedAt.remove(id);
  }

  /// Whether a folder, [except] this one, already has [name].
  bool folderNameTaken(String name, {String? except}) {
    final wanted = name.trim().toLowerCase();
    return _folders.any(
      (f) => f.id != except && f.name.toLowerCase() == wanted,
    );
  }

  /// Creates a folder and returns its id. A [name] that is taken, as by
  /// another group the host calls the same, gets a number.
  Future<String> createFolder(
    String name, {
    FolderSource source = FolderSource.local,
  }) async {
    final wanted = name.trim().isEmpty ? 'Folder' : name.trim();
    var free = wanted;
    for (var n = 2; folderNameTaken(free); n++) {
      free = '$wanted $n';
    }
    final slug = wanted
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    // A name with no Latin letters or digits leaves nothing to build from.
    final base = slug.isEmpty ? 'folder' : slug;
    var id = base;
    for (var n = 2; folderById(id) != null; n++) {
      id = '$base-$n';
    }
    _folders.add(Folder(id: id, name: free, source: source));
    await _changed();
    return id;
  }

  /// Gives folder [id] another name, unless that is blank or taken. Its id,
  /// place and projects stay.
  Future<void> renameFolder(String id, String name) async {
    final folder = folderById(id);
    final wanted = name.trim();
    if (folder == null ||
        wanted.isEmpty ||
        wanted == folder.name ||
        folderNameTaken(wanted, except: id)) {
      return;
    }
    _replaceFolder(folder.copyWith(name: wanted));
    await _changed();
  }

  /// Deletes a folder. Its projects stay in the library.
  Future<void> deleteFolder(String id) async {
    _folders.removeWhere((f) => f.id == id);
    for (final p in inFolder(id)) {
      _edit(
        p.id,
        (now) => now.copyWith(folderIds: [...now.folderIds]..remove(id)),
      );
    }
    await _changed();
  }

  /// New settings apply from the next check.
  Future<void> updateSettings(Settings s) async {
    final sourceChanged = s.githubSource != _settings.githubSource;
    // Anything an install switch was holding can go now, not next check.
    final freed =
        (s.autoInstall && !_settings.autoInstall) ||
        _settings.autoInstallOff.any((m) => !s.autoInstallOff.contains(m));
    _applySettings(s);
    await _changed();
    if (sourceChanged) await refreshCliStatus();
    if (freed) unawaited(runAutomatic());
  }

  /// Puts [s] in place. The caller tells the screens and saves.
  void _applySettings(Settings s) {
    // Picks are kept per project, and the platforms change what they are.
    if (!listEquals(s.platforms, _settings.platforms)) _picks = Expando();
    _settings = s;
    if (paused) installs.dropUnattended();
    downloads.maxActive = s.maxDownloads;
    onSettings?.call(s);
  }

  /// Applies a check result made from [checked]. A project removed meanwhile
  /// is ignored. One that changed meanwhile (marked seen, downloaded, a
  /// setting toggled) is judged again as it is now, from the same answer.
  void _apply(UpdateChecker checker, Project checked, CheckResult result) {
    final current = byId(checked.id);
    if (current == null) return;
    unawaited(_history.remove(checked.id));
    unawaited(_readmes.remove(checked.id));
    var r = result;
    if (!identical(current, checked)) {
      final answer = result.answer;
      // Its checks were off, so no host was asked and there is no news.
      if (answer == null) return;
      r = checker.judge(current, answer);
    }
    // [r] was judged from [current], with no wait since.
    _edit(checked.id, (_) => r.project);
    _record(r);
  }

  Future<void> _update(String id, Project Function(Project) change) async {
    if (_indexOf(id) < 0) return;
    _edit(id, change);
    await _changed();
  }

  /// The one way a project in the library changes. [change] gets it as it is
  /// now and must build on that: a project read before an await is out of
  /// date, and writing it back undoes whatever finished meanwhile.
  void _edit(String id, Project Function(Project now) change) {
    final i = _indexOf(id);
    if (i >= 0) _projects[i] = change(_projects[i]);
  }

  void _record(CheckResult r) {
    final id = r.project.id;
    if (byId(id) == null) return;
    final error = r.error;
    error == null ? _errors.remove(id) : _errors[id] = error;
    _askedAt[id] = clock();
    if (error == null) _checkedAt[id] = clock();
    if (r.project.checksEnabled && !(error?.noAnswer ?? false)) {
      _down.remove(hostLabel(r.project));
    }
    final waiting = r.waiting;
    waiting == null ? _waiting.remove(id) : _waiting[id] = waiting;
  }

  Future<void> _changed() async {
    notifyListeners();
    await _save();
  }

  /// Saves the library in the download folder, moving it there when another
  /// folder was picked. False when that did not happen.
  Future<bool> _save() async {
    final s = store;
    if (s == null) return true;
    if (_firstRun || savingHeld != null) return false;
    // Copies: a save is written later, and the lists may change meanwhile.
    final data = LibraryData(
      folders: List.of(_folders),
      projects: List.of(_projects),
      keptApps: Map.of(_keptApps),
      // One of the library before may have gone on after a switch, and paused.
      downloads: [
        for (final d in downloads.paused)
          if (byId(d.projectId) != null) d,
      ],
      settings: _settings,
    );
    final to = _saveTo(s);
    final held = _held;
    var saved = true;
    try {
      saved = s.pointer == null
          ? await s.save(data)
          : await s.saveIn(_settings.downloadFolder, to, data);
    } on FolderNotRemembered catch (e) {
      _sayNotRemembered(e);
    } on Object catch (e) {
      debugPrint('$e');
      final why = e is FileSystemException && isDiskFull(e)
          ? diskFullReason
          : 'Check that the drive is connected and that the folder allows '
                'changes.';
      _notice =
          'Could not save the library in ${to.parent.path}. $why '
          'Repo Updater tries again with your next change.';
      notifyListeners();
      return false;
    }
    // Unless another library was switched to while this was written.
    if (_held == held) _held = null;
    _sayReplaced(s);
    return saved;
  }
}
