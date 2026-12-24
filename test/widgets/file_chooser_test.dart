import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/asset_picker.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/file_chooser.dart';

import '../fixtures.dart';
import '../pump.dart';

void main() {
  testWidgets('files for another OS are listed once, under that OS', (
    tester,
  ) async {
    final release = Release(
      tag: 'v1.4.0',
      publishedAt: fixedNow,
      assets: const [
        Asset(fileName: 'app-v1.4.0-legacy-xr.apk', sizeBytes: 1, url: 'u'),
        Asset(fileName: 'app-v1.4.0.apk', sizeBytes: 1, url: 'u'),
      ],
    );
    final pick = pickAsset(release.assets, const Target('android', 'arm64'));
    await openWith(
      tester,
      (context) => chooseFile(
        context,
        fixtureProject('app', release: release),
        release,
        pick,
      ),
    );

    expect(find.text('app-v1.4.0.apk'), findsOneWidget);
    expect(find.textContaining('This device'), findsNothing);
    expect(find.text('Android'), findsOneWidget);
  });

  testWidgets('a file with no link looks turned off', (tester) async {
    final release = Release(
      tag: 'v1',
      publishedAt: fixedNow,
      assets: const [
        Asset(fileName: 'app-a.apk', sizeBytes: 1, url: 'u'),
        Asset(fileName: 'app-b.apk', sizeBytes: 1),
      ],
    );
    await openWith(
      tester,
      (context) => chooseFile(
        context,
        fixtureProject('app', release: release),
        release,
        pickAsset(release.assets, const Target('android', 'arm64')),
      ),
    );
    Color? ink(String file) =>
        tester.widget<Text>(find.text(file)).style?.color;
    final context = tester.element(find.text('app-a.apk'));
    expect(ink('app-a.apk'), context.ui.foreground);
    expect(ink('app-b.apk'), Theme.of(context).disabledColor);
  });
}
