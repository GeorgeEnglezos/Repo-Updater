import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/project_card.dart';
import 'package:repo_updater/widgets/status.dart';

import '../fixtures.dart';

const _t = UiTokens.light;

Future<BorderSide> pumpCard(
  WidgetTester tester,
  ProjectState state,
  String label, {
  String? file,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(_t, Brightness.light),
      home: Center(
        child: SizedBox(
          width: 300,
          height: 176,
          child: ProjectCard(
            project: fixtureProject(
              'a',
              state: state,
              release: Release(
                tag: 'v1.0.0',
                publishedAt: DateTime(2026),
                assets: const [],
              ),
            ).copyWith(downloadedFile: file),
            status: (label, _t.info),
            onOpen: () {},
          ),
        ),
      ),
    ),
  );
  final surface = tester.widget<Material>(
    find.byKey(const ValueKey('card-surface')),
  );
  return (surface.shape! as RoundedRectangleBorder).side;
}

void main() {
  testWidgets('the tooltip clears the card, so it cannot cover its controls', (
    tester,
  ) async {
    await pumpCard(tester, ProjectState.upToDate, 'Up to date');

    final card = tester.getSize(find.byType(ProjectCard));
    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip).first);

    expect(tooltip.verticalOffset, greaterThan(card.height / 2));
  });

  testWidgets('an update keeps its green border and shows its chip', (
    tester,
  ) async {
    final side = await pumpCard(tester, ProjectState.updateAvailable, 'Update');
    expect(side.color, _t.success);
    expect(find.text('Update'), findsOneWidget);
  });

  // Every state says itself in its chip.
  testWidgets('a card shows one chip and no stars', (tester) async {
    for (final (state, label) in [
      (ProjectState.upToDate, 'Up to date'),
      (ProjectState.installed, 'Installed'),
      (ProjectState.updateAvailable, 'Update'),
    ]) {
      await pumpCard(tester, state, label, file: 'saved.exe');
      expect(find.text(label), findsOneWidget, reason: label);
      expect(find.byType(StarCount), findsNothing);
      expect(find.text('a'), findsOneWidget);
      expect(find.text('acme'), findsOneWidget);
      expect(find.text('v1.0.0'), findsOneWidget);
    }
  });

  Project withRelease({bool auto = false, Host host = Host.github}) {
    final p = fixtureProject(
      'a',
      auto: auto,
      topics: ['cli'],
      release: Release(
        tag: 'v1.0.0',
        publishedAt: DateTime(2026),
        assets: [
          for (final ext in ['exe', 'apk'])
            Asset(fileName: 'a.$ext', sizeBytes: 1),
        ],
      ),
    );
    return host == Host.github
        ? p
        : Project(
            id: 'gitlab:acme/a',
            host: host,
            owner: p.owner,
            name: p.name,
            stars: p.stars,
            state: p.state,
            latestRelease: p.latestRelease,
            autoDownload: auto,
          );
  }

  Future<void> pumpTable(
    WidgetTester tester,
    double width,
    Project p, {
    List<String> downloading = const [],
  }) async {
    tester.view.physicalSize = Size(width, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(_t, Brightness.light),
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              ProjectTable(
                count: 1,
                row: (_, _) => ProjectRow(
                  project: p,
                  status: ('Up to date', _t.success),
                  folderLabel: 'Tools',
                  downloading: downloading,
                  onOpen: () {},
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  for (final width in [390.0, 1000.0]) {
    testWidgets('a ${width.toInt()} px row: name, owner, OS icons, version '
        'and status', (tester) async {
      await pumpTable(tester, width, withRelease());
      expect(find.textContaining('a  acme'), findsOneWidget);
      expect(find.text('v1.0.0'), findsOneWidget);
      expect(find.text('Up to date'), findsOneWidget);
      // The OS icons sit under the name.
      expect(find.byType(FaIcon), findsNWidgets(2));
      expect(
        tester.getTopLeft(find.byType(FaIcon).first).dy,
        greaterThanOrEqualTo(
          tester.getBottomLeft(find.textContaining('a  acme')).dy,
        ),
      );
      // Host, stars and the folder and tag line are on the page.
      expect(find.byType(StarCount), findsNothing);
      expect(find.text('1.2k'), findsNothing);
      expect(find.textContaining('GitHub'), findsNothing);
      expect(find.textContaining('#cli'), findsNothing);
      expect(find.textContaining('Tools'), findsNothing);
      expect(find.text('Host'), findsNothing);
    });
  }

  testWidgets('the table header is Project, Version, Status', (tester) async {
    await pumpTable(tester, 1000, withRelease());
    for (final head in ['Project', 'Version', 'Status']) {
      expect(find.text(head), findsOneWidget);
    }
    expect(find.text('Host'), findsNothing);
    expect(find.byTooltip('Stars'), findsNothing);
  });

  testWidgets('only a host other than GitHub is named beside the owner', (
    tester,
  ) async {
    await pumpTable(tester, 1000, withRelease(host: Host.gitlab));
    expect(find.textContaining('GitLab'), findsOneWidget);
  });

  testWidgets('auto-download is a sync mark with a tooltip', (tester) async {
    await pumpTable(tester, 1000, withRelease(auto: true));
    expect(find.byIcon(Icons.sync), findsOneWidget);
    expect(find.byTooltip('Auto-download on'), findsOneWidget);
    expect(find.text('Auto-download on'), findsNothing);
  });

  testWidgets('the screen reader label keeps version, status and downloads', (
    tester,
  ) async {
    await pumpTable(
      tester,
      1000,
      withRelease(auto: true),
      downloading: const ['android'],
    );
    expect(
      find.bySemanticsLabel(
        RegExp('v1.0.0.*Up to date.*downloads for Android.*auto-download on'),
      ),
      findsOneWidget,
    );
  });

  // A failed check must not look current.
  testWidgets('a failed check keeps its chip', (tester) async {
    await pumpCard(tester, ProjectState.upToDate, 'Not checked: offline');
    expect(find.text('Not checked: offline'), findsOneWidget);
  });

  group('corner fold', () {
    String? letter(WidgetTester tester) {
      final fold = find.byKey(const ValueKey('card-fold'));
      if (fold.evaluate().isEmpty) return null;
      return tester
          .widget<Text>(find.descendant(of: fold, matching: find.byType(Text)))
          .data;
    }

    testWidgets('says U, I or D, and nothing without a file', (tester) async {
      await pumpCard(tester, ProjectState.updateAvailable, 'Update');
      expect(letter(tester), 'U');
      await pumpCard(tester, ProjectState.installed, 'Installed');
      expect(letter(tester), 'I');
      await pumpCard(tester, ProjectState.upToDate, 'Up to date', file: 'a');
      expect(letter(tester), 'D');
      await pumpCard(tester, ProjectState.upToDate, 'Up to date');
      expect(letter(tester), isNull);
    });
  });

  testWidgets('OS icons are green when downloaded, muted when not', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(_t, Brightness.light),
        home: Center(
          child: SizedBox(
            width: 300,
            height: 176,
            child: ProjectCard(
              project: fixtureProject(
                'a',
                release: rel('v1', Duration.zero, ['a.exe', 'a.apk']),
              ),
              status: ('Up to date', _t.mutedForeground),
              downloading: const [Os.windows],
              onOpen: () {},
            ),
          ),
        ),
      ),
    );
    Color? color(String os) =>
        tester.widget<FaIcon>(find.byKey(ValueKey('os-$os'))).color;
    expect(color(Os.windows), _t.success);
    expect(color(Os.android), _t.mutedForeground);
  });
}
