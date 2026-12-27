import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../models/paused_download.dart';
import '../models/project.dart';
import 'device.dart';
import 'library_turn.dart';
import 'settings.dart';

/// Why a library file could not be used at all.
enum LoadProblem {
  /// There is no file: a new install, or a drive that is not connected.
  missing,

  /// The system refused to hand it over, as while another program holds it.
  /// What is in it may be fine.
  unreadable,

  /// It was read, and is not a library.
  damaged,
}

/// Everything the library persists.
class LibraryData {
  const LibraryData({
    this.folders = const [],
    this.projects = const [],
    this.settings = const Settings(),
    this.keptApps = const {},
    this.downloads = const [],
    this.skippedEntries = 0,
    this.problem,
    this.keptAs,
  });

  final List<Folder> folders;
  final List<Project> projects;
  final Settings settings;

  /// Apps of removed projects, left on disk, by lowercase project id.
  final Map<String, KeptApp> keptApps;

  /// Paused downloads, to go on with after a restart.
  final List<PausedDownload> downloads;

  /// Entries that could not be read (for example from a newer app version)
  /// and were left out of this load.
  final int skippedEntries;

  /// Why this came back empty. Null when it loaded.
  final LoadProblem? problem;

  /// The copy of the file as it was, made because this data lacks some of it.
  final String? keptAs;

  /// Whether saving over the file this came from loses nothing.
  bool get canReplaceFile => switch (problem) {
    LoadProblem.missing => true,
    null when skippedEntries == 0 => true,
    _ => keptAs != null,
  };

  LibraryData _withCopy(String copy) => LibraryData(
    folders: folders,
    projects: projects,
    settings: settings,
    keptApps: keptApps,
    downloads: downloads,
    skippedEntries: skippedEntries,
    problem: problem,
    keptAs: copy,
  );
}

/// A removed project's app and when its version came out, so adding the
/// project again picks it up.
typedef KeptApp = ({InstalledApp app, DateTime? released});

/// The app's own folder on Android, where the default can't be changed.
const _androidDownloads = '/storage/emulated/0/Download/repo-updater';

/// This device's library and its default download folder. The library is null
/// when a system folder or the note of where it is can't be read: guessing
/// could start an empty one beside the real one.
Future<({LibraryStore? store, String downloads})> findLibrary({
  Future<Directory> Function() support = getApplicationSupportDirectory,
  Future<Directory> Function() documents = getApplicationDocumentsDirectory,
  LibraryTurn? turn,
}) async {
  try {
    final dir = await support();
    final legacy = File(path.join(dir.path, LibraryStore.fileName));
    // Android has no download folder to pick, and its shared Download folder
    // is no place for the library.
    if (isAndroid) {
      return (
        store: LibraryStore(legacy, turn: turn),
        downloads: _androidDownloads,
      );
    }
    // Minimal Linux installs have no Documents folder to report.
    final docs = await documents().catchError(
      (Object _) => dir,
      test: (e) => e is MissingPlatformDirectoryException,
    );
    final downloads = path.join(docs.path, 'repo-updater');
    return (
      store: await LibraryStore.inDownloadFolder(
        pointer: File(path.join(dir.path, 'library-folder.txt')),
        legacy: legacy,
        defaultRoot: downloads,
      ),
      downloads: downloads,
    );
  } on Object catch (e, stack) {
    debugPrint('The library could not be found: $e\n$stack');
    return (
      store: null,
      downloads: isAndroid
          ? _androidDownloads
          : path.join(Directory.systemTemp.path, 'repo-updater'),
    );
  }
}

/// Saves the library as one JSON file. The location is injected so tests
/// use a temp folder. On desktop it sits in the download folder and goes
/// where that folder goes; on Android it stays in the support folder. One
/// running app owns the file: a change made to it from outside is not seen,
/// and the next save replaces it. Android's background check saves only while
/// it has the [turn].
class LibraryStore {
  LibraryStore(
    this.file, {
    this.pointer,
    this.chosen = '',
    this.turn,
    this.retryWait = const Duration(milliseconds: 300),
  });

  static const fileName = 'library.json';
  static const _version = 1;

  /// Where the library is now. Changes with [saveIn] and [switchTo].
  File file;

  /// A file of this device's own naming the download folder the library is
  /// in, empty for the default one. Null when the library never moves.
  final File? pointer;

  /// The download folder [pointer] names: what this device's settings show,
  /// even when the library was copied from a device with another one.
  String chosen;

  /// The background check's leave to save. Null for the app itself.
  final LibraryTurn? turn;

  /// Whether a save would be written now.
  bool get writable => turn?.mine ?? true;

  /// How long to wait between tries at a file another program holds.
  final Duration retryWait;
  static const _tries = 5;

  /// Another library that this one took the place of, for the user to hear.
  String? _replaced;

  /// What [_replaced] says, once.
  String? takeNotice() {
    final said = _replaced;
    _replaced = null;
    return said;
  }

  /// Files a save may replace: what is in them was read as the library in
  /// use, written by this store, or copied aside.
  final _known = path.PathSet();

  Future<void> _lastSave = Future.value();

  /// The download folder [chosen] stands for: [defaultRoot] when empty.
  static String rootOf(String chosen, String defaultRoot) =>
      chosen.isEmpty ? defaultRoot : chosen;

  /// The library in the download folder [pointer] names, else in
  /// [defaultRoot]. One left in [legacy] by an older version moves there
  /// first, kept as a backup; a library already there is backed up too, and
  /// [takeNotice] says so. If it can't move, or can't be read, the app keeps
  /// using [legacy].
  static Future<LibraryStore> inDownloadFolder({
    required File pointer,
    required File legacy,
    required String defaultRoot,
  }) async {
    if (await pointer.exists()) {
      final chosen = (await pointer.readAsString()).trim();
      return LibraryStore(
        File(path.join(rootOf(chosen, defaultRoot), fileName)),
        pointer: pointer,
        chosen: chosen,
      );
    }
    if (!await legacy.exists()) {
      return LibraryStore(
        File(path.join(defaultRoot, fileName)),
        pointer: pointer,
      );
    }
    final old = LibraryStore(legacy);
    final data = await old.peek(legacy);
    if (data.problem != null) return old;
    final chosen = data.settings.downloadFolder;
    final store = LibraryStore(
      File(path.join(rootOf(chosen, defaultRoot), fileName)),
      pointer: pointer,
      chosen: chosen,
    );
    try {
      await store.file.parent.create(recursive: true);
      if (await store.file.exists()) {
        await store._setAside(store.file);
      }
      await legacy.copy(store.file.path);
      await pointer.parent.create(recursive: true);
      await pointer.writeAsString(chosen, flush: true);
    } on FileSystemException {
      return old;
    }
    try {
      await legacy.rename('${legacy.path}.moved-$_stamp');
    } on FileSystemException {
      // Locked: harmless, as the pointer now says where the library is.
    }
    return store;
  }

  /// What is in the library in use, with [keep] run on it.
  Future<LibraryData> load() async => keep(file, await peek(file));

  /// Makes [file] safe to save over, now that [found], just read from it with
  /// [peek], is the library to use. Copies what the next save would lose: a
  /// damaged file is renamed to `<name>.corrupt-<time>`, and one with entries
  /// left out is copied to `<name>.backup-<time>`.
  Future<LibraryData> keep(File file, LibraryData found) async {
    var data = found;
    if (!found.canReplaceFile && found.problem != LoadProblem.unreadable) {
      try {
        final copy = found.problem == LoadProblem.damaged
            ? await file.rename('${file.path}.corrupt-$_stamp')
            : await _backUp(file);
        data = found._withCopy(copy.path);
      } on FileSystemException {
        // Without a copy: the caller must not save over it.
      }
    }
    if (data.problem == null && data.canReplaceFile) _known.add(file.path);
    return data;
  }

  /// What is in [file], touching nothing. A missing file is an empty library,
  /// and one unreadable entry is skipped on its own.
  Future<LibraryData> peek(File file) async {
    if (!await file.exists()) {
      return LibraryData(
        settings: _inThisFolder(),
        problem: LoadProblem.missing,
      );
    }
    final Uint8List bytes;
    try {
      bytes = await _bytes(file);
    } on FileSystemException {
      return LibraryData(
        settings: _inThisFolder(),
        problem: LoadProblem.unreadable,
      );
    }
    final Map<String, Object?> j;
    try {
      j =
          _paths(
                jsonDecode(utf8.decode(bytes)),
                (s) => _absolute(s, file.parent.path),
              )
              as Map<String, Object?>;
    } on Object {
      return LibraryData(
        settings: _inThisFolder(),
        problem: LoadProblem.damaged,
      );
    }
    var skipped = 0;
    List<T> each<T>(String key, T Function(Map<String, Object?>) parse) {
      final out = <T>[];
      final list = j[key];
      if (list is! List) {
        // Not a list at all: counted, so the file gets backed up.
        if (list != null) skipped++;
        return out;
      }
      for (final e in list) {
        try {
          out.add(parse((e as Map).cast<String, Object?>()));
        } on Object {
          skipped++;
        }
      }
      return out;
    }

    final saved = j['settings'];
    final settings = saved is Map
        ? Settings.fromJson(saved.cast<String, Object?>())
        : const Settings();
    // A value the app could not use came back as its default, and a key it
    // does not know is gone. Either way the next save would lose it.
    final kept = settings.toJson();
    bool same(Object? a, Object? b) =>
        a is num && b is num ? a == b : jsonEncode(a) == jsonEncode(b);
    if (saved is Map
        ? saved.entries.any(
            (e) => !kept.containsKey(e.key) || !same(e.value, kept[e.key]),
          )
        : saved != null) {
      skipped++;
    }
    final folders = each('folders', Folder.fromJson);
    final projects = each('projects', Project.fromJson);
    final downloads = each('downloads', PausedDownload.fromJson);
    final keptApps = <String, KeptApp>{};
    if (j['keptApps'] case final Map<String, Object?> kept) {
      for (final MapEntry(:key, :value) in kept.entries) {
        try {
          final e = (value! as Map).cast<String, Object?>();
          keptApps[key] = (
            app: InstalledApp.fromJson(
              (e['app']! as Map).cast<String, Object?>(),
            ),
            released: DateTime.tryParse(e['released'] as String? ?? ''),
          );
        } on Object {
          skipped++;
        }
      }
    }
    return LibraryData(
      folders: folders,
      projects: projects,
      keptApps: keptApps,
      downloads: downloads,
      settings: _inThisFolder(settings),
      skippedEntries: skipped,
    );
  }

  /// [s] with the download folder this device uses.
  Settings _inThisFolder([Settings s = const Settings()]) =>
      pointer == null ? s : s.copyWith(downloadFolder: chosen);

  Future<Uint8List> _bytes(File file) async {
    for (var failed = 0; failed < _tries - 1; failed++) {
      try {
        return await file.readAsBytes();
      } on FileSystemException {
        await Future<void>.delayed(retryWait);
      }
    }
    return file.readAsBytes();
  }

  static String get _stamp =>
      DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');

  static Future<File> _backUp(File file) =>
      file.copy('${file.path}.backup-$_stamp');

  /// Backs up another library at [file], which a save is about to replace.
  Future<void> _setAside(File file) async {
    final kept = await _backUp(file);
    _known.add(file.path);
    _replaced =
        'A library was already in ${file.parent.path}, maybe from another '
        "device or from before its drive was connected. This device's took "
        'its place, and the other one was backed up as '
        '${path.basename(kept.path)}.';
  }

  /// Ends once every save asked for so far is on disk, or has failed.
  Future<void> flush() => _lastSave.then((_) {}, onError: (Object _) {});

  /// Saves run one after another, and each writes a temp file then renames
  /// it over the old one, so a crash never leaves half a library on disk.
  /// A failed save does not block the ones after it; the caller still gets
  /// its error. Each goes where [file] was when it was asked for. False when
  /// nothing was written, as the [turn] was over.
  Future<bool> save(LibraryData data) {
    final to = file;
    return _queue(() => _write(to, data));
  }

  Future<T> _queue<T>(Future<T> Function() work) {
    final done = flush().then((_) => work());
    _lastSave = done;
    return done;
  }

  /// Saves [data] as the library of download folder [chosen], in [to]. When
  /// that is a move, the old file stays. Throws [FolderNotRemembered] when
  /// only the pointer failed: the library itself is saved.
  Future<bool> saveIn(String chosen, File to, LibraryData data) =>
      _queue(() async {
        final wrote = await _write(to, data);
        await _useFrom(to, chosen);
        return wrote;
      });

  /// Uses the library in [to] from now on, untouched by saves asked for
  /// before this. The old file stays where it is. Can throw
  /// [FolderNotRemembered] too.
  Future<void> switchTo(String chosen, File to) => _queue(() async {
    await _useFrom(to, chosen);
  });

  Future<void> _useFrom(File to, String chosen) async {
    // Left behind, the old file is a library of its own again.
    if (!path.equals(to.path, file.path)) _known.remove(file.path);
    file = to;
    try {
      await _point(chosen);
    } on FileSystemException catch (e) {
      throw FolderNotRemembered(e);
    }
  }

  Future<void> _point(String chosen) async {
    if (chosen == this.chosen) return;
    final p = pointer!;
    await p.parent.create(recursive: true);
    await p.writeAsString(chosen, flush: true);
    this.chosen = chosen;
  }

  /// The one way a library file is replaced. One that is there but not
  /// [_known], as on a drive that was not connected at the start, is copied
  /// first, and left alone if it can't be.
  Future<bool> _write(File file, LibraryData data) async {
    if (turn case final turn?) return turn.save(() => _replace(file, data));
    await _replace(file, data);
    return true;
  }

  Future<void> _replace(File file, LibraryData data) async {
    if (!_known.contains(file.path) && await file.exists()) {
      await _setAside(file);
    }
    await file.parent.create(recursive: true);
    final root = file.parent.path;
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(
        _paths({
          'version': _version,
          'settings': data.settings.toJson(),
          'folders': [for (final f in data.folders) f.toJson()],
          'projects': [for (final p in data.projects) p.toJson()],
          'downloads': [for (final d in data.downloads) d.toJson()],
          'keptApps': {
            for (final MapEntry(:key, :value) in data.keptApps.entries)
              key: {
                'app': value.app.toJson(),
                'released': value.released?.toIso8601String(),
              },
          },
        }, (s) => _relative(s, root)),
      ),
      flush: true,
    );
    await tmp.rename(file.path);
    _known.add(file.path);
  }
}

/// The library is in its folder, but the next start will not look there.
class FolderNotRemembered implements Exception {
  const FolderNotRemembered(this.cause);

  final FileSystemException cause;

  @override
  String toString() => 'The library folder could not be remembered: $cause';
}

/// Starts a saved path inside the library's own folder, so the folder can
/// show up under another path (another PC, another drive letter) and its
/// files still be found. Written with `/` whatever the system.
const _here = '<library>';

/// [json] with [f] applied to every string value; keys stay as they are.
Object? _paths(Object? json, String Function(String) f) => switch (json) {
  String s => f(s),
  List l => [for (final e in l) _paths(e, f)],
  Map m => <String, Object?>{
    for (final e in m.entries) e.key as String: _paths(e.value, f),
  },
  _ => json,
};

String _relative(String s, String root) {
  if (!path.isAbsolute(s)) return s;
  if (path.equals(s, root)) return _here;
  if (!path.isWithin(root, s)) return s;
  return path.posix.joinAll([
    _here,
    ...path.split(path.relative(s, from: root)),
  ]);
}

String _absolute(String s, String root) {
  if (s == _here) return root;
  if (!s.startsWith('$_here/')) return s;
  return path.joinAll([root, ...s.substring(_here.length + 1).split('/')]);
}
