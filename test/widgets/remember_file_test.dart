import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/asset_picker.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/widgets/project_actions.dart';

import '../fixtures.dart';
import '../pump.dart';

Release _release(String tag) => Release(
  tag: tag,
  publishedAt: fixedNow.subtract(const Duration(days: 9)),
  assets: [
    for (final name in ['full-$tag.apk', 'lite-$tag.apk', 'app-$tag.dmg'])
      Asset(fileName: name, sizeBytes: 1, url: 'https://x.test/$name'),
  ],
);

/// Notes what it is asked to fetch, and fetches nothing.
class _Started extends DownloadService {
  final files = <String>[];

  @override
  void start({
    required String projectId,
    required String tag,
    required Asset asset,
    required String file,
    required String? previousFile,
    String? platform,
    DateTime? publishedAt,
  }) => files.add(asset.fileName);
}

/// A file chosen by hand is used for the next release too.
void main() {
  late _Started started;
  final project = fixtureProject(
    'tunebox',
    state: ProjectState.updateAvailable,
    release: _release('v2'),
    installed: 'v1',
    platforms: [Os.android],
  );

  AppState make() => stateWith(
    data: LibraryData(projects: [project]),
    downloads: started = _Started(),
  );

  Future<void> choose(WidgetTester tester, String file) async {
    // The page behind the dialog lists it too.
    await tester.tap(find.text(file).last);
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Download'),
      ),
    );
    await settle(tester);
  }

  /// What the app picks alone once v3 is out.
  String? next(AppState state) => pickAsset(
    _release('v3').assets,
    targetFor(Os.android),
    pattern: state.projects.single.assetPattern,
  ).asset?.fileName;

  testWidgets('Choose file on the project page', (tester) async {
    final state = make();
    await pumpApp(tester, const Size(1400, 900), state: state);
    await openProject(tester, 'tunebox');
    await tester.tap(find.text('Choose file'));
    await settle(tester);
    await choose(tester, 'lite-v2.apk');
    expect(started.files, ['lite-v2.apk']);
    expect(next(state), 'lite-v3.apk');
  });

  testWidgets("another system's file is fetched but not remembered", (
    tester,
  ) async {
    final state = make();
    await pumpApp(tester, const Size(1400, 900), state: state);
    await openProject(tester, 'tunebox');
    await tester.tap(find.text('Choose file'));
    await settle(tester);
    await choose(tester, 'app-v2.dmg');
    expect(started.files, ['app-v2.dmg']);
    // It would match no Android file, and leave nothing to offer.
    expect(state.projects.single.assetPattern, isNull);
    expect(state.needsFileChoice(state.projects.single), isTrue);
  });

  for (final (name, act) in [
    ('Download', downloadLatest),
    ('Update', installLatest),
  ]) {
    testWidgets('$name that has to ask', (tester) async {
      final state = make();
      await openWith(tester, (context) => act(context, state, project));
      await choose(tester, 'lite-v2.apk');
      expect(started.files, ['lite-v2.apk']);
      expect(next(state), 'lite-v3.apk');
    });
  }
}
