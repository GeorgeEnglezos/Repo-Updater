import 'dart:ffi' show Abi;
import 'dart:io' show Platform;

import '../models/project.dart';
import 'device.dart' show isAndroid;
import 'maturity.dart' show bareVersion;

/// The device a download is for.
class Target {
  const Target(this.os, this.arch);

  /// `windows`, `linux`, `macos` or `android`.
  final String os;

  /// `x64`, `arm64` or `arm` (32-bit, old phones).
  final String arch;
}

/// This machine's CPU, or null when it is neither x64 nor ARM64. An x64 build
/// of this app also runs on ARM Windows, so Windows' own CPU name wins there.
// An x64-only build under Rosetta on a Mac still reads x64; ask
// sysctl.proc_translated if the macOS build ever stops being universal.
String? machineArch() {
  final cpu = Platform.environment['PROCESSOR_IDENTIFIER'] ?? '';
  if (Platform.isWindows && cpu.startsWith('ARM')) return 'arm64';
  final abi = Abi.current().toString();
  if (abi.endsWith('_x64')) return 'x64';
  if (abi.endsWith('_arm64')) return 'arm64';
  return null;
}

/// This device, from the running platform and CPU.
Target currentTarget() => Target(
  // The flag, so tests can stand in for a phone.
  isAndroid ? Os.android : Platform.operatingSystem,
  machineArch() ?? (Abi.current().toString().endsWith('_arm') ? 'arm' : 'x64'),
);

/// The device to pick [os] files for: this one when it runs [os], else that
/// OS on its usual CPU.
Target targetFor(String os) {
  final here = currentTarget();
  if (os == here.os) return here;
  return Target(os, os == Os.android || os == Os.ios ? 'arm64' : 'x64');
}

class AssetPick {
  const AssetPick({this.asset, this.candidates = const [], this.os});

  /// The OS these files were picked for; null when nothing was picked.
  final String? os;

  /// The chosen file, or null when none fits or the choice is ambiguous.
  final Asset? asset;

  /// Every file that fits this device, best first (for the asset picker).
  final List<Asset> candidates;

  /// More than one file fits equally well, so the user has to choose.
  bool get ambiguous => asset == null && candidates.length > 1;

  /// What to suggest: the chosen file, or else the most downloaded one. Equal
  /// counts fall back to the shortest name, because extras like `-pgo` or
  /// `-debug` mark special builds.
  Asset? get recommended =>
      asset ??
      (candidates.isEmpty
          ? null
          : candidates.reduce(
              (a, b) => a.downloads != b.downloads
                  ? (b.downloads > a.downloads ? b : a)
                  : (b.fileName.length < a.fileName.length ? b : a),
            ));
}

const _osWords = {
  Os.windows: ['windows', 'win'],
  Os.linux: ['linux', 'ubuntu'],
  Os.macos: ['macos', 'macosx', 'darwin', 'osx', 'mac'],
  Os.android: ['android'],
  Os.ios: ['ios'],
};

/// Named in files this app can run nowhere.
const _otherSystems = ['freebsd'];

const tarTypes = ['.tar.gz', '.tar.xz', '.tgz', '.tar.bz2', '.tar.zst'];

/// Installable types per OS, best first: installers and
/// packages beat raw archives. Checksums and signatures never match.
const _types = {
  Os.windows: ['.exe', '.msi', '.msix', '.zip'],
  Os.linux: ['.appimage', '.deb', '.rpm', ...tarTypes],
  Os.macos: ['.dmg', '.pkg', '.zip'],
  Os.android: ['.apk'],
  Os.ios: ['.ipa'],
};

/// These can hold a build for any OS, so only the file name can tell.
const archiveTypes = ['.zip', ...tarTypes];

/// A CPU this app runs on nowhere, such as RISC-V.
const otherCpu = 'other';

/// The words a file name uses for each CPU, as regular expressions: the
/// devices this app runs on, then `x86` (32-bit Intel or AMD) and [otherCpu],
/// which only release files have. One pattern per CPU, built once: the
/// picker runs for every row.
final _archPatterns = {
  for (final MapEntry(:key, :value) in const {
    'x64': ['x64', 'x86[-_]64', 'amd64', 'win64'],
    'arm64': ['arm64', 'aarch64'],
    'arm': ['armv[5-7][a-z]*', 'arm32', 'armeabi', 'armel', 'armhf', _goArm],
    'x86': ['x86(?![-_]64)', 'ia32', 'i[3-6]86', _go386],
    otherCpu: [
      'riscv64(gc)?',
      'ppc64(le|el)?',
      's390x',
      'mips(64)?(le|el)?',
      'loong(arch)?64',
    ],
  }.entries)
    key: RegExp('(^|[^a-z0-9])(${value.join('|')})([^a-z0-9]|\$)'),
};

// Go names its 32-bit builds `linux_arm` and `windows_386`. Alone, those
// words are too common to trust: `arm` is in tool names and means ARM64 on
// a Mac, and `386` can be a version number.
const _goArm = '(?<=(linux|android)[-_])arm';
const _go386 = '(?<=(linux|windows)[-_])386';

/// The words of [name] that can say an OS, trailing digits dropped so
/// `linux64` and `macos12` count.
List<String> _osWordsIn(String name) => [
  for (final word in name.toLowerCase().split(RegExp('[^a-z0-9]+')))
    word.replaceAll(RegExp(r'\d+$'), ''),
];

String? _osOf(String word) =>
    _osWords.entries.where((e) => e.value.contains(word)).firstOrNull?.key;

/// Every CPU [fileName] names.
Set<String> _archsIn(String fileName) {
  final name = fileName.toLowerCase();
  return {
    for (final MapEntry(:key, :value) in _archPatterns.entries)
      if (value.hasMatch(name)) key,
  };
}

/// The CPU [fileName] names, or null when it names none or several.
String? archOf(String fileName) {
  final named = _archsIn(fileName);
  return named.length == 1 ? named.single : null;
}

/// Whether a build for [arch] runs on [here]. Beyond its own CPU, Windows
/// runs 32-bit programs, Windows and macOS run x64 programs on ARM through
/// emulation, and ARM phones run 32-bit ARM builds.
bool runsOn(String arch, Target here) =>
    arch == here.arch ||
    switch (arch) {
      // A Mac has no 32-bit programs, so `x86` in a Mac file's name means
      // x64, which every Mac runs.
      'x86' => here.os == Os.windows || here.os == Os.macos,
      'x64' =>
        here.arch == 'arm64' && (here.os == Os.windows || here.os == Os.macos),
      'arm' => here.arch == 'arm64' && here.os == Os.android,
      _ => false,
    };

/// A pattern for [fileName] that still fits later releases: the version in
/// its name becomes a wildcard.
String filePattern(String fileName, String tag) {
  final version = bareVersion(tag);
  if (version.isEmpty) return fileName;
  // Not inside a longer word or number: `v6` must leave `x64` alone.
  return fileName.replaceAll(
    RegExp(
      '(?<![0-9]|[a-uw-z])${RegExp.escape(version)}(?![0-9])',
      caseSensitive: false,
    ),
    '*',
  );
}

/// Whether [fileName] is a type this app can install on [os].
bool isInstallable(String fileName, String os) =>
    (_types[os] ?? const <String>[]).any(fileName.toLowerCase().endsWith);

/// The OS a release file is for, or null when the name doesn't say.
String? assetOs(String fileName) {
  final name = fileName.toLowerCase();
  if (archiveTypes.any(name.endsWith)) {
    // Last word wins: `aarch64-linux-android` is Android.
    for (final word in _osWordsIn(name).reversed) {
      if (_otherSystems.contains(word)) return null;
      final os = _osOf(word);
      if (os != null) return os;
    }
    // A tar that names no OS is a Linux build; no other OS installs them.
    return tarTypes.any(name.endsWith) ? Os.linux : null;
  }
  return _types.entries
      .where((e) => e.value.any(name.endsWith))
      .firstOrNull
      ?.key;
}

/// Every OS [release] ships a file for, always in the same order.
List<String> releaseOses(Release? release) {
  final found = {...?release?.assets.map((a) => assetOs(a.fileName))};
  return [
    for (final os in _types.keys)
      if (found.contains(os)) os,
  ];
}

/// The files for each OS, always in the same order. Files that name no OS,
/// like checksums, are left out.
Map<String, List<Asset>> assetsByOs(List<Asset> assets) => {
  for (final os in _types.keys)
    if (assets.any((a) => assetOs(a.fileName) == os))
      os: assets.where((a) => assetOs(a.fileName) == os).toList(),
};

/// Picks the release file for [target]. A per-project
/// [pattern] like `*arm64*.apk` overrides the heuristics, but still only
/// picks installable files.
AssetPick pickAsset(List<Asset> assets, Target target, {String? pattern}) {
  final types = _types[target.os] ?? const <String>[];
  int typeRank(Asset a) => types.indexWhere(a.fileName.toLowerCase().endsWith);

  if (pattern != null && pattern.isNotEmpty) {
    final re = _glob(pattern);
    final hits = assets
        .where((a) => re.hasMatch(a.fileName) && typeRank(a) >= 0)
        .toList();
    return AssetPick(asset: hits.firstOrNull, candidates: hits, os: target.os);
  }

  final scored = <(Asset, int)>[];
  for (final a in assets) {
    final name = a.fileName.toLowerCase();
    final rank = typeRank(a);
    if (rank < 0) continue;
    final words = _osWordsIn(name);
    final ownOs = words.any((w) => _osOf(w) == target.os);
    // An .apk is only ever Android; other types must not name another OS.
    if (!ownOs &&
        target.os != Os.android &&
        words.any((w) => _osOf(w) != null || _otherSystems.contains(w))) {
      continue;
    }
    final cpus = _archsIn(name);
    if (cpus.isNotEmpty && !cpus.any((cpu) => runsOn(cpu, target))) continue;
    // A build for another CPU that the system can still run, such as x64 on
    // an ARM Mac, ranks below one that names no CPU.
    final cpuScore = cpus.contains(target.arch)
        ? 3
        : cpus.isEmpty
        ? 1
        : 0;
    scored.add((a, (types.length - rank) * 10 + cpuScore + (ownOs ? 2 : 0)));
  }
  if (scored.isEmpty) return const AssetPick();
  scored.sort((x, y) => y.$2.compareTo(x.$2));
  final candidates = [for (final s in scored) s.$1];
  if (scored.length > 1 && scored[0].$2 == scored[1].$2) {
    return AssetPick(candidates: candidates, os: target.os);
  }
  return AssetPick(
    asset: candidates.first,
    candidates: candidates,
    os: target.os,
  );
}

RegExp _glob(String pattern) => RegExp(
  '^${RegExp.escape(pattern).replaceAll(r'\*', '.*').replaceAll(r'\?', '.')}\$',
  caseSensitive: false,
);
