import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

  testWidgets('a phone shows whole names, and the picked card downloads', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.padding = const FakeViewPadding(bottom: 48);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const long = 'app-with-a-long-name-v1.4.0-arm64-v8a-release.apk';
    final release = Release(
      tag: 'v1.4.0',
      publishedAt: fixedNow,
      assets: const [
        Asset(fileName: 'app.apk', sizeBytes: 1, url: 'u', downloads: 9),
        Asset(fileName: long, sizeBytes: 1, url: 'u', downloads: 2),
      ],
    );
    final pick = pickAsset(release.assets, const Target('android', 'arm64'));
    Asset? picked;
    await openWith(tester, (context) async {
      picked = await chooseFile(
        context,
        fixtureProject('app', release: release),
        release,
        pick,
      );
    });
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(RadioListTile<Asset>), findsNothing);
    expect(find.textContaining('Recommended ·'), findsOneWidget);
    final other = [
      for (final a in release.assets)
        if (!identical(a, pick.recommended)) a,
    ].single;
    expect(
      tester.renderObject<RenderParagraph>(find.text(long)).didExceedMaxLines,
      isFalse,
    );
    final download = find.widgetWithText(FilledButton, 'Download');
    expect(tester.getRect(download).bottom, lessThanOrEqualTo(740 - 48));
    await tester.tap(find.text(other.fileName));
    await tester.pump();
    await tester.tap(download);
    await tester.pumpAndSettle();
    expect(picked, same(other));
  });
}
