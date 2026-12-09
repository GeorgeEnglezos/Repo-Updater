import 'dart:async';
import 'dart:convert' show jsonDecode, latin1;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data' show ByteData, BytesBuilder, Endian, Uint8List;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:path/path.dart' as path;

import '../models/project.dart';
import 'asset_picker.dart'
    show Target, archOf, archiveTypes, machineArch, runsOn, tarTypes;
import 'downloads.dart' show diskFullFix, diskFullReason, isDiskFull, safeName;

part 'installer_parsers.dart';
part 'installer_models.dart';

/// Beside the project's downloads: the unpacked app, and copies of it from
/// before each update.
const appFolder = 'app';
const backupFolder = 'repo-updater-backups';
const _stagingFolder = '.repo-updater-staging';

typedef Run =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments, {
      Map<String, String>? environment,
    });

Future<ProcessResult> _run(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
}) => Process.run(executable, arguments, environment: environment);

/// How long a tool may take before its job gives up. Installers wait for a
/// person, so they get hours; listings answer in moments or not at all.
Duration _timeLimit(String executable, List<String> arguments) {
  if (arguments.contains(elevatedScript) ||
      const {'pkexec', 'open', 'xdg-open'}.contains(executable)) {
    return const Duration(hours: 3);
  }
  final unpacking =
      path.basename(executable).startsWith('tar') || executable == 'ditto';
  return Duration(minutes: unpacking ? 30 : 2);
}

/// [run] with a time limit, so one hung tool can't hold a job all session.
// The process is left behind; switch to Process.start and kill it
// if a stuck tool ever has to be cleaned up.
Run _limited(Run run, Duration Function(String, List<String>) limit) =>
    (executable, arguments, {environment}) =>
        run(executable, arguments, environment: environment).timeout(
          limit(executable, arguments),
          onTimeout: () => throw InstallFailure(
            '${path.basename(executable)} stopped answering.',
            'Try again, or open the download folder and install it by hand.',
          ),
        );

/// MainActivity's side of Android installs.
const androidInstaller = MethodChannel('repo_updater/install');

typedef Android = Future<Object?> Function(String method, [Object? argument]);

Future<Object?> _askAndroid(String method, [Object? argument]) =>
    androidInstaller.invokeMethod(method, argument);

/// Runs installs. Portable apps go in parallel, installers
/// one at a time. Jobs live in memory, so closing the app ends them.
class InstallService extends ChangeNotifier {
  InstallService({
    Run run = _run,
    String? os,
    String? arch,
    String? home,
    String applications = '/Applications',
    Android android = _askAndroid,
    Duration Function(String, List<String>) timeout = _timeLimit,
  }) : _exec = _limited(run, timeout),
       _os = os ?? Platform.operatingSystem,
       _arch = arch ?? machineArch(),
       _home = home ?? Platform.environment['HOME'] ?? '',
       _applications = applications,
       _android = android;

  final Run _exec;
  final String _os;

  /// `x64` or `arm64`; null for any other CPU, which skips the CPU check.
  final String? _arch;
  final String _home;
  final String _applications;
  final Android _android;

  /// What the sheet calls the shortcut that is always made.
  String get menuShortcut =>
      _os == 'linux' ? 'App menu entry' : 'Start Menu shortcut';

  /// What the sheet warns about before an installer runs.
  String get permissionNote => switch (_os) {
    'linux' => 'Linux may ask for your password.',
    'macos' =>
      'macOS may block it. How to allow it: open System Settings, then '
          'Privacy & Security, then choose Open Anyway.',
    'android' => 'Android may ask you to confirm.',
    _ => 'Windows may ask for permission.',
  };

  /// Called once an app is in place.
  void Function(InstallRequest, InstalledApp)? onInstalled;

  /// Called when an install with no sheet open to show it fails.
  void Function(InstallRequest, InstallFailure)? onUnwatchedFailure;

  final _jobs = <String, InstallJob>{};

  InstallJob? of(String projectId) => _jobs[projectId];

  /// Whether an install is under way or waiting its turn.
  bool get active => _jobs.values.any(
    (j) =>
        j.status == InstallStatus.queued ||
        j.status == InstallStatus.running ||
        j.status == InstallStatus.waiting,
  );

  String get _system32 => path.join(
    Platform.environment['SystemRoot'] ?? r'C:\Windows',
    'System32',
  );

  /// By full path: Git Bash and others put their own tar first on the PATH,
  /// and Windows' copy is the one that reads zips.
  String get _tar => _os == 'windows' ? path.join(_system32, 'tar.exe') : 'tar';

  String get _reg => _os == 'windows' ? path.join(_system32, 'reg.exe') : 'reg';

  String get _powershell =>
      path.join(_system32, 'WindowsPowerShell', 'v1.0', 'powershell.exe');

  /// Values reach the script through [environment], never its text: names
  /// and paths come from hosts and archives.
  Future<ProcessResult> _script(
    String script,
    Map<String, String> environment,
  ) => _exec(_powershell, [
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    script,
  ], environment: environment);

  /// Where [recycle] puts things, as the system names it.
  String get binName => _os == 'windows' ? 'Recycle Bin' : 'Trash';

  /// Sends [paths], files or folders, to the [binName], so a slip can be
  /// undone. Returns the paths still there after, such as one held open.
  Future<List<String>> recycle(List<String> paths) async {
    Future<bool> there(String p) async =>
        await FileSystemEntity.type(p, followLinks: false) !=
        FileSystemEntityType.notFound;
    // One missing path would stop the Finder loop.
    final present = [
      for (final p in paths)
        if (await there(p)) p,
    ];
    // An environment variable holds at most 32,767 characters.
    final batches = <List<String>>[[]];
    var size = 0;
    for (final p in present) {
      if (size + p.length > 30000) {
        batches.add([]);
        size = 0;
      }
      batches.last.add(p);
      size += p.length + 1;
    }
    for (final batch in batches.where((b) => b.isNotEmpty)) {
      await _recycle(batch);
    }
    return [
      for (final p in present)
        if (await there(p)) p,
    ];
  }

  Future<void> _recycle(List<String> paths) async {
    try {
      await switch (_os) {
        'windows' => _script(_recycleScript, {'RU_PATHS': paths.join('\n')}),
        'macos' => _exec('osascript', [
          '-e',
          'on run argv',
          '-e',
          'repeat with p in argv',
          '-e',
          'tell application "Finder" to delete (POSIX file p as alias)',
          '-e',
          'end repeat',
          '-e',
          'end run',
          ...paths,
        ]),
        _ => _exec('gio', ['trash', '--', ...paths]),
      };
    } on ProcessException {
      // Reported by [recycle]: nothing moved.
    } on InstallFailure {
      // Timed out; whatever moved is gone, the rest is reported.
    }
  }

  /// Works out what [file] is, without running it. Whatever goes wrong
  /// comes back as an [InstallFailure], so callers have one thing to catch.
  Future<Inspection> inspect(String file) async {
    try {
      return await _inspect(file);
    } on FileSystemException catch (e) {
      throw unreadableFile(e);
    } on ProcessException catch (e) {
      throw _blocked(e);
    }
  }

  Future<Inspection> _inspect(String file) async {
    if (!await File(file).exists()) {
      throw const InstallFailure(
        'The downloaded file is gone.',
        'Download it again.',
      );
    }
    await _checkCpu(file);
    final name = file.toLowerCase();
    return switch (_os) {
      'linux' => _inspectLinux(file, name),
      'macos' => _inspectMac(file, name),
      'android' => _inspectAndroid(name),
      _ => _inspectWindows(file, name),
    };
  }

  /// Stops a program whose header names a CPU this device can't run. A file
  /// that can't be read is left to the install itself to report.
  Future<void> _checkCpu(String file) async {
    final here = _arch;
    if (here == null) return;
    final Uint8List head;
    try {
      head =
          (await File(file)
                  .openRead(0, 4096)
                  .fold<BytesBuilder>(
                    BytesBuilder(copy: false),
                    (b, c) => b..add(c),
                  ))
              .takeBytes();
    } on FileSystemException {
      return;
    }
    final arch = headerArch(head);
    if (arch == null || runsOn(arch, Target(_os, here))) return;
    throw InstallFailure(
      _cpuMismatch(arch, here),
      'Download the ${_cpus[here]} file from the release instead.',
      details: '${path.basename(file)}: $arch build. This device: $_os $here.',
    );
  }

  /// A caution when only [file]'s name points to another CPU: installers,
  /// packages and archives. A name can describe what a tool builds for, and
  /// some systems translate ARM code, so the install still goes ahead.
  String? cpuWarning(String file) {
    final here = _arch;
    final arch = archOf(path.basename(file));
    if (here == null || arch == null || runsOn(arch, Target(_os, here))) {
      return null;
    }
    return '${_cpuMismatch(arch, here)} It may not start.';
  }

  String _cpuMismatch(String arch, String here) =>
      'This file looks built for ${_cpus[arch]} processors, and this device '
      'has ${_cpus[here]}.';

  static const _cpus = {'x64': 'Intel or AMD (x64)', 'arm64': 'ARM'};

  Future<Inspection> _inspectAndroid(String name) async {
    if (name.endsWith('.apk')) {
      return const Inspection(kind: AppKind.installer, type: InstallerType.apk);
    }
    throw _unsupported;
  }

  Future<Inspection> _inspectLinux(String file, String name) async {
    if (name.endsWith('.deb')) {
      return const Inspection(kind: AppKind.installer, type: InstallerType.deb);
    }
    if (name.endsWith('.rpm')) {
      return const Inspection(kind: AppKind.installer, type: InstallerType.rpm);
    }
    if (name.endsWith('.appimage')) {
      return Inspection(
        kind: AppKind.portable,
        executables: [path.basename(file)],
      );
    }
    if (tarTypes.any(name.endsWith)) {
      return Inspection(
        kind: AppKind.portable,
        executables: await _listPrograms(file),
      );
    }
    throw _unsupported;
  }

  Future<Inspection> _inspectMac(String file, String name) async {
    const app = Inspection(kind: AppKind.installer, type: InstallerType.macApp);
    if (name.endsWith('.pkg')) {
      return const Inspection(kind: AppKind.installer, type: InstallerType.pkg);
    }
    if (name.endsWith('.dmg')) return app;
    if (name.endsWith('.zip')) {
      final r = await _exec(_tar, ['-tf', file]);
      if (r.exitCode != 0) {
        throw _corruptFile(r);
      }
      if ('${r.stdout}'.contains('.app/')) return app;
    }
    throw _unsupported;
  }

  Future<Inspection> _inspectWindows(String file, String name) async {
    if (name.endsWith('.msi')) {
      return const Inspection(kind: AppKind.installer, type: InstallerType.msi);
    }
    if (name.endsWith('.msix')) {
      return const Inspection(
        kind: AppKind.installer,
        type: InstallerType.other,
      );
    }
    if (name.endsWith('.exe')) return _inspectExe(file);
    if (archiveTypes.any(name.endsWith)) {
      return Inspection(
        kind: AppKind.portable,
        executables: await _listPrograms(file),
      );
    }
    throw _unsupported;
  }

  /// Whether an archive holds anything to run here. Reads the archive's
  /// table of contents only. Unsure answers true, so nothing is hidden by
  /// mistake.
  // Windows only; Linux needs execute bits that archives made on
  // Windows don't carry, so it would guess wrong.
  Future<bool> hasProgram(String file) async {
    if (_os != 'windows') return true;
    final r = await _exec(_tar, ['-tf', file]);
    if (r.exitCode != 0) return true;
    const runnable = ['.exe', '.msi', '.bat', '.cmd', '.jar', '.ps1'];
    return '${r.stdout}'
        .split(RegExp(r'\r?\n'))
        .any((e) => runnable.any(e.trim().toLowerCase().endsWith));
  }

  Future<List<String>> _listPrograms(String file) async {
    final linux = _os == 'linux';
    final r = await _exec(_tar, [linux ? '-tvf' : '-tf', file]);
    if (r.exitCode != 0) {
      throw _corruptFile(r);
    }
    if (linux) return programsInListing('${r.stdout}');
    return withoutSharedFolder(
      '${r.stdout}'.split(RegExp(r'\r?\n')),
    ).where((e) => e.toLowerCase().endsWith('.exe')).toList();
  }

  /// Installers announce themselves in their manifest, near the start.
  Future<Inspection> _inspectExe(String file) async {
    // Off the UI thread: reading and searching 8 MB would freeze the window.
    final type = await Isolate.run(() => _installerType(file));
    if (type != null) {
      return Inspection(kind: AppKind.installer, type: type);
    }
    if (RegExp('setup|install').hasMatch(path.basename(file).toLowerCase())) {
      return const Inspection(
        kind: AppKind.installer,
        type: InstallerType.other,
      );
    }
    return const Inspection();
  }

  /// Everything the system lists as installed.
  Future<List<InstalledProgram>> listPrograms() async {
    if (_os == 'linux') return _listPackages();
    if (_os == 'macos') {
      final r = await _exec('system_profiler', [
        'SPApplicationsDataType',
        '-json',
      ]);
      return r.exitCode == 0 ? parseMacApps('${r.stdout}') : const [];
    }
    if (_os != 'windows') return const [];
    const uninstall = r'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall';
    const wow =
        r'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall';
    final found = <InstalledProgram>[];
    for (final key in ['HKLM\\$uninstall', 'HKLM\\$wow', 'HKCU\\$uninstall']) {
      try {
        final r = await _exec(_reg, ['query', key, '/s']);
        if (r.exitCode == 0) found.addAll(parseUninstallKeys('${r.stdout}'));
      } on InstallFailure {
        // No answer. An empty list reads as "can't say", not "all gone".
        return const [];
      }
    }
    return found;
  }

  /// Whichever package database this distribution has.
  Future<List<InstalledProgram>> _listPackages() async {
    const tools = [
      (
        'dpkg-query',
        ['-W', r'-f=${db:Status-Abbrev}\t${Package}\t${Version}\n'],
      ),
      ('rpm', ['-qa', '--qf', r'%{NAME}\t%{VERSION}\n']),
    ];
    for (final (tool, arguments) in tools) {
      try {
        final r = await _exec(tool, arguments);
        final found = r.exitCode == 0
            ? parsePackages('${r.stdout}')
            : const <InstalledProgram>[];
        if (found.isNotEmpty) return found;
      } on ProcessException {
        continue;
      }
    }
    return const [];
  }

  /// Whether anything is running from inside [folder].
  Future<bool> isRunningFrom(String folder) async {
    if (_os == 'android') return false;
    final r = _os == 'windows'
        ? await _script(
            r'Get-CimInstance Win32_Process | Where-Object ExecutablePath | '
            r'ForEach-Object { $_.ExecutablePath }',
            const {},
          )
        : await _exec('ps', ['axww', '-o', 'args=']);
    final prefix = '${path.normalize(folder).toLowerCase()}${path.separator}';
    // ps gives whole command lines, and a script's path comes after its
    // interpreter, so the folder can be anywhere in one.
    return '${r.stdout}'.split(RegExp(r'\r?\n')).any((line) {
      final text = line.trim().toLowerCase();
      return _os == 'windows' ? text.startsWith(prefix) : text.contains(prefix);
    });
  }

  /// [watched] is false when no sheet is open to show the result.
  void start(InstallRequest request, {bool watched = true}) {
    final current = _jobs[request.projectId];
    if (current != null && current.status != InstallStatus.failed) return;
    _jobs[request.projectId] = InstallJob._(request)..watched = watched;
    notifyListeners();
    _pump();
  }

  /// The sheet closed. A failure stays, so the card and Notifications keep
  /// showing it.
  void leave(String projectId) {
    if (_jobs[projectId]?.status == InstallStatus.failed) {
      _jobs[projectId]!.watched = false;
      return;
    }
    dismiss(projectId);
  }

  /// The card's Dismiss, or Try again: a finished or failed job is forgotten.
  void dismiss(String projectId) {
    final job = _jobs[projectId];
    if (job == null) return;
    job.watched = false;
    // Unsure too: with the sheet gone no one can answer, and it would hold
    // up every other installer.
    if (job.status == InstallStatus.done ||
        job.status == InstallStatus.failed ||
        job.status == InstallStatus.unsure) {
      _jobs.remove(projectId);
    }
    notifyListeners();
    _pump();
  }

  /// The user's answer to "Did it install?".
  void answer(String projectId, {required bool installed}) {
    final job = _jobs[projectId];
    if (job == null || job.status != InstallStatus.unsure) return;
    installed
        ? _finished(job, _installerApp(job.request, null))
        : _failed(
            job,
            const InstallFailure(
              "The installer didn't finish.",
              'Try again, or run it from the download folder.',
            ),
          );
  }

  void _pump() {
    var installerBusy = _jobs.values.any(
      (j) =>
          j.request.kind == AppKind.installer &&
          (j.status == InstallStatus.running ||
              j.status == InstallStatus.waiting ||
              j.status == InstallStatus.unsure),
    );
    for (final job in _jobs.values.toList()) {
      if (job.status != InstallStatus.queued) continue;
      if (job.request.kind == AppKind.installer) {
        if (installerBusy) continue;
        installerBusy = true;
      }
      unawaited(_runJob(job));
    }
  }

  void _step(InstallJob job, String step) {
    job.step = step;
    notifyListeners();
  }

  Future<void> _runJob(InstallJob job) async {
    job.status = InstallStatus.running;
    notifyListeners();
    try {
      if (job.request.kind == AppKind.portable) {
        _finished(job, await _installPortable(job));
      } else {
        await _runInstaller(job);
      }
    } on InstallFailure catch (e) {
      _failed(job, e);
    } on FileSystemException catch (e) {
      _failed(job, copyFailure(e, _os));
    } on ProcessException catch (e) {
      _failed(job, _blocked(e));
    } on Object catch (e) {
      // A job left running would hold up every installer after it.
      _failed(
        job,
        InstallFailure(
          'The install stopped unexpectedly.',
          'Try again, or run it from the download folder.',
          details: e.toString(),
        ),
      );
    }
  }

  void _finished(InstallJob job, InstalledApp app) {
    onInstalled?.call(job.request, app);
    job.status = InstallStatus.done;
    if (!job.watched) _jobs.remove(job.request.projectId);
    notifyListeners();
    _pump();
  }

  void _failed(InstallJob job, InstallFailure failure) {
    job
      ..status = InstallStatus.failed
      ..failure = failure;
    if (!job.watched) onUnwatchedFailure?.call(job.request, failure);
    notifyListeners();
    _pump();
  }

  InstallFailure _stillRunning(InstallRequest r) => InstallFailure(
    'Close ${r.projectName} to continue.',
    'It has to be closed before its files can change.',
  );

  /// An empty staging folder in [folder], whatever a failed run left there.
  Future<Directory> _freshStaging(String folder) async {
    final staging = Directory(path.join(folder, _stagingFolder));
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);
    return staging;
  }

  Future<InstalledApp> _installPortable(InstallJob job) async {
    final r = job.request;
    final app = Directory(path.join(r.folder, appFolder));
    final exists = await app.exists();
    if (exists && await isRunningFrom(app.path)) throw _stillRunning(r);
    final staging = await _freshStaging(r.folder);
    try {
      _step(job, 'Unpacking');
      final source = await _unpack(r, staging);
      Directory? backup;
      if (exists) {
        _step(job, 'Backing up the current version');
        backup = await _backup(app, r);
      }
      _step(job, 'Copying the new files');
      final added = <String>[];
      try {
        await _overlay(source, app, added);
      } on Object {
        await _undo(added, backup, app);
        rethrow;
      }
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
    final relative = r.executable;
    final candidate = relative == null
        ? null
        : path.joinAll([app.path, ...relative.split('/')]);
    // An archive with no program in it leaves the sheet's guess pointing at
    // nothing.
    final executable = candidate != null && await File(candidate).exists()
        ? candidate
        : null;
    if (_os == 'linux' && executable != null) {
      final made = await _exec('chmod', ['+x', executable]);
      if (made.exitCode != 0) {
        throw InstallFailure(
          "Repo Updater couldn't make the app runnable.",
          'Check the folder and try again.',
          details: '${made.stderr}',
        );
      }
    }
    final shortcuts = executable == null
        ? const <String>[]
        : await _shortcuts(job, executable);
    // A renamed AppImage would otherwise stay beside the new one, and in
    // every backup after.
    final previous = r.previous?.executable;
    try {
      if (executable != null &&
          previous != null &&
          // A lone AppImage was downloaded: an archive may still hold the old.
          r.file.toLowerCase().endsWith('.appimage') &&
          previous.toLowerCase().endsWith('.appimage') &&
          // A shortcut that couldn't be moved still opens the old one.
          job.warning == null &&
          path.isWithin(app.path, previous) &&
          await File(previous).exists() &&
          // A drive that ignores case keeps one file under both names.
          !await FileSystemEntity.identical(previous, executable)) {
        await File(previous).delete();
      }
    } on FileSystemException {
      // Held, or gone; it does no harm.
    }
    return InstalledApp(
      kind: AppKind.portable,
      version: r.tag,
      folder: app.path,
      executable: executable,
      shortcuts: shortcuts,
      // Only shortcuts that were checked can say the choice changed.
      desktop: r.keepShortcuts && (r.previous?.shortcuts.isNotEmpty ?? false)
          ? shortcuts.any((s) => !_inMenu(s))
          : r.desktop,
    );
  }

  /// Unpacks into [staging] and returns where the app's files start. A lone
  /// program is copied, since it has nothing to unpack.
  Future<Directory> _unpack(InstallRequest r, Directory staging) async {
    final name = r.file.toLowerCase();
    if (name.endsWith('.exe') || name.endsWith('.appimage')) {
      await File(r.file).copy(path.join(staging.path, path.basename(r.file)));
      return staging;
    }
    final result = await _exec(_tar, ['-xf', r.file, '-C', staging.path]);
    if (result.exitCode != 0) {
      throw _corruptFile(result);
    }
    final entries = await staging.list(followLinks: false).toList();
    return entries.length == 1 && entries.single is Directory
        ? entries.single as Directory
        : staging;
  }

  Future<Directory> _backup(Directory app, InstallRequest r) async {
    final root = Directory(path.join(r.folder, backupFolder));
    final backup = Directory(
      path.join(root.path, safeName(r.previous?.version ?? 'older')),
    );
    if (await backup.exists()) await backup.delete(recursive: true);
    await _overlay(app, backup);
    // One backup is enough to undo with, so older ones go.
    // Listed first: deleting while listing isn't safe everywhere.
    for (final e in await root.list().toList()) {
      if (e is Directory && !path.equals(e.path, backup.path)) {
        await e.delete(recursive: true);
      }
    }
    return backup;
  }

  /// Puts [app] back after a copy that failed: [added] goes, then the old
  /// files return. Best effort, so the first error is the one reported.
  Future<void> _undo(
    List<String> added,
    Directory? backup,
    Directory app,
  ) async {
    for (final made in added.reversed) {
      try {
        final type = await FileSystemEntity.type(made, followLinks: false);
        if (type == FileSystemEntityType.directory) {
          await Directory(made).delete();
        } else if (type == FileSystemEntityType.link) {
          await Link(made).delete();
        } else if (type == FileSystemEntityType.file) {
          await File(made).delete();
        }
      } on FileSystemException {
        // Not empty or in use: leave it.
      }
    }
    if (backup == null) return;
    try {
      await _overlay(backup, app);
    } on FileSystemException {
      // The backup stays on disk to restore by hand.
    }
  }

  /// Copies [from] over [to]. Anything only in [to], like saves, stays. What
  /// did not exist before is noted in [added].
  Future<void> _overlay(
    Directory from,
    Directory to, [
    List<String>? added,
  ]) async {
    await to.create(recursive: true);
    await for (final entry in from.list(recursive: true, followLinks: false)) {
      // Making links on Windows needs a privilege most users don't have.
      if (entry is Link && _os == 'windows') continue;
      final target = path.join(
        to.path,
        path.relative(entry.path, from: from.path),
      );
      await _makeWayFor(entry, target);
      if (added != null &&
          await FileSystemEntity.type(target, followLinks: false) ==
              FileSystemEntityType.notFound) {
        added.add(target);
      }
      if (entry is Directory) {
        await Directory(target).create(recursive: true);
      } else if (entry is File) {
        await File(target).parent.create(recursive: true);
        await entry.copy(target);
      } else if (entry is Link) {
        // Linux libraries and macOS bundles rely on these.
        await File(target).parent.create(recursive: true);
        await Link(target).create(await entry.target());
      }
    }
  }

  /// Clears [target] unless it is already what [entry] can be written over.
  /// An old link has to go: writing through it could land outside the app.
  Future<void> _makeWayFor(FileSystemEntity entry, String target) async {
    final type = await FileSystemEntity.type(target, followLinks: false);
    final fits =
        type == FileSystemEntityType.notFound ||
        (entry is Directory && type == FileSystemEntityType.directory) ||
        (entry is File && type == FileSystemEntityType.file);
    if (fits) return;
    await switch (type) {
      FileSystemEntityType.link => Link(target).delete(),
      FileSystemEntityType.directory => Directory(
        target,
      ).delete(recursive: true),
      _ => File(target).delete(),
    };
  }

  Future<List<String>> _shortcuts(InstallJob job, String executable) async {
    final r = job.request;
    if (_os != 'windows' && _os != 'linux') return const [];
    _step(job, 'Adding shortcuts');
    final previous = r.previous?.shortcuts ?? const <String>[];
    if (r.keepShortcuts) {
      final kept = <String>[];
      for (final link in previous) {
        if (await File(link).exists() &&
            await _writeShortcut(r.projectName, executable, link)) {
          kept.add(link);
        } else if (await File(link).exists()) {
          job.warning = _noShortcut;
        }
      }
      return kept;
    }
    for (final old in previous) {
      final file = File(old);
      if (await file.exists()) await file.delete();
    }
    if (_os == 'linux') {
      // An empty HOME would put the entries wherever the app was started.
      if (_home.isNotEmpty) return _desktopEntries(r, executable);
      job.warning = _noShortcut;
      return const [];
    }
    // The owner from `host:owner/name`, for when another project already has
    // the plain name.
    final owner = r.projectId.split(':').last.split('/').reversed.skip(1);
    final made = <String>[];
    for (final desktop in [false, if (r.desktop) true]) {
      final result = await _script(_shortcutScript, {
        'RU_NAME': safeName(r.projectName),
        'RU_ALT': safeName(
          owner.isEmpty ? r.projectName : '${r.projectName} (${owner.first})',
        ),
        'RU_APP': path.join(r.folder, appFolder) + path.separator,
        'RU_TARGET': executable,
        'RU_DESKTOP': desktop ? '1' : '',
      });
      final link = '${result.stdout}'.trim();
      if (result.exitCode == 0 && link.isNotEmpty) {
        made.add(link);
      } else {
        job.warning = _noShortcut;
      }
    }
    return made;
  }

  static const _noShortcut =
      "A shortcut couldn't be made. Open the app from its folder.";

  /// Points [links] at [executable], as after the app's folder moved. One
  /// that was moved or deleted is made again where it was, since the old one
  /// no longer opens anything, if its folder is still there. Returns those
  /// now there, the only ones it may delete.
  Future<List<String>> repointShortcuts(
    List<String> links,
    String projectName,
    String executable,
  ) async {
    final kept = <String>[];
    for (final link in links) {
      if (_os == 'windows' || _os == 'linux') {
        await _writeShortcut(projectName, executable, link);
      }
      // What is on disk now: a folder that has gone, like a moved Desktop, is
      // not made again, and a shortcut that couldn't change is still known.
      if (await File(link).exists()) kept.add(link);
    }
    return kept;
  }

  /// Points the shortcut at [link] at [executable].
  Future<bool> _writeShortcut(
    String projectName,
    String executable,
    String link,
  ) async {
    if (_os == 'linux') {
      try {
        await File(
          link,
        ).writeAsString(desktopEntry(safeName(projectName), executable));
        try {
          // A remade Desktop entry only opens when marked runnable.
          await _exec('chmod', ['+x', link]);
        } on ProcessException {
          // Written all the same; the menu still opens it.
        } on InstallFailure {
          // Timed out; as above.
        }
        return true;
      } on FileSystemException {
        return false;
      }
    }
    final result = await _script(_shortcutScript, {
      'RU_LINK': link,
      'RU_TARGET': executable,
    });
    return result.exitCode == 0;
  }

  /// Menu entries sit in a folder of their own; anything else is the Desktop.
  bool _inMenu(String link) =>
      path.basename(path.dirname(link)) ==
      (_os == 'linux' ? 'applications' : 'Repo Updater');

  Future<List<String>> _desktopEntries(
    InstallRequest r,
    String executable,
  ) async {
    final made = <String>[];
    // By id: two repos can share a name, and each deletes its own on update.
    final fileName = 'repo-updater-${safeName(r.projectId)}.desktop';
    for (final folder in [
      path.join(_home, '.local', 'share', 'applications'),
      if (r.desktop) await _desktopFolder(),
    ]) {
      final file = File(path.join(folder, fileName));
      await file.parent.create(recursive: true);
      await file.writeAsString(
        desktopEntry(safeName(r.projectName), executable),
      );
      await _exec('chmod', ['+x', file.path]);
      made.add(file.path);
    }
    return made;
  }

  /// The desktop as the system names it, which a translated system does in
  /// its own language. xdg-user-dir answers the home folder itself when no
  /// desktop is set.
  Future<String> _desktopFolder() async {
    final fallback = path.join(_home, 'Desktop');
    try {
      final r = await _exec('xdg-user-dir', ['DESKTOP']);
      final named = '${r.stdout}'.trim();
      return r.exitCode == 0 && named.isNotEmpty && named != _home
          ? named
          : fallback;
    } on ProcessException {
      return fallback;
    }
  }

  /// Copies the app out of a `.dmg` or `.zip` into Applications.
  Future<InstalledProgram> _installMacApp(InstallJob job) async {
    final r = job.request;
    final staging = await _freshStaging(r.folder);
    final dmg = r.file.toLowerCase().endsWith('.dmg');
    final mount = path.join(staging.path, 'mount');
    try {
      _step(job, 'Unpacking');
      final opened = dmg
          ? await _exec('hdiutil', [
              'attach',
              r.file,
              '-nobrowse',
              '-readonly',
              '-mountpoint',
              mount,
            ])
          : await _exec('ditto', ['-x', '-k', r.file, staging.path]);
      if (opened.exitCode != 0) {
        throw _corruptFile(opened);
      }
      final source = await _findApp(
        Directory(dmg ? mount : staging.path),
        r.projectName,
      );
      final target = path.join(_applications, path.basename(source.path));
      // The release picks this name, so it could be any app on the Mac.
      if (await Directory(target).exists() && r.previous?.folder != target) {
        throw InstallFailure(
          '${path.basename(target)} is already in Applications.',
          'Repo Updater only replaces apps it installed. Move that copy, then '
              'try again.',
        );
      }
      if (await isRunningFrom(target)) throw _stillRunning(r);
      _step(job, 'Copying to Applications');
      await _swapIn(source, target);
      final version = await _exec('defaults', [
        'read',
        path.join(target, 'Contents', 'Info'),
        'CFBundleShortVersionString',
      ]);
      return InstalledProgram(
        name: path.basenameWithoutExtension(target),
        version: version.exitCode == 0 ? '${version.stdout}'.trim() : '',
        folder: target,
      );
    } finally {
      final detached =
          !dmg ||
          (await _exec('hdiutil', ['detach', mount, '-force'])).exitCode == 0;
      // Never delete through a volume that is still mounted.
      if (detached) await _tryDelete(staging);
    }
  }

  /// The app closest to [projectName], at the top of [root] or one folder in.
  /// Links are skipped: a `.dmg` usually holds one to Applications itself.
  Future<Directory> _findApp(Directory root, String projectName) async {
    Future<List<Directory>> folders(Directory parent) async => [
      await for (final e in parent.list(followLinks: false))
        if (e is Directory && !path.basename(e.path).startsWith('.')) e,
    ];
    final top = await folders(root);
    final apps = {
      for (final d in [...top, for (final f in top) ...await folders(f)])
        if (d.path.endsWith('.app'))
          path.relative(d.path, from: root.path).replaceAll(r'\', '/'): d,
    };
    final app = apps[guessExecutable(apps.keys.toList(), projectName)];
    if (app == null) {
      throw const InstallFailure('There is no app in this file.', _byHand);
    }
    return app;
  }

  /// Copies beside [target] first, so a failed copy leaves the current version
  /// alone, and replaces it whole, since leftovers would break its signature.
  Future<void> _swapIn(Directory source, String target) async {
    final current = Directory(target);
    final fresh = Directory('$target.new');
    final old = Directory('$target.old');
    // A crash between the renames below leaves .old as the only copy.
    if (await old.exists() && !await current.exists()) {
      await old.rename(target);
    }
    await _tryDelete(fresh);
    await _tryDelete(old);
    final copied = await _exec('ditto', [source.path, fresh.path]);
    if (copied.exitCode != 0) {
      await _tryDelete(fresh);
      throw InstallFailure(
        "Repo Updater can't write to Applications.",
        'Check it has free space and that you use an administrator account.',
        details: '${copied.stderr}',
      );
    }
    final replacing = await current.exists();
    if (replacing) await current.rename(old.path);
    try {
      await fresh.rename(target);
    } on FileSystemException {
      if (replacing) await old.rename(target);
      rethrow;
    }
    await _tryDelete(old);
  }

  /// For cleanup, which must not turn a finished job into a failed one.
  Future<void> _tryDelete(Directory folder) async {
    try {
      if (await folder.exists()) await folder.delete(recursive: true);
    } on FileSystemException {
      // Left behind. The next run tries again.
    }
  }

  /// pkexec exits 127 when it can't run the tool, such as a `.rpm` on Debian.
  /// Older releases can be installed too, and apt needs telling.
  Future<ProcessResult> _installPackage(InstallRequest r) async {
    final deb = r.type == InstallerType.deb;
    try {
      final result = await _exec('pkexec', [
        if (deb) ...['apt', 'install', '-y', '--allow-downgrades'],
        if (!deb) ...['dnf', 'install', '-y'],
        r.file,
      ]);
      if (result.exitCode != 127) return result;
    } on ProcessException {
      // No pkexec here.
    }
    return _exec('xdg-open', [r.file]);
  }

  /// Android's installer runs on its own and reports nothing back.
  Future<ProcessResult> _installApk(InstallRequest r) async {
    try {
      if (await _android('canInstall') != true) {
        await _android('allowInstalls');
        throw const InstallFailure(
          'Allow Repo Updater to install apps.',
          'Turn on Allow from this source, come back, and press Try again.',
        );
      }
      await _android('install', r.file);
    } on PlatformException catch (e) {
      throw _blocked(e);
    }
    return ProcessResult(0, 0, '', '');
  }

  Future<ProcessResult> _startInstaller(InstallRequest r) => switch (r.type) {
    InstallerType.deb || InstallerType.rpm => _installPackage(r),
    InstallerType.pkg => _exec('open', ['-W', r.file]),
    InstallerType.apk => _installApk(r),
    _ => _script(elevatedScript, _launch(r)),
  };

  Future<void> _runInstaller(InstallJob job) async {
    final r = job.request;
    final macApp = r.type == InstallerType.macApp;
    final before = macApp ? const <InstalledProgram>[] : await listPrograms();
    final folder = r.previous?.folder;
    if (folder != null &&
        folder.isNotEmpty &&
        !_shared(folder, r.previous?.systemName, before) &&
        await isRunningFrom(folder)) {
      throw _stillRunning(r);
    }
    if (macApp) {
      return _finished(job, _installerApp(r, await _installMacApp(job)));
    }
    job.status = InstallStatus.waiting;
    _step(job, 'Waiting for the installer');
    final result = await _startInstaller(r);
    final code = result.exitCode;
    // 3010 and 1641 mean it worked, with a restart wanted or under way.
    if (!const {0, 3010, 1641}.contains(code)) {
      if (code == installerNotStarted) {
        throw InstallFailure(
          "The installer couldn't start.",
          'Check your security software kept the file, or download it again.',
          details: '${result.stderr}'.trim(),
        );
      }
      // 1223 is a refused permission prompt and 1602 a cancelled MSI. Inno
      // and NSIS have codes of their own, and 126 is pkexec's password
      // prompt being dismissed.
      final cancelled =
          code == 1223 ||
          code == 1602 ||
          (code == 126 && (r.type?.isPackage ?? false)) ||
          (r.type == InstallerType.inno && (code == 2 || code == 5)) ||
          (r.type == InstallerType.nsis && code == 1);
      throw cancelled
          ? const InstallFailure(
              'The install was cancelled.',
              'Try again when you are ready.',
            )
          : InstallFailure(
              'The installer exited with an error.',
              'Try again, or run it from the download folder.',
              details: 'Exit code $code. ${result.stderr}'.trim(),
            );
    }
    final program = _found(r, before, await listPrograms());
    if (program == null && job.watched) {
      job.status = InstallStatus.unsure;
      notifyListeners();
      return;
    }
    if (program == null && _exitProvesNothing(r)) {
      throw const InstallFailure(
        "Repo Updater couldn't confirm the install.",
        'Open the app to check, then try again if it is missing.',
      );
    }
    // With no sheet open there is no one to ask, and it exited cleanly.
    _finished(job, _installerApp(r, program));
  }

  /// Whether other programs live in [folder] too, so something running from
  /// it says nothing about [own].
  bool _shared(String folder, String? own, List<InstalledProgram> programs) =>
      programs.any((p) {
        final other = p.folder;
        return p.name != own &&
            other != null &&
            other.isNotEmpty &&
            (path.equals(other, folder) || path.isWithin(folder, other));
      });

  /// `open -W`, `xdg-open` and Android's handoff end cleanly whatever the user
  /// did, so only a change in the system's list shows anything installed.
  bool _exitProvesNothing(InstallRequest r) =>
      (r.type?.isPackage ?? false) ||
      r.type == InstallerType.pkg ||
      r.type == InstallerType.apk;

  Map<String, String> _launch(InstallRequest r) {
    final silent = !r.silent
        ? ''
        : switch (r.type) {
            InstallerType.inno => '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART',
            InstallerType.nsis => '/S',
            InstallerType.msi => '/passive /norestart',
            _ => '',
          };
    return r.type == InstallerType.msi
        ? {'RU_FILE': 'msiexec', 'RU_ARGS': '/i "${r.file}" $silent'.trim()}
        : {'RU_FILE': r.file, 'RU_ARGS': silent};
  }

  /// What the installer added or changed, or failing that the closest name.
  /// Comparing with [before] finds apps named differently from their repo.
  InstalledProgram? _found(
    InstallRequest r,
    List<InstalledProgram> before,
    List<InstalledProgram> after,
  ) {
    final known = {for (final p in before) '${p.name}|${p.version}'};
    final changed = after
        .where((p) => !known.contains('${p.name}|${p.version}'))
        .toList();
    final added =
        matchPrograms(r.projectName, changed).firstOrNull ??
        (changed.length == 1 ? changed.single : null);
    if (added != null || _exitProvesNothing(r)) return added;
    // Nothing changed: the program linked before, or else one named after
    // the project. A looser match would link somebody else's program.
    return after.where((p) => p.name == r.previous?.systemName).firstOrNull ??
        matchPrograms(
          r.projectName,
          after,
        ).where((p) => namedAfter(p.name, r.projectName)).firstOrNull;
  }

  InstalledApp _installerApp(InstallRequest r, InstalledProgram? program) =>
      InstalledApp(
        kind: AppKind.installer,
        type: r.type,
        version: r.tag,
        systemName: program?.name ?? r.previous?.systemName,
        systemVersion: program?.version ?? r.previous?.systemVersion,
        folder: program?.folder ?? r.previous?.folder,
        executable: program?.executable ?? r.previous?.executable,
      );
}

const _shortcutScript = r'''
$link = $env:RU_LINK
if (-not $link) {
  $dir = if ($env:RU_DESKTOP) { [Environment]::GetFolderPath('Desktop') }
         else { Join-Path ([Environment]::GetFolderPath('Programs')) 'Repo Updater' }
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $link = Join-Path $dir ($env:RU_NAME + '.lnk')
  # Two projects can share a name. One that points outside this app is left.
  if (Test-Path -LiteralPath $link) {
    $old = (New-Object -ComObject WScript.Shell).CreateShortcut($link).TargetPath
    if ($old -and -not $old.StartsWith($env:RU_APP, 'OrdinalIgnoreCase')) {
      $link = Join-Path $dir ($env:RU_ALT + '.lnk')
    }
  }
}
$s = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
$s.TargetPath = $env:RU_TARGET
$s.WorkingDirectory = Split-Path $env:RU_TARGET
$s.Save()
Write-Output $link
''';

/// Recycles each line of RU_PATHS through the shell, with no dialogs. Flags:
/// allow undo, no confirm, no error UI, silent, and a warning before anything
/// that can't be recycled (a network drive) would be deleted for good.
const _recycleScript = r'''
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class RuBin {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct Op {
    public IntPtr hwnd; public uint func; public string from; public string to;
    public ushort flags; public bool aborted; public IntPtr map; public string title;
  }
  [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
  static extern int SHFileOperation(ref Op op);
  public static void Recycle(string p) {
    var op = new Op { func = 3, from = p + "\0\0", flags = 0x4454 };
    SHFileOperation(ref op);
  }
}
'@
foreach ($p in ($env:RU_PATHS -split "`n")) { if ($p) { [RuBin]::Recycle($p) } }
''';

/// What [elevatedScript] exits with when the installer could not be started.
const installerNotStarted = 9001;

/// Start-Process goes through the shell, which is what raises the UAC prompt
/// for installers that need it. Refusing that prompt throws. Not `-Wait`: it
/// also waits for whatever the installer starts, such as the app itself, so
/// an installer that opens its app at the end would never finish.
@visibleForTesting
const elevatedScript = r'''
$a = @{ FilePath = $env:RU_FILE; PassThru = $true }
if ($env:RU_ARGS) { $a.ArgumentList = $env:RU_ARGS }
try { $p = Start-Process @a } catch {
  # 1223 only for a refused permission prompt, recognised by the system's own
  # words for it, so any language works. Anything else did not start.
  $refused = (New-Object ComponentModel.Win32Exception 1223).Message
  if ($_.Exception.Message.Contains($refused)) { exit 1223 }
  [Console]::Error.WriteLine($_.Exception.Message)
  exit 9001
}
$null = $p.Handle
$p.WaitForExit()
exit $p.ExitCode
''';
