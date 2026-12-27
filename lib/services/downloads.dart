import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:math' show max;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as path;

import '../models/paused_download.dart';
import '../models/project.dart';

const _maxRetries = 3;

/// With no known size, this many bytes move the border one full lap.
const _bytesPerLap = 8 * 1024 * 1024;

/// The most [DownloadService.readText] takes in. A hash file is under 1 KB.
const _maxText = 16 * 1024;

enum DownloadStatus { queued, running, paused, failed }

enum _Stop { pause, cancel }

/// Text from a host as one safe file or folder name. GitLab link names are
/// free text, so `../../evil.exe` must not leave the download folder.
String safeName(String name) {
  var clean = name
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'[. ]+$'), '');
  if (clean.isEmpty) return '_';
  // Room under the file systems' 255 for [partSuffix] and a number. The end
  // holds the type, so the middle goes.
  if (clean.length > 200) {
    clean = clean.substring(0, 150) + clean.substring(clean.length - 50);
  }
  // On Windows these open a device, not a file, even with an extension.
  final device = RegExp(
    r'^(con|prn|aux|nul|com\d|lpt\d)(\.|$)',
    caseSensitive: false,
  );
  return device.hasMatch(clean) ? '_$clean' : clean;
}

/// Shown when a download or install runs out of disk.
const diskFull = '$diskFullReason $diskFullFix';
const diskFullReason = 'Not enough free space.';
const diskFullFix = 'Free some storage and retry.';

const _insecure = _Failure('This file has no secure link.');

/// [link], when it is secure. These are programs the user may run, and what
/// vouches for them: never over plain http.
Uri _secure(Uri? link) =>
    link != null && link.isScheme('https') ? link : throw _insecure;

const _changedOnServer = _Failure(
  'The file changed on the server.',
  retry: true,
);

/// A half-finished file is the app's own only if its name ends in this. A
/// plain `.part` may be any program's, as may one an older version of the app
/// left, so those only go when the user picks them in Clean up.
const partSuffix = '.repo-updater.part';

/// Where [file] is kept while it is still coming in.
File _partOf(String file) => File('$file$partSuffix');

/// Whether [e] failed on a full disk: ENOSPC on Linux, Android and macOS,
/// ERROR_DISK_FULL on Windows.
bool isDiskFull(FileSystemException e) =>
    const {28, 112}.contains(e.osError?.errorCode);

/// Why [folder] can't hold downloads, or null when it can. Nothing is made:
/// a half-typed path must leave no folder behind. The first download does.
Future<String?> folderProblem(String folder) async {
  if (!path.isAbsolute(folder)) return 'Enter a full path.';
  try {
    var there = folder;
    while (await FileSystemEntity.type(there) ==
        FileSystemEntityType.notFound) {
      final up = path.dirname(there);
      if (up == there) return "Can't save here: that drive isn't there.";
      there = up;
    }
    if (await FileSystemEntity.type(there) != FileSystemEntityType.directory) {
      return "Can't save here: a file is in the way.";
    }
    final probe = path.join(there, '.repo-updater-write-test');
    if (there == folder) {
      await File(probe).writeAsString('');
      await File(probe).delete();
    } else {
      // A folder, not a file: some places, like a drive's root, allow only
      // that. It is gone again at once.
      await Directory(probe).create();
      await Directory(probe).delete();
    }
    return null;
  } on FileSystemException catch (e) {
    return "Can't save here: ${e.osError?.message ?? e.message}";
  }
}

/// [file], or `name (2).ext` and so on when that is taken. A name already
/// holding the same bytes as [incoming] counts as free: that copy is this one.
Future<String> _freeName(String file, File incoming) async {
  final stem = path.withoutExtension(file);
  final extension = path.extension(file);
  var name = file;
  for (var n = 2; await File(name).exists(); n++) {
    if (await _sameBytes(File(name), incoming)) return name;
    name = '$stem ($n)$extension';
  }
  return name;
}

Future<bool> _sameBytes(File a, File b) async {
  if (await a.length() != await b.length()) return false;
  final hashes = await Future.wait([
    sha256.bind(a.openRead()).first,
    sha256.bind(b.openRead()).first,
  ]);
  return hashes[0] == hashes[1];
}

/// Whether [a] and [b] are one file on disk, also under another spelling,
/// like a different case or a folder link.
Future<bool> _sameEntry(String a, String b) async {
  if (path.equals(a, b)) return true;
  try {
    return await FileSystemEntity.identical(a, b);
  } on FileSystemException {
    return false; // One of them is gone.
  }
}

/// A rename can't cross drives, and a project's new folder may be on another.
Future<File> _move(File file, String to) async {
  try {
    return await file.rename(to);
  } on FileSystemException {
    final copy = await file.copy(to);
    await file.delete();
    return copy;
  }
}

/// Moves a saved [file] into [folder] under a free name and returns its new
/// path. A file that has gone keeps its old path. A copy of it already there
/// is kept in its place.
Future<String> moveInto(String file, String folder) async {
  final source = File(file);
  if (!await source.exists()) return file;
  await Directory(folder).create(recursive: true);
  final target = path.join(folder, path.basename(file));
  if (path.equals(target, file)) return file;
  final name = await _freeName(target, source);
  if (await File(name).exists()) {
    if (!await _sameEntry(name, file)) await source.delete();
    return name;
  }
  return (await _move(source, name)).path;
}

/// Deletes [files], and each of [emptied] once nothing is left in it.
/// Anything else is the user's.
Future<void> deleteDownloads(
  Iterable<String> files, {
  Iterable<String> emptied = const [],
}) async {
  for (final f in files) {
    try {
      await File(f).delete();
    } on FileSystemException {
      // Gone already, or open in a program.
    }
  }
  for (final dir in emptied) {
    await removeIfEmpty(dir);
  }
}

/// Removes [dir] if nothing is left in it.
Future<void> removeIfEmpty(String dir) async {
  try {
    await Directory(dir).delete();
  } on FileSystemException {
    // Not empty, or already gone.
  }
}

/// Moves a finished [part] into place and returns where it went, then
/// deletes the previous download. It runs only after a complete download.
/// Only [previousFile] is touched, because a project's folder can be the
/// user's own: anything else keeps its name and its bytes.
Future<String> placeDownload(
  File part,
  String file, {
  required String? previousFile,
}) async {
  final old = previousFile == null ? null : File(previousFile);
  final hasOld = old != null && await old.exists();
  final sameFile = hasOld && path.equals(old.path, file);
  final target = sameFile ? file : await _freeName(file, part);
  if (!sameFile && await File(target).exists()) {
    // The same bytes are already saved under this name.
    await part.delete();
  } else {
    await part.rename(target);
  }
  try {
    if (hasOld && !sameFile && !await _sameEntry(old.path, target)) {
      await old.delete();
    }
  } on FileSystemException {
    // Still running or already gone. The new file is safe either way.
  }
  return target;
}

/// One file on its way to disk. Live state, so unlike the models it changes.
class Download {
  Download._({
    required this.projectId,
    required this.tag,
    required this.asset,
    required this.file,
    required this.previousFile,
    required this.platform,
    required this.publishedAt,
  });

  final String projectId;
  final String tag;

  /// When [tag] came out, saved with the file so its order is known.
  final DateTime? publishedAt;
  final Asset asset;
  final String file;
  final String? previousFile;

  /// The chosen platform this file is for. Null for the project's main file.
  final String? platform;

  DownloadStatus status = DownloadStatus.queued;

  /// Why it failed, in words for the user.
  String? error;

  /// 0 to 1, or laps of the border when [determinate] is false. Its own
  /// notifier, so a tick repaints one border and not the whole library.
  final progress = ValueNotifier<double>(0);

  /// False when neither the host nor the server gave a size.
  bool determinate = true;

  /// Where the file really went. Differs from [file] when that was taken.
  late String savedFile;

  /// While the finished file is moved to its place.
  bool _placing = false;

  /// True once the `.part` file is this job's. Only then may it delete it.
  /// One that is no job's was left by a run that was cut off.
  bool _begun = false;

  /// How many bytes of the file are on disk.
  int _received = 0;

  /// Identifies the bytes on disk, so a resume can't mix two uploads.
  String? _validator;
  _Stop? _stop;
  http.Client? _client;

  /// Done once the last try has let go of the file.
  Future<void> _ended = Future.value();
  Completer<void>? _wake;

  /// Shows [_received] in [progress], against [total] when that is known.
  void _show(int? total) => progress.value = total == null
      ? _received / _bytesPerLap
      : _received / total;
}

class _Failure implements Exception {
  const _Failure(this.reason, {this.retry = false});
  final String reason;
  final bool retry;
}

/// The download queue. Pause, resume and retry share one path: stop the
/// stream, keep the `.part` file, ask for the rest with an HTTP Range header.
/// Jobs live in memory, so closing the app ends them, apart from the [paused]
/// ones, which the library keeps for [restore].
class DownloadService extends ChangeNotifier {
  DownloadService({
    http.Client Function()? newClient,
    this.retryWait = const Duration(seconds: 2),
    this.stallLimit = const Duration(seconds: 30),
  }) : _newClient = newClient ?? http.Client.new;

  final http.Client Function() _newClient;

  /// The first automatic retry waits this long; each next one twice as long.
  final Duration retryWait;

  /// A connection silent for this long counts as dropped.
  final Duration stallLimit;

  /// Whether the file a download takes the place of stays on disk.
  bool Function(Download)? keepsPrevious;

  /// Called once a file is in place.
  void Function(Download)? onFinished;

  /// Called whenever [paused] has changed, to save it.
  Future<void> Function()? onPausedChanged;

  /// The paused jobs [onPausedChanged] last heard of, and its work on them.
  var _toldPaused = <Download>{};
  Future<void> _pausedSaved = Future.value();

  final _jobs = <String, Download>{};
  final _failures = StreamController<Download>.broadcast();
  int _maxActive = 3;

  /// Each download that ran out of retries.
  Stream<Download> get failures => _failures.stream;

  set maxActive(int value) {
    _maxActive = value;
    _pump();
  }

  Download? of(String projectId) => _jobs[projectId];

  /// Whether anything is coming in or waiting to.
  bool get active => _jobs.values.any(
    (j) =>
        j.status == DownloadStatus.queued || j.status == DownloadStatus.running,
  );

  /// A small text file from a host, or null when it can't be had, is too big
  /// or isn't all on secure links.
  Future<String?> readText(String url) async {
    final client = _newClient();
    try {
      final response = await _get(client, _secure(Uri.tryParse(url)));
      if (response.statusCode != 200) return null;
      final bytes = <int>[];
      await for (final chunk in response.stream.timeout(stallLimit)) {
        bytes.addAll(chunk);
        if (bytes.length > _maxText) return null;
      }
      return utf8.decode(bytes, allowMalformed: true);
    } on Exception {
      return null;
    } finally {
      client.close();
    }
  }

  /// Queues a file. A project downloads one file at a time.
  void start({
    required String projectId,
    required String tag,
    required Asset asset,
    required String file,
    required String? previousFile,
    String? platform,
    DateTime? publishedAt,
  }) {
    if (_closing) return;
    // One that failed makes way, and so does one paused on another release,
    // which would keep the new one out for good. Anything else is on it.
    final current = _jobs[projectId];
    if (current != null) {
      final past =
          current.status == DownloadStatus.failed ||
          (current.status == DownloadStatus.paused && current.tag != tag);
      if (!past) return;
      unawaited(_drop(current));
    }
    _jobs[projectId] = Download._(
      projectId: projectId,
      tag: tag,
      asset: asset,
      file: file,
      previousFile: previousFile,
      platform: platform,
      publishedAt: publishedAt,
    );
    _changed();
    _pump();
  }

  void pause(String projectId) => _halt(projectId, _Stop.pause);

  /// Continues a paused download, or retries a failed one.
  void resume(String projectId) {
    final job = _jobs[projectId];
    if (job?.status != DownloadStatus.paused &&
        job?.status != DownloadStatus.failed) {
      return;
    }
    job!
      ..status = DownloadStatus.queued
      ..error = null;
    _changed();
    _pump();
  }

  Set<Download> get _paused => {
    for (final j in _jobs.values)
      if (j.status == DownloadStatus.paused) j,
  };

  /// The paused downloads, as [restore] takes them.
  List<PausedDownload> get paused => [
    for (final j in _paused)
      PausedDownload(
        projectId: j.projectId,
        tag: j.tag,
        asset: j.asset,
        file: j.file,
        previousFile: j.previousFile,
        platform: j.platform,
        publishedAt: j.publishedAt,
        validator: j._validator,
      ),
  ];

  /// Tells of a change to the jobs. Every change ends here, so none can leave
  /// the saved paused downloads behind.
  void _changed() {
    final now = _paused;
    if (!setEquals(now, _toldPaused)) {
      _toldPaused = now;
      _pausedSaved = onPausedChanged?.call() ?? Future.value();
    }
    notifyListeners();
  }

  /// Takes over the [paused] downloads of the library just opened, still
  /// paused. Those of the one before leave: they stay saved with that one.
  /// All are in place at once; how far each got is read from disk after.
  Future<void> restore(Iterable<PausedDownload> paused) async {
    _jobs.removeWhere((_, j) => j.status == DownloadStatus.paused);
    _toldPaused = {};
    for (final d in paused) {
      cancel(d.projectId);
    }
    for (final d in paused) {
      _jobs.putIfAbsent(
        d.projectId,
        () =>
            Download._(
                projectId: d.projectId,
                tag: d.tag,
                asset: d.asset,
                file: d.file,
                previousFile: d.previousFile,
                platform: d.platform,
                publishedAt: d.publishedAt,
              )
              ..status = DownloadStatus.paused
              ..determinate = d.asset.sizeBytes > 0
              .._begun = true
              .._validator = d.validator,
      );
    }
    // As the library has it, so there is nothing to save.
    _toldPaused = _paused;
    for (final job in _toldPaused) {
      final part = await _partOf(job.file).stat();
      // Resumed, cancelled or replaced meanwhile.
      if (!_paused.contains(job)) continue;
      final size = job.asset.sizeBytes;
      // Gone, or not the bytes of this file.
      if (part.type != FileSystemEntityType.file ||
          (size > 0 && part.size > size)) {
        unawaited(_drop(job));
        continue;
      }
      job
        .._received = part.size
        .._show(size > 0 ? size : null);
    }
  }

  /// Set for good by [stopForQuit]: nothing new starts.
  bool _closing = false;

  /// Drops every download that isn't paused, with its half-finished file.
  Future<void> stopForQuit() async {
    _closing = true;
    bool settled(Download j) => j.status == DownloadStatus.paused;
    // A cancelled one removes its file once its stream has closed, which is
    // given two seconds. A file being moved into place is always waited for.
    for (
      var i = 0;
      (_dropping.isNotEmpty || !_jobs.values.every(settled)) &&
          (i < 100 || _jobs.values.any((j) => j._placing));
      i++
    ) {
      for (final job in _jobs.values.toList()) {
        // Pause was pressed just before: it only has to get there.
        final pausing =
            job.status == DownloadStatus.running && job._stop == _Stop.pause;
        if (!settled(job) && !pausing) cancel(job.projectId);
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Ends a download and forgets it at once. One whose file is being moved
  /// into place is as good as done, and finishes.
  void cancel(String projectId) {
    final job = _jobs[projectId];
    if (job == null) return;
    _halt(projectId, _Stop.cancel);
    if (!job._placing) unawaited(_drop(job));
  }

  void _halt(String projectId, _Stop stop) {
    final job = _jobs[projectId];
    if (job == null || job.status != DownloadStatus.running) return;
    if (job._stop != _Stop.cancel) job._stop = stop;
    job._client?.close();
    job._wake?.complete();
    job._wake = null;
  }

  /// The download the `.part` of [file] belongs to. Never more than one.
  Download? _ownerOf(String file) => _jobs.values
      .where((j) => j._begun && path.equals(j.file, file))
      .firstOrNull;

  /// Where every download here keeps its half-finished file.
  Iterable<String> get partFiles =>
      _jobs.values.map((j) => _partOf(j.file).path);

  /// Deletes the app's half-finished files in [folder] that no download owns.
  Future<void> clearOrphans(String folder) async {
    final List<FileSystemEntity> found;
    try {
      found = await Directory(folder).list(followLinks: false).toList();
    } on FileSystemException {
      return; // Nothing downloaded there yet.
    }
    for (final f in found.whereType<File>()) {
      if (!f.path.endsWith(partSuffix)) continue;
      final file = f.path.substring(0, f.path.length - partSuffix.length);
      if (_ownerOf(file) != null) continue;
      // Nothing awaited in between: a download could claim the file.
      try {
        f.deleteSync();
      } on FileSystemException {
        // In use: a cancelled download removes it, or the next start does.
      }
    }
  }

  void _pump() {
    if (_closing) return;
    final running = _jobs.values
        .where((j) => j.status == DownloadStatus.running)
        .length;
    final next = _jobs.values
        .where((j) => j.status == DownloadStatus.queued)
        .take(max(0, _maxActive - running))
        .toList();
    for (final job in next) {
      job._ended = _run(job);
    }
  }

  Future<void> _run(Download job) async {
    job
      ..status = DownloadStatus.running
      ..error = null
      .._stop = null;
    _changed();
    final owner = _ownerOf(job.file);
    if (owner != null && !identical(owner, job)) {
      return _failed(job, 'Another project is saving this file.');
    }
    final part = _partOf(job.file);
    // Drops since the file last got further than it had ever been.
    var drops = 0;
    var furthest = job._received;
    while (true) {
      String reason;
      var retry = false;
      try {
        await _fetch(job, part);
        if (job._stop != null) return _stopped(job);
        job._placing = true;
        try {
          job.savedFile = await placeDownload(
            part,
            job.file,
            previousFile: (keepsPrevious?.call(job) ?? false)
                ? null
                : job.previousFile,
          );
        } finally {
          job._placing = false;
        }
        return _finished(job);
      } on _Failure catch (e) {
        reason = e.reason;
        retry = e.retry;
      } on FileSystemException catch (e) {
        reason = isDiskFull(e)
            ? diskFull
            : "Couldn't save the file: ${e.osError?.message ?? e.message}";
      } on Exception {
        reason = 'Connection lost.';
        retry = true;
      }
      if (job._received > furthest) {
        furthest = job._received;
        drops = 0;
      }
      if (job._stop == null && retry && drops < _maxRetries) {
        final wake = job._wake = Completer<void>();
        await Future.any([
          Future<void>.delayed(retryWait * (1 << drops++)),
          wake.future,
        ]);
        job._wake = null;
      } else if (job._stop == null) {
        return _failed(job, reason);
      }
      if (job._stop != null) return _stopped(job);
    }
  }

  /// Asks for [link]. Follows its redirects itself, so that every address on
  /// the way is seen.
  Future<http.StreamedResponse> _get(
    http.Client client,
    Uri link, [
    Map<String, String> headers = const {},
  ]) async {
    var url = link;
    for (var hops = 0; ; hops++) {
      final request = http.Request('GET', url)
        ..followRedirects = false
        ..headers.addAll(headers);
      final response = await client.send(request).timeout(stallLimit);
      final to = response.headers['location'];
      if (to == null ||
          !const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
        return response;
      }
      await response.stream.drain<void>().timeout(stallLimit);
      url = _secure(url.resolve(to));
      if (hops == 5) throw const _Failure('Too many redirects.');
    }
  }

  /// One try at fetching whatever [part] is still missing.
  Future<void> _fetch(Download job, File part) async {
    final link = _secure(Uri.tryParse(job.asset.url));
    if (!job._begun) {
      // Before any await, so a job starting right after sees the claim.
      job._begun = true;
      // A cancelled download may still have this very file open.
      await Future.wait([
        for (final MapEntry(key: old, value: done) in _dropping.entries)
          if (path.equals(old.file, job.file)) done,
      ]);
      // Saved as paused, the one before would take these bytes for its own.
      await _pausedSaved;
      // Left by a run that ended with the app, maybe of another version.
      if (await part.exists()) await part.delete();
    }
    await part.parent.create(recursive: true);
    final validator = job._validator;
    final have = validator != null && await part.exists()
        ? await part.length()
        : 0;
    final client = job._client = _newClient();
    try {
      if (job._stop != null) return;
      final response = await _get(client, link, {
        // Byte offsets must mean the same thing in every request.
        'Accept-Encoding': 'identity',
        if (have > 0) ...{
          'Range': 'bytes=$have-',
          // A re-uploaded file comes back whole (200) instead of as a tail.
          'If-Range': validator!,
        },
      });
      await _save(job, part, response, have);
    } finally {
      client.close();
      job._client = null;
    }
  }

  Future<void> _save(
    Download job,
    File part,
    http.StreamedResponse response,
    int have,
  ) async {
    if (response case http.BaseResponseWithUrl(
      :final url,
    ) when !url.isScheme('https')) {
      throw _insecure;
    }
    final status = response.statusCode;
    final range = response.headers['content-range'] ?? '';
    if (status == 416) {
      // Nothing left to send: the file was already complete.
      if (RegExp(r'^bytes \*/(\d+)$').firstMatch(range)?[1] == '$have') return;
      await part.delete();
      throw _changedOnServer;
    }
    if (status != 200 && status != 206) {
      throw _Failure(
        status == 404 || status == 410
            // Downloads carry no sign-in, so a private repo reads this way.
            ? 'The file is gone from the server, or the repository is private.'
            : 'The server answered $status.',
        retry: status == 429 || status >= 500,
      );
    }
    if (status == 206 &&
        RegExp(r'^bytes (\d+)-').firstMatch(range)?[1] != '$have') {
      await part.delete();
      throw _changedOnServer;
    }
    // 200 means the server ignored Range and is sending the whole file.
    if (status == 200) job._validator = _validatorOf(response.headers);
    job._received = status == 206 ? have : 0;
    final length = response.contentLength;
    final size = job.asset.sizeBytes;
    final total = length != null
        ? job._received + length
        : size > 0
        ? size
        : null;
    if (job.determinate != (total != null)) {
      job.determinate = total != null;
      _changed();
    }
    // Not openWrite: an IOSink holds write errors until close, so a full disk
    // would only fail after the whole file had streamed past.
    final out = await part.open(
      mode: status == 206 ? FileMode.append : FileMode.write,
    );
    try {
      await for (final chunk in response.stream.timeout(stallLimit)) {
        if (job._stop != null) return;
        await out.writeFrom(chunk);
        job._received += chunk.length;
        job._show(total);
      }
    } finally {
      await out.close();
    }
    if (job._stop == null && total != null && job._received != total) {
      throw const _Failure('Connection lost.', retry: true);
    }
  }

  void _finished(Download job) {
    _jobs.remove(job.projectId);
    onFinished?.call(job);
    _changed();
    _pump();
  }

  void _failed(Download job, String reason) {
    job
      ..status = DownloadStatus.failed
      ..error = reason;
    _failures.add(job);
    _changed();
    _pump();
  }

  void _stopped(Download job) {
    if (job._stop == _Stop.cancel) {
      // Still here only if it was being moved into place, which failed.
      if (identical(_jobs[job.projectId], job)) unawaited(_drop(job));
      return;
    }
    job.status = DownloadStatus.paused;
    _changed();
    _pump();
  }

  /// Cancelled downloads whose file isn't gone yet.
  final _dropping = <Download, Future<void>>{};

  /// Done once every cancelled download has cleared its files.
  @visibleForTesting
  Future<void> get dropped => Future.wait(_dropping.values);

  Future<void> _drop(Download job) {
    _jobs.remove(job.projectId);
    final done = job._ended.then((_) => _deletePart(job));
    // Before the next one starts, which may want the same file.
    _dropping[job] = done;
    _changed();
    _pump();
    return done.whenComplete(() => _dropping.remove(job));
  }

  Future<void> _deletePart(Download job) async {
    if (!job._begun) return;
    try {
      final part = _partOf(job.file);
      if (await part.exists()) await part.delete();
    } on FileSystemException {
      // Still locked. It is replaced when this file is next downloaded.
    }
  }
}

/// What If-Range can use. A weak ETag is not allowed there; without either,
/// a resume can't be trusted and the file starts over.
String? _validatorOf(Map<String, String> headers) {
  final etag = headers['etag'];
  return etag != null && !etag.startsWith('W/')
      ? etag
      : headers['last-modified'];
}
