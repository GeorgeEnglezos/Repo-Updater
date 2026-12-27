import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/asset_picker.dart';
import 'package:repo_updater/services/self_update.dart';

import '../fixtures.dart';

/// The files CI uploads to every release.
const _all = [
  'repo-updater-setup.exe',
  'repo-updater-windows.zip',
  'repo-updater-macos.zip',
  'repo-updater-linux-x64.tar.gz',
  'repo-updater-android.apk',
];

const _windows = Target('windows', 'x64');

Release _r(String tag, {List<String> files = _all, bool pre = false}) {
  final r = rel(tag, const Duration(days: 1), files);
  return Release(
    tag: r.tag,
    publishedAt: r.publishedAt,
    assets: r.assets,
    isPrerelease: pre,
  );
}

String? _newer(String current, List<Release> releases, [Target t = _windows]) =>
    newerRelease(current, releases, t)?.tag;

void main() {
  test('only a strictly newer version counts', () {
    expect(_newer('0.2.0', [_r('v0.1.9'), _r('v0.2.0')]), isNull);
    expect(_newer('0.2.0', [_r('v0.2.1')]), 'v0.2.1');
  });

  test('versions compare by number, not as text', () {
    expect(_newer('0.9.0', [_r('v0.10.0')]), 'v0.10.0');
  });

  test('the highest wins whatever order the host lists them in', () {
    expect(
      _newer('1.0.0', [_r('v1.1.0'), _r('v2.0.0'), _r('v1.5.0')]),
      'v2.0.0',
    );
  });

  test('pre-releases and tags that are not versions are skipped', () {
    expect(_newer('1.0.0', [_r('v2.0.0', pre: true), _r('nightly')]), isNull);
    expect(_newer('1.0.0', [_r('2.0.0')]), '2.0.0', reason: 'v is optional');
  });

  test('a release without a file for this device yet is skipped', () {
    // CI uploads each platform as it finishes, so Android may be there first.
    final early = _r('v2.0.0', files: ['repo-updater-android.apk']);
    expect(_newer('1.0.0', [early, _r('v1.5.0')]), 'v1.5.0');
    expect(
      _newer('1.0.0', [early], const Target('android', 'arm64')),
      'v2.0.0',
    );
    for (final t in const [
      Target('macos', 'arm64'),
      Target('linux', 'x64'),
      Target('android', 'arm64'),
    ]) {
      expect(_newer('1.0.0', [_r('v2.0.0')], t), 'v2.0.0', reason: t.os);
    }
  });

  test('a current version that cannot be read offers nothing', () {
    expect(_newer('dev', [_r('v9.0.0')]), isNull);
  });

  test('the release page is the tag on GitHub', () {
    expect(
      releasePage(_r('v1.2.0')),
      'https://github.com/GeorgeEnglezos/Repo-Updater/releases/tag/v1.2.0',
    );
  });
}
