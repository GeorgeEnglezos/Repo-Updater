import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import '../models/project.dart';
import 'settings.dart';

/// Everything the library persists.
class LibraryData {
  const LibraryData({
    this.folders = const [],
    this.projects = const [],
    this.settings = const Settings(),
    this.keptApps = const {},
    this.skippedEntries = 0,
  });

  final List<Folder> folders;
  final List<Project> projects;
  final Settings settings;

  /// Apps of removed projects, left on disk, by lowercase project id.
  final Map<String, KeptApp> keptApps;

  /// Entries that could not be read (for example from a newer app version)
  /// and were left out of this load.
  final int skippedEntries;
}

/// A removed project's app and when its version came out, so adding the
/// project again picks it up.
typedef KeptApp = ({InstalledApp app, DateTime? released});

/// Saves the library as one JSON file. The location is injected so tests
/// use a temp folder. On desktop it sits in the download folder, so syncing
/// that folder syncs the library; on Android it stays in the support folder.
class LibraryStore {
  LibraryStore(this.file, {this.pointer, this.chosen = ''});

  static const fileName = 'library.json';
  static const _version = 1;

  /// Where the library is now. Changes with [moveTo] and [switchTo].
  File file;

  /// A file of this device's own naming the download folder the library is
  /// in, empty for the default one. Null when the library never moves.
  final File? pointer;

  /// The download folder [pointer] names: what this device's settings show,
  /// whatever another device saved in the library.
  String chosen;

  /// Something the move in [inDownloadFolder] did that the user should hear.
  String? notice;

  Future<void> _lastSave = Future.value();

  /// The library in the download folder [pointer] names, else in
  /// [defaultRoot]. One left in [legacy] by an older version moves there
  /// first, kept as a backup; a library already there is backed up too, and
  /// [notice] says so. If it can't move, the app keeps using [legacy].
  static Future<LibraryStore> inDownloadFolder({
    required File pointer,
    required File legacy,
    required String defaultRoot,
  }) async {
    String rootOf(String chosen) => chosen.isEmpty ? defaultRoot : chosen;
    if (await pointer.exists()) {
      final chosen = (await pointer.readAsString()).trim();
      return LibraryStore(
        File(path.join(rootOf(chosen), fileName)),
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
    final chosen = (await old.load()).settings.downloadFolder;
    final store = LibraryStore(
      File(path.join(rootOf(chosen), fileName)),
      pointer: pointer,
      chosen: chosen,
    );
    try {
      await store.file.parent.create(recursive: true);
      if (await store.file.exists()) {
        await _backUp(store.file);
        store.notice =
            'A library was already in ${store.file.parent.path}, maybe from '
            "another device. It was backed up next to this device's, which "
            'took its place.';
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

  /// Missing file: an empty library. One unreadable entry is skipped on its
  /// own. A file that is not JSON at all is moved aside to
  /// `<name>.corrupt-<time>` instead of being overwritten by the next save.
  Future<LibraryData> load() => read(file);

  /// [load] for a library somewhere else, such as one found in a folder.
  Future<LibraryData> read(File file) async {
    if (!await file.exists()) return const LibraryData();
    final Map<String, Object?> j;
    try {
      j =
          _paths(
                jsonDecode(await file.readAsString()),
                (s) => _absolute(s, file.parent.path),
              )
              as Map<String, Object?>;
    } on Object {
      await _setAside(file);
      return const LibraryData();
    }
    var skipped = 0;
    List<T> each<T>(String key, T Function(Map<String, Object?>) parse) {
      final out = <T>[];
      final list = j[key];
      if (list is! List) {
        // Not a list at all: counted, so the file is backed up below.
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
    // The next save would drop the unreadable entries for good, so keep a
    // copy of the file as it was (for example after a downgrade).
    if (skipped > 0) await _backUp(file);
    return LibraryData(
      folders: folders,
      projects: projects,
      keptApps: keptApps,
      settings: pointer == null
          ? settings
          : settings.copyWith(downloadFolder: chosen),
      skippedEntries: skipped,
    );
  }

  static String get _stamp =>
      DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');

  static Future<void> _setAside(File file) async {
    try {
      await file.rename('${file.path}.corrupt-$_stamp');
    } on FileSystemException {
      // Locked or read-only: leave it in place. Saving is still safe
      // because a save replaces the file only after a complete write.
    }
  }

  static Future<void> _backUp(File file) async {
    try {
      await file.copy('${file.path}.backup-$_stamp');
    } on FileSystemException {
      // Best effort; the caller still reports the skipped entries.
    }
  }

  /// Ends once every save asked for so far is on disk, or has failed.
  Future<void> flush() => _lastSave.catchError((Object _) {});

  /// Saves run one after another, and each writes a temp file then renames
  /// it over the old one, so a crash never leaves half a library on disk.
  /// A failed save does not block the ones after it; the caller still gets
  /// its error. Each goes where [file] was when it was asked for.
  Future<void> save(LibraryData data) {
    final to = file;
    return _queue(() => _write(to, data));
  }

  Future<void> _queue(Future<void> Function() work) =>
      _lastSave = _lastSave.catchError((Object _) {}).then((_) => work());

  /// Saves [data] as the library in [to] from now on, backing up one already
  /// there. [chosen] is the new download folder. The old file stays: in a
  /// synced folder, deleting it would delete it on every device.
  Future<void> moveTo(String chosen, File to, LibraryData data) {
    _retarget(chosen, to);
    return _queue(() async {
      if (await to.exists()) await _backUp(to);
      await _write(to, data);
      await _point(chosen);
    });
  }

  /// Uses the library in [to] from now on, untouched by saves asked for
  /// before this. The old file stays where it is.
  Future<void> switchTo(String chosen, File to) {
    _retarget(chosen, to);
    return _queue(() => _point(chosen));
  }

  void _retarget(String chosen, File to) {
    this.chosen = chosen;
    file = to;
  }

  Future<void> _point(String chosen) async {
    final p = pointer!;
    await p.parent.create(recursive: true);
    await p.writeAsString(chosen, flush: true);
  }

  static Future<void> _write(File file, LibraryData data) async {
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
  }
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
