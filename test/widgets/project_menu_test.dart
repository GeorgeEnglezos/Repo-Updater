import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/screens/project_detail_screen.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/asset_picker.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/services/sideload.dart';
import 'package:repo_updater/widgets/project_actions.dart';
import 'package:repo_updater/widgets/project_menu.dart';

import '../fixtures.dart';
import '../pump.dart';

const _desktop = Size(1280, 900);
const _id = 'github:acme/tunebox';

Future<AppState> pumpLibrary(WidgetTester tester) =>
    pumpApp(tester, _desktop, state: stateWith(data: fullLibrary));

Future<void> rightClick(WidgetTester tester, String name) async {
  await tester.tap(card(name), buttons: kSecondaryButton);
  await settle(tester);
}

// The Library has an Auto-download filter too, so look inside the menu only.
Finder menuItem(String label) => find.descendant(
  of: find.byWidgetPredicate((w) => w is MenuItemButton || w is SubmenuButton),
  matching: find.text(label),
);

Future<void> choose(WidgetTester tester, String label) async {
  await tester.tap(menuItem(label));
  await settle(tester);
}

void main() {
  testWidgets('right-click shows every action, in groups', (tester) async {
    await pumpLibrary(tester);
    await rightClick(tester, 'tunebox');

    for (final label in [
      'Check now',
      'Auto-download',
      'Platforms',
      'Folders',
      'Open on GitHub',
      'Copy link',
      'Open download folder',
      'Remove',
    ]) {
      expect(menuItem(label), findsOneWidget, reason: label);
    }
  });

  testWidgets('the menu opens where the pointer is', (tester) async {
    // Tall enough that the menu fits below the row instead of shifting up.
    await pumpApp(
      tester,
      const Size(1280, 1400),
      state: stateWith(data: fullLibrary),
    );
    final at = tester.getTopLeft(card('tunebox')) + const Offset(40, 20);
    await tester.tapAt(at, buttons: kSecondaryButton);
    await settle(tester);

    final top = tester.getTopLeft(find.text('Check now'));
    expect((top - at).distance, lessThan(80));
  });

  testWidgets('the three dots open the same menu, in both views', (
    tester,
  ) async {
    final state = await pumpLibrary(tester);
    for (final grid in [false, true]) {
      await state.updateSettings(state.settings.copyWith(gridView: grid));
      await settle(tester);
      await tester.tap(find.byTooltip('More actions for tunebox'));
      await settle(tester);
      expect(menuItem('Copy link'), findsOneWidget, reason: 'grid $grid');
      expect(
        find.byType(ProjectDetailScreen),
        findsNothing,
        reason: 'the dots do not open the project',
      );
      await tester.tapAt(const Offset(1, 1));
      await settle(tester);
    }
  });

  testWidgets('Shift+F10 opens the focused project menu', (tester) async {
    await pumpLibrary(tester);
    final menu = find.descendant(
      of: card('tunebox'),
      matching: find.byType(ProjectMenu),
    );
    // The row's own focus, as Tab would give it.
    Focus.of(tester.element(menu)).requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.f10);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await settle(tester);
    expect(menuItem('Copy link'), findsOneWidget);
  });

  testWidgets('Escape closes a menu opened with Shift+F10', (tester) async {
    await pumpLibrary(tester);
    final menu = find.descendant(
      of: card('tunebox'),
      matching: find.byType(ProjectMenu),
    );
    final row = Focus.of(tester.element(menu))..requestFocus();
    await tester.pump();
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f10);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await settle(tester);
      expect(menuItem('Copy link'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(menuItem('Copy link'), findsNothing);
      expect(row.hasPrimaryFocus, isTrue, reason: 'focus returns to the row');
    }
  });

  // The menu's focus sits inside the row, and Flutter does not tell the row when
  // that focus leaves with the menu.
  for (final close in ['Escape', 'a click outside']) {
    testWidgets('a right-click menu closed by $close leaves no focus tint', (
      tester,
    ) async {
      await pumpLibrary(tester);
      final ink = find
          .descendant(of: card('tunebox'), matching: find.byType(InkWell))
          .first;
      final row = Focus.of(
        tester.element(
          find.descendant(
            of: card('tunebox'),
            matching: find.byType(ProjectMenu),
          ),
        ),
      );
      final away =
          tester.getBottomRight(find.byType(Scaffold).first) -
          const Offset(4, 4);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: away);
      addTearDown(mouse.removePointer);
      final at = tester.getCenter(card('tunebox'));
      await mouse.moveTo(at);
      await tester.tapAt(
        at,
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await settle(tester);
      expect(menuItem('Copy link'), findsOneWidget);

      if (close == 'Escape') {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await tester.tapAt(away, kind: PointerDeviceKind.mouse);
      }
      await mouse.moveTo(away);
      await settle(tester);

      expect(menuItem('Copy link'), findsNothing);
      expect(row.hasFocus, isFalse);
      final focusTint = Theme.of(tester.element(ink)).focusColor;
      expect(
        Material.of(tester.element(ink)),
        isNot(paints..rect(color: focusTint)),
      );
    });
  }

  testWidgets('a long press opens the menu too', (tester) async {
    await pumpLibrary(tester);
    await tester.longPress(card('tunebox'));
    await settle(tester);
    expect(find.text('Copy link'), findsOneWidget);
  });

  testWidgets('the menu works in Grid view and on Updates', (tester) async {
    final state = await pumpLibrary(tester);
    await state.updateSettings(state.settings.copyWith(gridView: true));
    await settle(tester);
    await rightClick(tester, 'tunebox');
    expect(find.text('Copy link'), findsOneWidget);
    await tester.tapAt(const Offset(1, 1));
    await settle(tester);

    await tapNav(tester, 'Updates');
    final ready = state.projects.firstWhere(
      (p) => p.state == ProjectState.updateAvailable,
    );
    await tester.tap(
      find.text(ready.name).hitTestable(),
      buttons: kSecondaryButton,
    );
    await settle(tester);
    expect(find.text('Copy link'), findsOneWidget);
  });

  testWidgets('Auto-download toggles', (tester) async {
    final state = await pumpLibrary(tester);
    final auto = state.byId(_id)!.autoDownload;

    await rightClick(tester, 'tunebox');
    await choose(tester, 'Auto-download');
    expect(state.byId(_id)!.autoDownload, !auto);
  });

  testWidgets('Folders adds and removes the project', (tester) async {
    final state = await pumpLibrary(tester);
    await rightClick(tester, 'tunebox');
    await choose(tester, 'Folders');
    await tester.tap(find.widgetWithText(CheckboxMenuButton, 'Tools'));
    await settle(tester);
    expect(state.byId(_id)!.folderIds, contains('tools'));

    await rightClick(tester, 'tunebox');
    await choose(tester, 'Folders');
    await tester.tap(find.widgetWithText(CheckboxMenuButton, 'Tools'));
    await settle(tester);
    expect(state.byId(_id)!.folderIds, isNot(contains('tools')));
  });

  testWidgets('clicking the card closes its menu and opens nothing', (
    tester,
  ) async {
    await pumpLibrary(tester);
    await rightClick(tester, 'tunebox');
    // The corner, because the open menu covers the row's center.
    await tester.tapAt(tester.getTopLeft(card('tunebox')) + const Offset(8, 8));
    await settle(tester);
    expect(find.text('Copy link'), findsNothing);
    expect(find.byType(ProjectDetails), findsNothing);

    await tester.tap(card('tunebox'));
    await settle(tester);
    expect(find.byType(ProjectDetails), findsOneWidget);
  });

  testWidgets('an open menu closes when its project leaves Updates', (
    tester,
  ) async {
    // Two ready, so the next tile moves into the slot of the one that leaves.
    final ready = [
      for (final p in fixtureProjects)
        if (p.latestRelease != null)
          p.copyWith(state: ProjectState.updateAvailable),
    ];
    final state = await pumpApp(
      tester,
      _desktop,
      state: stateWith(
        data: LibraryData(folders: fixtureFolders, projects: ready),
      ),
    );
    await tapNav(tester, 'Updates');
    await tester.tap(
      find.text(ready.first.name).hitTestable(),
      buttons: kSecondaryButton,
    );
    await settle(tester);

    await state.markSeen(ready.first.id);
    await settle(tester);
    expect(find.text('Copy link'), findsNothing);
  });

  testWidgets('Copy link copies the repository page', (tester) async {
    String? copied;
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await pumpLibrary(tester);
    await rightClick(tester, 'tunebox');
    await choose(tester, 'Copy link');
    expect(copied, 'https://github.com/acme/tunebox');
    expect(find.text('Link copied.'), findsOneWidget);
  });

  testWidgets('Remove asks first', (tester) async {
    final state = await pumpLibrary(tester);
    await rightClick(tester, 'tunebox');
    await choose(tester, 'Remove');
    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await settle(tester);
    expect(state.byId(_id), isNotNull);

    await rightClick(tester, 'tunebox');
    await choose(tester, 'Remove');
    await tester.tap(find.widgetWithText(OutlinedButton, 'Remove'));
    await settle(tester);
    expect(state.byId(_id), isNull);
  });

  testWidgets('Remove offers to delete downloaded files', (tester) async {
    final p = fixtureProjects.first.copyWith(
      downloadedFile: 'nowhere/app.exe',
      downloadedTag: 'v1',
    );
    final state = stateWith(data: LibraryData(projects: [p]));
    final answers = <RemoveChoice?>[];
    await pumpOpener(
      tester,
      (context) async => answers.add(await confirmRemove(context, state, [p])),
    );
    Future<void> answer(String button, {bool tick = false}) async {
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Also delete its downloaded files'), findsOneWidget);
      if (tick) await tester.tap(find.byKey(const ValueKey('remove-files')));
      await tester.pump();
      await tester.tap(find.widgetWithText(OutlinedButton, button));
      await tester.pumpAndSettle();
    }

    await answer('Cancel');
    await answer('Remove');
    await answer('Remove', tick: true);
    expect(answers, [
      null,
      (files: false, app: false),
      (files: true, app: false),
    ]);
  });

  testWidgets('Remove offers to delete its portable app', (tester) async {
    final root = p.join('dl');
    final app = fixtureProjects.first.copyWith(
      app: InstalledApp(
        kind: AppKind.portable,
        version: 'v1',
        folder: p.join(root, 'tool', 'app'),
      ),
    );
    final state = stateWith(
      data: LibraryData(
        projects: [app],
        settings: Settings(downloadFolder: root),
      ),
    );
    RemoveChoice? answer;
    await openWith(
      tester,
      (context) async => answer = await confirmRemove(context, state, [app]),
    );
    expect(find.textContaining('unless you delete them'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remove-app')));
    await tester.pump();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Remove'));
    await tester.pumpAndSettle();
    expect(answer, (files: false, app: true));
  });

  group('Remove during an install', () {
    /// A library whose [names] are being installed, by a program that never
    /// ends.
    Future<AppState> installing(WidgetTester tester, List<String> names) async {
      final state = stateWith(
        data: LibraryData(
          projects: [
            for (final n in ['one', 'two', 'three'])
              fixtureProject(n, downloaded: 'v1'),
          ],
        ),
        installs: InstallService(
          os: 'windows',
          run: (exe, args, {environment}) => Completer<ProcessResult>().future,
        ),
      );
      // Its time limit is a real timer, which the test clock would wait for.
      await tester.runAsync(() async {
        for (final n in names) {
          state.installs.start(
            InstallRequest(
              projectId: 'github:acme/$n',
              projectName: n,
              tag: 'v1',
              file: 'C:/dl/app-v1.msi',
              folder: 'C:/dl',
              kind: AppKind.installer,
              type: InstallerType.msi,
            ),
          );
        }
      });
      return state;
    }

    final files = find.byKey(const ValueKey('remove-files'));
    Future<void> ask(WidgetTester tester, AppState state, int count) =>
        openWith(
          tester,
          (context) => confirmRemove(
            context,
            state,
            state.projects.take(count).toList(),
          ),
        );

    testWidgets('one says its install goes on, and offers no deleting', (
      tester,
    ) async {
      await ask(tester, await installing(tester, ['one']), 1);
      expect(
        find.text(
          'It is still being installed. That goes on, and its files and app '
          'stay.',
        ),
        findsOneWidget,
      );
      expect(files, findsNothing);
    });

    testWidgets('several say how many, and offer it for the rest', (
      tester,
    ) async {
      await ask(tester, await installing(tester, ['one', 'two']), 3);
      expect(
        find.text(
          '2 of them are still being installed. That goes on, and their '
          'files and apps stay.',
        ),
        findsOneWidget,
      );
      expect(files, findsOneWidget);
    });

    testWidgets('with none there is no word of it', (tester) async {
      await ask(tester, await installing(tester, []), 3);
      expect(find.textContaining('being installed'), findsNothing);
    });
  });

  testWidgets('Unticking a platform with a saved file asks first', (
    tester,
  ) async {
    final tool = fixtureProjects.first.copyWith(
      platforms: ['windows', 'android'],
      extraFiles: {'android': const ExtraFile('dl/tool.apk', 'v1')},
    );
    final state = stateWith(data: LibraryData(projects: [tool]));
    await openWith(
      tester,
      (context) => setPlatformsOf(context, state, {
        state.byId(tool.id)!: ['windows'],
      }),
    );
    expect(find.text('Stop downloading Android files?'), findsOneWidget);
    expect(find.text('Also delete the saved file'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(state.byId(tool.id)!.extraFiles, isNotEmpty);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Stop downloading'));
    await tester.pumpAndSettle();
    expect(state.byId(tool.id)!.platforms, ['windows']);
    expect(state.byId(tool.id)!.extraFiles, isEmpty);
  });

  group('multi-select', () {
    Future<void> clickWith(
      WidgetTester tester,
      LogicalKeyboardKey key,
      String name,
    ) async {
      await tester.sendKeyDownEvent(key);
      await tester.tap(card(name));
      await tester.sendKeyUpEvent(key);
      await settle(tester);
    }

    Future<AppState> pickTwo(WidgetTester tester) async {
      final state = await pumpLibrary(tester);
      await clickWith(tester, LogicalKeyboardKey.controlLeft, 'tunebox');
      await clickWith(tester, LogicalKeyboardKey.controlLeft, 'agentdeck');
      return state;
    }

    testWidgets('Ctrl+click picks projects without opening them', (
      tester,
    ) async {
      await pickTwo(tester);
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.byType(ProjectDetails), findsNothing);

      await clickWith(tester, LogicalKeyboardKey.controlLeft, 'agentdeck');
      expect(find.text('1 selected'), findsOneWidget);
    });

    testWidgets('Ctrl+click keeps the open project in the selection', (
      tester,
    ) async {
      await pumpLibrary(tester);
      await tester.tap(card('tunebox'));
      await settle(tester);
      await clickWith(tester, LogicalKeyboardKey.controlLeft, 'agentdeck');
      expect(find.text('2 selected'), findsOneWidget);
    });

    testWidgets('Shift+click picks the range', (tester) async {
      await pumpLibrary(tester);
      await tester.tap(card('orbit-notes'));
      await settle(tester);
      await clickWith(tester, LogicalKeyboardKey.shiftLeft, 'tapestry');
      // orbit-notes, tunebox, tapestry.
      expect(find.text('3 selected'), findsOneWidget);
    });

    testWidgets('Esc, the cross and Select all', (tester) async {
      final state = await pickTwo(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.textContaining('selected'), findsNothing);

      await pickTwo(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Select all'));
      await settle(tester);
      expect(find.text('${state.projects.length} selected'), findsOneWidget);
      await tester.tap(find.byTooltip('Stop selecting'));
      await settle(tester);
      expect(find.textContaining('selected'), findsNothing);
    });

    testWidgets('the menu acts on every picked project', (tester) async {
      final state = await pickTwo(tester);
      await rightClick(tester, 'tunebox');
      expect(find.text('2 projects'), findsOneWidget);
      expect(menuItem('Open on GitHub'), findsNothing);
      expect(menuItem('Open download folder'), findsNothing);

      await choose(tester, 'Auto-download');
      for (final id in ['github:acme/tunebox', 'github:acme/agentdeck']) {
        expect(state.byId(id)!.autoDownload, isTrue, reason: id);
      }

      await rightClick(tester, 'tunebox');
      await choose(tester, 'Folders');
      await tester.tap(find.widgetWithText(CheckboxMenuButton, 'Games'));
      await settle(tester);
      for (final id in ['github:acme/tunebox', 'github:acme/agentdeck']) {
        expect(state.byId(id)!.folderIds, contains('games'), reason: id);
      }
    });

    testWidgets('Copy links copies one per line', (tester) async {
      String? copied;
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
          }
          return null;
        },
      );
      await pickTwo(tester);
      await rightClick(tester, 'tunebox');
      await choose(tester, 'Copy links');
      expect(copied!.split('\n').toSet(), {
        'https://github.com/acme/tunebox',
        'https://github.com/acme/agentdeck',
      });
    });

    testWidgets('Remove asks once and removes them all', (tester) async {
      final state = await pickTwo(tester);
      await rightClick(tester, 'agentdeck');
      await choose(tester, 'Remove');
      expect(find.text('Remove 2 projects?'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(OutlinedButton, 'Remove'),
        ),
      );
      await settle(tester);
      expect(state.byId('github:acme/tunebox'), isNull);
      expect(state.byId('github:acme/agentdeck'), isNull);
      expect(find.textContaining('selected'), findsNothing);
    });

    testWidgets('right-clicking an unpicked project acts on it alone', (
      tester,
    ) async {
      await pickTwo(tester);
      await rightClick(tester, 'emuhub');
      expect(find.text('2 projects'), findsNothing);
      expect(menuItem('Copy link'), findsOneWidget);
    });
  });

  testWidgets('Download latest hides when it cannot apply', (tester) async {
    final state = await pumpLibrary(tester);
    final none = state.projects.firstWhere(
      (p) => !state.canDownload(p) && p.app == null,
    );
    await rightClick(tester, none.name);
    expect(menuItem('Download latest'), findsNothing);
    // Auto-install works before a first install.
    expect(find.text('Auto-install'), findsOneWidget);
  });

  testWidgets('Auto-install says when Settings holds it, and still toggles', (
    tester,
  ) async {
    final state = await pumpLibrary(tester);
    await state.updateSettings(state.settings.copyWith(autoInstall: false));
    final none = state.projects.firstWhere(
      (p) => !state.canDownload(p) && p.app == null,
    );
    await rightClick(tester, none.name);
    await tester.tap(find.text('Auto-install (off in Settings)'));
    await settle(tester);
    expect(state.byId(none.id)!.autoInstall, isTrue);
  });

  testWidgets('Auto-install left on by a once-silent installer can be '
      'switched off', (tester) async {
    final state = await pumpApp(
      tester,
      _desktop,
      state: stateWith(
        data: LibraryData(
          projects: [
            for (final p in fullLibrary.projects)
              p.id == _id
                  ? p.copyWith(
                      autoInstall: true,
                      app: const InstalledApp(
                        kind: AppKind.installer,
                        type: InstallerType.other,
                        version: 'v1',
                      ),
                    )
                  : p,
          ],
        ),
      ),
    );
    expect(state.canAutoInstall(state.byId(_id)!), isFalse);
    await rightClick(tester, 'tunebox');
    await tester.tap(find.text('Auto-install'));
    await settle(tester);
    expect(state.byId(_id)!.autoInstall, isFalse);
  });

  testWidgets('Auto-install hides when only other platforms download', (
    tester,
  ) async {
    final state = await pumpLibrary(tester);
    await state.setAutoInstallFor([_id], true);
    final other = currentTarget().os == 'linux' ? 'macos' : 'linux';
    await state.setProjectPlatforms(_id, [other]);

    expect(state.byId(_id)!.autoInstall, isFalse);
    await rightClick(tester, 'tunebox');
    expect(find.textContaining('Auto-install'), findsNothing);
  });

  testWidgets('Platforms on one project adds an OS and keeps the rest', (
    tester,
  ) async {
    final state = stateWith(
      data: LibraryData(
        projects: [
          fixtureProject(
            'tunebox',
            platforms: ['windows'],
            release: rel('v1', const Duration(days: 2), ['a.exe', 'a.apk']),
          ),
        ],
      ),
    );
    await pumpApp(tester, _desktop, state: state);
    await rightClick(tester, 'tunebox');

    await choose(tester, 'Platforms');
    expect(menuItem('Linux'), findsNothing);
    await choose(tester, 'Android');

    expect(state.byId(_id)!.platforms, ['windows', 'android']);
  });

  testWidgets('Send to phone shows only with an APK, and hints without adb', (
    tester,
  ) async {
    await pumpLibrary(tester);
    await rightClick(tester, 'tunebox');
    expect(menuItem('Send to phone'), findsNothing);
    await tester.tapAt(Offset.zero);
    await settle(tester);

    final real = runAdb;
    addTearDown(() => runAdb = real);
    runAdb = (exe, args, {environment}) =>
        throw const ProcessException('adb', [], 'not found');
    final withApk = fixtureProject('tunebox').copyWith(
      extraFiles: {'android': const ExtraFile('C:/dl/tunebox.apk', 'v0.9.3')},
    );
    await pumpApp(
      tester,
      _desktop,
      state: stateWith(data: LibraryData(projects: [withApk])),
    );
    await rightClick(tester, 'tunebox');
    await choose(tester, 'Send to phone');

    expect(find.text('Set up sending to a phone'), findsOneWidget);
    expect(find.text('Get platform-tools'), findsOneWidget);
  });

  testWidgets('multi-select sends every picked APK and reports each', (
    tester,
  ) async {
    final real = runAdb;
    addTearDown(() => runAdb = real);
    final installed = <String>[];
    runAdb = (exe, args, {environment}) async {
      if (args.first == 'install') installed.add(args.last);
      return ProcessResult(
        0,
        0,
        args.first == 'devices'
            ? 'List of devices attached\nR5 device model:Pixel_7\n'
            : 'Success',
        '',
      );
    };
    ExtraFile apk(String name) => ExtraFile('C:/dl/$name.apk', 'v1');
    await pumpApp(
      tester,
      _desktop,
      state: stateWith(
        data: LibraryData(
          projects: [
            fixtureProject(
              'tunebox',
            ).copyWith(extraFiles: {'android': apk('a')}),
            fixtureProject(
              'agentdeck',
            ).copyWith(extraFiles: {'android': apk('b')}),
            fixtureProject('tapestry'),
          ],
        ),
      ),
    );
    for (final name in ['tunebox', 'agentdeck', 'tapestry']) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tap(card(name));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester);
    }
    await rightClick(tester, 'tunebox');
    await choose(tester, 'Send to phone');

    expect(installed, ['C:/dl/a.apk', 'C:/dl/b.apk']);
    expect(
      find.text(
        'tunebox: Installed on Pixel 7.\nagentdeck: Installed on Pixel 7.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('the phone sheet offers what the desktop menu does, less the '
      'desktop-only actions', (tester) async {
    await pumpLibrary(tester);
    await rightClick(tester, 'tunebox');
    final desktop = [
      for (final label in [
        'Check now',
        'Auto-download',
        'Auto-install',
        'Folders',
        'Open on GitHub',
        'Copy link',
        'Remove',
      ])
        if (menuItem(label).evaluate().isNotEmpty) label,
    ];
    await tester.tapAt(const Offset(1, 1));
    await settle(tester);

    asAndroid();
    await pumpApp(
      tester,
      const Size(412, 900),
      state: stateWith(data: fullLibrary),
    );
    await tester.longPress(card('tunebox'));
    await settle(tester);
    final rows = tester.widgetList<ListTile>(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(ListTile),
      ),
    );
    expect([for (final r in rows) (r.title! as Text).data], desktop);
  });

  // The switch moves the project to another group, so its row is rebuilt
  // elsewhere while the sheet stays open.
  testWidgets('the phone sheet outlives the row it was opened from', (
    tester,
  ) async {
    asAndroid();
    final state = await pumpApp(
      tester,
      const Size(412, 900),
      state: stateWith(data: fullLibrary),
    );
    await tester.longPress(card('tunebox'));
    await settle(tester);
    final auto = state.byId(_id)!.autoDownload;
    for (final want in [!auto, auto, !auto]) {
      await tester.tap(find.widgetWithText(SwitchListTile, 'Auto-download'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(state.byId(_id)!.autoDownload, want);
    }
    await tester.tap(find.widgetWithText(ListTile, 'Folders'));
    await settle(tester);
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Tools'));
    await settle(tester);
    expect(state.byId(_id)!.folderIds, contains('tools'));
  });

  testWidgets('on Android a long press opens a bottom sheet', (tester) async {
    asAndroid();
    final state = await pumpApp(
      tester,
      const Size(412, 900),
      state: stateWith(data: fullLibrary),
    );
    await tester.longPress(card('tunebox'));
    await settle(tester);

    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(MenuItemButton), findsNothing);
    final remove = find.widgetWithText(ListTile, 'Remove');
    expect(remove, findsOneWidget);
    expect(tester.getSize(remove).height, greaterThanOrEqualTo(48));
    for (final label in [
      'Platforms',
      'Open download folder',
      'Send to phone',
    ]) {
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text(label),
        ),
        findsNothing,
        reason: label,
      );
    }
    // Android updates apps this one installed without asking.
    expect(find.text('Auto-install'), findsOneWidget);

    final auto = state.byId(_id)!.autoDownload;
    await tester.tap(find.text('Auto-download'));
    await settle(tester);
    expect(state.byId(_id)!.autoDownload, !auto);
  });
}
