import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/project_card.dart';
import 'package:repo_updater/widgets/segments.dart';

import 'fixtures.dart';
import 'pump.dart';

Finder chipWithTooltip(String label) =>
    find.ancestor(of: find.byTooltip(label), matching: find.byType(FilterChip));

void main() {
  testWidgets(
    'the system bars are transparent with icons that follow the theme',
    (tester) async {
      final s = await pumpApp(tester, const Size(1280, 800));
      // The first region is the app's own; pages like an AppBar add more below.
      SystemUiOverlayStyle bars() => tester
          .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
            find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
          )
          .value;

      expect(bars().systemNavigationBarColor, Colors.transparent);
      expect(bars().statusBarColor, Colors.transparent);
      expect(bars().systemNavigationBarIconBrightness, Brightness.dark);
      expect(bars().statusBarIconBrightness, Brightness.dark);

      await s.updateSettings(s.settings.copyWith(darkTheme: true));
      await tester.pump();
      expect(bars().systemNavigationBarIconBrightness, Brightness.light);
      expect(bars().statusBarIconBrightness, Brightness.light);
    },
  );

  testWidgets('a new library shows an empty state with Add, not sample data', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 800), state: stateWith());
    expect(find.text('Your library is empty'), findsOneWidget);
    await tester.tap(find.text('Add repositories'));
    await tester.pumpAndSettle();
    expect(
      find.text('Add repositories'),
      findsNWidgets(2),
      reason: 'button and dialog title',
    );
  });

  testWidgets('adding a link puts a real card in the library', (tester) async {
    final host = FakeHost({
      'pixelforge': repoInfo([
        rel('v2.9.0', const Duration(days: 3)),
      ], description: 'Fast editor.'),
    });
    await pumpApp(tester, const Size(1280, 800), state: stateWith(host: host));
    await tester.tap(find.text('Add repositories'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField),
      'https://github.com/acme/pixelforge',
    );
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Add'),
      ),
    );
    await tester.pumpAndSettle();
    expect(card('pixelforge'), findsOneWidget);
    expect(find.text('Your library is empty'), findsNothing);
  });

  // Bottom bar under 600, rail up to 1023, sidebar from 1024.
  for (final (size, bar, rail, sidebar) in [
    (const Size(400, 800), true, false, false),
    (const Size(800, 900), false, true, false),
    (const Size(1280, 800), false, false, true),
  ]) {
    testWidgets('navigation adapts at ${size.width.toInt()} px', (
      tester,
    ) async {
      await pumpApp(tester, size);
      Matcher one(bool shown) => shown ? findsOneWidget : findsNothing;
      expect(find.byType(NavigationBar), one(bar));
      expect(find.byType(NavigationRail), one(rail));
      expect(find.byKey(const ValueKey('nav-Library')), one(sidebar));
    });
  }

  testWidgets('Library lists every project and a folder narrows it', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 1000));
    expect(card('agentdeck'), findsOneWidget, reason: 'lives in a folder');
    expect(card('tunebox'), findsOneWidget, reason: 'lives in no folder');

    await tester.tap(find.byKey(const ValueKey('folder-tools')));
    await tester.pump();
    expect(card('agentdeck'), findsOneWidget);
    expect(card('tunebox'), findsNothing);
  });

  testWidgets('narrow windows reach folders from the Library itself', (
    tester,
  ) async {
    await pumpApp(tester, const Size(800, 1000));
    await tester.tap(find.byKey(const ValueKey('folder-tools')));
    await tester.pump();
    expect(card('tunebox'), findsNothing);
  });

  testWidgets('search flattens results; no results offers to clear', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 1000));
    await tester.enterText(find.byType(TextField), 'tag:ai');
    await tester.pump();
    expect(card('agentdeck'), findsOneWidget);
    expect(card('tunebox'), findsNothing);

    await tester.enterText(find.byType(TextField), 'zzzz');
    await tester.pump();
    expect(find.text('No projects match'), findsOneWidget);
    await tester.tap(find.text('Clear filters'));
    await tester.pump();
    expect(card('tunebox'), findsOneWidget);
  });

  group('OS tags', () {
    const age = Duration(days: 1);
    final osLibrary = LibraryData(
      folders: fixtureFolders,
      settings: const Settings(gridView: true),
      projects: [
        fixtureProject('droid', release: rel('v1', age, ['a.apk'])),
        fixtureProject('desk', release: rel('v1', age, ['a.exe'])),
        fixtureProject(
          'foldered',
          folderIds: ['tools'],
          release: rel('v1', age, ['a.apk']),
        ),
        fixtureProject(
          'desk-foldered',
          folderIds: ['tools'],
          release: rel('v1', age, ['a.exe']),
        ),
      ],
    );
    Finder chip(String label) => chipWithTooltip(label);

    // The chips filter on the files each release has.
    testWidgets('the Library chips filter by them', (tester) async {
      await pumpApp(
        tester,
        const Size(1280, 1000),
        state: stateWith(data: osLibrary),
      );

      await tester.tap(chip('Android'));
      await tester.pump();
      expect(card('droid'), findsOneWidget);
      expect(card('foldered'), findsOneWidget);
      expect(card('desk'), findsNothing);

      await tester.tap(chip('macOS'));
      await tester.tap(chip('Android'));
      await tester.pump();
      await tester.tap(find.text('Clear filters'));
      await tester.pump();
      expect(card('desk'), findsOneWidget);
      expect(tester.widget<FilterChip>(chip('macOS')).selected, isFalse);
    });

    testWidgets('the chips filter inside a folder', (tester) async {
      await pumpApp(
        tester,
        const Size(1280, 1000),
        state: stateWith(data: osLibrary),
      );
      await tester.tap(find.byKey(const ValueKey('folder-tools')));
      await tester.pump();
      await tester.tap(chip('Windows'));
      await tester.pump();
      expect(card('desk-foldered'), findsOneWidget);
      expect(card('foldered'), findsNothing);
      expect(card('desk'), findsNothing);
    });

    testWidgets('large text on a narrow card does not overflow', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpApp(
        tester,
        const Size(404, 2000),
        state: stateWith(
          data: LibraryData(
            settings: const Settings(gridView: true),
            projects: [
              fixtureProject(
                'everywhere',
                release: rel('v1', age, [
                  'a.exe',
                  'a.deb',
                  'a.dmg',
                  'a.apk',
                  'a.ipa',
                ]),
              ),
              fixtureProject('other'),
            ],
          ),
        ),
      );
      // Any overflow fails the test.
      expect(card('everywhere'), findsOneWidget);
    });
  });

  testWidgets(
    'the search field has a magnifying glass and matches the filter height',
    (tester) async {
      await loadAppFont();
      await pumpApp(tester, const Size(1280, 1000));
      final field = find.widgetWithIcon(TextField, Icons.search);
      double fieldHeight() => tester.getSize(field).height;
      for (final label in ['Updates', 'Auto-download']) {
        expect(
          tester.getSize(find.widgetWithText(FilterChip, label)).height,
          fieldHeight(),
        );
      }
      expect(tester.getSize(chipWithTooltip('Windows')).height, fieldHeight());
      expect(
        tester.getBottomLeft(find.byTooltip('List')).dy,
        tester.getBottomLeft(find.widgetWithText(FilterChip, 'Updates')).dy,
      );

      // The clear button must not stretch it.
      final before = fieldHeight();
      await tester.enterText(field, 'x');
      await tester.pump();
      expect(find.byTooltip('Clear search'), findsOneWidget);
      expect(fieldHeight(), before);
    },
  );

  testWidgets(
    'List and Grid match the other buttons on dense desktop layouts',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(UiTokens.light, Brightness.light).copyWith(
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          home: Scaffold(
            body: Column(
              children: [
                ViewSwitch(state: stateWith()),
                OutlinedButton(
                  onPressed: () {},
                  child: const Text('Check now'),
                ),
              ],
            ),
          ),
        ),
      );
      final height = tester.getSize(find.byType(OutlinedButton)).height;
      for (final tooltip in ['List', 'Grid']) {
        expect(tester.getSize(find.byTooltip(tooltip)), Size.square(height));
      }
    },
  );

  testWidgets('a filter stays as tall as a button on dense desktop layouts', (
    tester,
  ) async {
    late double height;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(visualDensity: VisualDensity.compact),
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (context) {
                height = controlHeight(context);
                return FilterToggle(
                  label: const Text('Updates'),
                  selected: false,
                  onSelected: (_) {},
                );
              },
            ),
          ),
        ),
      ),
    );
    expect(tester.getSize(find.byType(FilterChip)).height, height);
  });

  for (final layout in UiLayout.values) {
    testWidgets('the shell at the narrowest ${layout.name} width', (
      tester,
    ) async {
      final width = layout == UiLayout.phone ? 360.0 : layout.from;
      await pumpApp(tester, Size(width, 1000));
      Matcher when(bool shown) => shown ? findsOneWidget : findsNothing;
      final sidebar = layout >= UiLayout.desktop;
      expect(find.byType(NavigationBar), when(layout == UiLayout.phone));
      expect(
        find.byType(NavigationRail),
        when(layout >= UiLayout.tablet && !sidebar),
      );
      expect(find.byKey(const ValueKey('nav-Library')), when(sidebar));
      await openProject(tester, 'pixelforge');
      expect(
        find.byKey(const ValueKey('panel-handle')),
        when(layout >= UiLayout.desktopWide),
      );
      await tester.pumpWidget(const SizedBox());
      await pumpApp(tester, Size(width, 1000));
      await tapNav(tester, 'Settings');
      // Without the pane the page list fills the screen, with no page open.
      expect(
        find.text('Stored securely on this device only.'),
        when(layout >= UiLayout.tabletWide),
      );
    });
  }

  for (final dark in [false, true]) {
    testWidgets('what is picked is neutral, dark $dark', (tester) async {
      await pumpApp(
        tester,
        const Size(1280, 1000),
        state: stateWith(
          data: LibraryData(
            projects: fixtureProjects,
            settings: Settings(darkTheme: dark),
          ),
        ),
      );
      final t = dark ? UiTokens.oled : UiTokens.light;
      Material around(Finder f) => tester.widget<Material>(
        find.descendant(of: f, matching: find.byType(Material)).first,
      );
      expect(
        around(find.byKey(const ValueKey('nav-Library'))).color,
        t.selection,
      );
      final list = tester.widget<IconButton>(
        find.ancestor(
          of: find.byIcon(Icons.view_list_outlined),
          matching: find.byType(IconButton),
        ),
      );
      expect(list.isSelected, isTrue);
      expect(list.style?.backgroundColor?.resolve({}), t.selection);
      expect(list.style?.foregroundColor?.resolve({}), t.foreground);

      await tapNav(tester, 'Settings');
      final page = tester.widget<ListTile>(
        find.byKey(const ValueKey('settings-accounts')),
      );
      expect(page.selected, isTrue);
      expect(page.selectedTileColor, t.selection);
      expect(page.selectedColor, t.foreground);
    });
  }

  testWidgets('hovering a card shows its description and tags', (tester) async {
    await pumpApp(tester, const Size(1280, 1000));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(card('pixelforge')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(
      find.textContaining('Fast, scriptable image editor.', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('#image', findRichText: true), findsWidgets);
  });

  testWidgets('auto-download repos get their own group, not a tint', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 1000));
    double top(Finder f) => tester.getTopLeft(f).dy;
    const autoGroup = ValueKey('group-auto');
    const otherGroup = ValueKey('group-other');
    expect(top(find.byKey(autoGroup)), lessThan(top(card('pixelforge'))));
    expect(top(card('pixelforge')), lessThan(top(find.byKey(otherGroup))));
    expect(top(find.byKey(otherGroup)), lessThan(top(card('tunebox'))));
    expect(
      tester
          .widget<Material>(
            find.descendant(
              of: card('pixelforge'),
              matching: find.byKey(const ValueKey('card-surface')),
            ),
          )
          .color,
      UiTokens.light.card,
    );
  });

  testWidgets('a folder with no auto-download repos still shows the group', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 1000));
    await tester.tap(find.text('Tools').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('group-auto')), findsOneWidget);
    expect(find.textContaining('Turn on Auto-download'), findsOneWidget);
    expect(card('agentdeck'), findsOneWidget);
  });

  testWidgets('the grid has the same groups as the list', (tester) async {
    final s = await pumpApp(tester, const Size(1280, 1000));
    await s.updateSettings(s.settings.copyWith(gridView: true));
    await tester.pumpAndSettle();
    expect(find.byType(ProjectCard), findsWidgets);
    expect(find.byKey(const ValueKey('group-auto')), findsOneWidget);
    expect(find.byKey(const ValueKey('group-other')), findsOneWidget);
  });
}
