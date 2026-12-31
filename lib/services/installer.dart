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
    show Target, archOf, archiveTypes, machineArch, otherCpu, runsOn, tarTypes;
import 'device.dart' show toolTimeout;
import 'downloads.dart' show diskFullFix, diskFullReason, isDiskFull, safeName;
import 'format.dart';

part 'installer_parsers.dart';
part 'installer_models.dart';

/// Beside the project's downloads: the unpacked app, and a copy of it from
/// before its last update, in a folder named after the version it holds. A
/// copy with a `.unfinished` file beside it has parts missing.
const appFolder = 'app';
const backupFolder = 'repo-updater-backups';
const _stagingFolder = '.repo-updater-staging';

/// Names the backup of an app whose version isn't known.
const _unknownVersion = 'older';

typedef Run =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments, {
      Map<String, String>? environment,
    });

Future<ProcessResult> _runTool(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
}) => Process.run(executable, arguments, environment: environment);

/// How long unpacking or copying a whole app may take.
const _unpackLimit = Duration(minutes: 30);

/// How long a silent installer may take, with its permission prompt. One still
/// open then is likely stuck, and would hold up every installer after it.
const _silentLimit = Duration(minutes: 30);

/// MainActivity's side of Android installs.
const androidInstaller = MethodChannel('repo_updater/install');

/// The apk_session plugin's side: the installs themselves, which the
/// background check runs too, where there is no MainActivity.
const _apkSessions = MethodChannel('repo_updater/apk');

typedef Android = Future<Object?> Function(String method, [Object? argument]);

Future<Object?> _askAndroid(String method, [Object? argument]) =>
    (method == 'install' || method == 'silent'
            ? _apkSessions
            : androidInstaller)
        .invokeMethod(method, argument);

/// Runs installs. Portable apps go in parallel, installers
/// one at a time. Jobs live in memory, so closing the app ends them.
class InstallService extends ChangeNotifier {
  InstallService({
    Run run = _runTool,
    String? os,
    String? arch,
    String? home,
    String applications = '/Applications',
    Android android = _askAndroid,
  }) : _run = run,
       _os = os ?? Platform.operatingSystem,
       _arch = arch ?? machineArch(),
       _home = home ?? Platform.environment['HOME'] ?? '',
       _applications = applications,
       _android = android;

  final Run _run;
  final String _os;

  /// `x64` or `arm64`; null for any other CPU, which skips the CPU check.
  final String? _arch;
  final String _home;
  final String _applications;
  final Android _android;

  /// What the install dialog calls the shortcut that is always made.
  String get menuShortcut =>
      _os == Os.linux ? 'App menu entry' : 'Start Menu shortcut';

  /// What the install dialog warns about before an installer runs.
  String get permissionNote => switch (_os) {
    Os.linux => 'Linux may ask for your password.',
    Os.macos =>
      'macOS may block it. How to allow it: open System Settings, then '
          'Privacy & Security, then choose Open Anyway.',
    Os.android => 'Android may ask you to confirm.',
    _ => 'Windows may ask for permission.',
  };

  /// Called once an app is in place, to take it into the library.
  FutureOr<void> Function(InstallRequest, InstalledApp)? onInstalled;

  /// Writes the library to disk. False when it could not. Null in tests that
  /// do not need one.
  Future<bool> Function()? saveLibrary;

  /// Called when an install with no dialog open to show it fails.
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
  String get _tar =>
      _os == Os.windows ? path.join(_system32, 'tar.exe') : 'tar';

  String get _reg =>
      _os == Os.windows ? path.join(_system32, 'reg.exe') : 'reg';

  String get _powershell =>
      path.join(_system32, 'WindowsPowerShell', 'v1.0', 'powershell.exe');

  /// Runs a tool, for at most [limit], so one that hangs can't hold a job all
  /// session. Null for what waits for a person, who may take any time.
  // The tool itself is left running, as Process.run gives no way to stop it.
  // One that hung while unpacking keeps its files open, and a retry fails
  // until it ends. Process.start could be stopped, if that ever happens.
  Future<ProcessResult> _exec(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    Duration? limit = toolTimeout,
  }) {
    final result = _run(executable, arguments, environment: environment);
    return limit == null
        ? result
        : result.timeout(
            limit,
            onTimeout: () => throw InstallFailure(
              'The system took too long to answer.',
              'Try again, or open the download folder and install it by hand.',
              details:
                  '${path.basename(executable)}: no answer in '
                  '${formatDuration(limit)}.',
            ),
          );
  }

  /// Values reach the script through [environment], never its text: names
  /// and paths come from hosts and archives.
  Future<ProcessResult> _script(
    String script,
    Map<String, String> environment, {
    Duration? limit = toolTimeout,
  }) => _exec(
    _powershell,
    ['-NoProfile', '-NonInteractive', '-Command', script],
    environment: environment,
    limit: limit,
  );

  /// Where [recycle] puts things, as the system names it.
  String get binName => _os == Os.windows ? 'Recycle Bin' : 'Trash';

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
        Os.windows => _script(_recycleScript, {'RU_PATHS': paths.join('\n')}),
        Os.macos => _exec('osascript', [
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
      Os.linux => _inspectLinux(file, name),
      Os.macos => _inspectMac(file, name),
      Os.android => _inspectAndroid(name),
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
      'Download the file for ${_cpus[here]} from the release instead.',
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
      'This file looks built for ${_cpus[arch]}, and this device has '
      '${_cpus[here]}.';

  static const _cpus = {
    'x64': 'an Intel or AMD (x64) processor',
    'arm64': 'a 64-bit ARM processor',
    'arm': 'a 32-bit ARM processor',
    'x86': 'a 32-bit Intel or AMD processor',
    otherCpu: 'another kind of processor',
  };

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
    if (_os != Os.windows) return true;
    final r = await _exec(_tar, ['-tf', file]);
    if (r.exitCode != 0) return true;
    const runnable = ['.exe', '.msi', '.bat', '.cmd', '.jar', '.ps1'];
    return '${r.stdout}'
        .split(RegExp(r'\r?\n'))
        .any((e) => runnable.any(e.trim().toLowerCase().endsWith));
  }

  Future<List<String>> _listPrograms(String file) async {
    final linux = _os == Os.linux;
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

  /// Everything the system lists as installed. An empty list reads as "can't
  /// say", not "all gone".
  Future<List<InstalledProgram>> listPrograms() async =>
      await _programs() ?? const [];

  /// [listPrograms], or null when the system's tool is missing or hung.
  Future<List<InstalledProgram>?> _programs() async {
    try {
      return await switch (_os) {
        Os.windows => _listRegistry(),
        Os.macos => _listMacApps(),
        Os.linux => _listPackages(),
        _ => Future.value(),
      };
    } on ProcessException {
      return null;
    } on InstallFailure {
      return null;
    }
  }

  Future<List<InstalledProgram>?> _listMacApps() async {
    final r = await _exec('system_profiler', [
      'SPApplicationsDataType',
      '-json',
    ]);
    return r.exitCode == 0 ? parseMacApps('${r.stdout}') : null;
  }

  Future<List<InstalledProgram>> _listRegistry() async {
    const uninstall = r'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall';
    const wow =
        r'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall';
    final found = <InstalledProgram>[];
    for (final key in ['HKLM\\$uninstall', 'HKLM\\$wow', 'HKCU\\$uninstall']) {
      final r = await _exec(_reg, ['query', key, '/s']);
      if (r.exitCode == 0) found.addAll(parseUninstallKeys('${r.stdout}'));
    }
    return found;
  }

  /// Whichever package database this distribution has. One that hangs is not
  /// answered for by the next: a Debian's rpm knows nothing.
  Future<List<InstalledProgram>?> _listPackages() async {
    const tools = [
      (
        'dpkg-query',
        ['-W', r'-f=${db:Status-Abbrev}\t${Package}\t${Version}\n'],
      ),
      ('rpm', ['-qa', '--qf', r'%{NAME}\t%{VERSION}\n']),
    ];
    List<InstalledProgram>? found;
    for (final (tool, arguments) in tools) {
      try {
        final r = await _exec(tool, arguments);
        if (r.exitCode == 0) found = parsePackages('${r.stdout}');
        if (found?.isNotEmpty ?? false) break;
      } on ProcessException {
        continue;
      }
    }
    return found;
  }

  /// Whether anything is running from inside [folder]. Null when the system's
  /// tool failed, so that can't be told.
  Future<bool?> isRunningFrom(String folder) async {
    if (_os == Os.android) return false;
    final r = _os == Os.windows
        ? await _script(
            r'Get-CimInstance Win32_Process | Where-Object ExecutablePath | '
            r'ForEach-Object { $_.ExecutablePath }',
            const {},
          )
        : await _exec('ps', ['axww', '-o', 'args=']);
    final prefix = '${path.normalize(folder).toLowerCase()}${path.separator}';
    // ps gives whole command lines, and a script's path comes after its
    // interpreter, so the folder can be anywhere in one.
    final found = '${r.stdout}'.split(RegExp(r'\r?\n')).any((line) {
      final text = line.trim().toLowerCase();
      return _os == Os.windows
          ? text.startsWith(prefix)
          : text.contains(prefix);
    });
    return found || r.exitCode == 0 ? found : null;
  }

  /// [watched] is false when no dialog is open to show the result.
  void start(InstallRequest request, {bool watched = true}) {
    final current = _jobs[request.projectId];
    if (current != null && current.status != InstallStatus.failed) return;
    _jobs[request.projectId] = InstallJob._(request, unattended: !watched);
    notifyListeners();
    _pump();
  }

  /// Takes back installs nobody asked for that still wait their turn.
  void dropUnattended() {
    final before = _jobs.length;
    _jobs.removeWhere(
      (_, j) => j.unattended && j.status == InstallStatus.queued,
    );
    if (_jobs.length != before) notifyListeners();
  }

  /// The dialog closed. A failure stays, so the card and Updates keep
  /// showing it.
  void leave(String projectId) {
    if (_jobs[projectId]?.status == InstallStatus.failed) {
      _jobs[projectId]!.watched = false;
      return;
    }
    dismiss(projectId);
  }

  /// The card's Dismiss, or Retry: a finished or failed job is forgotten.
  void dismiss(String projectId) {
    final job = _jobs[projectId];
    if (job == null) return;
    job.watched = false;
    // Unsure too: with the dialog gone no one can answer, and it would hold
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
        final (app, backup) = await _installPortable(job);
        await _handOver(app, backup, (a) => onInstalled?.call(job.request, a));
        _done(job);
      } else {
        await _runInstaller(job);
      }
    } on Object catch (e) {
      // A job left running would hold up every installer after it.
      _failed(job, _failureOf(e));
    }
  }

  InstallFailure _failureOf(Object e) => switch (e) {
    InstallFailure() => e,
    FileSystemException() => copyFailure(e, _os),
    ProcessException() => _blocked(e),
    _ => InstallFailure(
      'The install stopped unexpectedly.',
      'Try again, or run it from the download folder.',
      details: e.toString(),
    ),
  };

  void _finished(InstallJob job, InstalledApp app) {
    unawaited(Future.sync(() => onInstalled?.call(job.request, app)));
    _done(job);
  }

  void _done(InstallJob job) {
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

  InstallFailure _stillRunning(String projectName) => InstallFailure(
    'Close $projectName to continue.',
    'It has to be closed before its files can change.',
  );

  /// An empty staging folder in [folder], whatever a failed run left there.
  Future<Directory> _freshStaging(String folder) async {
    final staging = Directory(path.join(folder, _stagingFolder));
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);
    return staging;
  }

  /// Returns the app, and the copy of the version before that [_handOver]
  /// lets go of.
  Future<(InstalledApp, Directory?)> _installPortable(InstallJob job) async {
    final r = job.request;
    final app = Directory(path.join(r.folder, appFolder));
    final before = r.previous?.kind == AppKind.portable ? r.previous : null;
    if (before != null) await _mend(r.projectName, app, before.version);
    final exists = await app.exists();
    if (exists && (await isRunningFrom(app.path) ?? false)) {
      throw _stillRunning(r.projectName);
    }
    final Directory? backup;
    final back = await keptFor(r.tag, r.folder, before);
    if (back != null) {
      _step(job, 'Putting ${r.tag} back');
      backup = await _swapWithBackup(r.projectName, before!, back);
    } else {
      final staging = await _freshStaging(r.folder);
      try {
        _step(job, 'Unpacking');
        backup = await _replaceApp(job, await _unpack(r, staging), app);
      } finally {
        await _tryDelete(staging);
      }
    }
    // The new version is in place: from here on, what goes wrong is a warning.
    final executable =
        await _programIn(app, r.executable) ??
        await _programIn(app, back?.program);
    if (_os == Os.linux &&
        executable != null &&
        await _optional(() => _exec('chmod', ['+x', executable])) == null) {
      job.warning =
          "Repo Updater couldn't make the app runnable. Allow it to run in "
          "its file's properties.";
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
    final installed = InstalledApp(
      kind: AppKind.portable,
      version: r.tag,
      folder: app.path,
      executable: executable,
      shortcuts: shortcuts,
      // Only shortcuts that were checked can say the choice changed.
      desktop: r.keepShortcuts && (r.previous?.shortcuts.isNotEmpty ?? false)
          ? shortcuts.any((s) => !_inMenu(s))
          : r.desktop,
      kept: switch (before) {
        null => null,
        // The same version again: the other one stays the one to go back to.
        InstalledApp(:final kept?) when isCopyOf(_versionOf(before), r.tag) =>
          kept,
        _ => _versionOf(before),
      },
    );
    return (installed, backup);
  }

  /// The backup of [app] that installing [tag] in [project] puts back, with
  /// the saves it was last used with, instead of unpacking that version over
  /// newer ones. Null when there is none.
  Future<KeptVersion?> keptFor(
    String tag,
    String project,
    InstalledApp? app,
  ) async {
    final folder = app?.folder;
    if (folder == null || !path.equals(folder, path.join(project, appFolder))) {
      return null;
    }
    final kept = await backupOf(app!);
    return kept != null && isCopyOf(kept, tag)
        ? KeptVersion(tag, program: kept.program)
        : null;
  }

  KeptVersion _versionOf(InstalledApp app) =>
      KeptVersion(app.version, program: programOf(app));

  /// The version from before [app] that [restore] can put back. Null when its
  /// copy has gone or has parts missing.
  Future<KeptVersion?> backupOf(InstalledApp app) async {
    final folder = app.folder;
    if (app.kind != AppKind.portable || folder == null) return null;
    final project = path.dirname(folder);
    try {
      final kept = app.kept ?? await _unnoted(project, app);
      if (kept == null) return null;
      final backup = _backupFor(project, kept.version);
      final whole =
          await backup.exists() &&
          !await _unfinished(backup).exists() &&
          (kept.program == null ||
              await _programIn(backup, kept.program) != null);
      // The same version installed again: there is nothing to go back to.
      final other = !path.equals(
        backup.path,
        _backupFor(project, app.version).path,
      );
      return whole && other ? kept : null;
    } on FileSystemException {
      return null;
    }
  }

  /// What the one backup in [project] holds, going by its folder's name, for
  /// an [app] last updated before that was noted.
  Future<KeptVersion?> _unnoted(String project, InstalledApp app) async {
    final root = Directory(path.join(project, backupFolder));
    if (!await root.exists()) return null;
    final backups = (await root.list().toList()).whereType<Directory>();
    if (backups.length != 1) return null;
    final name = path.basename(backups.single.path);
    return name == _unknownVersion
        ? null
        : KeptVersion(name, program: programOf(app));
  }

  /// Puts [to], which [backupOf] found, back in place of [app]. The two change
  /// places by a rename, so nothing is copied over, and [app] becomes the
  /// backup. [record] takes the restored app into the library, once more when
  /// its shortcuts changed. Whatever goes wrong is an [InstallFailure].
  Future<({InstalledApp app, String? warning})> restore({
    required String projectId,
    required String projectName,
    required InstalledApp app,
    required KeptVersion to,
    required FutureOr<void> Function(InstalledApp) record,
  }) async {
    final before = _jobs[projectId];
    if (before != null && before.status != InstallStatus.failed) {
      throw InstallFailure(
        '$projectName is being installed.',
        'Wait until that is done, then try again.',
      );
    }
    final appPath = app.folder;
    if (appPath == null) throw _noBackup(to);
    final project = path.dirname(appPath);
    // A job, so no install of the same app starts meanwhile.
    final job = InstallJob._(
      InstallRequest(
        projectId: projectId,
        projectName: projectName,
        file: _backupFor(project, to.version).path,
        tag: to.version,
        folder: project,
        kind: AppKind.portable,
        executable: to.program,
        keepShortcuts: true,
        previous: app,
      ),
      unattended: false,
      restoring: true,
    )..status = InstallStatus.running;
    _jobs[projectId] = job;
    notifyListeners();
    try {
      final folder = Directory(appPath);
      await _mend(projectName, folder, app.version);
      final backup = await _swapWithBackup(projectName, app, to);
      final executable = await _programIn(folder, to.program);
      var restored = InstalledApp(
        kind: AppKind.portable,
        version: to.version,
        folder: folder.path,
        executable: executable,
        shortcuts: app.shortcuts,
        desktop: app.desktop,
        kept: _versionOf(app),
      );
      // Before the shortcuts, which can take seconds.
      await _handOver(restored, backup, record);
      if (executable != null) {
        final shortcuts = await _shortcuts(job, executable);
        if (!listEquals(shortcuts, app.shortcuts)) {
          restored = restored.copyWith(shortcuts: shortcuts);
          await record(restored);
        }
      }
      _jobs.remove(projectId);
      return (app: restored, warning: job.warning);
    } on Object catch (e) {
      // An install that failed before this is still worth showing.
      before == null ? _jobs.remove(projectId) : _jobs[projectId] = before;
      throw _failureOf(e);
    } finally {
      notifyListeners();
    }
  }

  InstallFailure _noBackup(KeptVersion to) => InstallFailure(
    'The backup of ${to.version} is gone or has parts missing.',
    'Download ${to.version} from the Releases tab and install that.',
  );

  /// Swaps the folders of [app] and its backup [to], and returns where [app]
  /// went. [_mend] can tell every step of it from the next.
  Future<Directory> _swapWithBackup(
    String projectName,
    InstalledApp app,
    KeptVersion to,
  ) async {
    final kept = await backupOf(app);
    if (kept == null || !isCopyOf(kept, to.version)) throw _noBackup(to);
    final current = Directory(app.folder!);
    final project = path.dirname(current.path);
    final backup = _backupFor(project, to.version);
    final replaced = _backupFor(project, app.version);
    final exists = await current.exists();
    if (exists) {
      final running = await isRunningFrom(current.path);
      // Outside Windows a running app's folder can be renamed, and the app
      // then goes on saving into the one that takes its place.
      if (running == null) {
        throw InstallFailure(
          "Repo Updater can't tell whether $projectName is running.",
          'Close it, then try again.',
        );
      }
      if (running) throw _stillRunning(projectName);
    }
    // The app is half new, so it must not take the place of that copy.
    if (await _neededBackup(project, app) != null) {
      throw InstallFailure(
        'The last update of $projectName stopped half way.',
        'Run that update again first, then go back to ${to.version}.',
      );
    }
    await _discard(replaced);
    if (await _unfinished(replaced).exists()) {
      throw const InstallFailure(
        "An old backup couldn't be deleted.",
        'Close anything using the download folder, then try again.',
      );
    }
    await _needed(
      replaced,
    ).writeAsString('${path.basename(backup.path)}\n', flush: true);
    try {
      if (exists) await current.rename(replaced.path);
      await backup.rename(current.path);
    } on FileSystemException catch (e) {
      try {
        await _mend(projectName, current, app.version);
      } on Object {
        final why = copyFailure(e, _os);
        throw InstallFailure(
          why.reason,
          '${app.version} is safe in ${replaced.path}. Try again, and it is '
          'put back first.',
          details: why.details,
        );
      }
      rethrow;
    }
    return replaced;
  }

  /// Has [record] take [app] into the library, then lets go of the mark on
  /// [backup] and of every backup but the one to go back to. Not before the library is on disk: until then the
  /// next start finds the version before listed as installed.
  Future<void> _handOver(
    InstalledApp app,
    Directory? backup,
    FutureOr<void> Function(InstalledApp) record,
  ) async {
    await record(app);
    if (backup == null || !(await saveLibrary?.call() ?? true)) return;
    await _tryDelete(_needed(backup));
    final kept = app.kept == null
        ? backup
        : Directory(path.join(backup.parent.path, safeName(app.kept!.version)));
    await _discardOthers(await kept.exists() ? kept : backup);
  }

  final _mending = <String, Future<void>>{};

  /// Undoes a swap that a crash or a held file cut short, so that [version],
  /// the one the library has as installed, is back in [current].
  ///
  /// What this relies on: at every moment that version is either in [current]
  /// or whole in the backups under its own name, and while [current] may hold
  /// anything else, the mark beside its backup says so. Everything that
  /// changes [current] calls this first.
  Future<void> _mend(String projectName, Directory current, String version) =>
      _mending[current.path] ??= _undoSwap(projectName, current, version)
          .whenComplete(() {
            // Not returned: it is this very future, which would wait on itself.
            unawaited(_mending.remove(current.path));
          });

  Future<void> _undoSwap(
    String projectName,
    Directory current,
    String version,
  ) async {
    final mine = _backupFor(path.dirname(current.path), version);
    final mark = _needed(mine);
    final written = await mark.exists() ? await mark.readAsString() : '';
    // One cut short has no line end, and then nothing had moved yet.
    final swappedWith = written.endsWith('\n') ? written.trimRight() : '';
    if (swappedWith.isNotEmpty) {
      final other = Directory(path.join(mine.parent.path, swappedWith));
      // Both moves were made.
      if (await current.exists() && !await other.exists()) {
        if (await isRunningFrom(current.path) ?? true) {
          throw _stillRunning(projectName);
        }
        await current.rename(other.path);
      }
    }
    final stranded =
        !await current.exists() &&
        await mine.exists() &&
        !await _unfinished(mine).exists();
    if (stranded) await mine.rename(current.path);
    // Without a name it is from an update, and the app is still half new.
    if (stranded || swappedWith.isNotEmpty) await _tryDelete(mark);
  }

  /// Whether [app]'s folder is there, after putting back a version whose swap
  /// was cut short. One that can't be put back yet is there too, only held.
  Future<bool> present(
    String projectId,
    String projectName,
    InstalledApp app,
  ) async {
    final folder = Directory(app.folder!);
    if (app.kind != AppKind.portable) return folder.exists();
    // The job itself has the folder away for a moment.
    if (_jobs[projectId]?.status == InstallStatus.running) return true;
    try {
      await _mend(projectName, folder, app.version);
    } on FileSystemException {
      return true;
    } on ProcessException {
      return true;
    } on InstallFailure {
      return true;
    }
    return folder.exists();
  }

  /// The program at [relative] in [app]. Null when it isn't there, as when
  /// the archive holds no program, or when its path or a link leads out of
  /// the app: that file isn't the release's.
  Future<String?> _programIn(Directory app, String? relative) async {
    if (relative == null) return null;
    final program = path.joinAll([app.path, ...relative.split('/')]);
    if (!path.isWithin(app.path, program) || !await File(program).exists()) {
      return null;
    }
    // Nothing is linked there: [_overlay] leaves links out.
    if (_os == Os.windows) return program;
    try {
      final real = await File(program).resolveSymbolicLinks();
      final root = await app.resolveSymbolicLinks();
      return path.isWithin(root, real) ? program : null;
    } on FileSystemException {
      return null;
    }
  }

  /// Unpacks into [staging] and returns where the app's files start. A lone
  /// program is copied, since it has nothing to unpack. An odd path in an
  /// archive can unpack elsewhere than its list says, so the program picked
  /// from that list has to be there.
  Future<Directory> _unpack(InstallRequest r, Directory staging) async {
    final name = r.file.toLowerCase();
    if (name.endsWith('.exe') || name.endsWith('.appimage')) {
      await File(r.file).copy(path.join(staging.path, path.basename(r.file)));
      return staging;
    }
    final result = await _exec(_tar, [
      '-xf',
      r.file,
      '-C',
      staging.path,
    ], limit: _unpackLimit);
    if (result.exitCode != 0) {
      throw _corruptFile(result);
    }
    final entries = await staging.list(followLinks: false).toList();
    final root = entries.length == 1 && entries.single is Directory
        ? entries.single as Directory
        : staging;
    final program = r.executable;
    if (program != null &&
        !await File(
          path.joinAll([root.path, ...program.split('/')]),
        ).exists()) {
      throw const InstallFailure(
        "The app's program is missing from this file.",
        _byHand,
      );
    }
    return root;
  }

  /// Copies the new files in [source] over [app], or puts [app] back when that
  /// fails. Returns the backup of [app] as it was before, still marked, or
  /// null when there was none.
  Future<Directory?> _replaceApp(
    InstallJob job,
    Directory source,
    Directory app,
  ) async {
    final r = job.request;
    final exists = await app.exists();
    var backup = await _neededBackup(r.folder, r.previous);
    if (!exists && backup != null) {
      // The half new app it was needed for is gone.
      await _tryDelete(_needed(backup));
      backup = null;
    }
    final kept = backup != null;
    if (exists && !kept) {
      _step(job, 'Backing up the current version');
      backup = await _backup(app, r);
    }
    _step(job, 'Copying the new files');
    final added = <String>[];
    final replaced = <String>[];
    try {
      if (backup != null) await _needed(backup).create();
      await _overlay(source, app, added: added, replaced: replaced);
    } on Object {
      final restored = await _undo(added, replaced, backup, app);
      // Undoing this try mends nothing an earlier one left half new.
      if (restored && backup != null && !kept) await _discard(backup);
      rethrow;
    }
    return backup;
  }

  /// Deletes every backup but [backup]. Best effort: the new version is in
  /// place by now.
  Future<void> _discardOthers(Directory backup) async {
    try {
      // Listed first: deleting while listing isn't safe everywhere.
      for (final e in await backup.parent.list().toList()) {
        // A mark can be all that is left of a backup.
        final other = e is File ? path.withoutExtension(e.path) : e.path;
        if (!path.equals(other, backup.path)) await _discard(Directory(other));
      }
    } on FileSystemException {
      // The next update tries again.
    }
  }

  /// Beside a backup that is being made or deleted, so one with parts missing
  /// is never trusted.
  File _unfinished(Directory backup) => File('${backup.path}.unfinished');

  /// Beside the installed version's backup from before the app's files change
  /// until they are all back, or the library has the new version. Empty, it
  /// says the app may be half new and this backup is the only whole copy.
  /// Written by a swap, its one line names the backup that the app folder may
  /// hold.
  File _needed(Directory backup) => File('${backup.path}.needed');

  /// The backup an earlier try in [folder] still needs: [app]'s, or whatever
  /// its version when that isn't known.
  Future<Directory?> _neededBackup(String folder, InstalledApp? app) async {
    Future<bool> needed(Directory backup) async =>
        await backup.exists() &&
        await _needed(backup).exists() &&
        !await _unfinished(backup).exists();
    if (app != null) {
      final own = _backupFor(folder, app.version);
      return await needed(own) ? own : null;
    }
    final root = Directory(path.join(folder, backupFolder));
    if (!await root.exists()) return null;
    for (final e in await root.list().toList()) {
      if (e is Directory && await needed(e)) return e;
    }
    return null;
  }

  Directory _backupFor(String project, String version) =>
      Directory(path.join(project, backupFolder, safeName(version)));

  /// Copies [app] to a folder named after its version, in place of any copy
  /// already there: the app may have new saves since.
  Future<Directory> _backup(Directory app, InstallRequest r) async {
    final backup = _backupFor(r.folder, r.previous?.version ?? _unknownVersion);
    await _unfinished(backup).create(recursive: true);
    if (await backup.exists()) await backup.delete(recursive: true);
    await _overlay(app, backup);
    await _unfinished(backup).delete();
    return backup;
  }

  /// Deletes [backup] and its marks. Best effort: one that is held stays,
  /// marked as unfinished.
  Future<void> _discard(Directory backup) async {
    try {
      if (await backup.exists()) await _unfinished(backup).create();
    } on FileSystemException {
      return;
    }
    await _tryDelete(_needed(backup));
    await _tryDelete(backup);
    if (!await backup.exists()) await _tryDelete(_unfinished(backup));
  }

  /// Puts [app] back after a copy that failed: [added] goes, then what was
  /// [replaced] returns from [backup]. Nothing else does, since a kept backup
  /// can hold older saves. Best effort, so the first error is the one
  /// reported. Returns whether all of it was put back.
  Future<bool> _undo(
    List<String> added,
    List<String> replaced,
    Directory? backup,
    Directory app,
  ) async {
    var whole = true;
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
        whole = false;
      }
    }
    if (backup == null) return whole;
    for (final target in replaced) {
      final saved = path.join(
        backup.path,
        path.relative(target, from: app.path),
      );
      try {
        final type = await FileSystemEntity.type(saved, followLinks: false);
        final entry = switch (type) {
          FileSystemEntityType.directory => Directory(saved),
          FileSystemEntityType.link => Link(saved),
          FileSystemEntityType.file => File(saved),
          _ => null,
        };
        if (entry == null) {
          whole = false;
          continue;
        }
        await _put(entry, target);
        if (entry is Directory) await _overlay(entry, Directory(target));
      } on FileSystemException {
        // The backup stays on disk to restore by hand.
        whole = false;
      }
    }
    return whole;
  }

  /// Copies [from] over [to]. Anything only in [to], like saves, stays. Notes
  /// what did not exist before in [added], and what did in [replaced].
  Future<void> _overlay(
    Directory from,
    Directory to, {
    List<String>? added,
    List<String>? replaced,
  }) async {
    await to.create(recursive: true);
    await for (final entry in from.list(recursive: true, followLinks: false)) {
      // Making links on Windows needs a privilege most users don't have.
      if (entry is Link && _os == Os.windows) continue;
      final target = path.join(
        to.path,
        path.relative(entry.path, from: from.path),
      );
      final before = await FileSystemEntity.type(target, followLinks: false);
      if (before == FileSystemEntityType.notFound) {
        added?.add(target);
      } else if (entry is! Directory ||
          before != FileSystemEntityType.directory) {
        replaced?.add(target);
      }
      await _put(entry, target);
    }
  }

  /// Copies [entry] itself to [target], in place of what is there. A folder
  /// comes without what is in it.
  Future<void> _put(FileSystemEntity entry, String target) async {
    await _makeWayFor(entry, target);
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
    if (_os != Os.windows && _os != Os.linux) return const [];
    _step(job, 'Adding shortcuts');
    final previous = r.previous?.shortcuts ?? const <String>[];
    if (r.keepShortcuts) {
      final kept = <String>[];
      for (final link in previous) {
        if (await File(link).exists() &&
            await _writeShortcut(r.projectName, executable, link)) {
          kept.add(link);
        } else if (await File(link).exists()) {
          job.warning ??= _noShortcut;
        }
      }
      return kept;
    }
    for (final old in previous) {
      try {
        if (await File(old).exists()) await File(old).delete();
      } on FileSystemException {
        job.warning ??= "An old shortcut couldn't be removed.";
      }
    }
    if (_os == Os.linux) return _desktopEntries(job, executable);
    // The owner from `host:owner/name`, for when another project already has
    // the plain name.
    final owner = r.projectId.split(':').last.split('/').reversed.skip(1);
    final made = <String>[];
    for (final desktop in [false, if (r.desktop) true]) {
      final result = await _optional(
        () => _script(_shortcutScript, {
          'RU_NAME': safeName(r.projectName),
          'RU_ALT': safeName(
            owner.isEmpty ? r.projectName : '${r.projectName} (${owner.first})',
          ),
          'RU_APP': path.join(r.folder, appFolder) + path.separator,
          'RU_TARGET': executable,
          'RU_DESKTOP': desktop ? '1' : '',
        }),
      );
      final link = '${result?.stdout ?? ''}'.trim();
      if (link.isNotEmpty) {
        made.add(link);
      } else {
        job.warning ??= _noShortcut;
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
      if (_os == Os.windows || _os == Os.linux) {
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
    if (_os == Os.linux) {
      try {
        await File(
          link,
        ).writeAsString(desktopEntry(safeName(projectName), executable));
      } on FileSystemException {
        return false;
      }
      // A Desktop entry only opens when marked runnable; the menu opens it
      // all the same.
      await _optional(() => _exec('chmod', ['+x', link]));
      return true;
    }
    final result = await _optional(
      () =>
          _script(_shortcutScript, {'RU_LINK': link, 'RU_TARGET': executable}),
    );
    return result != null;
  }

  /// Menu entries sit in a folder of their own; anything else is the Desktop.
  bool _inMenu(String link) =>
      path.basename(path.dirname(link)) ==
      (_os == Os.linux ? 'applications' : 'Repo Updater');

  Future<List<String>> _desktopEntries(
    InstallJob job,
    String executable,
  ) async {
    final r = job.request;
    // An empty HOME would put the entries wherever the app was started.
    if (_home.isEmpty) {
      job.warning ??= _noShortcut;
      return const [];
    }
    final made = <String>[];
    // By id: two repos can share a name, and each deletes its own on update.
    final fileName = 'repo-updater-${safeName(r.projectId)}.desktop';
    for (final folder in [
      path.join(_home, '.local', 'share', 'applications'),
      if (r.desktop) await _desktopFolder(),
    ]) {
      final link = path.join(folder, fileName);
      try {
        await Directory(folder).create(recursive: true);
      } on FileSystemException {
        // Writing the entry says so.
      }
      if (await _writeShortcut(r.projectName, executable, link)) {
        made.add(link);
      } else {
        job.warning ??= _noShortcut;
      }
    }
    return made;
  }

  /// The desktop as the system names it, which a translated system does in
  /// its own language. xdg-user-dir answers the home folder itself when no
  /// desktop is set.
  Future<String> _desktopFolder() async {
    final r = await _optional(() => _exec('xdg-user-dir', ['DESKTOP']));
    final named = '${r?.stdout ?? ''}'.trim();
    return named.isNotEmpty && named != _home
        ? named
        : path.join(_home, 'Desktop');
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
            ], limit: _unpackLimit)
          : await _exec('ditto', [
              '-x',
              '-k',
              r.file,
              staging.path,
            ], limit: _unpackLimit);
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
      if (await isRunningFrom(target) ?? false) {
        throw _stillRunning(r.projectName);
      }
      _step(job, 'Copying to Applications');
      await _swapIn(source, target);
      final version = await _optional(
        () => _exec('defaults', [
          'read',
          path.join(target, 'Contents', 'Info'),
          'CFBundleShortVersionString',
        ]),
      );
      return InstalledProgram(
        name: path.basenameWithoutExtension(target),
        version: '${version?.stdout ?? ''}'.trim(),
        folder: target,
      );
    } finally {
      final detached =
          !dmg ||
          await _optional(
                () => _exec('hdiutil', ['detach', mount, '-force']),
              ) !=
              null;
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
    final copied = await _exec('ditto', [
      source.path,
      fresh.path,
    ], limit: _unpackLimit);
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

  /// What [run] answered, or null when it failed, is missing or hung. For
  /// steps that must not turn a finished job into a failed one.
  Future<ProcessResult?> _optional(Future<ProcessResult> Function() run) async {
    try {
      final r = await run();
      return r.exitCode == 0 ? r : null;
    } on ProcessException {
      return null;
    } on InstallFailure {
      return null;
    }
  }

  /// For cleanup, which must not turn a finished job into a failed one.
  Future<void> _tryDelete(FileSystemEntity entry) async {
    try {
      if (await entry.exists()) await entry.delete(recursive: true);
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
      ], limit: null);
      if (result.exitCode != 127) return result;
    } on ProcessException {
      // No pkexec here.
    }
    return _exec('xdg-open', [r.file], limit: null);
  }

  /// Files Android wanted a confirmation for when no one was there to give
  /// it, so the same file isn't copied to Android again after every check.
  // ponytail: forgotten with the app, so a background check tries such a file
  // once per run. Keep it in the library if that ever costs battery.
  final _asksFor = <String>{};

  /// Whether Android may update an app with no confirmation: on Android 12
  /// and later, one that Repo Updater installed last. Named by its [package],
  /// or by the [file] that updates it. Android has the last word when the
  /// update runs.
  Future<bool> updatesSilently({String? package, String? file}) async {
    if (_os != Os.android || _asksFor.contains(file)) return false;
    try {
      return await _android('silent', {'package': package, 'file': file}) ==
          true;
    } on PlatformException {
      return false;
    }
  }

  /// Android installs it and says how that ended. It asks the user first
  /// unless it may update the app without, and an install nobody is watching
  /// is taken back instead.
  Future<void> _installApk(InstallJob job) async {
    final r = job.request;
    Object? package;
    try {
      if (!job.unattended && await _android('canInstall') != true) {
        await _android('allowInstalls');
        throw const InstallFailure(
          'Allow Repo Updater to install apps.',
          'Turn on Allow from this source, come back, and press Retry.',
        );
      }
      job.status = InstallStatus.waiting;
      _step(job, 'Waiting for Android');
      final run = _android('install', {'file': r.file, 'ask': !job.unattended});
      // With its question open, it waits for a person, who may take any time.
      package = await (job.unattended ? run.timeout(_silentLimit) : run);
    } on PlatformException catch (e) {
      // The app is in use and updating it would close it. Nobody asked for
      // this install, so it waits, and the next check tries again.
      if (e.code == 'busy') return _drop(job);
      throw _apkFailure(e);
    } on TimeoutException {
      // Android never answered: it waits for the user like one it asks about.
      package = null;
    }
    if (package == null) {
      if (!job.unattended) {
        throw const InstallFailure(
          "Android couldn't show its question.",
          'Open Repo Updater and try again.',
        );
      }
      // Left as it was, ready to install, for the user to start.
      _asksFor.add(r.file);
      return _drop(job);
    }
    _finished(
      job,
      _installerApp(
        r,
        package == '' ? null : InstalledProgram(name: '$package'),
      ),
    );
  }

  /// Forgets [job] with no result: its file stays ready to install.
  void _drop(InstallJob job) {
    _jobs.remove(job.request.projectId);
    notifyListeners();
    _pump();
  }

  /// Why Android turned an APK down, from the status the plugin names.
  InstallFailure _apkFailure(PlatformException e) {
    final (reason, fix) = switch (e.code) {
      // Android's own question was answered with Cancel.
      'aborted' => (
        'The install was cancelled.',
        'Try again when you are ready.',
      ),
      'conflict' => (
        "This file can't replace the app that is installed.",
        'It may be signed by someone else. Uninstall the app, then try again.',
      ),
      'storage' => (diskFullReason, diskFullFix),
      'incompatible' => (
        "This file doesn't work on this device.",
        'Pick another file from the release.',
      ),
      'invalid' => (
        "Android couldn't use this file.",
        'It may be damaged, or older than the app that is installed. '
            'Download it again.',
      ),
      _ => (
        'Android blocked this install.',
        "Check the device's security settings and try again.",
      ),
    };
    return InstallFailure(reason, fix, details: e.message ?? e.code);
  }

  Future<ProcessResult> _startInstaller(InstallRequest r) => switch (r.type) {
    InstallerType.deb || InstallerType.rpm => _installPackage(r),
    InstallerType.pkg => _exec('open', ['-W', r.file], limit: null),
    _ => _script(elevatedScript, _launch(r), limit: null),
  };

  Future<void> _runInstaller(InstallJob job) async {
    final r = job.request;
    if (r.type == InstallerType.apk) return _installApk(job);
    final macApp = r.type == InstallerType.macApp;
    final before = macApp ? null : await _programs();
    final folder = r.previous?.folder;
    if (folder != null &&
        folder.isNotEmpty &&
        !_shared(folder, r.previous?.systemName, before ?? const []) &&
        (await isRunningFrom(folder) ?? false)) {
      throw _stillRunning(r.projectName);
    }
    if (macApp) {
      return _finished(job, _installerApp(r, await _installMacApp(job)));
    }
    job.status = InstallStatus.waiting;
    _step(job, 'Waiting for the installer');
    final run = _startInstaller(r);
    final ProcessResult result;
    try {
      // With its window open, it waits for a person, who may take any time.
      final silent = r.silent && (r.type?.silent ?? false);
      result = await (silent ? run.timeout(_silentLimit) : run);
    } on TimeoutException {
      return _finished(job, _installerApp(r, await _stuck(r, before)));
    }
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
    final unlinked = r.previous?.unlinked ?? false;
    final (program, candidates) = _found(r, before, await listPrograms());
    if (candidates.isNotEmpty) {
      return _finished(
        job,
        InstalledApp(
          kind: AppKind.installer,
          type: r.type,
          version: r.tag,
          candidates: candidates,
          unlinked: unlinked,
        ),
      );
    }
    // Never linked, it is no surprise that nothing was found.
    final expected = unlinked && !_exitProvesNothing(r);
    if (program == null && job.watched && !expected) {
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
    // With no dialog open there is no one to ask, and it exited cleanly.
    _finished(job, _installerApp(r, program));
  }

  /// What a silent installer that never ended has installed. It is left
  /// running: one that opened its app and waits for it has done its work, and
  /// stopping it could close the app too. Anything else may have updated
  /// itself meanwhile, so only a change to the app's own entry counts.
  Future<InstalledProgram> _stuck(
    InstallRequest r,
    List<InstalledProgram>? before,
  ) async {
    final changed = _changed(before, await listPrograms());
    final previous = r.previous;
    final neverLinked =
        previous?.systemName == null && !(previous?.unlinked ?? false);
    final program = neverLinked
        ? changed.where((p) => namedAfter(p.name, r.projectName)).firstOrNull
        : entryOf(previous, changed);
    if (program != null) return program;
    throw InstallFailure(
      "The installer didn't finish within ${_silentLimit.inMinutes} minutes.",
      'If it is asking for something, answer it. If not, restart your PC and '
          'try again.',
    );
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

  /// `open -W` and `xdg-open` end cleanly whatever the user did, so only a
  /// change in the system's list shows anything installed.
  bool _exitProvesNothing(InstallRequest r) =>
      (r.type?.isPackage ?? false) || r.type == InstallerType.pkg;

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

  /// What is new in [after], or has another version. Nothing when [before]
  /// isn't known.
  List<InstalledProgram> _changed(
    List<InstalledProgram>? before,
    List<InstalledProgram> after,
  ) {
    if (before == null) return const [];
    String entry(InstalledProgram p) => '${p.name}|${p.version}';
    final known = {...before.map(entry)};
    // Windows can list one program under two keys.
    return after.where((p) => known.add(entry(p))).toList();
  }

  /// What to link after the installer ran. Comparing with [before] finds apps
  /// named differently from their repo. When several changed, which one it is
  /// can't be told: then there are candidates to ask about instead of a
  /// program. An app the user left unlinked stays so, whatever changed.
  (InstalledProgram?, List<InstalledProgram> candidates) _found(
    InstallRequest r,
    List<InstalledProgram>? before,
    List<InstalledProgram> after,
  ) {
    final changed = _changed(before, after);
    // The program linked before is known, whatever else changed meanwhile.
    final updated = entryOf(r.previous, changed);
    if (updated != null) return (updated, const []);
    final linked = entryOf(r.previous, after);
    if (linked != null) {
      return (_exitProvesNothing(r) ? null : linked, const []);
    }
    final unlinked = r.previous?.unlinked ?? false;
    if (changed.length == 1 && !unlinked) return (changed.single, const []);
    if (changed.isNotEmpty) {
      return (
        null,
        {...matchPrograms(r.projectName, changed), ...changed}.toList(),
      );
    }
    if (unlinked || _exitProvesNothing(r)) return (null, const []);
    // A looser match would link somebody else's program.
    final named = matchPrograms(
      r.projectName,
      after,
    ).where((p) => namedAfter(p.name, r.projectName)).firstOrNull;
    return (named, const []);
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
        // Still not answered when this install tells nothing new.
        candidates: program == null
            ? r.previous?.candidates ?? const []
            : const [],
        unlinked: program == null && (r.previous?.unlinked ?? false),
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
