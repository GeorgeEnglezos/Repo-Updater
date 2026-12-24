part of 'installer.dart';

/// What the install dialog needs to know about a file before anything runs.
@immutable
class Inspection {
  const Inspection({this.kind, this.type, this.executables = const []});

  /// Null when it can't tell, and the dialog has to ask.
  final AppKind? kind;
  final InstallerType? type;

  /// For archives: every program inside, relative to the app folder.
  final List<String> executables;

  bool get canRunSilently => type?.silent ?? false;
}

/// The file checked against the host's checksum.
enum Checksum { matches, differs, unknown }

/// The installer toolkit [file] was built with, from the mark in its first
/// 8 MB. A bare mention of a toolkit's name is not enough: the Silent switch
/// would be passed to a program that doesn't know it.
Future<InstallerType?> _installerType(String file) async {
  const window = 8 * 1024 * 1024;
  final head = await File(file)
      .openRead(0, window)
      .fold<BytesBuilder>(BytesBuilder(copy: false), (b, c) => b..add(c));
  final text = latin1.decode(head.takeBytes());
  bool has(String mark) => text.contains(mark);
  if (has('JR.Inno.Setup') || has('Inno Setup Setup Data')) {
    return InstallerType.inno;
  }
  if (has('Nullsoft.NSIS') || has('NullsoftInst')) return InstallerType.nsis;
  return null;
}

Future<Checksum> verifyChecksum(File file, String? expected) async {
  if (expected == null) return Checksum.unknown;
  // Off the UI thread: a large file would freeze the window while hashing.
  final filePath = file.path;
  final actual = await Isolate.run(
    () async => '${await sha256.bind(File(filePath).openRead()).first}',
  );
  return actual == expected.toLowerCase() ? Checksum.matches : Checksum.differs;
}

/// Why an install stopped, in the user's words.
class InstallFailure implements Exception {
  const InstallFailure(this.reason, this.tryThis, {this.details = ''});

  final String reason;
  final String tryThis;
  final String details;

  @override
  String toString() => '$reason $tryThis $details'.trim();
}

/// The download itself could not be read: gone, locked, or not a file.
InstallFailure unreadableFile(FileSystemException e) => InstallFailure(
  "Repo Updater couldn't read this file.",
  'Close anything using it, then try again.',
  details: e.toString(),
);

/// Why copying the app's files failed on [os]. The same number means
/// different things on Windows and elsewhere: 5 is "access denied" on
/// Windows but a disk read or write error on Linux and macOS.
InstallFailure copyFailure(FileSystemException e, String os) {
  final details = e.toString();
  if (isDiskFull(e)) {
    return InstallFailure(diskFullReason, diskFullFix, details: details);
  }
  final windows = os == Os.windows;
  final (reason, fix) = switch ((windows, e.osError?.errorCode)) {
    // Sharing or lock violation; ETXTBSY, a program that is running.
    (true, 32 || 33) ||
    (false, 26) => ('A file is in use.', 'Close the app, then try again.'),
    (true, 5) => (
      "Repo Updater can't write to this folder.",
      'Close anything using it, or pick another folder for this project.',
    ),
    // EPERM, EACCES.
    (false, 1 || 13) => (
      "Repo Updater can't write to this folder.",
      'Pick another folder for this project, or check its permissions.',
    ),
    // Write-protected; EROFS.
    (true, 19) || (false, 30) => (
      'This drive is read-only.',
      'Pick a folder on another drive for this project.',
    ),
    // EIO.
    (false, 5) => (
      'The drive reported a read or write error.',
      'Check the drive, then try again.',
    ),
    _ => (
      "Couldn't finish copying the files.",
      'Check the folder and try again.',
    ),
  };
  return InstallFailure(reason, fix, details: details);
}

/// [result] is the failed run of the tool that tried to read the file.
InstallFailure _corruptFile(ProcessResult result) => InstallFailure(
  'The file is corrupt or incomplete.',
  'Download it again.',
  details: '${result.stderr}',
);

const _byHand = 'Open the download folder and install it by hand.';

const _unsupported = InstallFailure('Unsupported file type.', _byHand);

InstallFailure _blocked(Object e) => InstallFailure(
  'The system blocked this.',
  'Check your security software and try again.',
  details: e.toString(),
);

@immutable
class InstallRequest {
  const InstallRequest({
    required this.projectId,
    required this.projectName,
    required this.file,
    required this.tag,
    required this.folder,
    required this.kind,
    this.type,
    this.executable,
    this.desktop = false,
    this.silent = false,
    this.keepShortcuts = false,
    this.previous,
  });

  final String projectId;
  final String projectName;
  final String file;
  final String tag;

  /// The project's folder, which holds [appFolder] and [backupFolder].
  final String folder;
  final AppKind kind;
  final InstallerType? type;

  /// Relative to the app folder, with forward slashes. Null when the file
  /// has no program to open.
  final String? executable;
  final bool desktop;
  final bool silent;

  /// An update nobody asked for: only the shortcuts still where they were
  /// made get refreshed, so one the user moved or deleted stays gone.
  final bool keepShortcuts;
  final InstalledApp? previous;
}

/// [waiting] is an external installer we can't see inside; [unsure] is one
/// that ended without the system listing the app.
enum InstallStatus { queued, running, waiting, unsure, done, failed }

class InstallJob {
  InstallJob._(this.request, {required this.unattended, this.restoring = false})
    : watched = !unattended;

  final InstallRequest request;

  /// Started by auto-install, not by the user.
  final bool unattended;

  /// Puts a backup back, which has a dialog of its own.
  final bool restoring;
  InstallStatus status = InstallStatus.queued;
  InstallFailure? failure;

  /// Something that did not work although the app is in place.
  String? warning;

  /// Shown in the dialog while running.
  String step = '';

  /// False once the dialog is gone: a finished job then has nowhere to show.
  bool watched;
}
