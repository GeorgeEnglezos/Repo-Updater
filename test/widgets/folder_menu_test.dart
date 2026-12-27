import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/installer.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/repo_ref.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/folder_dialogs.dart';
import 'package:repo_updater/widgets/platforms.dart' show osLabels;

import '../fixtures.dart';
import '../pump.dart';

const _desktop = Size(1280, 900);

final _folder = find.byKey(const ValueKey('folder-tools'));
final _deleteItem = find.widgetWithText(MenuItemButton, 'Delete folder');
final _projectsToo = find.byKey(const ValueKey('remove-projects'));
final _confirmButton = find.widgetWithText(OutlinedButton, 'Delete');

Future<void> _rightClick(WidgetTester tester) async {
  await tester.tap(_folder, buttons: kSecondaryButton);
  await settle(tester);
}

Future<void> _askToDelete(WidgetTester tester) async {
  await _rightClick(tester);
  await tester.tap(_deleteItem);
  await settle(tester);
}

class _SlowGroups extends FakeHost {
  _SlowGroups(this.gate) : super({}, groups: {'acme': []});

  final Completer<void> gate;

  @override
  Future<GroupResult> listGroup(GroupRef group) async {
    await gate.future;
    return super.listGroup(group);
  }
}

void main() {
  testWidgets('Delete keeps the projects unless the box is ticked', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    final projects = state.projects.length;

    await _askToDelete(tester);
    expect(find.text('Delete Tools?'), findsOneWidget);
    expect(
      find.text('The folder is deleted. Its 2 projects stay in your library.'),
      findsOneWidget,
    );
    expect(tester.widget<CheckboxListTile>(_projectsToo).value, isFalse);
    expect(find.text('Also remove its 2 projects'), findsOneWidget);
    expectDialogButtonsMatch(tester);
    await tester.tap(_confirmButton);
    await settle(tester);

    expect(state.folderById('tools'), isNull);
    expect(_folder, findsNothing);
    expect(state.projects, hasLength(projects));
    expect(state.byId('github:acme/emuhub')!.folderIds, ['games']);
  });

  group('ticked, Delete', () {
    final filesToo = find.byKey(const ValueKey('remove-files'));
    final appsToo = find.byKey(const ValueKey('remove-app'));

    /// Tools holds two projects, each with a file and an unpacked app on
    /// disk. The bin is a fake that deletes.
    Future<(AppState, List<File>, List<Directory>)> onDisk(
      WidgetTester tester,
    ) async {
      final root = Directory.systemTemp.createTempSync('ru-folder');
      addTearDown(() => tester.runAsync(() => deleteWhenFree(root)));
      final names = ['one', 'two'];
      final files = [
        for (final n in names)
          File(p.join(root.path, n, '$n.zip'))..createSync(recursive: true),
      ];
      final apps = [
        for (final n in names)
          Directory(p.join(root.path, n, 'app'))..createSync(recursive: true),
      ];
      final state = await pumpApp(
        tester,
        _desktop,
        state: stateWith(
          data: LibraryData(
            folders: fixtureFolders,
            projects: [
              for (final (i, n) in names.indexed)
                fixtureProject(n, folderIds: ['tools']).copyWith(
                  downloadedFile: files[i].path,
                  downloadedTag: 'v1',
                  app: InstalledApp(
                    kind: AppKind.portable,
                    version: 'v1',
                    folder: apps[i].path,
                  ),
                ),
              fixtureProject('outside'),
            ],
            settings: Settings(downloadFolder: root.path),
          ),
          host: FakeHost({'one': repoInfo([])}),
          installs: InstallService(
            os: 'linux',
            run: (exe, args, {environment}) async {
              for (final path in args.skip(2)) {
                await Directory(path).delete(recursive: true);
              }
              return ProcessResult(0, 0, '', '');
            },
          ),
        ),
      );
      return (state, files, apps);
    }

    testWidgets('offers what Remove does, off, and says what stays', (
      tester,
    ) async {
      await onDisk(tester);
      await _askToDelete(tester);
      expect(filesToo, findsNothing);
      expect(appsToo, findsNothing);

      Future<void> tap(Finder box) async {
        await tester.tap(box);
        await settle(tester);
      }

      bool? value(Finder box) => tester.widget<CheckboxListTile>(box).value;

      await tap(_projectsToo);
      expect((value(filesToo), value(appsToo)), (false, false));
      expect(find.text('Also delete their downloaded files'), findsOneWidget);
      expect(find.text('Also delete the 2 installed apps'), findsOneWidget);
      expect(find.textContaining('With their shortcuts'), findsOneWidget);
      for (final (box, stays) in [
        (null, 'Downloaded files and installed apps stay.'),
        (filesToo, 'Installed apps stay.'),
        (appsToo, 'Other installed apps stay.'),
        (filesToo, 'Downloaded files and other installed apps stay.'),
      ]) {
        if (box != null) await tap(box);
        expect(
          find.text(
            'The folder is deleted. Its 2 projects leave your library. $stays',
          ),
          findsOneWidget,
        );
      }

      // Changing one's mind about the projects takes the rest back too.
      await tap(_projectsToo);
      expect(appsToo, findsNothing);
      await tap(_projectsToo);
      expect(value(appsToo), isFalse);
      expectDialogButtonsMatch(tester);
    });

    for (final (files, apps) in [
      (false, false),
      (true, false),
      (false, true),
      (true, true),
    ]) {
      testWidgets('removes its projects; files too: $files, apps too: $apps', (
        tester,
      ) async {
        final (state, saved, unpacked) = await onDisk(tester);
        await _askToDelete(tester);
        await tester.tap(_projectsToo);
        await settle(tester);
        for (final box in [if (files) filesToo, if (apps) appsToo]) {
          await tester.tap(box);
          await tester.pump();
        }
        await tapReally(
          tester,
          _confirmButton,
          () => state.folderById('tools') == null,
        );

        expect(state.projects.map((p) => p.name), ['outside']);
        expect(
          saved.map((f) => f.existsSync()),
          everyElement(files ? isFalse : isTrue),
        );
        expect(
          unpacked.map((d) => d.existsSync()),
          everyElement(apps ? isFalse : isTrue),
        );
      });
    }

    testWidgets('keeps an app that adding its project again picks up', (
      tester,
    ) async {
      final (state, _, apps) = await onDisk(tester);
      await _askToDelete(tester);
      await tester.tap(_projectsToo);
      await settle(tester);
      await tapReally(
        tester,
        _confirmButton,
        () => state.folderById('tools') == null,
      );
      await tester.runAsync(() => state.addLinks('github.com/acme/one'));
      expect(state.byId('github:acme/one')!.app?.folder, apps.first.path);
    });

    testWidgets('says which projects another folder has too', (tester) async {
      await pumpApp(tester, _desktop);
      await _askToDelete(tester);
      expect(find.textContaining('another folder'), findsNothing);
      await tester.tap(_projectsToo);
      await settle(tester);
      // emuhub is in Games as well.
      expect(
        find.textContaining('1 of them is also in another folder.'),
        findsOneWidget,
      );
    });

    testWidgets('says nothing of other folders when there are none', (
      tester,
    ) async {
      await onDisk(tester);
      await _askToDelete(tester);
      await tester.tap(_projectsToo);
      await settle(tester);
      expect(find.textContaining('another folder'), findsNothing);
    });

    testWidgets('fits a small phone at large text', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final (state, _, _) = await onDisk(tester);
      tester.view.physicalSize = const Size(360, 480);
      await settle(tester);
      final context = tester.element(find.byType(Scaffold).first);
      unawaited(
        showDeleteFolderDialog(context, state, state.folderById('tools')!),
      );
      await settle(tester);
      await tapVisible(tester, _projectsToo);
      await tapVisible(tester, appsToo);
      expect(tester.takeException(), isNull);
      expect(tester.widget<CheckboxListTile>(appsToo).value, isTrue);
      expect(_confirmButton.hitTestable(), findsOneWidget);
    });
  });

  group('with downloads grouped by library folder', () {
    late Directory root;

    /// Tools, the only folder, holds solo, whose file is where it belongs.
    /// Not [grouped], it was left there when grouping was turned off.
    Future<AppState> pumpGrouped(
      WidgetTester tester, {
      bool grouped = true,
    }) async {
      root = Directory.systemTemp.createTempSync('ru-grouped');
      addTearDown(() => tester.runAsync(() => deleteWhenFree(root)));
      final file = File(p.join(root.path, 'Tools', 'solo', 'solo.zip'))
        ..createSync(recursive: true);
      final state = await pumpApp(
        tester,
        _desktop,
        state: stateWith(
          data: LibraryData(
            folders: [fixtureFolders.first],
            projects: [
              fixtureProject(
                'solo',
                folderIds: ['tools'],
              ).copyWith(downloadedFile: file.path, downloadedTag: 'v1'),
            ],
            settings: Settings(
              downloadFolder: root.path,
              groupByFolder: grouped,
            ),
          ),
        ),
      );
      expect(state.misplaced, grouped ? isEmpty : hasLength(1));
      return state;
    }

    Future<void> rename(WidgetTester tester, String name) async {
      await _rightClick(tester);
      await tester.tap(find.widgetWithText(MenuItemButton, 'Rename'));
      await settle(tester);
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        name,
      );
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
      await settle(tester);
    }

    final offer = find.text('Move downloaded files?');

    for (final (what, act, to) in [
      (
        'renaming a folder',
        (WidgetTester tester) => rename(tester, 'Work'),
        ['Work', 'solo'],
      ),
      (
        'deleting a folder',
        (WidgetTester tester) async {
          await _askToDelete(tester);
          await tester.tap(_confirmButton);
          await settle(tester);
        },
        ['solo'],
      ),
    ]) {
      testWidgets('$what offers to move its files along', (tester) async {
        final state = await pumpGrouped(tester);
        await act(tester);
        expect(offer, findsOneWidget);
        await tapReally(
          tester,
          find.widgetWithText(FilledButton, 'Move files'),
          () => state.misplaced.isEmpty,
        );
        final moved = p.joinAll([root.path, ...to, 'solo.zip']);
        expect(state.projects.single.downloadedFile, moved);
        expect(File(moved).existsSync(), isTrue);
        // Looks in the parent: Windows answers "Access is denied" when asked
        // about a folder it is still deleting.
        await pumpUntil(
          tester,
          () => !root.listSync().any((e) => p.basename(e.path) == 'Tools'),
        );
      });
    }

    testWidgets('nothing is offered when no file has to move', (tester) async {
      // The same folder on disk.
      await pumpGrouped(tester);
      await rename(tester, 'Tools ');
      expect(offer, findsNothing);

      await _askToDelete(tester);
      await tester.tap(_projectsToo);
      await settle(tester);
      await tapReally(tester, _confirmButton, () => _folder.evaluate().isEmpty);
      expect(offer, findsNothing);
    });

    testWidgets("another folder's files left where they were are not brought "
        'up', (tester) async {
      final state = await pumpGrouped(tester);
      await state.setInFolder('github:acme/solo', 'tools', false);
      expect(state.misplaced, hasLength(1));
      await rename(tester, 'Work');
      expect(offer, findsNothing);
    });

    testWidgets('without grouping, a rename moves nothing', (tester) async {
      await pumpGrouped(tester, grouped: false);
      await rename(tester, 'Work');
      expect(offer, findsNothing);
    });
  });

  testWidgets('a project running a download stops it when its folder takes it '
      'along', (tester) async {
    // Never answered, so the download keeps running.
    final downloads = DownloadService(
      newClient: () => MockClient((_) => Completer<http.Response>().future),
    );
    final state = await pumpApp(
      tester,
      _desktop,
      state: stateWith(data: fullLibrary, downloads: downloads),
    );
    downloads.start(
      projectId: 'github:acme/agentdeck',
      tag: 'v1',
      asset: const Asset(
        fileName: 'a.exe',
        sizeBytes: 10,
        url: 'https://dl/a.exe',
      ),
      file: 'C:/dl/a.exe',
      previousFile: null,
    );
    await tester.pump();
    expect(downloads.of('github:acme/agentdeck'), isNotNull);

    await _askToDelete(tester);
    await tester.tap(_projectsToo);
    await settle(tester);
    await tester.tap(_confirmButton);
    await settle(tester);

    expect(downloads.of('github:acme/agentdeck'), isNull);
    expect(state.byId('github:acme/agentdeck'), isNull);
  });

  testWidgets('an empty folder is deleted without a word on projects', (
    tester,
  ) async {
    final state = await pumpApp(
      tester,
      _desktop,
      state: stateWith(data: const LibraryData(folders: fixtureFolders)),
    );
    await _askToDelete(tester);
    expect(find.text('The folder is deleted.'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNothing);
    await tester.tap(_confirmButton);
    await settle(tester);
    expect(state.folders.map((f) => f.id), ['games']);
  });

  testWidgets('Rename asks as New folder does, and keeps the projects', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    final inside = state.inFolder('tools').length;
    await _rightClick(tester);
    await tester.tap(find.widgetWithText(MenuItemButton, 'Rename'));
    await settle(tester);

    expect(find.text('Rename folder'), findsOneWidget);
    expectDialogButtonsMatch(tester);
    final field = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(field).controller!.text, 'Tools');
    FilledButton rename() =>
        tester.widget(find.widgetWithText(FilledButton, 'Rename'));
    expect(rename().onPressed, isNotNull, reason: 'its own name is free');
    for (final (name, fine) in [
      ('  ', false),
      ('games', false),
      ('TOOLS', true),
      ('Work', true),
    ]) {
      await tester.enterText(field, name);
      await tester.pump();
      expect(rename().onPressed != null, fine, reason: name);
    }
    await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
    await settle(tester);

    expect(state.folders.map((f) => f.name), ['Work', 'Games']);
    expect(state.inFolder('tools'), hasLength(inside));
    expect(
      find.descendant(of: _folder, matching: find.text('Work')),
      findsOneWidget,
    );
  });

  testWidgets('Rename starts with the name selected, and Enter renames', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    await _rightClick(tester);
    await tester.tap(find.widgetWithText(MenuItemButton, 'Rename'));
    await settle(tester);
    final field = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    final text = tester.widget<TextField>(field).controller!.value;
    expect(text.selection.textInside(text.text), 'Tools');

    await tester.enterText(field, 'games');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(find.text('A folder already has this name.'), findsOneWidget);

    await tester.enterText(field, 'Work');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(state.folderById('tools')!.name, 'Work');
  });

  testWidgets("a folder's three dots open its menu", (tester) async {
    await pumpApp(tester, _desktop);
    await tester.tap(find.byTooltip('More actions for Tools'));
    await settle(tester);
    expect(find.text('Delete folder'), findsOneWidget);
  });

  testWidgets('the dialog keeps the width of a dialog, ticked or not', (
    tester,
  ) async {
    await pumpApp(tester, const Size(1280, 800));
    await _askToDelete(tester);
    final before = tester.getSize(_projectsToo).width;
    expect(before, lessThanOrEqualTo(UiSize.dialogWide));
    await tester.tap(_projectsToo);
    await tester.pump();
    expect(tester.getSize(_projectsToo).width, before);
  });

  testWidgets('Cancel keeps the folder', (tester) async {
    final state = await pumpApp(tester, _desktop);

    await _askToDelete(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await settle(tester);

    expect(state.folderById('tools'), isNotNull);
  });

  testWidgets('an imported folder says the host is left alone', (tester) async {
    await pumpApp(
      tester,
      _desktop,
      state: stateWith(
        data: const LibraryData(
          folders: [
            Folder(id: 'tools', name: 'Tools', source: FolderSource.githubList),
          ],
        ),
      ),
    );

    await _askToDelete(tester);

    expect(
      find.textContaining('does not change your list on GitHub'),
      findsOneWidget,
    );
  });

  testWidgets('deleting the open folder goes back to the whole library', (
    tester,
  ) async {
    await pumpApp(tester, _desktop);
    await tester.tap(_folder);
    await settle(tester);

    await _askToDelete(tester);
    await tester.tap(_confirmButton);
    await settle(tester);

    final library = find.descendant(
      of: find.byKey(const ValueKey('nav-Library')),
      matching: find.byType(Semantics),
    );
    expect(tester.widget<Semantics>(library.first).properties.selected, isTrue);
  });

  testWidgets('a folder mid-sync cannot be deleted', (tester) async {
    final gate = Completer<void>();
    final state = await pumpApp(
      tester,
      _desktop,
      state: stateWith(
        host: _SlowGroups(gate),
        data: const LibraryData(
          folders: [
            Folder(
              id: 'tools',
              name: 'Tools',
              source: FolderSource.githubList,
              linkedRef: 'https://github.com/acme',
            ),
          ],
        ),
      ),
    );
    final sync = state.syncFolder('tools');
    await tester.pump();

    await _rightClick(tester);
    expect(tester.widget<MenuItemButton>(_deleteItem).onPressed, isNull);

    gate.complete();
    await sync;
  });

  testWidgets('long press opens the menu on a folder chip', (tester) async {
    // Chips are what a window too narrow for the sidebar shows.
    await pumpApp(tester, const Size(700, 844));

    await tester.longPress(_folder);
    await settle(tester);

    expect(_deleteItem, findsOneWidget);
  });

  testWidgets('clicking the folder closes its open menu', (tester) async {
    await pumpApp(tester, _desktop);
    await _rightClick(tester);

    await tester.tap(_folder);
    await settle(tester);

    expect(_deleteItem, findsNothing);
  });

  testWidgets('Auto-download flips every project in the folder, only them', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    final inside = {for (final p in state.inFolder('tools')) p.id};
    final outside = {
      for (final p in state.projects)
        if (!inside.contains(p.id)) p.id: p.autoDownload,
    };
    final wasAllOn = state.inFolder('tools').every((p) => p.autoDownload);

    await _rightClick(tester);
    await tester.tap(find.widgetWithText(CheckboxMenuButton, 'Auto-download'));
    await settle(tester);

    for (final p in state.projects) {
      expect(
        p.autoDownload,
        inside.contains(p.id) ? !wasAllOn : outside[p.id],
        reason: p.name,
      );
    }
  });

  testWidgets('an empty folder shows the actions greyed out', (tester) async {
    await pumpApp(
      tester,
      _desktop,
      state: stateWith(
        data: const LibraryData(
          folders: [
            Folder(id: 'tools', name: 'Tools', source: FolderSource.local),
          ],
        ),
      ),
    );

    await _rightClick(tester);

    final check = find.widgetWithText(MenuItemButton, 'Check now');
    final auto = find.widgetWithText(CheckboxMenuButton, 'Auto-download');
    expect(tester.widget<MenuItemButton>(check).onPressed, isNull);
    expect(tester.widget<CheckboxMenuButton>(auto).onChanged, isNull);
    expect(tester.widget<CheckboxMenuButton>(auto).value, isFalse);
  });
  Future<void> openPlatforms(WidgetTester tester) async {
    await _rightClick(tester);
    await tester.tap(find.widgetWithText(SubmenuButton, 'Platforms'));
    await settle(tester);
  }

  testWidgets('Platforms adds an OS to every project in the folder', (
    tester,
  ) async {
    final state = stateWith(
      data: LibraryData(
        settings: const Settings(platforms: [Os.windows]),
        folders: fixtureFolders,
        projects: [
          for (final name in ['one', 'two'])
            fixtureProject(
              name,
              folderIds: ['tools'],
              release: rel('v1', const Duration(days: 2), ['a.exe', 'a.apk']),
            ),
        ],
      ),
    );
    await pumpApp(tester, _desktop, state: state);
    final before = {
      for (final p in state.inFolder('tools')) p.id: state.platformsFor(p),
    };
    const os = Os.android;

    await openPlatforms(tester);
    await tester.tap(find.widgetWithText(CheckboxMenuButton, osLabels[os]!));
    await settle(tester);

    for (final p in state.inFolder('tools')) {
      expect(state.platformsFor(p), contains(os), reason: p.name);
      expect(state.platformsFor(p), containsAll(before[p.id]!));
    }
  });

  testWidgets('Use the default puts the folder back on the default', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    for (final p in state.inFolder('tools')) {
      await state.setProjectPlatforms(p.id, ['linux']);
    }
    await tester.pump();

    await openPlatforms(tester);
    await tester.tap(
      find.widgetWithText(CheckboxMenuButton, 'Use the default'),
    );
    await settle(tester);

    expect(
      state.inFolder('tools').map((p) => p.platforms),
      everyElement(isNull),
    );
  });

  testWidgets('the last platform of a project cannot be unticked', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    for (final p in state.inFolder('tools')) {
      await state.setProjectPlatforms(p.id, ['linux']);
    }
    await tester.pump();

    await openPlatforms(tester);

    final linux = find.widgetWithText(CheckboxMenuButton, 'Linux');
    expect(tester.widget<CheckboxMenuButton>(linux).onChanged, isNull);
  });

  testWidgets('Use the default, ticked, gives each project its own list', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    for (final p in state.inFolder('tools')) {
      await state.setProjectPlatforms(p.id, null);
    }
    await tester.pump();
    final defaults = state.platformsFor(state.inFolder('tools').first);

    await openPlatforms(tester);
    await tester.tap(
      find.widgetWithText(CheckboxMenuButton, 'Use the default'),
    );
    await settle(tester);

    expect(
      state.inFolder('tools').map((p) => p.platforms),
      everyElement(defaults),
    );
  });

  testWidgets('unticking an OS spares a project with only that one', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    final [only, both, ...] = state.inFolder('tools');
    await state.setProjectPlatforms(only.id, ['linux']);
    await state.setProjectPlatforms(both.id, ['windows', 'linux']);
    for (final p in state.inFolder('tools').skip(2)) {
      await state.setProjectPlatforms(p.id, ['linux']);
    }
    await tester.pump();

    await openPlatforms(tester);
    await tester.tap(find.widgetWithText(CheckboxMenuButton, 'Linux'));
    await settle(tester);

    expect(state.byId(only.id)!.platforms, ['linux']);
    expect(state.byId(both.id)!.platforms, ['windows']);
  });
}
