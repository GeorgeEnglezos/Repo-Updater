/// Models shared by the UI and the logic layer.
library;

import 'package:flutter/foundation.dart';

/// [forgejo] is any self-hosted Forgejo or Gitea server; the project's
/// `server` says which.
enum Host { github, gitlab, codeberg, forgejo }

enum FolderSource { local, githubList, gitlabGroup, codebergOrg }

/// Card states, listed in chip priority order
/// (first wins when several apply).
enum ProjectState {
  error,
  updateAvailable,
  maturing,
  paused,
  archived,
  noReleases,
  checking,
  upToDate,
  installed,
}

@immutable
class Folder {
  const Folder({
    required this.id,
    required this.name,
    required this.source,
    this.linkedRef,
    this.removed = const [],
  });

  final String id;
  final String name;
  final FolderSource source;

  /// The group link this folder was imported from. Null for a local folder,
  /// and for one imported before links were kept.
  final String? linkedRef;

  /// Lower case ids of projects taken out by hand, which a sync doesn't add
  /// back.
  final List<String> removed;

  Folder copyWith({String? name, String? linkedRef, List<String>? removed}) =>
      Folder(
        id: id,
        name: name ?? this.name,
        source: source,
        linkedRef: linkedRef ?? this.linkedRef,
        removed: removed ?? this.removed,
      );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'source': source.name,
    'linkedRef': linkedRef,
    'removed': removed,
  };

  factory Folder.fromJson(Map<String, Object?> j) => Folder(
    id: j['id']! as String,
    name: j['name']! as String,
    source: FolderSource.values.byName(j['source']! as String),
    linkedRef: j['linkedRef'] as String?,
    removed: [for (final id in j['removed'] as List? ?? const []) id as String],
  );
}

@immutable
class Asset {
  const Asset({
    required this.fileName,
    required this.sizeBytes,
    this.url = '',
    this.sha256,
    this.downloads = 0,
  });

  final String fileName;

  /// 0 when the host does not say (GitLab release links).
  final int sizeBytes;
  final String url;

  /// From the host, when it publishes one.
  final String? sha256;

  /// 0 when the host does not say (GitLab release links).
  final int downloads;

  Map<String, Object?> toJson() => {
    'fileName': fileName,
    'sizeBytes': sizeBytes,
    'url': url,
    'sha256': sha256,
    'downloads': downloads,
  };

  factory Asset.fromJson(Map<String, Object?> j) => Asset(
    fileName: j['fileName']! as String,
    sizeBytes: j['sizeBytes']! as int,
    url: j['url'] as String? ?? '',
    sha256: j['sha256'] as String?,
    downloads: j['downloads'] as int? ?? 0,
  );
}

@immutable
class Release {
  const Release({
    required this.tag,
    required this.publishedAt,
    this.isPrerelease = false,
    this.notesMarkdown = '',
    this.assets = const [],
  });

  final String tag;
  final DateTime publishedAt;
  final bool isPrerelease;
  final String notesMarkdown;
  final List<Asset> assets;

  Map<String, Object?> toJson() => {
    'tag': tag,
    'publishedAt': publishedAt.toUtc().toIso8601String(),
    'isPrerelease': isPrerelease,
    'notesMarkdown': notesMarkdown,
    'assets': [for (final a in assets) a.toJson()],
  };

  factory Release.fromJson(Map<String, Object?> j) => Release(
    tag: j['tag']! as String,
    publishedAt: DateTime.parse(j['publishedAt']! as String),
    isPrerelease: j['isPrerelease'] as bool? ?? false,
    notesMarkdown: j['notesMarkdown'] as String? ?? '',
    assets: [
      for (final a in j['assets'] as List? ?? const [])
        Asset.fromJson((a as Map).cast<String, Object?>()),
    ],
  );
}

/// How an app got onto this device: through its own installer, or unpacked
/// by this app into the project's folder.
enum AppKind { installer, portable }

/// Which family an installer belongs to, which decides its silent switches.
enum InstallerType {
  inno,
  nsis,
  msi,
  deb,
  rpm,
  pkg,
  apk,

  /// A `.app` in a `.dmg` or `.zip`, copied to Applications.
  macApp,
  other;

  /// Has switches that skip its window, so it can run unattended.
  bool get silent => this == inno || this == nsis || this == msi;

  /// A Linux package, which the system's own installer handles.
  bool get isPackage => this == deb || this == rpm;
}

/// A file saved for one of the chosen platforms other than the main one.
@immutable
class ExtraFile {
  const ExtraFile(this.file, this.tag);

  final String file;
  final String tag;

  Map<String, Object?> toJson() => {'file': file, 'tag': tag};

  factory ExtraFile.fromJson(Map<String, Object?> j) =>
      ExtraFile(j['file']! as String, j['tag']! as String);
}

/// What happens to a project's download once a newer release's is in.
enum OldReleases {
  delete('Delete'),
  keepLast('Keep the last one'),
  keepAll('Keep all');

  const OldReleases(this.label);
  final String label;
}

/// A file of an older release, still on disk after a newer one came in.
@immutable
class OldFile {
  const OldFile(this.file, this.tag, {this.os});

  final String file;
  final String tag;

  /// The platform it was saved for. Null for the project's main file.
  final String? os;

  Map<String, Object?> toJson() => {'file': file, 'tag': tag, 'os': os};

  factory OldFile.fromJson(Map<String, Object?> j) => OldFile(
    j['file']! as String,
    j['tag']! as String,
    os: j['os'] as String?,
  );
}

/// A program the system lists as installed.
@immutable
class InstalledProgram {
  const InstalledProgram({
    required this.name,
    this.version = '',
    this.folder,
    this.executable,
  });

  final String name;
  final String version;
  final String? folder;
  final String? executable;

  /// Its name and version. Many names already hold the version.
  String get label => name.contains(version) ? name : '$name $version';

  // By value: a list read again holds the same programs as new objects.
  @override
  bool operator ==(Object other) =>
      other is InstalledProgram &&
      other.name == name &&
      other.version == version &&
      other.folder == folder &&
      other.executable == executable;

  @override
  int get hashCode => Object.hash(name, version, folder, executable);

  Map<String, Object?> toJson() => {
    'name': name,
    'version': version,
    'folder': folder,
    'executable': executable,
  };

  factory InstalledProgram.fromJson(Map<String, Object?> j) => InstalledProgram(
    name: j['name']! as String,
    version: j['version'] as String? ?? '',
    folder: j['folder'] as String?,
    executable: j['executable'] as String?,
  );
}

/// The version a portable app had before its last install, which left a copy
/// of it on disk.
@immutable
class KeptVersion {
  const KeptVersion(this.version, {this.program});

  final String version;

  /// The program to open, relative to the app folder with forward slashes.
  final String? program;

  Map<String, Object?> toJson() => {'version': version, 'program': program};

  factory KeptVersion.fromJson(Map<String, Object?> j) =>
      KeptVersion(j['version']! as String, program: j['program'] as String?);
}

/// The installed program a project updates.
@immutable
class InstalledApp {
  const InstalledApp({
    required this.kind,
    required this.version,
    this.type,
    this.systemName,
    this.systemVersion,
    this.folder,
    this.executable,
    this.shortcuts = const [],
    this.desktop = false,
    this.candidates = const [],
    this.unlinked = false,
    this.kept,
  });

  final AppKind kind;

  /// Null for portable apps, and for apps this app didn't install.
  final InstallerType? type;

  /// What the app counts as, which is not always what the system says.
  final String version;

  /// The system's entry for it. Portable apps have none.
  final String? systemName;

  /// The system's version string when [version] was last set. It can be stale
  /// for years, so it only matters if it changes.
  final String? systemVersion;
  final String? folder;
  final String? executable;

  /// Shortcuts this app made, the only ones it may delete.
  final List<String> shortcuts;

  /// Whether the user asked for a Desktop shortcut.
  final bool desktop;

  /// The programs that changed during the install, when it can't be told which
  /// one this is. Nothing is linked till the user says.
  final List<InstalledProgram> candidates;

  /// The user said it is none of [candidates]: installs link nothing and don't
  /// ask, until the user picks one after all.
  final bool unlinked;

  /// Null for installers, and for portable apps last updated before this was
  /// noted. Its files can have gone since.
  final KeptVersion? kept;

  InstalledApp copyWith({
    String? version,
    String? systemName,
    String? systemVersion,
    String? folder,
    String? executable,
    List<String>? shortcuts,
    List<InstalledProgram>? candidates,
    bool? unlinked,
  }) => InstalledApp(
    kind: kind,
    type: type,
    version: version ?? this.version,
    systemName: systemName ?? this.systemName,
    systemVersion: systemVersion ?? this.systemVersion,
    folder: folder ?? this.folder,
    executable: executable ?? this.executable,
    shortcuts: shortcuts ?? this.shortcuts,
    desktop: desktop,
    candidates: candidates ?? this.candidates,
    unlinked: unlinked ?? this.unlinked,
    kept: kept,
  );

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'type': type?.name,
    'version': version,
    'systemName': systemName,
    'systemVersion': systemVersion,
    'folder': folder,
    'executable': executable,
    'shortcuts': shortcuts,
    'desktop': desktop,
    if (candidates.isNotEmpty)
      'candidates': [for (final c in candidates) c.toJson()],
    if (unlinked) 'unlinked': true,
    'kept': ?kept?.toJson(),
  };

  factory InstalledApp.fromJson(Map<String, Object?> j) => InstalledApp(
    kind: AppKind.values.byName(j['kind']! as String),
    type: InstallerType.values.asNameMap()[j['type']],
    version: j['version']! as String,
    systemName: j['systemName'] as String?,
    systemVersion: j['systemVersion'] as String?,
    // A saved library can hold the path in quotes.
    folder: (j['folder'] as String?)?.replaceAll('"', ''),
    executable: j['executable'] as String?,
    shortcuts: [
      for (final s in j['shortcuts'] as List? ?? const []) s as String,
    ],
    desktop: j['desktop'] as bool? ?? false,
    candidates: [
      for (final c in j['candidates'] as List? ?? const [])
        InstalledProgram.fromJson((c as Map).cast<String, Object?>()),
    ],
    unlinked: j['unlinked'] == true,
    kept: j['kept'] == null
        ? null
        : KeptVersion.fromJson((j['kept'] as Map).cast<String, Object?>()),
  );
}

@immutable
class Project {
  const Project({
    required this.id,
    required this.host,
    this.server,
    required this.owner,
    required this.name,
    required this.stars,
    required this.state,
    this.description,
    this.topics = const [],
    this.folderIds = const [],
    this.namedByOwner = false,
    this.latestRelease,
    this.app,
    this.seenVersion,
    this.notifiedTag,
    this.autoDownload = false,
    this.autoInstall = false,
    this.checksEnabled = true,
    this.isArchived = false,
    this.assetPattern,
    this.downloadFolder = '',
    this.downloadedFile,
    this.downloadedTag,
    this.downloadedSha256,
    this.downloadOnly = false,
    this.checkedFile,
    this.platforms,
    this.extraFiles = const {},
    this.oldReleases,
    this.oldFiles = const [],
    this.releaseDates = const {},
  });

  final String id;
  final Host host;

  /// The self-hosted server's domain (with any port), for [Host.forgejo].
  final String? server;

  /// Owner, or a group path on GitLab (`group/subgroup`).
  final String owner;
  final String name;
  final int stars;
  final ProjectState state;
  final String? description;

  /// Repo topics from the host (read-only).
  final List<String> topics;

  /// Empty means a root project.
  final List<String> folderIds;

  /// The default download folder carries the owner's name. Set when an older
  /// project of the same name left, so this one keeps its folder.
  final bool namedByOwner;

  /// The release the current [state] refers to.
  final Release? latestRelease;

  /// The linked installed app, when one is linked.
  final InstalledApp? app;
  String? get installedVersion => app?.version;

  /// Newest version the user has already been told about or downloaded.
  /// Used as the baseline when no installed app is linked.
  final String? seenVersion;

  /// The last release a notification went out for, so it is only sent once.
  final String? notifiedTag;
  final bool autoDownload;

  /// Installs new releases unattended. Keeps [autoDownload] on while set.
  final bool autoInstall;

  /// False means checks are paused for this project.
  final bool checksEnabled;
  final bool isArchived;

  /// Per-project file pattern like `*arm64*.apk`.
  final String? assetPattern;

  /// Where this project's files go. Empty means the global default.
  final String downloadFolder;

  /// The last file the app saved for this project, and its version. The only
  /// file the app may later archive or delete.
  final String? downloadedFile;
  final String? downloadedTag;

  /// What the host says [downloadedFile] should hash to, when it says.
  final String? downloadedSha256;

  /// Never offer to install: the files are for another device, or have
  /// nothing to run on this one. Set by the user, or after a download that
  /// holds no program.
  final bool downloadOnly;

  /// The downloaded file already looked inside for a program. Saved so the
  /// look happens once per file, and never undoes the user's own choice.
  final String? checkedFile;

  /// OS ids whose files get downloaded. Null uses the global setting.
  final List<String>? platforms;

  /// Files saved for the other chosen platforms, by OS id. Like
  /// [downloadedFile], the only ones the app may later archive or delete.
  final Map<String, ExtraFile> extraFiles;

  /// What happens to its older releases. Null uses the global setting.
  final OldReleases? oldReleases;

  /// Files of its older releases, the last one replaced first.
  final List<OldFile> oldFiles;

  /// The releases with a file on disk, by tag.
  Set<String> get savedTags => {
    ?downloadedTag,
    for (final f in extraFiles.values) f.tag,
    for (final f in oldFiles) f.tag,
  };

  /// When each release a check found came out, by tag, so the releases this
  /// project holds (seen, downloaded, installed) can be put in date order.
  final Map<String, DateTime> releaseDates;

  /// When the release [tag] came out, if known.
  DateTime? dateOf(String? tag) => tag == null
      ? null
      : tag == latestRelease?.tag
      ? latestRelease!.publishedAt
      : releaseDates[tag];

  /// Whether the release [candidate] came out after the one [held]. Holding
  /// nothing, it did. The same release, or one whose date isn't known, did
  /// not: an unknown date never starts a download or an install. Tags only
  /// name releases here; their order comes from the dates alone.
  bool isNewer(String? candidate, String? held) {
    if (candidate == null || candidate.isEmpty) return false;
    if (held == null) return true;
    if (candidate == held) return false;
    final a = dateOf(candidate);
    final b = dateOf(held);
    return a != null && b != null && a.isAfter(b);
  }

  /// Changes the user's own settings. Host data goes through [refreshed].
  Project copyWith({
    ProjectState? state,
    String? seenVersion,
    String? notifiedTag,
    bool? autoDownload,
    bool? autoInstall,
    String? assetPattern,
    bool? checksEnabled,
    List<String>? folderIds,
    bool? namedByOwner,
    String? downloadFolder,
    String? downloadedFile,
    String? downloadedTag,
    String? downloadedSha256,
    bool? downloadOnly,
    String? checkedFile,
    InstalledApp? app,
    List<String>? platforms,
    Map<String, ExtraFile>? extraFiles,
    OldReleases? oldReleases,
    List<OldFile>? oldFiles,
    Map<String, DateTime>? releaseDates,
    bool forgetDownload = false,
    bool useDefaultPlatforms = false,
    bool useDefaultOldReleases = false,
  }) => Project(
    id: id,
    host: host,
    server: server,
    owner: owner,
    name: name,
    stars: stars,
    state: state ?? this.state,
    description: description,
    topics: topics,
    folderIds: folderIds ?? this.folderIds,
    namedByOwner: namedByOwner ?? this.namedByOwner,
    latestRelease: latestRelease,
    app: app ?? this.app,
    seenVersion: seenVersion ?? this.seenVersion,
    notifiedTag: notifiedTag ?? this.notifiedTag,
    autoDownload: autoDownload ?? this.autoDownload,
    autoInstall: autoInstall ?? this.autoInstall,
    checksEnabled: checksEnabled ?? this.checksEnabled,
    isArchived: isArchived,
    assetPattern: assetPattern ?? this.assetPattern,
    downloadFolder: downloadFolder ?? this.downloadFolder,
    downloadedFile: forgetDownload
        ? null
        : downloadedFile ?? this.downloadedFile,
    downloadedTag: forgetDownload ? null : downloadedTag ?? this.downloadedTag,
    downloadedSha256: forgetDownload
        ? null
        : downloadedSha256 ?? this.downloadedSha256,
    downloadOnly: downloadOnly ?? this.downloadOnly,
    checkedFile: checkedFile ?? this.checkedFile,
    platforms: useDefaultPlatforms ? null : platforms ?? this.platforms,
    extraFiles: extraFiles ?? this.extraFiles,
    oldReleases: useDefaultOldReleases ? null : oldReleases ?? this.oldReleases,
    oldFiles: oldFiles ?? this.oldFiles,
    releaseDates: releaseDates ?? this.releaseDates,
  );

  /// Replaces everything a check learns from the host. Every value is set
  /// explicitly, so a deleted description or release really disappears.
  /// [owner] is the host's spelling of it, when it gave one.
  Project refreshed({
    String? owner,
    required int stars,
    required String? description,
    required List<String> topics,
    required bool isArchived,
    required ProjectState state,
    required Release? latestRelease,
    required String? seenVersion,
    required Map<String, DateTime> releaseDates,
  }) => Project(
    id: id,
    host: host,
    server: server,
    owner: owner ?? this.owner,
    name: name,
    stars: stars,
    state: state,
    description: description,
    topics: topics,
    folderIds: folderIds,
    namedByOwner: namedByOwner,
    latestRelease: latestRelease,
    app: app,
    seenVersion: seenVersion,
    notifiedTag: notifiedTag,
    autoDownload: autoDownload,
    autoInstall: autoInstall,
    checksEnabled: checksEnabled,
    isArchived: isArchived,
    assetPattern: assetPattern,
    downloadFolder: downloadFolder,
    downloadedFile: downloadedFile,
    downloadedTag: downloadedTag,
    downloadedSha256: downloadedSha256,
    downloadOnly: downloadOnly,
    checkedFile: checkedFile,
    platforms: platforms,
    extraFiles: extraFiles,
    oldReleases: oldReleases,
    oldFiles: oldFiles,
    releaseDates: releaseDates,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'host': host.name,
    'server': server,
    'owner': owner,
    'name': name,
    'stars': stars,
    'state': state.name,
    'description': description,
    'topics': topics,
    'folderIds': folderIds,
    if (namedByOwner) 'namedByOwner': true,
    'latestRelease': latestRelease?.toJson(),
    'app': app?.toJson(),
    'seenVersion': seenVersion,
    'notifiedTag': notifiedTag,
    'autoDownload': autoDownload,
    'autoInstall': autoInstall,
    'checksEnabled': checksEnabled,
    'isArchived': isArchived,
    'assetPattern': assetPattern,
    'downloadFolder': downloadFolder,
    'downloadedFile': downloadedFile,
    'downloadedTag': downloadedTag,
    'downloadedSha256': downloadedSha256,
    'downloadOnly': downloadOnly,
    'checkedFile': checkedFile,
    'platforms': platforms,
    'extraFiles': {for (final e in extraFiles.entries) e.key: e.value.toJson()},
    'oldReleases': oldReleases?.name,
    'oldFiles': [for (final f in oldFiles) f.toJson()],
    'releaseDates': {
      for (final e in releaseDates.entries)
        e.key: e.value.toUtc().toIso8601String(),
    },
  };

  factory Project.fromJson(Map<String, Object?> j) {
    List<String> strings(String key) => [
      for (final s in j[key] as List? ?? const []) s as String,
    ];
    final release = j['latestRelease'];
    final app = j['app'];
    final host = Host.values.byName(j['host']! as String);
    final server = j['server'] as String?;
    if (host == Host.forgejo && server == null) {
      throw const FormatException('self-hosted project without a server');
    }
    return Project(
      id: j['id']! as String,
      host: host,
      server: server,
      owner: j['owner']! as String,
      name: j['name']! as String,
      stars: j['stars'] as int? ?? 0,
      // An unknown name, such as a state an older version saved, reads as
      // checking and the next check works it out.
      state:
          ProjectState.values.asNameMap()[j['state']] ?? ProjectState.checking,
      description: j['description'] as String?,
      topics: strings('topics'),
      folderIds: strings('folderIds'),
      namedByOwner: j['namedByOwner'] == true,
      latestRelease: release == null
          ? null
          : Release.fromJson((release as Map).cast<String, Object?>()),
      app: app == null
          ? null
          : InstalledApp.fromJson((app as Map).cast<String, Object?>()),
      seenVersion: j['seenVersion'] as String?,
      notifiedTag: j['notifiedTag'] as String?,
      autoDownload: j['autoDownload'] as bool? ?? false,
      autoInstall: j['autoInstall'] as bool? ?? false,
      checksEnabled: j['checksEnabled'] as bool? ?? true,
      isArchived: j['isArchived'] as bool? ?? false,
      assetPattern: j['assetPattern'] as String?,
      downloadFolder: j['downloadFolder'] as String? ?? '',
      downloadedFile: j['downloadedFile'] as String?,
      downloadedTag: j['downloadedTag'] as String?,
      downloadedSha256: j['downloadedSha256'] as String?,
      downloadOnly: j['downloadOnly'] as bool? ?? false,
      checkedFile: j['checkedFile'] as String?,
      platforms: j['platforms'] == null ? null : strings('platforms'),
      oldReleases: OldReleases.values.asNameMap()[j['oldReleases']],
      oldFiles: [
        for (final f in j['oldFiles'] as List? ?? const [])
          OldFile.fromJson((f as Map).cast()),
      ],
      extraFiles: {
        for (final MapEntry(:key, :value)
            in (j['extraFiles'] as Map? ?? const {}).entries)
          key as String: ExtraFile.fromJson(
            (value as Map).cast<String, Object?>(),
          ),
      },
      releaseDates: {
        for (final MapEntry(:key, :value)
            in (j['releaseDates'] as Map? ?? const {}).entries)
          // A damaged date only loses that date, not the project.
          key as String: ?DateTime.tryParse('$value'),
      },
    );
  }
}

String hostName(Host host) => switch (host) {
  Host.github => 'GitHub',
  Host.gitlab => 'GitLab',
  Host.codeberg => 'Codeberg',
  Host.forgejo => 'Forgejo',
};

/// Where [p] lives, as shown to the user: the server's domain when it is
/// self-hosted.
String hostLabel(Project p) => p.server ?? hostName(p.host);

/// Who publishes [p] and where, as in "acme on GitHub".
String ownerLine(Project p) => '${p.owner} on ${hostLabel(p)}';

/// The OS ids, as releases, settings and the library file spell them.
abstract final class Os {
  static const windows = 'windows';
  static const linux = 'linux';
  static const macos = 'macos';
  static const android = 'android';
  static const ios = 'ios';
}
