import '../models/project.dart';
import 'device.dart';

/// How GitHub requests sign in: anonymously, with the GitHub CLI's token
/// once the anonymous limit is hit, or with that token from the start.
enum GitHubSource { api, cliBackup, cli }

/// The choices for pausing automatic checks.
enum CheckPause {
  off('Off'),
  hour('1 hour'),
  tomorrow('Until tomorrow'),
  always('Until resumed');

  const CheckPause(this.label);
  final String label;
}

/// When a pause picked at [now] ends. Ending now is how a pause is cleared.
DateTime pauseEnd(CheckPause choice, DateTime now) => switch (choice) {
  CheckPause.off => now,
  CheckPause.hour => now.add(const Duration(hours: 1)),
  CheckPause.tomorrow => DateTime(now.year, now.month, now.day + 1),
  CheckPause.always => DateTime(9999),
};

/// Whether [until] is the end of a pause that lasts until resumed.
bool isForever(DateTime until) => until.year == 9999;

/// The kinds of file auto-install can run with no window. Nothing else ever
/// installs unattended, so nothing else gets a switch.
enum AutoMethod {
  portable('Portable apps', 'Zip archives and AppImages, unpacked in place.'),
  inno('Inno Setup installers', 'A common kind of setup .exe.'),
  nsis('NSIS installers', 'Another common kind of setup .exe.'),
  msi('MSI installers', 'Windows .msi packages.'),
  apk(
    'App updates',
    'On Android 12 and later, for apps Repo Updater installed. Android '
        'still asks about any other, and those wait for you.',
  );

  const AutoMethod(this.label, this.note);
  final String label;
  final String note;

  /// Which switch covers a file, or null when none does.
  static AutoMethod? of(AppKind? kind, InstallerType? type) =>
      kind == AppKind.portable
      ? portable
      : switch (type) {
          InstallerType.inno => inno,
          InstallerType.nsis => nsis,
          InstallerType.msi => msi,
          InstallerType.apk => apk,
          _ => null,
        };

  /// The ones that can happen on [os]: the installers are Windows only, and
  /// a macOS app or a package always needs a person.
  static List<AutoMethod> on(String os) => switch (os) {
    Os.windows => const [portable, inno, nsis, msi],
    Os.linux => const [portable],
    Os.android => const [apk],
    _ => const [],
  };
}

/// The order projects are listed in.
enum LibrarySort {
  added('Added order'),
  name('Name'),
  release('Newest release'),
  status('Status');

  const LibrarySort(this.label);
  final String label;
}

/// Which choice produced [until], the stored end of a pause.
CheckPause pauseChoice(DateTime? until, DateTime now) {
  if (until == null || !until.isAfter(now)) return CheckPause.off;
  if (isForever(until)) return CheckPause.always;
  // Until tomorrow ends exactly at midnight; an hour almost never does.
  final midnight = DateTime(until.year, until.month, until.day);
  return until == midnight ? CheckPause.tomorrow : CheckPause.hour;
}

/// Whether a full interval has passed since [last].
bool checkDue(DateTime now, Settings s, DateTime? last) =>
    last == null || now.difference(last) >= s.checkEvery;

/// Global settings, saved with the library.
class Settings {
  const Settings({
    this.maturityHours = 24,
    this.includePrereleases = true,
    this.githubSource = GitHubSource.api,
    this.darkTheme = false,
    this.gridView = false,
    this.sort = LibrarySort.added,
    this.libraryByFolder = false,
    this.panelWidth = 440,
    this.windowBounds,
    this.windowMaximized = false,
    this.downloadFolder = '',
    this.groupByFolder = false,
    this.maxDownloads = 3,
    this.oldReleases = OldReleases.delete,
    this.deleteAfterInstall = false,
    this.desktopShortcut = false,
    this.autoInstall = true,
    this.autoInstallOff = const [],
    this.platforms,
    this.notificationsOn = true,
    this.checkMinutes,
    this.checkOnStart = true,
    this.unmeteredOnly = false,
    this.keepRunning,
    this.launchAtLogin = false,
    this.pausedUntil,
    this.lastCheck,
  });

  final int maturityHours;
  final bool includePrereleases;
  final GitHubSource githubSource;
  final bool darkTheme;

  /// Library and Updates show cards instead of rows.
  final bool gridView;

  /// How the Library orders its projects.
  final LibrarySort sort;

  /// The Library lists its projects under their folders' names.
  final bool libraryByFolder;

  /// Width of the project panel beside the list, as last dragged.
  final double panelWidth;

  /// The desktop window as last closed: left, top, width, height. Null until
  /// then.
  final List<double>? windowBounds;

  /// Whether the window was maximized when last closed. [windowBounds] then
  /// hold where it goes when it no longer is.
  final bool windowMaximized;

  /// Where downloads go. Empty means the platform's default folder.
  final String downloadFolder;

  /// New downloads go in a folder named after the project's library folder.
  final bool groupByFolder;

  /// How many files download at once.
  final int maxDownloads;

  /// What happens to a project's older releases, unless it has its own choice.
  final OldReleases oldReleases;

  /// Removes a portable app's archive once it is unpacked, and an APK once
  /// it is installed.
  final bool deleteAfterInstall;

  /// New portable apps get a Desktop shortcut. The install dialog starts
  /// from this.
  final bool desktopShortcut;

  /// Off holds every project's Auto-install at Ready to install. Each
  /// project keeps its own choice for when it comes back on.
  final bool autoInstall;

  /// Kinds of file that wait for Install even with Auto-install on.
  final List<AutoMethod> autoInstallOff;

  /// Whether a file of kind [method] may install unattended. A file no
  /// switch covers follows [autoInstall] alone.
  bool autoInstalls(AutoMethod? method) =>
      autoInstall && !autoInstallOff.contains(method);

  /// OS ids whose files get downloaded. Null means this device only.
  final List<String>? platforms;

  final bool notificationsOn;

  /// Minutes between automatic checks. Null uses the platform's default.
  final int? checkMinutes;
  final bool checkOnStart;

  /// Automatic checks wait for a network that isn't charged by use.
  final bool unmeteredOnly;

  /// Closing the window leaves the app in the tray. Null until the first-run
  /// question is answered.
  final bool? keepRunning;
  final bool launchAtLogin;

  /// Automatic checks stop until then. See [pauseEnd].
  final DateTime? pausedUntil;

  /// When the last full check finished.
  final DateTime? lastCheck;

  Duration get checkEvery =>
      Duration(minutes: checkMinutes ?? (isAndroid ? 180 : 60));

  Duration get window => Duration(hours: maturityHours);

  Settings copyWith({
    int? maturityHours,
    bool? includePrereleases,
    GitHubSource? githubSource,
    bool? darkTheme,
    bool? gridView,
    LibrarySort? sort,
    bool? libraryByFolder,
    double? panelWidth,
    List<double>? windowBounds,
    bool? windowMaximized,
    String? downloadFolder,
    bool? groupByFolder,
    int? maxDownloads,
    OldReleases? oldReleases,
    bool? deleteAfterInstall,
    bool? desktopShortcut,
    bool? autoInstall,
    List<AutoMethod>? autoInstallOff,
    List<String>? platforms,
    bool? notificationsOn,
    int? checkMinutes,
    bool? checkOnStart,
    bool? unmeteredOnly,
    bool? keepRunning,
    bool? launchAtLogin,
    DateTime? pausedUntil,
    DateTime? lastCheck,
  }) => Settings(
    maturityHours: maturityHours ?? this.maturityHours,
    includePrereleases: includePrereleases ?? this.includePrereleases,
    githubSource: githubSource ?? this.githubSource,
    darkTheme: darkTheme ?? this.darkTheme,
    gridView: gridView ?? this.gridView,
    sort: sort ?? this.sort,
    libraryByFolder: libraryByFolder ?? this.libraryByFolder,
    panelWidth: panelWidth ?? this.panelWidth,
    windowBounds: windowBounds ?? this.windowBounds,
    windowMaximized: windowMaximized ?? this.windowMaximized,
    downloadFolder: downloadFolder ?? this.downloadFolder,
    groupByFolder: groupByFolder ?? this.groupByFolder,
    maxDownloads: maxDownloads ?? this.maxDownloads,
    oldReleases: oldReleases ?? this.oldReleases,
    deleteAfterInstall: deleteAfterInstall ?? this.deleteAfterInstall,
    desktopShortcut: desktopShortcut ?? this.desktopShortcut,
    autoInstall: autoInstall ?? this.autoInstall,
    autoInstallOff: autoInstallOff ?? this.autoInstallOff,
    platforms: platforms ?? this.platforms,
    notificationsOn: notificationsOn ?? this.notificationsOn,
    checkMinutes: checkMinutes ?? this.checkMinutes,
    checkOnStart: checkOnStart ?? this.checkOnStart,
    unmeteredOnly: unmeteredOnly ?? this.unmeteredOnly,
    keepRunning: keepRunning ?? this.keepRunning,
    launchAtLogin: launchAtLogin ?? this.launchAtLogin,
    pausedUntil: pausedUntil ?? this.pausedUntil,
    lastCheck: lastCheck ?? this.lastCheck,
  );

  Map<String, Object?> toJson() => {
    'maturityHours': maturityHours,
    'includePrereleases': includePrereleases,
    'githubSource': githubSource.name,
    'darkTheme': darkTheme,
    'gridView': gridView,
    'sort': sort.name,
    'libraryByFolder': libraryByFolder,
    'panelWidth': panelWidth,
    'windowBounds': windowBounds,
    'windowMaximized': windowMaximized,
    'downloadFolder': downloadFolder,
    'groupByFolder': groupByFolder,
    'maxDownloads': maxDownloads,
    'oldReleases': oldReleases.name,
    'deleteAfterInstall': deleteAfterInstall,
    'desktopShortcut': desktopShortcut,
    'autoInstall': autoInstall,
    'autoInstallOff': [for (final m in autoInstallOff) m.name],
    'platforms': platforms,
    'notificationsOn': notificationsOn,
    'checkMinutes': checkMinutes,
    'checkOnStart': checkOnStart,
    'unmeteredOnly': unmeteredOnly,
    'keepRunning': keepRunning,
    'launchAtLogin': launchAtLogin,
    'pausedUntil': pausedUntil?.toIso8601String(),
    'lastCheck': lastCheck?.toIso8601String(),
  };

  /// A missing value, or one of the wrong type, falls back to the
  /// constructor's default.
  factory Settings.fromJson(Map<String, Object?> j) {
    const d = Settings();
    T? read<T>(String key) {
      final v = j[key];
      return v is T ? v : null;
    }

    T? named<T extends Enum>(List<T> values, String key) =>
        values.asNameMap()[j[key]];
    DateTime? time(String key) => DateTime.tryParse(read<String>(key) ?? '');
    final platforms = read<List<Object?>>('platforms')?.whereType<String>();
    final bounds = read<List<Object?>>('windowBounds')?.whereType<num>();
    return Settings(
      maturityHours: read<int>('maturityHours') ?? d.maturityHours,
      includePrereleases:
          read<bool>('includePrereleases') ?? d.includePrereleases,
      githubSource:
          named(GitHubSource.values, 'githubSource') ?? d.githubSource,
      darkTheme: read<bool>('darkTheme') ?? d.darkTheme,
      gridView: read<bool>('gridView') ?? d.gridView,
      sort: named(LibrarySort.values, 'sort') ?? d.sort,
      libraryByFolder: read<bool>('libraryByFolder') ?? d.libraryByFolder,
      panelWidth: read<num>('panelWidth')?.toDouble() ?? d.panelWidth,
      windowBounds: bounds?.length == 4
          ? [for (final n in bounds!) n.toDouble()]
          : null,
      windowMaximized: read<bool>('windowMaximized') ?? d.windowMaximized,
      downloadFolder: read<String>('downloadFolder') ?? d.downloadFolder,
      groupByFolder: read<bool>('groupByFolder') ?? d.groupByFolder,
      maxDownloads: read<int>('maxDownloads') ?? d.maxDownloads,
      oldReleases: named(OldReleases.values, 'oldReleases') ?? d.oldReleases,
      deleteAfterInstall:
          read<bool>('deleteAfterInstall') ?? d.deleteAfterInstall,
      desktopShortcut: read<bool>('desktopShortcut') ?? d.desktopShortcut,
      autoInstall: read<bool>('autoInstall') ?? d.autoInstall,
      autoInstallOff: [
        for (final name in read<List<Object?>>('autoInstallOff') ?? const [])
          ?AutoMethod.values.asNameMap()[name],
      ],
      // One platform always stays chosen, so an empty list is no choice.
      platforms: platforms == null || platforms.isEmpty
          ? null
          : platforms.toList(),
      notificationsOn: read<bool>('notificationsOn') ?? d.notificationsOn,
      checkMinutes: read<int>('checkMinutes'),
      checkOnStart: read<bool>('checkOnStart') ?? d.checkOnStart,
      unmeteredOnly: read<bool>('unmeteredOnly') ?? d.unmeteredOnly,
      keepRunning: read<bool>('keepRunning'),
      launchAtLogin: read<bool>('launchAtLogin') ?? d.launchAtLogin,
      pausedUntil: time('pausedUntil'),
      lastCheck: time('lastCheck'),
    );
  }
}
