import 'dart:io';

import 'package:path/path.dart' as path;

import 'downloads.dart' show partSuffix;
import 'installer.dart' show appFolder, backupFolder;
import 'library_store.dart';

/// Something in the download folder that no project uses.
typedef Leftover = ({String path, int bytes, bool folder});

/// Whether [l] is a file that never finished coming in.
bool isHalfFinished(Leftover l) => !l.folder && l.path.endsWith('.part');

/// Whether [l] is safe to pick without asking. A folder may hold an app's
/// saves, and a plain `.part` may be one another program is still writing.
bool pickedAtFirst(Leftover l) =>
    !l.folder && (!isHalfFinished(l) || l.path.endsWith(partSuffix));

/// Folders an unpacked app keeps beside it, under this app's old names too.
/// One no project uses is offered whole: it may hold an app and its saves.
const _appFolders = {
  appFolder,
  backupFolder,
  'git-updater-backups',
  'git-updater-history',
};

/// Files Windows keeps in folders by itself.
const _systemFiles = {'desktop.ini', 'thumbs.db'};

/// What under [root] is neither in [keep] nor inside [skip]: old downloads,
/// half-finished files, and app folders no project uses. Paths in both sets
/// are [path.canonicalize]d. Links are never followed, and the library and
/// hidden entries are never offered.
Future<List<Leftover>> findLeftovers(
  String root, {
  required Set<String> keep,
  required Set<String> skip,
}) async {
  final found = <Leftover>[];
  Future<void> walk(Directory dir) async {
    final List<FileSystemEntity> entries;
    try {
      entries = await dir.list(followLinks: false).toList();
    } on FileSystemException {
      return; // Unreadable: nothing in it is offered.
    }
    for (final e in entries) {
      final name = path.basename(e.path);
      final key = path.canonicalize(e.path);
      if (name.startsWith('.') ||
          _systemFiles.contains(name.toLowerCase()) ||
          keep.contains(key) ||
          skip.contains(key)) {
        continue;
      }
      if (e is Directory) {
        if (_appFolders.contains(name) && !_holds(key, keep, skip)) {
          found.add((path: e.path, bytes: await _size(e), folder: true));
        } else {
          await walk(e);
        }
      } else if (e is File &&
          !(path.equals(dir.path, root) &&
              name.startsWith(LibraryStore.fileName))) {
        try {
          found.add((path: e.path, bytes: await e.length(), folder: false));
        } on FileSystemException {
          // Gone since the folder was listed.
        }
      }
    }
  }

  if (await Directory(root).exists()) await walk(Directory(root));
  return found;
}

/// Whether [p] may still go: inside [root], and neither kept nor holding
/// something kept. Checked again right before deleting, since a download or
/// install may have finished since the list was made.
bool stillLeftover(String p, String root, Set<String> keep) {
  final key = path.canonicalize(p);
  return path.isWithin(root, p) &&
      !keep.contains(key) &&
      !keep.any((k) => path.isWithin(key, k));
}

/// Whether something in [keep] or [skip] is inside [folder].
bool _holds(String folder, Set<String> keep, Set<String> skip) =>
    keep.any((k) => path.isWithin(folder, k)) ||
    skip.any((k) => path.isWithin(folder, k));

Future<int> _size(Directory dir) async {
  var total = 0;
  try {
    await for (final e in dir.list(recursive: true, followLinks: false)) {
      if (e is File) total += await e.length();
    }
  } on FileSystemException {
    // Part of it unreadable: the size shown is what could be counted.
  }
  return total;
}
