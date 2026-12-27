part of 'installer.dart';

/// The CPU in a Windows (PE) or Linux (ELF) program's header, or null for
/// anything else. 32-bit builds count as unknown, so only their file name can
/// warn about them.
String? headerArch(Uint8List b) {
  final d = ByteData.sublistView(b);
  if (b.length >= 0x14 &&
      b[0] == 0x7f &&
      b[1] == 0x45 &&
      b[2] == 0x4c &&
      b[3] == 0x46) {
    return switch (d.getUint16(0x12, Endian.little)) {
      0x3e => 'x64',
      0xb7 => 'arm64',
      _ => null,
    };
  }
  if (b.length < 0x40 || b[0] != 0x4d || b[1] != 0x5a) return null;
  final pe = d.getUint32(0x3c, Endian.little);
  if (pe + 6 > b.length || d.getUint32(pe, Endian.little) != 0x4550) {
    return null;
  }
  return switch (d.getUint16(pe + 4, Endian.little)) {
    0x8664 => 'x64',
    0xaa64 => 'arm64',
    _ => null,
  };
}

/// Reads `reg query /s` output over the Uninstall keys. Entries with no
/// display name are updates and components, not programs.
List<InstalledProgram> parseUninstallKeys(String output) {
  final programs = <InstalledProgram>[];
  var values = <String, String>{};
  void flush() {
    final name = values['DisplayName'];
    if (name != null && values['SystemComponent'] != '0x1') {
      final icon = values['DisplayIcon']?.split(',').first.replaceAll('"', '');
      programs.add(
        InstalledProgram(
          name: name,
          version: values['DisplayVersion'] ?? '',
          // Some installers write it in quotes.
          folder: values['InstallLocation']?.replaceAll('"', ''),
          executable: icon != null && icon.toLowerCase().endsWith('.exe')
              ? icon
              : null,
        ),
      );
    }
    values = {};
  }

  final value = RegExp(r'^\s+(\S.*?)\s{4}REG_\w+\s{4}(.*)$');
  for (final line in output.split(RegExp(r'\r?\n'))) {
    if (line.startsWith('HKEY_')) {
      flush();
    } else if (value.firstMatch(line) case final m?) {
      values[m[1]!] = m[2]!.trim();
    }
  }
  flush();
  return programs;
}

/// Reads lines from rpm (`name<tab>version`) or dpkg-query, which adds a status
/// first. Only `ii` is installed: `rc` is removed with its config left behind.
List<InstalledProgram> parsePackages(String output) => [
  for (final line in output.split('\n'))
    ...switch (line.split('\t')) {
      [final name, final version] || ['ii ', final name, final version] => [
        InstalledProgram(name: name, version: version.trim()),
      ],
      _ => const <InstalledProgram>[],
    },
];

/// Reads `system_profiler SPApplicationsDataType -json`.
/// Anything else reads as an empty list, which means this OS can't say.
List<InstalledProgram> parseMacApps(String output) {
  final Object? json;
  try {
    json = jsonDecode(output);
  } on FormatException {
    return const [];
  }
  if (json case {'SPApplicationsDataType': final List<Object?> apps}) {
    return [
      for (final a in apps)
        if (a case {'_name': final String name})
          InstalledProgram(
            name: name,
            version: (a as Map)['version'] as String? ?? '',
            folder: a['path'] as String?,
          ),
    ];
  }
  return const [];
}

/// A Linux menu entry. Exec is escaped twice, as the spec has it: once for
/// the quoted argument, once for the file's own string rules.
String desktopEntry(String name, String executable) {
  final exec = executable
      .replaceAllMapped(RegExp(r'["`$\\]'), (m) => '\\${m[0]}')
      .replaceAll(r'\', r'\\')
      .replaceAll('%', '%%')
      .replaceAll(RegExp(r'[\r\n]'), ' ');
  final folder = path
      .dirname(executable)
      .replaceAll(r'\', r'\\')
      .replaceAll(RegExp(r'[\r\n]'), ' ');
  return '[Desktop Entry]\n'
      'Type=Application\n'
      'Name=$name\n'
      'Exec="$exec"\n'
      'Path=$folder\n'
      'Terminal=false\n';
}

String _bare(String s) => s.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');

/// Whether a new file's only program, the one in [names], is an AppImage
/// taking over from the [saved] one. AppImages often carry their version in
/// their name, so the names rarely match.
bool renamedAppImage(List<String> names, String? saved) {
  bool appImage(String? name) =>
      name?.toLowerCase().endsWith('.appimage') ?? false;
  return names.length == 1 && appImage(names.single) && appImage(saved);
}

/// Whether [program] is named after [project]: the same name, or one that
/// begins with the project's whole words (`Foo Desktop` for `foo`). A shared
/// run of letters is not enough: `go` must not pick up Google Chrome.
bool namedAfter(String program, String project) {
  List<String> words(String s) => s
      .toLowerCase()
      .split(RegExp('[^a-z0-9]+'))
      .where((w) => w.isNotEmpty)
      .toList();
  final want = words(project);
  if (want.isEmpty) return false;
  return _bare(program) == _bare(project) ||
      words(program).take(want.length).join(' ') == want.join(' ');
}

/// Programs that could be [projectName], closest first.
List<InstalledProgram> matchPrograms(
  String projectName,
  List<InstalledProgram> programs,
) {
  final want = _bare(projectName);
  if (want.isEmpty) return const [];
  int rank(InstalledProgram p) {
    final name = _bare(p.name);
    if (name == want) return 0;
    return name.startsWith(want) ? 1 : 2;
  }

  return programs.where((p) => _bare(p.name).contains(want)).toList()
    ..sort((a, b) => rank(a).compareTo(rank(b)));
}

/// [app]'s program relative to its folder, with forward slashes. Null when it
/// has none there.
String? programOf(InstalledApp app) {
  final (folder, program) = (app.folder, app.executable);
  return folder == null || program == null || !path.isWithin(folder, program)
      ? null
      : path.split(path.relative(program, from: folder)).join('/');
}

/// Whether [kept] is a copy of the release [tag]. Its version can come from
/// the name of its folder, which can't hold every character of a tag.
bool isCopyOf(KeptVersion kept, String tag) =>
    safeName(kept.version) == safeName(tag);

/// The entry in [programs] that [app] is linked to, under its new name when
/// an update changed the version in it.
InstalledProgram? entryOf(InstalledApp? app, List<InstalledProgram> programs) =>
    app?.systemName == null
    ? null
    : programs.where((p) => p.name == app!.systemName).firstOrNull ??
          renamed(app!, programs);

/// Whether [program] is still in [listed], whatever its version is by now.
bool stillListed(InstalledProgram program, List<InstalledProgram> listed) {
  final want = _unversioned(program.name);
  return listed.any((p) => _unversioned(p.name) == want);
}

/// The entry [app] became when an update changed the version in its name:
/// the one with the same name otherwise, told apart by folder if need be.
InstalledProgram? renamed(InstalledApp app, List<InstalledProgram> programs) {
  final old = app.systemName;
  if (old == null) return null;
  final want = _unversioned(old);
  // Only the version may differ: "Git" is not "Git LFS", wherever it sits.
  final same = programs.where((p) => _unversioned(p.name) == want).toList();
  if (same.length == 1) return same.single;
  final folder = app.folder;
  if (folder == null) return null;
  final here = same
      .where((p) => p.folder != null && path.equals(p.folder!, folder))
      .toList();
  return here.length == 1 ? here.single : null;
}

/// [name] without its version numbers: "7-Zip 24.08 (x64)" and "7-Zip 25.00
/// (x64)" read the same. A number inside a word, as in x64, stays.
String _unversioned(String name) => name
    .toLowerCase()
    .replaceAll(RegExp(r'(?<![\w.-])v?\d+(\.\d+)*(?![\w.-])'), ' ')
    .replaceAll(RegExp(r'\bversion\b'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// What the system says now, applied to [app]. A stale string
/// is fine: only a change means something else updated the app.
InstalledApp reconcile(InstalledApp app, InstalledProgram program) =>
    program.version.isEmpty || program.version == app.systemVersion
    ? app.copyWith(systemName: program.name)
    : app.copyWith(
        version: program.version,
        systemName: program.name,
        systemVersion: program.version,
      );

/// The executable a user most likely means.
String? guessExecutable(List<String> files, String projectName) {
  if (files.isEmpty) return null;
  final want = _bare(projectName);
  int score(String f) {
    final name = _bare(path.posix.withoutExtension(path.posix.basename(f)));
    // A project called "updater" is not its own helper.
    final helper =
        name != want &&
        RegExp('unins|crash|helper|update|setup').hasMatch(name);
    return f.split('/').length + (name == want ? -20 : 0) + (helper ? 20 : 0);
  }

  return (files.toList()..sort((a, b) => score(a).compareTo(score(b)))).first;
}

/// [entries] with the one folder they all sit in removed: most archives wrap
/// everything in one, and [InstallService] installs without it.
List<String> withoutSharedFolder(List<String> entries) {
  final split = _split(entries);
  final wrapped = _isWrapped(split);
  return [
    for (final s in split)
      if (!wrapped) s.join('/') else if (s.length > 1) s.skip(1).join('/'),
  ];
}

List<List<String>> _split(List<String> entries) => [
  for (final e in entries) ?_partsOf(e),
];

/// The folders and name of an archive's [entry]. Null when it has none, or
/// when it could leave the app folder: an absolute path, a drive letter or
/// any `..`.
List<String>? _partsOf(String entry) {
  final name = entry.replaceAll(r'\', '/');
  final parts = name.split('/').where((s) => s.isNotEmpty && s != '.').toList();
  final leaves =
      name.startsWith('/') ||
      RegExp('^[A-Za-z]:').hasMatch(name) ||
      parts.contains('..');
  return leaves || parts.isEmpty ? null : parts;
}

bool _isWrapped(List<List<String>> split) =>
    split.isNotEmpty &&
    split.every((s) => s.first == split.first.first) &&
    split.any((s) => s.length > 1);

/// Reads GNU `tar -tvf`: Linux programs have no extension to go by, so a
/// program is a file its owner can run. Shared libraries often can be too.
List<String> programsInListing(String listing) {
  final entry = RegExp(r'^(\S+)\s+\S+\s+\d+\s+\S+\s+\S+\s+(.+)$');
  final names = <String>[];
  final programs = <String>[];
  for (final line in listing.split('\n')) {
    final m = entry.firstMatch(line.trim());
    if (m == null) continue;
    final (mode, name) = (m[1]!, m[2]!);
    names.add(name);
    if (RegExp(r'^-..x').hasMatch(mode) &&
        !RegExp(r'\.so(\.\d+)*$').hasMatch(name)) {
      programs.add(name);
    }
  }
  final wrapped = _isWrapped(_split(names));
  return [for (final s in _split(programs)) s.skip(wrapped ? 1 : 0).join('/')];
}
