import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/asset_picker.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/file_chooser.dart';

import '../fixtures.dart';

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
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(UiTokens.light, Brightness.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => chooseFile(
              context,
              fixtureProject('app', release: release),
              release,
              pick,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('app-v1.4.0.apk'), findsOneWidget);
    expect(find.textContaining('This device'), findsNothing);
    expect(find.text('Android'), findsOneWidget);
  });
}
