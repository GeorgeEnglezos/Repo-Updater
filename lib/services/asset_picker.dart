import 'dart:ffi' show Abi;
import 'dart:io' show Platform;

import '../models/project.dart';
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
  Platform.operatingSystem,
  machineArch() ?? (Abi.current().toString().endsWith('_arm') ? 'arm' : 'x64'),
);

/// The device to pick [os] files for: this one when it runs [os], else that
/// OS on its usual CPU.
Target targetFor(String os) {
  final here = currentTarget();
  if (os == here.os) return here;
  return Target(os, os == 'android' || os == 'ios' ? 'arm64' : 'x64');
}

class AssetPick {
  const AssetPick({
    this.asset,
    this.candidates = const [],
    this.reason = '',
    this.os,
  });

  /// The OS these files were picked for; null when nothing was picked.
  final String? os;

  /// The chosen file, or null when none fits or the choice is ambiguous.
  final Asset? asset;

  /// Every file that fits this device, best first (for the asset picker).
  final List<Asset> candidates;

  /// One-line reason shown next to "Best match"; empty when nothing fits.
  final String reason;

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
  Os.windows: ['windows', 'win64', 'win32', 'win'],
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

/// One pattern per CPU, built once: the picker runs for every row.
final _archPatterns = {
  for (final MapEntry(:key, :value) in const {
    'x64': ['x64', 'x86_64', 'amd64', 'win64'],
    'arm64': ['arm64', 'aarch64', 'arm64-v8a'],
    'arm': ['armv7', 'armv7a', 'armv7l', 'armeabi', 'armhf'],
  }.entries)
    key: RegExp('(^|[^a-z0-9])(${value.join('|')})([^a-z0-9]|\$)'),
};

/// The words of [name] that can say an OS, trailing digits dropped so
/// `linux64` and `macos12` count.
List<String> _osWordsIn(String name) => [
  for (final word in name.toLowerCase().split(RegExp('[^a-z0-9]+')))
    word.replaceAll(RegExp(r'\d+$'), ''),
];

String? _osOf(String word) =>
    _osWords.entries.where((e) => e.value.contains(word)).firstOrNull?.key;

/// The CPU [fileName] names, or null when it names none or several.
String? archOf(String fileName) {
  final name = fileName.toLowerCase();
  final named = [
    for (final MapEntry(:key, :value) in _archPatterns.entries)
      if (value.hasMatch(name)) key,
  ];
  return named.length == 1 ? named.single : null;
}

/// Whether a build for [arch] runs on [here]. Windows and macOS run x64
/// programs on ARM through emulation, and ARM phones run 32-bit builds;
/// nothing runs ARM builds on x64.
bool runsOn(String arch, Target here) =>
    arch == here.arch ||
    (here.arch == 'arm64' &&
        (arch == 'x64'
            ? here.os == 'windows' || here.os == 'macos'
            : arch == 'arm' && here.os == 'android'));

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
    return AssetPick(
      asset: hits.firstOrNull,
      candidates: hits,
      reason: hits.isEmpty ? '' : 'matches your pattern $pattern',
      os: target.os,
    );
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
        target.os != 'android' &&
        words.any((w) => _osOf(w) != null || _otherSystems.contains(w))) {
      continue;
    }
    final ownArch = _archPatterns[target.arch]?.hasMatch(name) ?? false;
    // A build for another CPU still fits where the system can run it, such
    // as x64 on an ARM Mac, but ranks below one that names no CPU.
    final other = ownArch ? null : archOf(a.fileName);
    final emulated = other != null && runsOn(other, target);
    final foreign = _archPatterns.entries.any(
      (e) => e.key != target.arch && e.value.hasMatch(name),
    );
    if (!ownArch && !emulated && foreign) continue;
    scored.add((
      a,
      (types.length - rank) * 10 +
          (ownArch
              ? 3
              : emulated
              ? 0
              : 1) +
          (ownOs ? 2 : 0),
    ));
  }
  if (scored.isEmpty) return const AssetPick();
  scored.sort((x, y) => y.$2.compareTo(x.$2));
  final candidates = [for (final s in scored) s.$1];
  if (scored.length > 1 && scored[0].$2 == scored[1].$2) {
    return AssetPick(
      candidates: candidates,
      reason: 'several files fit equally',
      os: target.os,
    );
  }
  final best = scored.first.$1;
  return AssetPick(
    asset: best,
    candidates: candidates,
    reason:
        'best match for ${target.os} ${target.arch}: ${types[typeRank(best)]} file',
    os: target.os,
  );
}

RegExp _glob(String pattern) => RegExp(
  '^${RegExp.escape(pattern).replaceAll(r'\*', '.*').replaceAll(r'\?', '.')}\$',
  caseSensitive: false,
);
