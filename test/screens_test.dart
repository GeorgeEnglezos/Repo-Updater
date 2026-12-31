import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/screens/app_shell.dart';
import 'package:repo_updater/screens/project_detail_screen.dart';
import 'package:repo_updater/screens/settings_screen.dart';
import 'package:repo_updater/screens/setup_wizard.dart';
import 'package:repo_updater/screens/updates_screen.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/asset_picker.dart';
import 'package:repo_updater/services/background.dart';
import 'package:repo_updater/services/build_info.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/notifications.dart';
import 'package:repo_updater/services/repo_ref.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/theme/app_theme.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/accounts.dart';
import 'package:repo_updater/widgets/install_dialog.dart' show androidAutoNote;
import 'package:repo_updater/widgets/segments.dart';
import 'package:repo_updater/widgets/app_version.dart';
import 'package:repo_updater/widgets/labeled_frame.dart';
import 'package:repo_updater/widgets/list_frame.dart';
import 'package:repo_updater/widgets/project_card.dart';
import 'package:repo_updater/widgets/setting_rows.dart';
import 'package:repo_updater/widgets/status.dart';
import 'package:tray_manager/tray_manager.dart' show MenuItem;

import 'fixtures.dart';
import 'pump.dart';

void main() {
  group('picking a download folder that has a library', () {
    late Directory dir;
    late String b;
    late AppState state;
    late bool? adopted;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('repo_updater_pick');
      final a = p.join(dir.path, 'a');
      b = p.join(dir.path, 'b');
      state = stateWith(
        store: LibraryStore(
          File(p.join(a, LibraryStore.fileName)),
          pointer: File(p.join(dir.path, 'library-folder.txt')),
        ),
        defaultDownloadRoot: a,
        data: LibraryData(projects: [fixtureProject('mine')]),
      );
      adopted = null;
    });
    tearDown(() => deleteWhenFree(dir));

    // File reads need real time, which widget tests only give in runAsync.
    Future<void> pick(WidgetTester tester) async {
      await tester.runAsync(
        () => LibraryStore(
          File(p.join(b, LibraryStore.fileName)),
        ).save(LibraryData(projects: fixtureProjects)),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(UiTokens.light, Brightness.light),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => adopted = await changeDownloadLayout(
                context,
                state,
                (now) => now.copyWith(downloadFolder: b),
              ),
              child: const Text('pick'),
            ),
          ),
        ),
      );
      await tapReally(
        tester,
        find.text('pick'),
        () => find.text("Use this folder's").evaluate().isNotEmpty,
      );
    }

    testWidgets('shows both counts and can use the folder\'s', (tester) async {
      await pick(tester);
      expect(
        find.textContaining('with ${fixtureProjects.length} projects'),
        findsOneWidget,
      );
      expect(find.textContaining('Yours has 1 project.'), findsOneWidget);
      expectDialogButtonsMatch(tester);
      await tapReally(
        tester,
        find.text("Use this folder's"),
        () => adopted != null,
      );
      expect(adopted, isTrue);
      expect(state.projects, hasLength(fixtureProjects.length));
    });

    testWidgets('Keep mine keeps a setting changed while it asked', (
      tester,
    ) async {
      await pick(tester);
      await tester.runAsync(
        () => state.updateSettings(state.settings.copyWith(darkTheme: true)),
      );
      await tapReally(tester, find.text('Keep mine'), () => adopted != null);
      expect(state.settings.downloadFolder, b);
      expect(state.settings.darkTheme, isTrue);
    });

    testWidgets('Cancel changes nothing', (tester) async {
      await pick(tester);
      await tapReally(tester, find.text('Cancel'), () => adopted != null);
      expect(adopted, isFalse);
      expect(state.settings.downloadFolder, '');
      expect(state.projects.map((x) => x.name), ['mine']);
    });
  });

  testWidgets('a held library says so on every page until it ends', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('repo_updater_held');
    addTearDown(() => deleteWhenFree(dir));
    final file = File(p.join(dir.path, LibraryStore.fileName))
      ..writeAsStringSync('{}');
    final state = stateWith(
      store: LibraryStore(HeldFile(file.path), retryWait: Duration.zero),
    );
    await tester.runAsync(state.load);
    await pumpApp(tester, const Size(360, 900), state: state);
    final held = find.textContaining('Nothing you change is being saved');
    expect(held, findsOneWidget);

    state.report();
    await settle(tester);
    await tester.tap(find.widgetWithText(TextButton, 'Dismiss'));
    await settle(tester);
    expect(find.text('Dismiss'), findsNothing);
    expect(held, findsOneWidget);
    await tapNav(tester, 'Settings');
    expect(held.hitTestable(), findsOneWidget);
  });

  // Any overflow fails the test: every screen at phone, tablet, a window with
  // a sidebar but no panel, and desktop, in both views and both themes.
  for (final width in [360.0, 600.0, 1100.0, 1280.0]) {
    for (final grid in [false, true]) {
      testWidgets(
        'every screen renders cleanly at ${width.toInt()} px, grid $grid',
        (tester) async {
          await pumpApp(
            tester,
            Size(width, 900),
            state: stateWith(
              data: LibraryData(
                folders: fixtureFolders,
                projects: fixtureProjects,
                settings: Settings(gridView: grid, darkTheme: grid),
              ),
            ),
          );
          await tapNav(tester, 'Updates');
          await tapNav(tester, 'Settings');
          await tapNav(tester, 'Library');
          await openProject(tester, 'pixelforge');
          final latest = width < UiLayout.tablet.from
              ? 'Releases'
              : 'Latest release';
          await tapVisible(tester, find.widgetWithText(Tab, latest));
          expect(find.text('Release notes'), findsOneWidget);
          await tapVisible(tester, find.widgetWithText(Tab, 'Settings'));
          expect(find.text('Remove from library'), findsOneWidget);
          if (width >= 1200) {
            await tapVisible(tester, find.text('Close'));
          } else {
            await tester.pageBack();
            await settle(tester);
          }
          expect(find.text('Remove from library'), findsNothing);
        },
      );
    }
  }

  group('notification taps', () {
    const size = Size(1280, 900);
    AppState library() => stateWith(data: fullLibrary);

    testWidgets('a project with something to show filters Updates', (
      tester,
    ) async {
      final state = await pumpApp(tester, size, state: library());
      state.handleNote(NoteAction.open, 'github:acme/pixelforge');
      await settle(tester);
      expect(find.text('Showing pixelforge'), findsOneWidget);
      expect(card('orbit-notes'), findsNothing);
    });

    testWidgets('a note about a replaced release names the newer one', (
      tester,
    ) async {
      final state = await pumpApp(tester, size, state: library());
      const id = 'github:acme/pixelforge';
      final latest = state.byId(id)!.latestRelease!.tag;
      state.handleNote(NoteAction.open, id, 'v2.8.1');
      await settle(tester);
      expect(
        find.text('Showing pixelforge. v2.8.1 was replaced by $latest.'),
        findsOneWidget,
      );

      state.handleNote(NoteAction.open, id, latest);
      await settle(tester);
      expect(find.text('Showing pixelforge'), findsOneWidget);
    });

    testWidgets('a project with nothing on Updates opens instead', (
      tester,
    ) async {
      final state = await pumpApp(tester, size, state: library());
      state.handleNote(NoteAction.details, 'github:acme/tunebox');
      await settle(tester);
      expect(find.textContaining('Showing'), findsNothing);
      expect(find.text('You are up to date.'), findsNothing);
      expect(find.byType(ProjectDetails), findsOneWidget);
    });

    testWidgets('below the panel width it opens as a page', (tester) async {
      final state = await pumpApp(
        tester,
        const Size(600, 900),
        state: library(),
      );
      state.handleNote(NoteAction.open, 'github:acme/tunebox');
      await settle(tester);
      await settle(tester);
      expect(find.byType(ProjectDetailScreen), findsOneWidget);
    });

    testWidgets('the page stays above the system gesture bar', (tester) async {
      const bar = FakeViewPadding(bottom: 48);
      tester.view.padding = bar;
      tester.view.viewPadding = bar;
      final state = await pumpApp(
        tester,
        const Size(600, 900),
        state: library(),
      );
      state.handleNote(NoteAction.open, 'github:acme/tunebox');
      await settle(tester);
      await settle(tester);
      final list = find.descendant(
        of: find.byType(ProjectDetailScreen),
        matching: find.byType(ListView),
      );
      expect(tester.getRect(list.first).bottom, lessThanOrEqualTo(900 - 48));
    });

    testWidgets('a removed project falls back to all of Updates', (
      tester,
    ) async {
      final state = await pumpApp(tester, size, state: library());
      state.handleNote(NoteAction.open, 'github:acme/gone');
      await settle(tester);
      expect(find.textContaining('Showing'), findsNothing);
      expect(card('pixelforge'), findsOneWidget);
    });

    for (final width in [360.0, 1280.0]) {
      testWidgets('Fix in Settings lands on Accounts at ${width.toInt()} px', (
        tester,
      ) async {
        final state = await pumpApp(tester, Size(width, 900), state: library());
        state.handleNote(NoteAction.fixSettings, null);
        await settle(tester);
        await settle(tester);
        expect(find.text('GitHub requests'), findsOneWidget);
      });
    }

    testWidgets('an open dialog closes to show the update', (tester) async {
      final state = await pumpApp(tester, size, state: library());
      await tester.tap(find.text('New folder'));
      await settle(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      state.handleNote(NoteAction.open, 'github:acme/pixelforge');
      await settle(tester);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Showing pixelforge'), findsOneWidget);
    });

    // Each lands elsewhere: Updates, a project page and a settings page.
    for (final (action, id) in [
      (NoteAction.open, 'github:acme/pixelforge'),
      (NoteAction.open, 'github:acme/tunebox'),
      (NoteAction.fixSettings, null),
    ]) {
      testWidgets('${action.name} on $id leaves the setup wizard open', (
        tester,
      ) async {
        final state = await pumpApp(
          tester,
          const Size(600, 900),
          state: library(),
        );
        final shell = tester.element(find.byType(AppShell));
        unawaited(showSetupWizard(shell, state));
        await settle(tester);
        await tester.tap(find.widgetWithText(FilledButton, 'Next'));
        await settle(tester);

        state.handleNote(action, id);
        await settle(tester);
        await settle(tester);
        // On top, and on the step it was on.
        expect(find.text('Set up Repo Updater').hitTestable(), findsOneWidget);
        expect(find.text('Back').hitTestable(), findsOneWidget);
      });
    }

    // Only Fix picks Accounts: the tray keeps the page last shown.
    testWidgets('the tray opens Settings on the page last shown', (
      tester,
    ) async {
      final state = await pumpApp(tester, size, state: library());
      await tapSettingsPage(tester, SettingsPage.checking);
      await tapNav(tester, 'Library');
      DesktopShell(
        state,
      ).onTrayMenuItemClick(MenuItem(key: 'settings', label: 'Settings'));
      await settle(tester);
      expect(find.text('Check on app start'), findsOneWidget);
    });
  });

  testWidgets('an expired token shows on the Library with its Fix', (
    tester,
  ) async {
    final state = AppState(
      checkerFor: (_) => throw UnimplementedError(),
      checkToken: (_, _) async => (login: 'me', error: null),
      initial: fullLibrary,
    );
    await pumpApp(tester, const Size(1280, 900), state: state);
    await state.accounts.connect(Host.gitlab, 'old');
    state.accounts.accountRejected(Host.gitlab, 'old');
    await settle(tester);

    expect(find.textContaining('GitLab token expired'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Reconnect'));
    await settle(tester);
    expect(find.text('Connect GitLab'), findsOneWidget);
  });

  group('Sync button', () {
    Future<AppState> openFolder(WidgetTester tester, Folder folder) async {
      final state = stateWith(
        data: LibraryData(
          folders: [folder],
          projects: [
            fixtureProject('tunebox').copyWith(folderIds: [folder.id]),
          ],
        ),
      );
      await pumpApp(tester, const Size(1280, 900), state: state);
      await tester.tap(find.byKey(ValueKey('folder-${folder.id}')));
      await settle(tester);
      return state;
    }

    testWidgets('an imported folder has it, and it reports the result', (
      tester,
    ) async {
      await openFolder(
        tester,
        const Folder(id: 'f', name: 'Imp', source: FolderSource.githubList),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Sync'));
      await settle(tester);
      expect(find.textContaining('Add the group'), findsOneWidget);
    });

    testWidgets('a local folder does not', (tester) async {
      await openFolder(
        tester,
        const Folder(id: 'f', name: 'Mine', source: FolderSource.local),
      );
      expect(find.widgetWithText(OutlinedButton, 'Sync'), findsNothing);
    });
  });

  testWidgets('the download folder hint follows the grouping setting', (
    tester,
  ) async {
    final state = stateWith();
    await pumpApp(tester, const Size(1280, 4000), state: state);
    await tapSettingsPage(tester, SettingsPage.downloads);
    expect(find.textContaining('its own folder'), findsOneWidget);

    await tester.tap(
      find.widgetWithText(SwitchListTile, 'Group downloads by library folder'),
    );
    await settle(tester);
    expect(state.settings.groupByFolder, isTrue);
    expect(find.textContaining('its own folder'), findsNothing);
    expect(find.textContaining('<library folder>'), findsOneWidget);
  });

  testWidgets('the auto-install switch greys out its kinds and keeps them', (
    tester,
  ) async {
    final state = stateWith();
    await pumpApp(tester, const Size(1280, 4000), state: state);
    await tapSettingsPage(tester, SettingsPage.downloads);
    SwitchListTile row(String label) =>
        tester.widget(find.widgetWithText(SwitchListTile, label));

    await tester.tap(find.text('Portable apps'));
    await settle(tester);
    expect(state.settings.autoInstallOff, [AutoMethod.portable]);

    await tester.tap(find.text('Install updates automatically'));
    await settle(tester);
    expect(state.settings.autoInstall, isFalse);
    expect(row('Portable apps').onChanged, isNull);
    expect(row('Portable apps').value, isFalse);

    await tester.tap(find.text('Install updates automatically'));
    await settle(tester);
    expect(row('Portable apps').onChanged, isNotNull);
    expect(state.settings.autoInstallOff, [AutoMethod.portable]);
  });

  group('Settings layout', () {
    // Any overflow fails the test, as in the sweep at the top of this file.
    for (final width in [360.0, 600.0, 1100.0, 1280.0]) {
      testWidgets('every page renders cleanly at ${width.toInt()} px', (
        tester,
      ) async {
        await pumpApp(tester, Size(width, 900));
        await tapNav(tester, 'Settings');
        for (final page in settingsPages) {
          await tester.tap(find.byKey(ValueKey('settings-${page.name}')));
          await settle(tester);
          expect(find.byType(SettingsCard), findsWidgets);
          if (UiLayout.of(width) < UiLayout.tabletWide) {
            await tester.pageBack();
            await settle(tester);
          }
        }
      });
    }

    for (final width in [360.0, 1280.0]) {
      testWidgets('Run setup again opens the wizard at ${width.toInt()} px', (
        tester,
      ) async {
        await pumpApp(tester, Size(width, 900));
        await tapNav(tester, 'Settings');
        await tester.tap(find.byKey(const ValueKey('settings-setup')));
        await settle(tester);
        expect(find.byType(SetupWizard), findsOneWidget);
        // Any overflow on a step fails the test.
        for (var i = 0; i < 3; i++) {
          await tester.tap(find.widgetWithText(FilledButton, 'Next'));
          await settle(tester);
        }
        expect(find.text('Include pre-releases'), findsOneWidget);
      });
    }

    for (final android in [false, true]) {
      testWidgets('GitHub requests ${android ? 'hides' : 'shows'} on '
          '${android ? 'Android' : 'desktop'}', (tester) async {
        if (android) asAndroid();
        await pumpApp(tester, const Size(1280, 900));
        await tapSettingsPage(tester, SettingsPage.accounts);
        expect(
          find.text('GitHub requests'),
          android ? findsNothing : findsWidgets,
        );
        await tapSettingsPage(
          tester,
          android ? SettingsPage.checks : SettingsPage.downloads,
        );
        expect(
          find.text('Platforms to download'),
          android ? findsNothing : findsOneWidget,
        );
        expect(
          find.text('Delete the APK after installing'),
          android ? findsOneWidget : findsNothing,
        );
      });
    }

    testWidgets('Android has three pages; the middle one holds checking, '
        'maturity and the APK row in that order', (tester) async {
      asAndroid();
      await pumpApp(tester, const Size(360, 4000));
      await tapNav(tester, 'Settings');
      expect(settingsPages.map((p) => p.label), [
        'Accounts',
        'Checks and downloads',
        'Notifications',
      ]);
      for (final p in SettingsPage.values) {
        expect(
          find.byKey(ValueKey('settings-${p.name}')),
          settingsPages.contains(p) ? findsOneWidget : findsNothing,
        );
      }
      await tester.tap(find.byKey(const ValueKey('settings-checks')));
      await settle(tester);
      final rows = [
        'Check interval',
        'Only on Wi-Fi',
        'Pause checks',
        'Wait before a release counts as an update',
        'Include pre-releases',
        'Changes apply from the next check.',
        'Delete the APK after installing',
        'Install updates automatically',
        'App updates',
      ];
      final tops = [for (final r in rows) tester.getTopLeft(find.text(r)).dy];
      expect(tops, [...tops]..sort());
    });

    testWidgets('a phone lists the pages before showing one', (tester) async {
      await pumpApp(tester, const Size(360, 900));
      await tapNav(tester, 'Settings');
      // The theme sits above the list, the rest wait behind their pages.
      expect(find.byType(ThemeSwitch), findsOneWidget);
      expect(find.text('Check on app start'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('settings-checking')));
      await settle(tester);
      expect(find.text('Check on app start'), findsOneWidget);
    });

    testWidgets('a turned off switch does not look on', (tester) async {
      await pumpApp(tester, const Size(1280, 900));
      final context = tester.element(find.byType(AppShell));
      final theme = Theme.of(context).switchTheme;
      final on = {WidgetState.selected};
      final off = {WidgetState.selected, WidgetState.disabled};
      expect(
        theme.trackColor!.resolve(off),
        isNot(theme.trackColor!.resolve(on)),
      );
    });

    testWidgets('a stored value outside the list leaves the choice blank', (
      tester,
    ) async {
      await pumpApp(
        tester,
        const Size(1280, 900),
        state: stateWith(
          data: const LibraryData(settings: Settings(maxDownloads: 9)),
        ),
      );
      await tapSettingsPage(tester, SettingsPage.downloads);
      expect(tester.takeException(), isNull);
      expect(
        tester
            .widgetList<DropdownButton<int>>(find.byType(DropdownButton<int>))
            .first
            .value,
        isNull,
      );
    });
  });

  group('Maturity hours', () {
    Future<AppState> open(WidgetTester tester) async {
      final state = await pumpApp(tester, const Size(1280, 900));
      await tapSettingsPage(tester, SettingsPage.maturity);
      return state;
    }

    final field = find.byKey(const ValueKey('maturity-hours'));

    testWidgets('any whole number of hours is saved as it is typed', (
      tester,
    ) async {
      final state = await open(tester);
      await tester.enterText(field, '36');
      await settle(tester);
      expect(state.settings.maturityHours, 36);
      await tester.enterText(field, '0');
      await settle(tester);
      expect(state.settings.window, Duration.zero);
    });

    testWidgets('anything but digits is refused', (tester) async {
      final state = await open(tester);
      await tester.enterText(field, '-1.5x');
      await settle(tester);
      expect(state.settings.maturityHours, 15);
    });

    testWidgets('a field left empty goes back to the saved hours', (
      tester,
    ) async {
      final state = await open(tester);
      await tester.enterText(field, '');
      await settle(tester);
      expect(state.settings.maturityHours, 24);
      FocusManager.instance.primaryFocus?.unfocus();
      await settle(tester);
      expect(tester.widget<TextField>(field).controller?.text, '24');
    });
  });

  group('Notifications settings', () {
    test('each system gets its own steps, Linux none', () {
      final steps = {
        for (final os in [Os.windows, Os.macos, Os.android])
          enableNotificationsSteps(os),
      };
      expect(steps, hasLength(3));
      expect(steps, isNot(contains(null)));
      expect(enableNotificationsSteps(Os.linux), isNull);
    });

    Future<AppState> openSettings(WidgetTester tester, AppState state) async {
      await pumpApp(tester, const Size(1280, 4000), state: state);
      await tapSettingsPage(tester, SettingsPage.notifications);
      return state;
    }

    testWidgets('the blocked banner follows the system while open', (
      tester,
    ) async {
      var allowed = false;
      final state = stateWith(
        notificationsAllowed: () async => allowed,
        clock: () => fixedNow,
      );
      await state.refreshNotificationStatus();
      await openSettings(tester, state);
      const banner = 'Notifications are off for Repo Updater.';
      expect(find.text(banner), findsOneWidget);

      state.startTimers();
      allowed = true;
      await tester.pump(const Duration(minutes: 1));
      await tester.pump();
      expect(find.text(banner), findsNothing);
      await tester.pumpWidget(const SizedBox());
      state.dispose();
    });
  });

  testWidgets('a project opens in the panel on desktop, a page below that', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 900));
    await openProject(tester, 'tunebox');
    expect(find.byType(ProjectDetails), findsOneWidget);
    expect(find.byType(ProjectDetailScreen), findsNothing);
    expect(card('pixelforge'), findsOneWidget, reason: 'the list stays');
  });

  testWidgets('the sidebar shows the pubspec version', (tester) async {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('version: $appVersion+'));
    await pumpApp(tester, const Size(1280, 900));
    expect(find.text(versionLabel), findsOneWidget);
  });

  group('a newer Repo Updater', () {
    Future<AppState> newer(List<Release> releases) async {
      final state = AppState(
        checkerFor: (_) => throw UnimplementedError(),
        fetchSelf: () async => Fetched(repoInfo(releases)),
        initial: fullLibrary,
      );
      await state.checkAppUpdate();
      return state;
    }

    final release = rel('v99.0.0', const Duration(days: 1), [
      'repo-updater-setup.exe',
      'repo-updater-macos.zip',
      'repo-updater-linux-x64.tar.gz',
      'repo-updater-android.apk',
    ]);
    final chip = find.byKey(const ValueKey('app-update'));

    testWidgets('shows a chip above the sidebar version', (tester) async {
      await pumpApp(
        tester,
        const Size(1280, 900),
        state: await newer([release]),
      );
      expect(find.textContaining('v99.0.0 available'), findsOneWidget);
      expect(
        tester.getBottomLeft(chip).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text(versionLabel)).dy),
      );
    });

    testWidgets('appears on an open Settings page when found', (tester) async {
      final state = AppState(
        checkerFor: (_) => throw UnimplementedError(),
        fetchSelf: () async => Fetched(repoInfo([release])),
        initial: fullLibrary,
      );
      await pumpApp(tester, const Size(390, 844), state: state);
      await tapNav(tester, 'Settings');
      expect(chip, findsNothing);
      await state.checkAppUpdate();
      await settle(tester);
      expect(chip, findsOneWidget);
    });

    testWidgets('Settings leaves the version to the sidebar on desktop', (
      tester,
    ) async {
      await pumpApp(
        tester,
        const Size(1280, 900),
        state: await newer([release]),
      );
      await tapNav(tester, 'Settings');
      expect(find.text(versionLabel), findsOneWidget);
      expect(chip, findsOneWidget);
    });

    testWidgets('shows nothing when this is the newest', (tester) async {
      final old = rel('v$appVersion', const Duration(days: 1), [
        'repo-updater-setup.exe',
      ]);
      await pumpApp(tester, const Size(1280, 900), state: await newer([old]));
      expect(chip, findsNothing);
      expect(find.text(versionLabel), findsOneWidget);
    });

    // Below the sidebar's width only Settings shows the version.
    for (final size in const [Size(390, 844), Size(900, 900)]) {
      testWidgets('Settings shows it with the version at ${size.width}', (
        tester,
      ) async {
        await pumpApp(tester, size, state: await newer([release]));
        expect(find.text(versionLabel), findsNothing);
        await tapNav(tester, 'Settings');
        await tester.ensureVisible(find.text(versionLabel));
        await settle(tester);
        expect(find.text(versionLabel).hitTestable(), findsOneWidget);
        expect(chip.hitTestable(), findsOneWidget);
      });
    }
  });

  testWidgets('a project opens as a page below the panel width', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1100, 900));
    await openProject(tester, 'tunebox');
    expect(find.byType(ProjectDetailScreen), findsOneWidget);
  });

  testWidgets('the List and Grid switch applies to both screens and is saved', (
    tester,
  ) async {
    final state = await pumpApp(tester, const Size(1280, 900));
    expect(find.byType(ProjectRow), findsWidgets);
    expect(find.byType(ProjectCard), findsNothing);

    await tester.tap(find.byTooltip('Grid'));
    await settle(tester);
    expect(state.settings.gridView, isTrue);
    expect(find.byType(ProjectCard), findsWidgets);
    expect(find.byType(ProjectRow), findsNothing);

    await tapNav(tester, 'Updates');
    expect(find.byType(GridView), findsWidgets);
    await tester.tap(find.byTooltip('List'));
    await settle(tester);
    expect(find.byType(GridView), findsNothing);
    expect(state.settings.gridView, isFalse);
  });

  const checkTip = 'Check all projects for updates';
  const addTip = 'Add repositories';

  testWidgets('Library: List and Grid under search, buttons in the title', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 900));
    // Only the sidebar still says where you are.
    expect(find.text('Library'), findsOneWidget);
    final search = find.widgetWithIcon(TextField, Icons.search);
    expect(
      tester.getTopLeft(find.byTooltip('List')).dy,
      greaterThan(tester.getBottomLeft(search).dy),
    );
    expect(
      tester.getTopLeft(find.byTooltip('List')).dx,
      tester.getTopLeft(search).dx,
    );

    final check = tester.getRect(find.byTooltip(checkTip));
    final add = tester.getRect(find.byTooltip(addTip));
    expect(find.text('All projects'), findsNothing);
    expect(check.right, lessThan(add.left));
    expect(check.center.dy, add.center.dy);
    expect(check.height, add.height);
    expect(add.top, tester.getTopLeft(search).dy);
    expect(add.height, tester.getSize(search).height);
    // Flush with the row below.
    expect(
      add.right,
      closeTo(
        tester.getRect(find.widgetWithText(OutlinedButton, 'Select')).right,
        1,
      ),
    );

    // Updates has no search bar, so the switch stays in its toolbar.
    await tapNav(tester, 'Updates');
    expect(find.text('Updates').hitTestable(), findsOneWidget);
    expect(
      tester.getCenter(find.byTooltip('Grid')).dy,
      tester.getCenter(find.text('Check now')).dy,
    );
    await tapNav(tester, 'Settings');
    expect(find.text('Settings'), findsOneWidget);
  });

  testWidgets('narrow lists use one-line rows with nothing cut off', (
    tester,
  ) async {
    await pumpApp(tester, const Size(390, 800));
    expect(find.text('Host'), findsNothing);
    final row = tester.getRect(find.byType(PhoneProjectRow).first);
    expect(row.right, lessThanOrEqualTo(390));
    expect(find.byType(StarCount), findsNothing);
    expect(find.textContaining(' stars'), findsNothing);
  });

  group('phone Library', () {
    Future<AppState> pumpPhone(
      WidgetTester tester, {
      Size size = const Size(390, 800),
    }) async {
      asAndroid();
      final state = stateWith(
        data: LibraryData(
          folders: fixtureFolders,
          projects: [
            fixtureProject(
              'alpha',
              state: ProjectState.updateAvailable,
              release: rel('v2', const Duration(days: 9)),
            ),
            fixtureProject('beta', folderIds: ['tools']),
            fixtureProject('gamma'),
          ],
        ),
        host: FakeHost(
          {},
          fail: {
            for (final n in ['alpha', 'beta', 'gamma'])
              n: HostError(
                HostErrorKind.rateLimited,
                'rate limit reached',
                resetAt: fixedNow.add(const Duration(hours: 1)),
              ),
          },
        ),
      );
      await state.checkAll(announce: false);
      await pumpApp(tester, size, state: state);
      return state;
    }

    testWidgets('a header with Check all, summary chips and one Add button', (
      tester,
    ) async {
      await pumpPhone(tester);
      expect(find.byKey(const ValueKey('library-title')), findsOneWidget);
      expect(find.byTooltip('Check all projects for updates'), findsOneWidget);
      expect(find.byTooltip('Add repositories'), findsOneWidget);
      expect(find.text('3 projects'), findsOneWidget);
      expect(find.text('1 update'), findsOneWidget);
      expect(find.text('3 not checked'), findsOneWidget);
      expect(find.text('·'), findsNothing, reason: 'loose when a line wraps');
      expect(
        find.textContaining('GitHub limit reached. Resets '),
        findsOneWidget,
      );

      // The updates count turns on the Updates filter.
      await tester.tap(find.text('1 update'));
      await settle(tester);
      expect(find.byType(PhoneProjectRow), findsOneWidget);
    });

    testWidgets('filters live in a sheet and show as chips while on', (
      tester,
    ) async {
      await pumpPhone(tester, size: const Size(390, 900));
      // No strip of filter chips running off the screen.
      expect(find.widgetWithText(FilterChip, 'Auto-download'), findsNothing);
      await tester.tap(find.byTooltip('Filters'));
      await settle(tester);
      await tester.tap(find.widgetWithText(FilterChip, 'Updates'));
      await settle(tester);
      await tester.tap(find.text('Show 1 project'));
      await settle(tester);
      expect(find.byType(PhoneProjectRow), findsOneWidget);
      expect(find.widgetWithText(InputChip, 'Updates'), findsOneWidget);
      // What is drawn, without the tap room around it.
      double drawn(Type type) => tester
          .getSize(
            find
                .descendant(
                  of: find.byType(type),
                  matching: find.byType(Material),
                )
                .first,
          )
          .height;
      expect(drawn(InputChip), drawn(TextButton));

      await tester.tap(find.widgetWithText(TextButton, 'Clear'));
      await settle(tester);
      expect(find.byType(PhoneProjectRow), findsNWidgets(3));
      expect(find.byType(InputChip), findsNothing);
    });

    testWidgets('the title picks the folder, in place of folder chips', (
      tester,
    ) async {
      await pumpPhone(tester);
      expect(find.byKey(const ValueKey('folder-tools')), findsNothing);
      expect(find.text('All projects'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('library-title')));
      await settle(tester);
      await tester.tap(find.text('Tools'));
      await settle(tester);
      expect(find.text('All projects'), findsNothing);
      expect(find.text('Tools'), findsOneWidget);
      expect(find.byType(PhoneProjectRow), findsOneWidget);
    });

    testWidgets('Compact or Cards; a card offers its next step', (
      tester,
    ) async {
      // Tall enough to build all three cards.
      final state = await pumpPhone(tester, size: const Size(390, 1400));
      expect(find.byTooltip('Grid'), findsNothing);
      await tester.tap(find.byTooltip('Cards'));
      await settle(tester);
      expect(state.settings.gridView, isTrue);
      expect(find.byType(PhoneProjectRow), findsNothing);
      expect(find.byType(PhoneProjectCard), findsNWidgets(3));
      // Every check hit the rate limit.
      expect(
        find.widgetWithText(OutlinedButton, 'Retry').hitTestable(),
        findsNWidgets(3),
      );

      await tester.tap(find.byTooltip('Compact'));
      await settle(tester);
      expect(find.byType(PhoneProjectRow), findsNWidgets(3));
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets('a card offers Download for an update; up to date, none', (
      tester,
    ) async {
      asAndroid();
      final state = stateWith(
        data: LibraryData(
          projects: [
            fixtureProject(
              'alpha',
              state: ProjectState.updateAvailable,
              // Only a file with a link can be fetched.
              release: Release(
                tag: 'v2',
                publishedAt: fixedNow.subtract(const Duration(days: 9)),
                assets: [
                  Asset(
                    fileName: 'app.apk',
                    sizeBytes: 1,
                    url: 'https://example.com/app',
                  ),
                ],
              ),
            ),
            fixtureProject('beta', release: rel('v1', Duration.zero)),
          ],
        ),
      );
      await state.updateSettings(state.settings.copyWith(gridView: true));
      await pumpApp(tester, const Size(390, 800), state: state);
      final buttons = find.byType(FilledButton).hitTestable();
      expect(buttons, findsOneWidget);
      expect(
        find.descendant(of: buttons, matching: find.text('Download')),
        findsOneWidget,
      );
    });

    testWidgets('long tags and five OSes fit a narrow phone at large text', (
      tester,
    ) async {
      asAndroid();
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final state = stateWith(
        data: LibraryData(
          projects: [
            fixtureProject(
              'a-rather-long-project-name',
              state: ProjectState.updateAvailable,
              seen: 'nightly-2026-11-01-abcdef',
              release: rel('nightly-2026-11-22-abcdef', Duration.zero, [
                'app.exe',
                'app.AppImage',
                'app.dmg',
                'app.apk',
                'app.ipa',
              ]),
            ),
          ],
        ),
      );
      await pumpApp(tester, const Size(320, 1600), state: state);
      expect(find.byType(PhoneProjectRow), findsOneWidget);
      await tester.tap(find.byTooltip('Cards'));
      await settle(tester);
      // Any overflow fails the test.
      expect(find.byType(PhoneProjectCard), findsOneWidget);
    });

    testWidgets('not checked opens Updates', (tester) async {
      await pumpPhone(tester);
      await tester.tap(find.text('3 not checked'));
      await settle(tester);
      expect(find.text("GitHub's hourly limit is used up"), findsOneWidget);
    });

    testWidgets('Connect opens the accounts page', (tester) async {
      await pumpPhone(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Connect'));
      await settle(tester);
      expect(find.byType(AccountsSection), findsOneWidget);
    });
  });

  testWidgets('width picks the layout, on a desktop too', (tester) async {
    await pumpApp(tester, const Size(700, 800));
    expect(find.widgetWithText(FilledButton, 'Add'), findsOneWidget);
    expect(find.byKey(const ValueKey('library-title')), findsNothing);
    tester.view.physicalSize = const Size(390, 800);
    await settle(tester);
    expect(find.widgetWithText(FilledButton, 'Add'), findsNothing);
    expect(find.byKey(const ValueKey('library-title')), findsOneWidget);
    expect(find.byTooltip('Add repositories'), findsOneWidget);
  });

  testWidgets(
    'dragging the panel edge resizes it, saves it, and stops at the limits',
    (tester) async {
      final state = await pumpApp(tester, const Size(1440, 900));
      await openProject(tester, 'tunebox');
      final handle = find.byKey(const ValueKey('panel-handle'));
      double panel() => tester.getSize(find.byType(ProjectDetails)).width;
      final start = panel();

      await tester.drag(handle, const Offset(-100, 0));
      await settle(tester);
      expect(panel(), greaterThan(start + 50));
      expect(state.settings.panelWidth, panel());

      await tester.drag(handle, const Offset(-2000, 0));
      await settle(tester);
      expect(
        tester.getTopLeft(find.byType(ProjectDetails)).dx,
        greaterThan(500),
      );

      await tester.drag(handle, const Offset(2000, 0));
      await settle(tester);
      expect(panel(), lessThan(start));
      expect(panel(), greaterThan(300));
    },
  );

  testWidgets('the theme setting switches between light and OLED', (
    tester,
  ) async {
    final state = await pumpApp(tester, const Size(1280, 900));
    UiTokens tokens() =>
        Theme.of(tester.element(find.byType(AppShell))).extension<UiTokens>()!;
    expect(tokens().background, UiTokens.light.background);

    await tapNav(tester, 'Settings');
    await tester.tap(find.widgetWithText(ThemeSwitch, 'Dark'));
    await settle(tester);
    await tester.pumpAndSettle();
    expect(state.settings.darkTheme, isTrue);
    expect(tokens().background, UiTokens.oled.background);
  });

  testWidgets('the theme switch keeps a setting changed since it was drawn', (
    tester,
  ) async {
    final state = await pumpApp(tester, const Size(1280, 900));
    await tapSettingsPage(tester, SettingsPage.checking);
    final before = state.settings.checkOnStart;
    await tester.tap(find.text('Check on app start'));
    await settle(tester);
    await tester.tap(find.widgetWithText(ThemeSwitch, 'Dark'));
    await settle(tester);
    expect(state.settings.darkTheme, isTrue);
    expect(state.settings.checkOnStart, !before);
  });

  testWidgets('Retry appears on a failed check and checks again', (
    tester,
  ) async {
    final host = FakeHost({
      'emuhub': repoInfo([rel('v7.0.2', const Duration(days: 4))]),
    });
    await pumpApp(
      tester,
      const Size(1280, 900),
      state: stateWith(data: fullLibrary, host: host),
    );
    await openProject(tester, 'emuhub');
    await tapVisible(tester, find.text('Retry'));
    expect(host.asked, contains('emuhub'));
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('a failed download popup leaves on its own', (tester) async {
    final state = stateWith(data: fullLibrary, host: FakeHost({}));
    await pumpApp(tester, const Size(1280, 900), state: state);
    final p = state.projects.firstWhere((x) => x.latestRelease != null);

    state.download(
      p,
      p.latestRelease!,
      const Asset(fileName: 'a.exe', sizeBytes: 1, url: 'http://not-secure/a'),
    );
    await settle(tester);
    expect(find.byType(SnackBar), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a healthy project offers no Retry', (tester) async {
    await pumpApp(tester, const Size(1280, 900));
    await openProject(tester, 'tunebox');
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('an install question that fails leaves the next one asked', (
    tester,
  ) async {
    Project ambiguous(String name) => fixtureProject(
      name,
      state: ProjectState.updateAvailable,
      release: Release(
        tag: 'v2',
        publishedAt: fixedNow,
        assets: const [
          Asset(fileName: 'a.apk', sizeBytes: 1, url: 'https://x.test/a'),
          Asset(fileName: 'b.apk', sizeBytes: 1, url: 'https://x.test/b'),
        ],
      ),
      platforms: ['android'],
    );
    final state = _CannotRemember(
      checkerFor: (_) => throw UnimplementedError(),
      initial: LibraryData(projects: [ambiguous('one'), ambiguous('two')]),
    );
    await pumpApp(tester, const Size(1280, 900), state: state);
    state
      ..handleNote(NoteAction.download, 'github:acme/one')
      ..handleNote(NoteAction.download, 'github:acme/two');
    await settle(tester);
    expect(find.text('Choose a file for one'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Download').last);
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('Choose a file for two'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await settle(tester);
    state.handleNote(NoteAction.download, 'github:acme/one');
    await settle(tester);
    expect(find.text('Choose a file for one'), findsOneWidget);
  });

  testWidgets('system back leaves a folder before leaving the app', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 900));
    await tester.tap(find.byKey(const ValueKey('folder-tools')));
    await tester.pump();
    expect(find.text('Search in Tools'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('Search in Tools'), findsNothing);
  });

  testWidgets('system back on another tab leaves the open folder alone', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 900));
    await tester.tap(find.byKey(const ValueKey('folder-tools')));
    await tester.pump();
    await tapNav(tester, 'Settings');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('GitHub requests').hitTestable(), findsOneWidget);
    await tapNav(tester, 'Library');
    expect(find.text('Search in Tools'), findsOneWidget);
  });

  testWidgets('removing a project asks first and then really removes it', (
    tester,
  ) async {
    final state = await pumpApp(
      tester,
      const Size(1280, 900),
      state: stateWith(data: fullLibrary),
    );
    await openProject(tester, 'tunebox');
    await tapVisible(tester, find.widgetWithText(Tab, 'Settings'));
    await tapVisible(tester, find.text('Remove from library'));
    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await settle(tester);
    expect(state.byId('github:acme/tunebox'), isNotNull);

    await tapVisible(tester, find.text('Remove from library'));
    await tester.tap(find.widgetWithText(OutlinedButton, 'Remove'));
    await settle(tester);
    expect(state.byId('github:acme/tunebox'), isNull);
    expect(card('tunebox'), findsNothing);
    expect(find.byType(ProjectDetails), findsNothing);
  });

  testWidgets('marking an update as seen clears it from Updates', (
    tester,
  ) async {
    final state = await pumpApp(tester, const Size(1280, 900));
    expect(state.updatesCount, 1);
    await tapNav(tester, 'Updates');
    await tester.tap(find.byTooltip('Skip this release'));
    await settle(tester);
    expect(state.updatesCount, 0);
  });

  Future<void> openWith(
    WidgetTester tester,
    Release release,
    double width,
  ) async {
    await pumpApp(
      tester,
      Size(width, 900),
      state: stateWith(
        data: LibraryData(
          projects: [fixtureProject('notes', release: release)],
        ),
      ),
    );
    await openProject(tester, 'notes');
  }

  Future<void> openNotes(
    WidgetTester tester, {
    required Release release,
    ProjectState state = ProjectState.upToDate,
    String? installed,
    String? downloaded,
    Map<String, String> readmes = const {},
    Map<String, HostError> fail = const {},
    List<String>? platforms,
  }) async {
    await pumpApp(
      tester,
      const Size(1280, 900),
      state: stateWith(
        host: FakeHost({}, readmes: readmes, fail: fail),
        data: LibraryData(
          projects: [
            fixtureProject(
              'notes',
              release: release,
              state: state,
              installed: installed,
              downloaded: downloaded,
              platforms: platforms,
            ),
          ],
        ),
      ),
    );
    await openProject(tester, 'notes');
  }

  testWidgets('installed latest says up to date and offers no download', (
    tester,
  ) async {
    await openNotes(
      tester,
      release: rel('v2', const Duration(minutes: 33)),
      state: ProjectState.installed,
      installed: 'v2',
    );
    expect(find.textContaining('Installed · Up to date · v2'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ProjectDetails),
        matching: find.text('Installed'),
      ),
      findsNothing,
    );
    expect(find.text('Download'), findsNothing);
    expect(find.textContaining('→'), findsNothing);
    expect(find.textContaining('Ready in'), findsNothing);
  });

  testWidgets('download-only: downloaded latest is up to date, no Download', (
    tester,
  ) async {
    await openNotes(
      tester,
      release: rel('v2', const Duration(days: 9)),
      downloaded: 'v2',
    );
    expect(find.textContaining('Downloaded · Up to date · v2'), findsOneWidget);
    expect(find.text('Download'), findsNothing);
  });

  testWidgets('download-only: an older download shows which is newer', (
    tester,
  ) async {
    await openNotes(
      tester,
      release: rel('v2', const Duration(days: 9)),
      downloaded: 'v1',
    );
    expect(find.textContaining('Downloaded v1  →  v2'), findsOneWidget);
    expect(find.textContaining('No description'), findsNothing);
  });

  group('a release with only an Android file', () {
    Future<void> openApkOnly(
      WidgetTester tester,
      List<String>? platforms,
    ) async {
      final release = Release(
        tag: 'v2',
        publishedAt: fixedNow,
        assets: const [
          Asset(fileName: '416.apk', sizeBytes: 3, url: 'https://dl/416.apk'),
        ],
      );
      await pumpApp(
        tester,
        const Size(1280, 900),
        state: stateWith(
          data: LibraryData(
            settings: Settings(platforms: platforms),
            projects: [fixtureProject('notes', release: release)],
          ),
        ),
      );
      await openProject(tester, 'notes');
    }

    testWidgets('offers Download when Android is a chosen platform', (
      tester,
    ) async {
      await openApkOnly(tester, [currentTarget().os, 'android']);
      expect(find.widgetWithText(FilledButton, 'Download'), findsOneWidget);
    });

    testWidgets('says so when no chosen platform has a file', (tester) async {
      if (currentTarget().os == 'android') return;
      await openApkOnly(tester, null);
      expect(find.text('No file for your platforms'), findsOneWidget);
      expect(find.text('Download'), findsNothing);
    });
  });

  testWidgets('a failed check with an app linked never says up to date', (
    tester,
  ) async {
    await openNotes(
      tester,
      release: rel('v2', const Duration(days: 9)),
      state: ProjectState.error,
      installed: 'v1',
    );
    expect(find.textContaining('Up to date'), findsNothing);
    expect(find.textContaining('v1 installed'), findsOneWidget);
  });

  testWidgets('a README that failed to load offers Retry', (tester) async {
    final fail = {'notes': const HostError(HostErrorKind.network, 'offline')};
    await openNotes(
      tester,
      release: rel('v1', const Duration(days: 9)),
      readmes: {'notes': 'Welcome to notes'},
      fail: fail,
    );
    await tapVisible(tester, find.widgetWithText(Tab, 'README'));
    expect(find.textContaining("Couldn't reach the host"), findsOneWidget);
    fail.clear();
    await tapVisible(tester, find.text('Retry'));
    expect(find.text('Welcome to notes'), findsOneWidget);
  });

  testWidgets('an offered update shows installed to latest with actions', (
    tester,
  ) async {
    await openNotes(
      tester,
      release: rel('v2', const Duration(days: 9), [
        'app-x64-setup.exe',
        'app-x86_64.AppImage',
        'app-universal.dmg',
      ]),
      state: ProjectState.updateAvailable,
      installed: 'v1',
    );
    expect(find.textContaining('v1  →  v2'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ProjectDetails),
        matching: find.text('Update v2'),
      ),
      findsNothing,
    );
    expect(find.text('Download'), findsOneWidget);
  });

  testWidgets('All files labels the best file of each chosen platform only', (
    tester,
  ) async {
    await openNotes(
      tester,
      release: rel('v2', const Duration(days: 9), [
        'app-x64-setup.exe',
        'app-x86_64.AppImage',
        'app-arm64.apk',
      ]),
      platforms: ['windows', 'android'],
    );
    // No taps: the project opens on Latest release with All files open.
    Finder labelOn(String file, String os) => find.descendant(
      of: find.ancestor(
        of: find.text(file),
        matching: find.byType(LabeledFrame),
      ),
      matching: find.text(os),
    );
    expect(labelOn('app-x64-setup.exe', 'Windows'), findsOneWidget);
    expect(labelOn('app-arm64.apk', 'Android'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('app-x86_64.AppImage'),
        matching: find.byType(LabeledFrame),
      ),
      findsNothing,
    );
  });

  testWidgets('a release in its wait time offers to update early', (
    tester,
  ) async {
    await openNotes(
      tester,
      release: rel('v2', const Duration(hours: 1)),
      state: ProjectState.maturing,
      installed: 'v1',
    );
    expect(find.textContaining('v2 ready in'), findsOneWidget);
    expect(find.text('Update now anyway'), findsOneWidget);
  });

  testWidgets('a project opens on Latest release; notes start collapsed', (
    tester,
  ) async {
    await openNotes(
      tester,
      release: Release(
        tag: 'v1',
        publishedAt: fixedNow,
        notesMarkdown: 'Fixed a crash',
      ),
      readmes: {'notes': 'Welcome to notes'},
    );
    expect(find.text('Welcome to notes'), findsNothing);
    expect(find.text('Fixed a crash'), findsNothing);
    expect(find.text('Release notes'), findsOneWidget);
    await tapVisible(tester, find.widgetWithText(Tab, 'README'));
    expect(find.text('Welcome to notes'), findsOneWidget);
  });

  testWidgets('notes render without loading images or overflowing a phone', (
    tester,
  ) async {
    final notes = [
      '## Changes',
      '- Fixed a crash',
      '![build badge](https://example.com/b.png)',
      '| a | b |\n|---|---|\n| 1 | 2 |',
      '```\n${'x' * 300}\n```',
    ].join('\n\n');
    await openWith(
      tester,
      Release(
        tag: 'v1',
        publishedAt: fixedNow,
        notesMarkdown: notes,
        assets: [Asset(fileName: '${'long' * 40}.exe', sizeBytes: 5)],
      ),
      360,
    );
    await tapVisible(tester, find.text('Release notes'));
    expect(find.textContaining('Fixed a crash'), findsOneWidget);
    expect(find.textContaining('build badge'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  group('Auto-install on the Settings tab', () {
    CheckTile tile(WidgetTester tester, String label) => tester.widget(
      find.ancestor(of: find.text(label), matching: find.byType(CheckTile)),
    );
    Future<AppState> open(
      WidgetTester tester,
      Project project, {
      Settings settings = const Settings(),
    }) async {
      final state = await pumpApp(
        tester,
        const Size(1280, 1400),
        state: stateWith(
          data: LibraryData(projects: [project], settings: settings),
        ),
      );
      await openProject(tester, 'tunebox');
      await tapVisible(tester, find.widgetWithText(Tab, 'Settings'));
      return state;
    }

    testWidgets('turns on with Auto-download, and off alone', (tester) async {
      final state = await open(tester, fixtureProject('tunebox'));
      await tapVisible(tester, find.text('Auto-install'));
      expect(state.projects.single.autoInstall, isTrue);
      expect(tile(tester, 'Auto-install').value, isTrue);
      expect(tile(tester, 'Auto-download').value, isTrue);
      expect(tile(tester, 'Auto-download').onChanged, isNull);
      await tapVisible(tester, find.text('Auto-install'));
      expect(state.projects.single.autoInstall, isFalse);
      expect(state.projects.single.autoDownload, isTrue);
    });

    testWidgets('greys out for an app whose installer needs you', (
      tester,
    ) async {
      final loud = fixtureProject('tunebox').copyWith(
        app: const InstalledApp(
          kind: AppKind.installer,
          version: 'v1',
          type: InstallerType.other,
        ),
      );
      await open(tester, loud);
      expect(tile(tester, 'Auto-install').onChanged, isNull);
      expect(find.text('Needs a silent installer.'), findsOneWidget);
    });

    testWidgets('on Android it says what Android allows', (tester) async {
      asAndroid();
      await open(tester, fixtureProject('tunebox'));
      expect(tile(tester, 'Auto-install').onChanged, isNotNull);
      expect(find.text(androidAutoNote), findsOneWidget);
    });

    testWidgets('says when Settings has it off', (tester) async {
      await open(
        tester,
        fixtureProject('tunebox'),
        settings: const Settings(autoInstall: false),
      );
      expect(tile(tester, 'Auto-install').onChanged, isNotNull);
      expect(find.textContaining('Off in Settings'), findsOneWidget);
    });

    testWidgets('is left out where the app installs nothing', (tester) async {
      await open(
        tester,
        fixtureProject('tunebox').copyWith(downloadOnly: true),
      );
      expect(find.text('Download only'), findsOneWidget);
      expect(find.text('Auto-install'), findsNothing);
    });
  });

  testWidgets('folder checkboxes add and remove the project', (tester) async {
    final state = await pumpApp(tester, const Size(1280, 900));
    await openProject(tester, 'tunebox');
    await tapVisible(tester, find.widgetWithText(Tab, 'Settings'));
    final box = find.widgetWithText(CheckboxListTile, 'Tools');
    await tapVisible(tester, box);
    expect(state.byId('github:acme/tunebox')!.folderIds, ['tools']);
    await tapVisible(tester, box);
    expect(state.byId('github:acme/tunebox')!.folderIds, isEmpty);
  });

  testWidgets('an opened fold stays open across a tab switch', (tester) async {
    // Real notes: their text scrollables once crashed on the fold's saved state.
    await openWith(
      tester,
      Release(tag: 'v1', publishedAt: fixedNow, notesMarkdown: 'Fixed a crash'),
      1280,
    );
    final notes = find.textContaining('Fixed a crash');
    expect(notes, findsNothing);
    await tapVisible(tester, find.text('Release notes'));
    expect(notes, findsOneWidget);
    await tapVisible(tester, find.widgetWithText(Tab, 'Settings'));
    await tapVisible(tester, find.widgetWithText(Tab, 'Latest release'));
    expect(notes, findsOneWidget);
  });

  testWidgets('Releases lists every release newest first, asked once', (
    tester,
  ) async {
    final host = FakeHost({
      'tunebox': repoInfo([
        rel('v1', const Duration(days: 9)),
        Release(
          tag: 'v2',
          publishedAt: fixedNow,
          assets: const [
            Asset(fileName: 'a.exe', sizeBytes: 1, url: 'https://x.test/a'),
          ],
        ),
      ]),
    });
    await pumpApp(
      tester,
      const Size(1280, 900),
      state: stateWith(data: fullLibrary, host: host),
    );
    await openProject(tester, 'tunebox');
    await tapVisible(tester, find.widgetWithText(Tab, 'Releases'));
    expect(
      tester.getTopLeft(find.text('v2')).dy,
      lessThan(tester.getTopLeft(find.text('v1')).dy),
    );

    await tapVisible(tester, find.text('v2'));
    expect(find.byTooltip('Download a.exe'), findsOneWidget);

    await tapVisible(tester, find.widgetWithText(Tab, 'Settings'));
    await tapVisible(tester, find.widgetWithText(Tab, 'Releases'));
    expect(host.asked, ['tunebox']);
  });

  testWidgets('a narrow page folds Latest release into the top of Releases, '
      'and keeps its tab when it widens', (tester) async {
    final latest = rel('v2', const Duration(days: 2), ['app-arm64.apk']);
    await pumpApp(
      tester,
      const Size(390, 800),
      state: stateWith(
        host: FakeHost({
          'notes': repoInfo([rel('v1', const Duration(days: 9)), latest]),
        }),
        data: LibraryData(projects: [fixtureProject('notes', release: latest)]),
      ),
    );
    await openProject(tester, 'notes');
    expect(
      find.descendant(of: find.byType(TabBar), matching: find.byType(Tab)),
      findsNWidgets(3),
    );
    expect(find.widgetWithText(Tab, 'Latest release'), findsNothing);
    await tapVisible(tester, find.widgetWithText(Tab, 'Releases'));
    expect(find.textContaining('All files'), findsOneWidget);
    expect(find.text('Release notes'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Release notes')).dy,
      lessThan(tester.getTopLeft(find.text('v1')).dy),
    );

    await tapVisible(tester, find.widgetWithText(Tab, 'Settings'));
    tester.view.physicalSize = const Size(800, 800);
    await settle(tester);
    expect(find.widgetWithText(Tab, 'Latest release'), findsOneWidget);
    expect(find.text('Remove from library'), findsOneWidget);
  });

  testWidgets('a failed history load offers Retry', (tester) async {
    final fail = {'tunebox': const HostError(HostErrorKind.network, 'offline')};
    final host = FakeHost({
      'tunebox': repoInfo([rel('v2', const Duration(days: 2))]),
    }, fail: fail);
    await pumpApp(
      tester,
      const Size(1280, 900),
      state: stateWith(data: fullLibrary, host: host),
    );
    await openProject(tester, 'tunebox');
    await tapVisible(tester, find.widgetWithText(Tab, 'Releases'));
    expect(find.textContaining("Couldn't reach the host"), findsOneWidget);

    fail.clear();
    await tapVisible(tester, find.text('Retry'));
    expect(find.text('v2'), findsOneWidget);
  });

  testWidgets('a history load that throws says so, and Retry asks again', (
    tester,
  ) async {
    final host = _BrokenOnce({
      'tunebox': repoInfo([rel('v2', const Duration(days: 2))]),
    });
    await pumpApp(
      tester,
      const Size(1280, 900),
      state: stateWith(data: fullLibrary, host: host),
    );
    await openProject(tester, 'tunebox');
    await tapVisible(tester, find.widgetWithText(Tab, 'Releases'));
    expect(find.text("Couldn't load the releases."), findsOneWidget);

    await tapVisible(tester, find.text('Retry'));
    expect(find.text('v2'), findsOneWidget);
  });

  testWidgets('opening notes on one project leaves the next one closed', (
    tester,
  ) async {
    final release = Release(
      tag: 'v1',
      publishedAt: fixedNow,
      notesMarkdown: 'Fixed a crash',
    );
    await pumpApp(
      tester,
      const Size(1280, 900),
      state: stateWith(
        data: LibraryData(
          projects: [
            fixtureProject('first', release: release),
            fixtureProject('second', release: release),
          ],
        ),
      ),
    );
    await openProject(tester, 'first');
    await tapVisible(tester, find.widgetWithText(Tab, 'Latest release'));
    await tapVisible(tester, find.text('Release notes'));
    expect(find.textContaining('Fixed a crash'), findsOneWidget);
    await openProject(tester, 'second');
    await tapVisible(tester, find.widgetWithText(Tab, 'Latest release'));
    expect(find.textContaining('Fixed a crash'), findsNothing);
  });

  testWidgets('Releases reloads after a check', (tester) async {
    final releases = [rel('v1', const Duration(days: 9))];
    final host = FakeHost({'tunebox': repoInfo(releases)});
    final state = await pumpApp(
      tester,
      const Size(1280, 900),
      state: stateWith(data: fullLibrary, host: host),
    );
    await openProject(tester, 'tunebox');
    await tapVisible(tester, find.widgetWithText(Tab, 'Releases'));
    expect(find.text('v1'), findsOneWidget);

    host.byName['tunebox'] = repoInfo([
      ...releases,
      rel('v2', const Duration(days: 8)),
    ]);
    await state.checkOne('github:acme/tunebox');
    await settle(tester);
    expect(
      find.descendant(
        of: find.byType(ProjectDetails),
        matching: find.text('v2'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Retry also appears when a failed check kept old data', (
    tester,
  ) async {
    final fail = {'tunebox': const HostError(HostErrorKind.network, 'offline')};
    final host = FakeHost({
      'tunebox': repoInfo([rel('v1', const Duration(days: 9))]),
    }, fail: fail);
    final state = await pumpApp(
      tester,
      const Size(1280, 900),
      state: stateWith(data: fullLibrary, host: host),
    );
    await openProject(tester, 'tunebox');
    await state.checkOne('github:acme/tunebox');
    await settle(tester);
    fail.clear();
    await tapVisible(tester, find.text('Retry').first);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('removing from the page closes it and removes the project', (
    tester,
  ) async {
    final state = await pumpApp(tester, const Size(1100, 900));
    await openProject(tester, 'tunebox');
    await tapVisible(tester, find.widgetWithText(Tab, 'Settings'));
    await tapVisible(tester, find.text('Remove from library'));
    await tester.tap(find.widgetWithText(OutlinedButton, 'Remove'));
    await settle(tester);
    expect(state.byId('github:acme/tunebox'), isNull);
    expect(find.byType(ProjectDetailScreen), findsNothing);
  });

  testWidgets('a folder survives a trip to Updates; Library then leaves it', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 900));
    await tester.tap(find.byKey(const ValueKey('folder-tools')));
    await settle(tester);
    await tapNav(tester, 'Updates');
    await tapNav(tester, 'Library');
    expect(find.text('Search in Tools'), findsOneWidget);
    await tapNav(tester, 'Library');
    expect(find.text('Search in Tools'), findsNothing);
  });

  testWidgets('an empty folder offers to add projects to itself', (
    tester,
  ) async {
    await pumpApp(
      tester,
      const Size(1280, 900),
      state: stateWith(
        data: LibraryData(
          folders: fixtureFolders,
          projects: [fixtureProject('tunebox')],
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('folder-games')));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add repositories'));
    await settle(tester);
    expect(
      find.descendant(of: find.byType(Dialog), matching: find.text('Games')),
      findsOneWidget,
    );
  });

  testWidgets('narrowing the window clears the highlight of a closed panel', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 900));
    await openProject(tester, 'tunebox');
    bool highlighted() => tester
        .widget<ProjectRow>(find.byKey(const ValueKey('github:acme/tunebox')))
        .selected;
    expect(highlighted(), isTrue);
    tester.view.physicalSize = const Size(1100, 900);
    await settle(tester);
    expect(find.byType(ProjectDetails), findsNothing);
    expect(highlighted(), isFalse);
  });

  testWidgets('New folder creates a folder from the sidebar', (tester) async {
    final state = await pumpApp(tester, const Size(1280, 900));
    await tester.tap(find.text('New folder'));
    await settle(tester);
    Future<void> type(String name) async {
      await tester.enterText(find.byType(TextField).last, name);
      await tester.pump();
    }

    FilledButton create() =>
        tester.widget(find.widgetWithText(FilledButton, 'Create'));
    expect(create().onPressed, isNull, reason: 'no name yet');
    await type('tools');
    expect(create().onPressed, isNull, reason: 'the name is taken');
    await type('Editors');
    await tester.tap(find.text('Create'));
    await settle(tester);
    expect(state.folders.map((f) => f.name), contains('Editors'));
  });

  group('folder update counts', () {
    // Tools: three projects, two with an update. Games: none.
    AppState counted() => stateWith(
      data: LibraryData(
        folders: fixtureFolders,
        projects: [
          for (final name in ['a', 'b'])
            fixtureProject(
              name,
              folderIds: ['tools'],
              state: ProjectState.updateAvailable,
              release: rel('v2', const Duration(days: 9)),
            ),
          fixtureProject('c', folderIds: ['tools', 'games']),
        ],
      ),
    );

    testWidgets('the sidebar shows them like Updates, none at zero', (
      tester,
    ) async {
      await pumpApp(tester, const Size(1280, 900), state: counted());
      Finder inRow(String id, String text) => find.descendant(
        of: find.byKey(ValueKey('folder-$id')),
        matching: find.text(text),
      );
      expect(inRow('tools', '2'), findsOneWidget);
      expect(inRow('games', '0'), findsNothing);
    });

    testWidgets('the phone folder sheet shows a badge, none at zero', (
      tester,
    ) async {
      asAndroid();
      await pumpApp(tester, const Size(390, 800), state: counted());
      await tester.tap(find.byKey(const ValueKey('library-title')));
      await settle(tester);
      Finder badge(String folder) => find.descendant(
        of: find.widgetWithText(ListTile, folder),
        matching: find.byType(Badge),
      );
      expect(
        find.descendant(of: badge('Tools'), matching: find.text('2')),
        findsOneWidget,
      );
      expect(badge('Games'), findsNothing);
      expect(badge('All projects'), findsNothing);
    });
  });

  group('Needs attention', () {
    Future<void> pumpUpdates(
      WidgetTester tester,
      Size size,
      List<String> names,
      Map<String, HostError> fail, {
      VoidCallback? onConnect,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final state = stateWith(
        data: LibraryData(projects: [for (final n in names) fixtureProject(n)]),
        host: FakeHost({}, fail: fail),
      );
      await state.checkAll(announce: false);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(UiTokens.light, Brightness.light),
          home: Scaffold(
            body: UpdatesScreen(
              state: state,
              onOpen: (_) {},
              onConnect: onConnect ?? () {},
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('a project with no release keeps its row', (tester) async {
      await pumpApp(
        tester,
        const Size(1280, 900),
        state: stateWith(
          data: LibraryData(
            projects: [
              fixtureProject('ready', state: ProjectState.updateAvailable),
              fixtureProject('waiting', state: ProjectState.maturing),
            ],
          ),
        ),
      );
      await tapNav(tester, 'Updates');
      expect(tester.takeException(), isNull);
      expect(card('ready'), findsOneWidget);
      expect(card('waiting'), findsOneWidget);
    });

    testWidgets('errors with the same message share one card', (tester) async {
      var connects = 0;
      await pumpUpdates(
        tester,
        const Size(1280, 900),
        ['delta', 'alpha', 'beta', 'gamma'],
        {
          'delta': const HostError(HostErrorKind.notFound, 'gone'),
          for (final n in ['alpha', 'beta', 'gamma'])
            n: const HostError(HostErrorKind.rateLimited, 'rate limit reached'),
        },
        onConnect: () => connects++,
      );
      expect(find.text("GitHub's hourly limit is used up"), findsOneWidget);
      expect(find.text('delta'), findsOneWidget);
      expect(find.text('alpha'), findsNothing);

      await tester.tap(find.text('Show 3 projects'));
      await settle(tester);
      for (final n in ['alpha', 'beta', 'gamma']) {
        expect(find.text(n), findsOneWidget);
      }

      await tester.tap(find.text('Connect GitHub'));
      expect(connects, 1);
    });

    testWidgets('a phone always lists, with nothing to switch views', (
      tester,
    ) async {
      asAndroid();
      final state = await pumpApp(
        tester,
        const Size(412, 892),
        state: stateWith(
          data: LibraryData(
            projects: fixtureProjects,
            settings: const Settings(gridView: true),
          ),
        ),
      );
      await tapNav(tester, 'Updates');
      expect(state.settings.gridView, isTrue);
      expect(find.byType(ListFrame).hitTestable(), findsWidgets);
      expect(find.byType(ViewSwitch).hitTestable(), findsNothing);
      expect(find.text('Check now').hitTestable(), findsOneWidget);
    });

    testWidgets('list rows span the page without an action', (tester) async {
      await pumpUpdates(
        tester,
        const Size(400, 800),
        ['delta'],
        {'delta': const HostError(HostErrorKind.notFound, 'gone')},
      );
      // The frame can shrink with its rows, so measure the page.
      const width = 400 - 2 * UiSpace.lg;
      expect(tester.getSize(find.byType(ListFrame)).width, width);
      expect(
        tester.getSize(find.byKey(const ValueKey('github:acme/delta'))).width,
        width,
      );
    });
  });

  testWidgets('a phone offers Install on the project page, not the card', (
    tester,
  ) async {
    asAndroid();
    final projects = [
      for (final p in fixtureProjects)
        p.name == 'tunebox'
            ? p.copyWith(downloadedFile: 'app.apk', downloadedTag: 'v0.9.3')
            : p,
    ];
    await pumpApp(
      tester,
      const Size(412, 892),
      state: stateWith(
        data: LibraryData(folders: fixtureFolders, projects: projects),
      ),
    );
    expect(find.byKey(const ValueKey('phone-install')), findsNothing);
    expect(find.text('Install'), findsNothing);

    await tester.tap(card('tunebox'));
    await settle(tester);
    expect(find.byKey(const ValueKey('phone-install')), findsOneWidget);
    expect(find.text('Install v0.9.3'), findsOneWidget);
  });

  testWidgets('Updates and Settings sit at the sidebar foot, by the version', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 800));
    double top(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dy;
    expect(top('nav-Library'), lessThan(top('folder-tools')));
    expect(top('nav-Updates'), greaterThan(top('folder-games')));
    expect(top('nav-Settings'), greaterThan(top('nav-Updates')));
    expect(
      tester.getTopLeft(find.textContaining(appVersion)).dy,
      greaterThan(top('nav-Settings')),
    );
  });

  group('Group by folder', () {
    Future<AppState> pumpGrouped(WidgetTester tester) async {
      final state = stateWith(data: fullLibrary);
      await pumpApp(tester, const Size(1280, 1600), state: state);
      await tester.tap(find.textContaining('Sort: '));
      await settle(tester);
      await tester.tap(find.text('Group by folder'));
      await settle(tester);
      return state;
    }

    testWidgets('splits each group by folder, those in none last', (
      tester,
    ) async {
      final state = await pumpGrouped(tester);
      expect(state.settings.libraryByFolder, isTrue);
      double top(Finder f) => tester.getTopLeft(f).dy;
      final other = top(find.byKey(const ValueKey('group-other')));
      // One in two folders comes once, under its first.
      final tools = top(find.text('Tools  2'));
      expect(find.textContaining('Games  '), findsNothing);
      expect(find.text('No folder  1'), findsOneWidget);
      final none = top(find.text('No folder  3'));
      expect(tools, greaterThan(other));
      expect(top(card('agentdeck')), greaterThan(tools));
      expect(none, greaterThan(top(card('emuhub'))));
      expect(top(card('tunebox')), greaterThan(none));
    });

    testWidgets('names no folder inside one', (tester) async {
      await pumpGrouped(tester);
      await tester.tap(find.byKey(const ValueKey('folder-tools')));
      await settle(tester);
      expect(find.text('Tools  2'), findsNothing);
      await tester.tap(find.textContaining('Sort: '));
      await settle(tester);
      final option = find.widgetWithText(CheckboxMenuButton, 'Group by folder');
      expect(tester.widget<CheckboxMenuButton>(option).onChanged, isNull);
      expect(card('agentdeck'), findsOneWidget);
    });
  });

  testWidgets("a project's page sets its own old releases", (tester) async {
    final state = await pumpApp(tester, const Size(1280, 900));
    await openProject(tester, 'tunebox');
    await tapVisible(tester, find.widgetWithText(Tab, 'Settings'));
    expect(find.textContaining('App default: Delete.'), findsOneWidget);
    await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Keep all'));
    expect(state.byId('github:acme/tunebox')!.oldReleases, OldReleases.keepAll);
    await tapVisible(tester, find.text('App default'));
    expect(state.byId('github:acme/tunebox')!.oldReleases, isNull);
  });

  testWidgets('beside the widest panel, Check and Add stay on their line', (
    tester,
  ) async {
    await loadAppFont();
    final state = stateWith(data: fullLibrary);
    await state.updateSettings(state.settings.copyWith(panelWidth: 2000));
    await pumpApp(tester, const Size(1280, 800), state: state);
    await openProject(tester, 'tunebox');
    final check = tester.getRect(
      find.byTooltip('Check all projects for updates'),
    );
    final add = tester.getRect(find.byTooltip('Add repositories'));
    expect(check.top, add.top);
    expect(check.height, add.height);
    expect(check.right, lessThan(add.left));
  });
}

/// Breaks on the first question, then answers.
class _BrokenOnce extends FakeHost {
  _BrokenOnce(super.byName);

  var _broken = true;

  @override
  Future<FetchResult> fetch(RepoRef ref, {bool allReleases = false}) async {
    if (_broken) {
      _broken = false;
      throw StateError('boom');
    }
    return super.fetch(ref, allReleases: allReleases);
  }
}

/// Fails on every answered install question.
class _CannotRemember extends AppState {
  _CannotRemember({required super.checkerFor, super.initial});

  @override
  Future<void> rememberFile(
    Project p,
    Release release,
    Asset asset, {
    bool? thenInstall,
  }) => throw StateError('boom');
}
