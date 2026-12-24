import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/widgets/platforms.dart';

import '../fixtures.dart';

void main() {
  Project having(List<String> files, {List<String>? platforms}) =>
      fixtureProject(
        'a',
        release: rel('v1', const Duration(days: 1), files),
        platforms: platforms,
      );
  final apkOnly = having(['416.apk']);

  test('a project offers only the platforms it has files for', () {
    expect(offeredPlatforms([apkOnly]), [Os.android]);
    expect(
      offeredPlatforms([
        having(['a.exe', 'a.apk']),
      ]),
      [Os.windows, Os.android],
    );
  });

  test('one ticked by hand stays on offer, to untick it', () {
    final p = having(['416.apk'], platforms: [Os.windows]);
    expect(offeredPlatforms([p]), [Os.windows, Os.android]);
  });

  test('all are on offer while a project does not say', () {
    final all = osLabels.keys.toList();
    expect(offeredPlatforms([fixtureProject('a')]), all);
    expect(
      offeredPlatforms([
        apkOnly,
        having(['notes.txt']),
      ]),
      all,
    );
  });

  test('leaving the default starts from what the project has', () {
    expect(startingPlatforms(apkOnly, [Os.windows]), [Os.android]);
    final both = having(['a.exe', 'a.apk']);
    expect(startingPlatforms(both, [Os.windows]), [Os.windows]);
    expect(startingPlatforms(fixtureProject('a'), [Os.linux]), [Os.linux]);
  });
}
