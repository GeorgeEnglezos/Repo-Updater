import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/repo_ref.dart';
import 'package:repo_updater/widgets/platforms.dart' show osLabels;

import '../fixtures.dart';
import '../screens_test.dart' show settle;
import '../widget_test.dart' show pumpApp, stateWith;

const _desktop = Size(1280, 900);

final _folder = find.byKey(const ValueKey('folder-tools'));
final _deleteItem = find.widgetWithText(MenuItemButton, 'Delete folder');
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
  testWidgets('right-click deletes a folder and the projects only it holds', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    final gone = state.onlyInFolder('tools').length;
    final projects = state.projects.length;
    expect(gone, greaterThan(0));

    await _askToDelete(tester);
    await tester.tap(_confirmButton);
    await settle(tester);

    expect(state.folderById('tools'), isNull);
    expect(_folder, findsNothing);
    expect(state.projects, hasLength(projects - gone));
  });

  testWidgets("a folder's three dots open its menu", (tester) async {
    await pumpApp(tester, _desktop);
    await tester.tap(find.byTooltip('More actions for Tools'));
    await settle(tester);
    expect(find.text('Delete folder'), findsOneWidget);
  });

  testWidgets('Cancel keeps the folder', (tester) async {
    final state = await pumpApp(tester, _desktop);

    await _askToDelete(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
    await settle(tester);

    expect(state.folderById('tools'), isNotNull);
  });

  testWidgets('the dialog says how many projects leave', (tester) async {
    final state = await pumpApp(tester, _desktop);
    final count = state.onlyInFolder('tools').length;

    await _askToDelete(tester);

    expect(find.text('Delete Tools?'), findsOneWidget);
    expect(
      find.textContaining('$count ${count == 1 ? 'project' : 'projects'}'),
      findsOneWidget,
    );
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
    final state = await pumpApp(tester, _desktop);
    final inside = state.inFolder('tools');
    final before = {for (final p in inside) p.id: state.platformsFor(p)};
    final os = osLabels.keys.firstWhere(
      (os) => !inside.every((p) => state.platformsFor(p).contains(os)),
    );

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
