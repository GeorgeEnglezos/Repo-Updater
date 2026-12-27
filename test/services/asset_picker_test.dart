import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/asset_picker.dart';

List<Asset> files(List<String> names) => [
  for (final n in names) Asset(fileName: n, sizeBytes: 1),
];

// A typical multi-platform release.
final release = files([
  'pixelforge-2.9.0-x64-setup.exe',
  'pixelforge-2.9.0-arm64-setup.exe',
  'pixelforge-2.9.0-windows-x64.zip',
  'pixelforge-2.9.0-x86_64.AppImage',
  'pixelforge_2.9.0_amd64.deb',
  'pixelforge-2.9.0-universal.dmg',
  'pixelforge-2.9.0-arm64-v8a.apk',
  'pixelforge-2.9.0-x86_64.apk',
  'SHA256SUMS.txt',
  'pixelforge-2.9.0-x64-setup.exe.sha256',
]);

String? pick(String os, String arch, [List<Asset>? assets]) =>
    pickAsset(assets ?? release, Target(os, arch)).asset?.fileName;

void main() {
  test('a tie recommends the plainest name without choosing it', () {
    const plain = Asset(fileName: 'app-windows-x86_64.zip', sizeBytes: 1);
    const special = Asset(fileName: 'app-windows-x86_64-pgo.zip', sizeBytes: 1);

    final pick = pickAsset([special, plain], const Target('windows', 'x64'));

    expect(pick.asset, isNull);
    expect(pick.ambiguous, isTrue);
    expect(pick.recommended, plain);
  });

  test('a tie recommends the most downloaded file over the plainest name', () {
    const plain = Asset(
      fileName: 'app-windows-x86_64.zip',
      sizeBytes: 1,
      downloads: 10,
    );
    const popular = Asset(
      fileName: 'app-windows-x86_64-pgo.zip',
      sizeBytes: 1,
      downloads: 900,
    );

    final pick = pickAsset([plain, popular], const Target('windows', 'x64'));

    expect(pick.asset, isNull);
    expect(pick.recommended, popular);
  });

  test('equal counts fall back to the plainest name', () {
    const plain = Asset(fileName: 'app-win.zip', sizeBytes: 1, downloads: 5);
    const special = Asset(
      fileName: 'app-win-pgo.zip',
      sizeBytes: 1,
      downloads: 5,
    );

    const rare = Asset(
      fileName: 'app-win-debug.zip',
      sizeBytes: 1,
      downloads: 1,
    );

    final pick = pickAsset([
      special,
      plain,
      rare,
    ], const Target('windows', 'x64'));

    expect(pick.recommended, plain);
  });

  test('downloads never override a clear match', () {
    const exe = Asset(fileName: 'app.exe', sizeBytes: 1);
    const zip = Asset(fileName: 'app.zip', sizeBytes: 1, downloads: 900);

    final pick = pickAsset([zip, exe], const Target('windows', 'x64'));

    expect(pick.recommended, exe);
  });

  test('a library saved before download counts still loads', () {
    final saved = const Asset(fileName: 'a.exe', sizeBytes: 1).toJson()
      ..remove('downloads');

    expect(Asset.fromJson(saved).downloads, 0);
    const counted = Asset(fileName: 'a.exe', sizeBytes: 1, downloads: 7);
    expect(Asset.fromJson(counted.toJson()).downloads, 7);
  });

  test('a clear match is its own recommendation', () {
    const only = Asset(fileName: 'app.exe', sizeBytes: 1);

    final pick = pickAsset([only], const Target('windows', 'x64'));

    expect(pick.recommended, only);
    expect(const AssetPick().recommended, isNull);
  });

  test('files group by OS, leaving out what names none', () {
    const exe = Asset(fileName: 'app.exe', sizeBytes: 1);
    const apk = Asset(fileName: 'app.apk', sizeBytes: 1);
    const sums = Asset(fileName: 'checksums.txt', sizeBytes: 1);

    expect(assetsByOs([apk, sums, exe]), {
      'windows': [exe],
      'android': [apk],
    });
  });

  test('each platform gets its installer, right CPU, never a checksum', () {
    expect(pick('windows', 'x64'), 'pixelforge-2.9.0-x64-setup.exe');
    expect(pick('windows', 'arm64'), 'pixelforge-2.9.0-arm64-setup.exe');
    expect(pick('linux', 'x64'), 'pixelforge-2.9.0-x86_64.AppImage');
    expect(pick('macos', 'arm64'), 'pixelforge-2.9.0-universal.dmg');
    expect(pick('android', 'arm64'), 'pixelforge-2.9.0-arm64-v8a.apk');
  });

  test('an x64 build is picked on ARM only where the system runs it', () {
    expect(pick('macos', 'arm64', files(['app-x64.dmg'])), 'app-x64.dmg');
    expect(pick('windows', 'arm64', files(['app-x64.msi'])), 'app-x64.msi');
    expect(pick('linux', 'arm64', files(['app-x86_64.AppImage'])), isNull);
    expect(pick('macos', 'x64', files(['app-arm64.dmg'])), isNull);
    // A native build, or one that names no CPU, still wins.
    expect(
      pick('macos', 'arm64', files(['app-x64.dmg', 'app-arm64.dmg'])),
      'app-arm64.dmg',
    );
    expect(
      pick('macos', 'arm64', files(['app-x64.dmg', 'app.dmg'])),
      'app.dmg',
    );
  });

  test('an installer beats an archive for the same platform', () {
    final r = pickAsset(release, const Target('windows', 'x64'));
    expect(
      r.candidates.indexWhere((a) => a.fileName.endsWith('.zip')),
      greaterThan(r.candidates.indexWhere((a) => a.fileName.endsWith('.exe'))),
    );
  });

  test('nothing for this OS means no file', () {
    expect(
      pick('windows', 'x64', files(['app.dmg', 'app.apk', 'app.AppImage'])),
      isNull,
    );
  });

  test('equally good files are ambiguous, so the user is asked once', () {
    final r = pickAsset(
      files(['app-a.apk', 'app-b.apk']),
      const Target('android', 'arm64'),
    );
    expect(r.asset, isNull);
    expect(r.ambiguous, isTrue);
  });

  test('a project pattern overrides the heuristics', () {
    final r = pickAsset(
      release,
      const Target('android', 'arm64'),
      pattern: '*x86_64.apk',
    );
    expect(r.asset?.fileName, 'pixelforge-2.9.0-x86_64.apk');
  });

  group('assetOs', () {
    test('a package type names its OS, whatever the file name says', () {
      expect(assetOs('App-Setup.EXE'), 'windows');
      expect(assetOs('App.ipa'), 'ios');
      expect(assetOs('app-linux.apk'), 'android');
    });

    test('an archive needs an OS word in its name', () {
      expect(assetOs('app-x86_64-pc-windows-msvc.zip'), 'windows');
      expect(assetOs('app-aarch64-apple-darwin.tar.gz'), 'macos');
      expect(assetOs('app-linux-amd64.tar.xz'), 'linux');
      expect(assetOs('app-ios-arm64.zip'), 'ios');
      expect(assetOs('app-1.2.zip'), isNull);
    });

    test('a tar that names no OS is for Linux', () {
      for (final tar in ['tar.gz', 'tar.xz', 'tgz', 'tar.bz2', 'tar.zst']) {
        expect(assetOs('app-1.2.$tar'), 'linux', reason: tar);
      }
      expect(assetOs('app-freebsd-amd64.tar.gz'), isNull);
    });

    test('more OS words are known', () {
      expect(assetOs('app-macosx.zip'), 'macos');
      expect(assetOs('app-ubuntu22.zip'), 'linux');
    });

    test('the last OS word wins and trailing digits are ignored', () {
      expect(assetOs('app-aarch64-linux-android.tar.gz'), 'android');
      expect(assetOs('windows-exporter-linux.tar.gz'), 'linux');
      expect(assetOs('app-linux64.tar.gz'), 'linux');
      expect(assetOs('app-osx64.zip'), 'macos');
      expect(assetOs('app-macos12.zip'), 'macos');
    });

    test('checksums and signatures have no OS', () {
      expect(assetOs('app-setup.exe.sha256'), isNull);
      expect(assetOs('SHA256SUMS.txt'), isNull);
    });
  });

  test('releaseOses lists each OS once in a fixed order', () {
    final r = Release(
      tag: 'v1',
      publishedAt: DateTime.utc(2026),
      assets: files(['e.ipa', 'a.apk', 'b.apk', 'c.deb', 'd.exe', 'notes.txt']),
    );
    expect(releaseOses(r), ['windows', 'linux', 'android', 'ios']);
    expect(releaseOses(null), isEmpty);
  });

  test('the picker reads OS words the way the icons do', () {
    final assets = files(['app-linux64.zip', 'app-freebsd.zip', 'app-x64.zip']);
    expect(
      pickAsset(
        assets,
        const Target('windows', 'x64'),
      ).candidates.map((a) => a.fileName),
      ['app-x64.zip'],
    );
  });

  test('a build for a CPU this device cannot run is never picked', () {
    expect(
      pick('android', 'arm64', files(['app-x86.apk', 'app-armeabi-v7a.apk'])),
      'app-armeabi-v7a.apk',
    );
    final goStyle = files([
      'tool_linux_386.tar.gz',
      'tool_linux_arm.tar.gz',
      'tool_linux_riscv64.tar.gz',
    ]);
    expect(
      pickAsset(goStyle, const Target('linux', 'x64')).candidates,
      isEmpty,
    );
  });

  test('x86-64 is the x64 build, with a hyphen or an underscore', () {
    expect(archOf('app-linux-x86-64.tar.gz'), 'x64');
    expect(archOf('app-x86_64.AppImage'), 'x64');
    expect(pick('linux', 'arm64', files(['app-linux-x86-64.tar.gz'])), isNull);
  });

  test('a 32-bit build is picked only on Windows, below a 64-bit one', () {
    expect(pick('windows', 'x64', files(['app-x86.exe'])), 'app-x86.exe');
    expect(
      pick('windows', 'x64', files(['app-x86.exe', 'app-x64.exe'])),
      'app-x64.exe',
    );
    expect(pick('linux', 'x64', files(['app-i686.AppImage'])), isNull);
  });

  test('arm, x86 and 386 are a CPU only where a release uses them as one', () {
    for (final (os, arch, name) in [
      ('windows', 'x64', 'arm-template-viewer-setup.exe'),
      ('windows', 'x64', 'gcc-arm-none-eabi-10.3-win32.exe'),
      ('windows', 'arm64', 'app-windows-arm.zip'),
      ('linux', 'x64', 'app-1.2.386.deb'),
      ('android', 'arm64', 'org.example.app_386.apk'),
      ('macos', 'x64', 'app-mac-x86.dmg'),
    ]) {
      expect(pick(os, arch, files([name])), name);
    }
    // On a Mac both names are 64-bit builds, so the user still chooses.
    final mac = files(['app-mac-arm.dmg', 'app-mac-intel.dmg']);
    expect(pickAsset(mac, const Target('macos', 'arm64')).ambiguous, isTrue);
  });

  test('a file that names several CPUs fits when one of them runs here', () {
    final both = files(['app-x64-armv7-setup.exe']);
    expect(pick('windows', 'arm64', both), isNotNull);
    expect(pick('windows', 'x64', both), isNotNull);
  });

  test('a 32-bit ARM phone takes its own build, and a 64-bit one may', () {
    final assets = files(['app-arm64-v8a.apk', 'app-armeabi-v7a.apk']);
    expect(
      pickAsset(assets, const Target('android', 'arm')).asset?.fileName,
      'app-armeabi-v7a.apk',
    );
    expect(
      pickAsset(assets, const Target('android', 'arm64')).asset?.fileName,
      'app-arm64-v8a.apk',
    );
    expect(
      pickAsset(
        files(['app-armeabi-v7a.apk']),
        const Target('android', 'arm64'),
      ).asset,
      isNotNull,
    );
  });

  test('a saved pattern wildcards the version, not other numbers', () {
    expect(filePattern('app-6-x64-win64.exe', 'v6'), 'app-*-x64-win64.exe');
    expect(filePattern('appv1.2.zip', '1.2'), 'appv*.zip');
  });

  group('targetFor', () {
    test('this device keeps its own CPU', () {
      final here = currentTarget();
      expect(targetFor(here.os).arch, here.arch);
    });

    test('a phone OS is arm64 and a desktop one x64', () {
      final here = currentTarget().os;
      for (final os in ['android', 'ios', 'linux', 'windows']) {
        if (os == here) continue;
        expect(targetFor(os).os, os);
        expect(
          targetFor(os).arch,
          os == 'android' || os == 'ios' ? 'arm64' : 'x64',
        );
      }
    });

    test('picks the Android file from a release with a Windows one', () {
      final assets = files(['app-x64-setup.exe', '416.apk']);
      expect(
        pickAsset(assets, targetFor('android')).asset?.fileName,
        '416.apk',
      );
      expect(
        pickAsset(assets, const Target('windows', 'x64')).asset?.fileName,
        'app-x64-setup.exe',
      );
    });
  });
}
