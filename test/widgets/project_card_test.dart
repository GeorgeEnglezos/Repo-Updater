import 'dart:math' show sqrt2;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/status_box.dart';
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
            status: (label, _t.accent),
            downloading: const [Os.windows],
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

  testWidgets('an update has the accent border', (tester) async {
    final side = await pumpCard(tester, ProjectState.updateAvailable, 'Update');
    expect(side.color, _t.accent);
  });

  // The corner icon says the rest, in its tooltip and to screen readers too.
  testWidgets('a card names only a status its corner does not', (tester) async {
    for (final (state, label, shown) in [
      (ProjectState.upToDate, 'Up to date', true),
      (ProjectState.upToDate, 'Ready to install', false),
      (ProjectState.installed, 'Installed', false),
      (ProjectState.installed, 'App not found', true),
      (ProjectState.updateAvailable, 'Update', false),
      (ProjectState.updateAvailable, 'Update v2', false),
      (ProjectState.updateAvailable, 'Download failed', true),
    ]) {
      await pumpCard(tester, state, label, file: 'saved.exe');
      expect(
        find.text(label),
        shown ? findsOneWidget : findsNothing,
        reason: label,
      );
      expect(find.bySemanticsLabel(RegExp(label)), findsOneWidget);
      expect(find.byKey(const ValueKey('card-fold')), findsOneWidget);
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
    List<String> downloading = const [Os.windows, Os.android],
    bool selecting = false,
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
                selecting: selecting,
                row: (_, _) => ProjectRow(
                  selecting: selecting,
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
        RegExp(
          'v1.0.0.*Up to date.*Downloads Android files, Also available: Windows.*auto-download on',
        ),
      ),
      findsOneWidget,
    );
  });

  // A failed check must not look current.
  testWidgets('a failed check keeps its chip', (tester) async {
    await pumpCard(tester, ProjectState.upToDate, 'Not checked: offline');
    expect(find.text('Not checked: offline'), findsOneWidget);
  });

  // The one message that says the data is stale is the longest one.
  testWidgets('a long status keeps its room and the tooltip has it all', (
    tester,
  ) async {
    const long = 'Not checked: rate limited';
    await pumpCard(tester, ProjectState.upToDate, long);
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(StatusChip)).width,
      greaterThan(tester.getSize(find.byType(ProjectCard)).width / 2),
    );
    expect(
      tester
          .widget<Tooltip>(find.byType(Tooltip).first)
          .richMessage!
          .toPlainText(),
      contains('v1.0.0 · $long'),
    );
  });

  for (final cards in [false, true]) {
    testWidgets(
      'a phone ${cards ? 'card' : 'row'} fits a long name and status',
      (tester) async {
        final p = fixtureProject('a-project-with-a-long-name');
        const status = ('Not checked: rate limited', Color(0xFF000000));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(_t, Brightness.light),
            home: Center(
              child: SizedBox(
                width: 390,
                child: cards
                    ? PhoneProjectCard(
                        project: p,
                        status: status,
                        downloading: const [Os.android],
                        onOpen: () {},
                      )
                    : PhoneProjectRow(
                        project: p,
                        status: status,
                        downloading: const [Os.android],
                        onOpen: () {},
                      ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        final chip = tester.getSize(find.byType(StatusChip)).width;
        expect(chip, inExclusiveRange(390 / 2, 390 * 2 / 3));
        expect(tester.getSize(find.text(p.name)).width, greaterThan(80));
      },
    );
  }

  testWidgets('a phone card says once that there are no releases', (
    tester,
  ) async {
    Future<void> pump(String status) => tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(_t, Brightness.light),
        home: Center(
          child: PhoneProjectCard(
            project: fixtureProject('a', state: ProjectState.noReleases),
            status: (status, _t.mutedForeground),
            downloading: const [Os.android],
            onOpen: () {},
          ),
        ),
      ),
    );
    await pump(noReleasesYet);
    expect(find.text(noReleasesYet), findsOneWidget);
    await pump('Paused');
    expect(find.text(noReleasesYet), findsOneWidget);
  });

  group('select mode', () {
    Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(_t, Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 340, height: 176, child: child),
          ),
        ),
      ),
    );

    for (final (name, make) in [
      ('a card', ProjectCard.new),
      ('a row', ProjectRow.new),
      ('a phone row', PhoneProjectRow.new),
      ('a phone card', PhoneProjectCard.new),
    ]) {
      testWidgets('$name shows a box, and a neutral fill once picked', (
        tester,
      ) async {
        for (final (selecting, selected) in [
          (false, false),
          (true, false),
          (true, true),
        ]) {
          await pump(
            tester,
            make(
              project: withRelease(),
              status: ('Up to date', _t.success),
              downloading: const [Os.windows],
              onOpen: () {},
              selecting: selecting,
              selected: selected,
            ),
          );
          final boxes = tester.widgetList<Checkbox>(find.byType(Checkbox));
          expect(boxes.map((b) => b.value), [if (selecting) selected]);
          expect(
            tester
                .widget<Material>(find.byKey(const ValueKey('card-surface')))
                .color,
            selected ? Color.alphaBlend(_t.selection, _t.card) : _t.card,
          );
        }
      });
    }

    testWidgets('a phone card hides its button and keeps its height', (
      tester,
    ) async {
      asAndroid();
      final button = find.text('Download');
      final heights = <double>{};
      for (final selecting in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(
              _t,
              Brightness.light,
            ).copyWith(materialTapTargetSize: MaterialTapTargetSize.padded),
            home: Scaffold(
              body: ListView(
                children: [
                  PhoneProjectCard(
                    project: withRelease(),
                    status: ('Update', _t.accent),
                    downloading: const [Os.windows],
                    onOpen: () {},
                    selecting: selecting,
                    action: FilledButton(
                      onPressed: () {},
                      child: const Text('Download'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        expect(button.hitTestable(), selecting ? findsNothing : findsOneWidget);
        heights.add(tester.getSize(find.byType(PhoneProjectCard)).height);
      }
      expect(heights, hasLength(1));
    });

    testWidgets('the table header moves over with the rows', (tester) async {
      Future<(double, double)> lefts({required bool selecting}) async {
        await pumpTable(tester, 1000, withRelease(), selecting: selecting);
        return (
          tester.getTopLeft(find.text('Project')).dx,
          tester.getTopLeft(find.textContaining('a  acme')).dx,
        );
      }

      final (head, row) = await lefts(selecting: false);
      expect(head, row);
      final (shiftedHead, shiftedRow) = await lefts(selecting: true);
      expect(shiftedHead, shiftedRow);
      expect(shiftedHead, greaterThan(head));
    });
  });

  group('corner fold', () {
    IconData? icon(WidgetTester tester) {
      final fold = find.byKey(const ValueKey('card-fold'));
      if (fold.evaluate().isEmpty) return null;
      return tester
          .widget<Icon>(find.descendant(of: fold, matching: find.byType(Icon)))
          .icon;
    }

    testWidgets('shows its state as an icon, and nothing without a file', (
      tester,
    ) async {
      await pumpCard(tester, ProjectState.updateAvailable, 'Update');
      expect(icon(tester), Icons.autorenew);
      await pumpCard(tester, ProjectState.installed, 'Installed');
      expect(icon(tester), Icons.computer);
      await pumpCard(tester, ProjectState.upToDate, 'Up to date', file: 'a');
      expect(icon(tester), Icons.folder);
      await pumpCard(tester, ProjectState.upToDate, 'Up to date');
      expect(icon(tester), isNull);
    });

    testWidgets('its icon is as far from the diagonal as from the edges', (
      tester,
    ) async {
      await pumpCard(tester, ProjectState.installed, 'Installed');
      final fold = find.byKey(const ValueKey('card-fold'));
      final box = tester.getRect(fold);
      final icon = tester.getCenter(
        find.descendant(of: fold, matching: find.byType(Icon)),
      );
      final right = box.right - icon.dx;
      final top = icon.dy - box.top;
      final diagonal = (box.width - right - top) / sqrt2;
      expect(right, top);
      expect(diagonal, closeTo(top, 0.5));
    });

    testWidgets('its icon is spelled out on hover and for screen readers', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      for (final (state, file, meaning) in [
        (ProjectState.updateAvailable, null, 'Update available'),
        (ProjectState.installed, null, 'Installed'),
        (ProjectState.upToDate, 'a', 'Downloaded'),
      ]) {
        await pumpCard(tester, state, 'Not checked: offline', file: file);
        expect(
          find.ancestor(
            of: find.byKey(const ValueKey('card-fold')),
            matching: find.byTooltip(meaning),
          ),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel(RegExp('Not checked: offline, $meaning')),
          findsOneWidget,
        );
      }
      handle.dispose();
    });

    testWidgets('a status that says it already is read once', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpCard(tester, ProjectState.installed, 'Installed');
      expect(
        find.bySemanticsLabel(RegExp('Installed.*Installed')),
        findsNothing,
      );
      handle.dispose();
    });
  });

  group('platforms', () {
    Future<String> pumpFiles(WidgetTester tester, List<String> files) async {
      final p = fixtureProject('a', release: rel('v1', Duration.zero, files));
      await pumpTable(tester, 1000, p, downloading: const [Os.windows]);
      return tester
          .widget<Tooltip>(find.byType(Tooltip).first)
          .richMessage!
          .toPlainText();
    }

    testWidgets('only those the project downloads have an icon', (
      tester,
    ) async {
      final tooltip = await pumpFiles(tester, ['a.exe', 'a.apk']);
      expect(find.byKey(const ValueKey('os-${Os.windows}')), findsOneWidget);
      expect(find.byKey(const ValueKey('os-${Os.android}')), findsNothing);
      expect(tooltip, contains('Downloads Windows files'));
      expect(tooltip, contains('Also available: Android'));
    });

    testWidgets('a release for other platforms only says so', (tester) async {
      final tooltip = await pumpFiles(tester, ['a.apk']);
      expect(find.byType(FaIcon), findsNothing);
      expect(find.text('Not for Windows'), findsOneWidget);
      expect(tooltip, contains('Not for Windows\nAvailable: Android'));
    });

    testWidgets('a release with no files says nothing', (tester) async {
      final tooltip = await pumpFiles(tester, []);
      expect(find.textContaining('Not for'), findsNothing);
      expect(tooltip, isNot(contains('vailable')));
    });
  });

  for (final (t, brightness) in [
    (UiTokens.light, Brightness.light),
    (UiTokens.oled, Brightness.dark),
  ]) {
    testWidgets(
      'a picked row is filled, its chip is not (${brightness.name})',
      (tester) async {
        Future<(Color, Color)> fills({required bool selected}) async {
          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(t, brightness),
              home: Scaffold(
                body: ProjectRow(
                  project: fixtureProject('a'),
                  status: ('Update', t.accent),
                  selected: selected,
                  downloading: const [Os.windows],
                  onOpen: () {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final surface = tester.widget<Material>(
            find.byKey(const ValueKey('card-surface')),
          );
          final chip = tester.widget<DecoratedBox>(
            find.descendant(
              of: find.byType(StatusChip),
              matching: find.byType(DecoratedBox),
            ),
          );
          return (surface.color!, (chip.decoration as BoxDecoration).color!);
        }

        final (plain, plainChip) = await fills(selected: false);
        final (picked, pickedChip) = await fills(selected: true);
        expect(plain, t.card);
        expect(picked, Color.alphaBlend(t.selection, t.card));
        // The tint would otherwise take contrast from the label.
        expect(pickedChip, plainChip);
        expect(pickedChip.a, 1);
      },
    );
  }
}
