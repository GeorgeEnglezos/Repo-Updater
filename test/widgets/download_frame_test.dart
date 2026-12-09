import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/download_frame.dart';

import '../fixtures.dart';

const _t = UiTokens.light;

/// One file per desktop OS, so a test finds a match wherever it runs.
Project _project(
  String url, {
  List<String> files = const ['app.exe', 'app.AppImage', 'app.dmg'],
}) {
  final base = fixtureProject('app');
  return Project(
    id: base.id,
    host: base.host,
    owner: base.owner,
    name: base.name,
    stars: base.stars,
    state: base.state,
    latestRelease: Release(
      tag: 'v1',
      publishedAt: fixedNow,
      assets: [
        for (final f in files) Asset(fileName: f, sizeBytes: 10, url: url),
      ],
    ),
  );
}

AppState _state(Project p, {int max = 3}) {
  final state = AppState(
    checkerFor: (_) => throw UnimplementedError(),
    defaultDownloadRoot: Directory.systemTemp.path,
    downloads: DownloadService(
      // The fake never closes its stream, so Cancel waits for this.
      stallLimit: const Duration(milliseconds: 50),
      newClient: () => MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          StreamController<List<int>>().stream,
          200,
          contentLength: 10,
        ),
      ),
    ),
    initial: LibraryData(projects: [p]),
  );
  state.downloads.maxActive = max;
  return state;
}

Future<void> _pump(WidgetTester tester, AppState state) => tester.pumpWidget(
  MaterialApp(
    theme: buildTheme(_t, Brightness.light),
    home: Scaffold(
      body: ListenableBuilder(
        listenable: state,
        builder: (_, _) => SizedBox(
          width: 300,
          height: 150,
          child: DownloadFrame(
            state: state,
            project: state.projects.single,
            radius: 8,
            alignment: Alignment.bottomRight,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    ),
  ),
);

Future<void> _hover(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(
    location: tester.getCenter(find.byType(DownloadFrame)),
  );
  addTearDown(mouse.removePointer);
  await tester.pump();
}

double _opacity(WidgetTester tester) =>
    tester.widget<Opacity>(find.byType(Opacity)).opacity;

void main() {
  test('the border starts along the bottom and ends down the left', () {
    const rect = Rect.fromLTWH(0, 0, 100, 100);
    final metric = progressPath(rect, 8).computeMetrics().first;
    Offset at(double share) =>
        metric.getTangentForOffset(share * metric.length)!.position;

    expect(at(0).dx, lessThan(50), reason: 'starts on the left');
    expect(at(0).dy, 100, reason: 'at the bottom');
    expect(at(0.1).dy, 100, reason: 'still on the bottom');
    expect(at(0.1).dx, greaterThan(at(0).dx), reason: 'moving right');
    expect(at(0.375).dx, 100, reason: 'then up the right side');
    expect(at(0.625).dy, 0, reason: 'then along the top');
    expect(at(0.875).dx, 0, reason: 'then down the left');
  });

  testWidgets('a matching file offers Download on hover only', (tester) async {
    final p = _project('https://dl/app');
    final state = _state(p, max: 0);
    await _pump(tester, state);

    expect(_opacity(tester), 0);
    expect(find.byKey(const ValueKey('progress-border')), findsNothing);

    await _hover(tester);
    expect(_opacity(tester), 1);

    await tester.tap(find.byIcon(Icons.download));
    await tester.pump();

    expect(state.downloads.of(p.id)?.status, DownloadStatus.queued);
    expect(find.byKey(const ValueKey('progress-border')), findsOneWidget);
    expect(find.byTooltip('Cancel'), findsOneWidget);
    expect(find.byTooltip('Pause'), findsNothing);
  });

  group('when two files fit equally', () {
    const files = [
      'app.exe',
      'app-pgo.exe',
      'app.AppImage',
      'app-pgo.AppImage',
      'app.dmg',
      'app-pgo.dmg',
      'app.apk',
    ];

    Future<AppState> openChooser(WidgetTester tester) async {
      final state = _state(_project('https://dl/app', files: files), max: 0);
      await _pump(tester, state);
      await _hover(tester);
      await tester.tap(find.byIcon(Icons.download));
      await tester.pumpAndSettle();
      return state;
    }

    testWidgets('Download asks, with the plain build already chosen', (
      tester,
    ) async {
      final state = await openChooser(tester);

      expect(find.text('Recommended'), findsOneWidget);
      expect(find.textContaining('This device'), findsOneWidget);
      expect(find.text('Android'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Download'));
      await tester.pumpAndSettle();

      final job = state.downloads.of(state.projects.single.id)!;
      expect(job.asset.fileName, isNot(contains('pgo')));
    });

    testWidgets('another file can be chosen instead', (tester) async {
      final state = await openChooser(tester);

      await tester.ensureVisible(find.text('app.apk'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('app.apk'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Download'));
      await tester.pumpAndSettle();

      final job = state.downloads.of(state.projects.single.id)!;
      expect(job.asset.fileName, 'app.apk');
    });

    testWidgets('Cancel starts nothing', (tester) async {
      final state = await openChooser(tester);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(state.downloads.of(state.projects.single.id), isNull);
    });
  });

  testWidgets('no matching file means no Download control', (tester) async {
    final state = _state(
      fixtureProject('app', release: rel('v1', Duration.zero)),
    );
    await _pump(tester, state);
    await _hover(tester);

    expect(find.byIcon(Icons.download), findsNothing);
  });

  testWidgets('a running download offers Pause and its percentage', (
    tester,
  ) async {
    final p = _project('https://dl/app');
    final state = _state(p);
    await _pump(tester, state);

    await tester.runAsync(() async {
      state.download(p, p.latestRelease!, p.latestRelease!.assets.first);
      while (state.downloads.of(p.id)?.status != DownloadStatus.running) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    });
    state.downloads.of(p.id)!.progress.value = 0.63;
    await tester.pump();

    expect(find.byTooltip('Pause'), findsOneWidget);
    expect(find.text('63%'), findsOneWidget);

    await tester.runAsync(() async {
      state.downloads.cancel(p.id);
      while (state.downloads.of(p.id) != null) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
    });
  });

  testWidgets('a failed download stays visible with its reason and Retry', (
    tester,
  ) async {
    final p = _project('http://not-secure/app');
    final state = _state(p);
    await _pump(tester, state);

    await tester.runAsync(() async {
      state.download(p, p.latestRelease!, p.latestRelease!.assets.first);
      await state.downloads.failures.first;
    });
    await tester.pump();

    expect(find.byTooltip('Retry'), findsOneWidget);
    expect(find.text('This file has no secure link.'), findsOneWidget);

    await tester.tap(find.byTooltip('Dismiss'), warnIfMissed: false);
    await tester.pump();
    expect(_opacity(tester), 0, reason: 'nothing hovers it yet');
  });
}
