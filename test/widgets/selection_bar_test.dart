import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show Response;
import 'package:http/testing.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/screens/library_screen.dart';
import 'package:repo_updater/screens/project_detail_screen.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/notifications.dart';
import 'package:repo_updater/services/settings.dart';
import 'package:repo_updater/theme/ui_tokens.dart';
import 'package:repo_updater/widgets/download_frame.dart';
import 'package:repo_updater/widgets/project_card.dart';
import 'package:repo_updater/widgets/selection_bar.dart';

import '../fixtures.dart';
import '../pump.dart';

const _desktop = Size(1280, 900);
const _phone = Size(375, 812);
const _smallPhone = Size(360, 740);
const _barButtons = ['Select all', 'Check', 'Download', 'Move to', 'Remove'];
const _tunebox = 'github:acme/tunebox';
const _agentdeck = 'github:acme/agentdeck';

/// A word, or an icon where the list is narrow.
final _select = find.byWidgetPredicate(
  (w) => switch (w) {
    OutlinedButton(child: Text(data: 'Select')) => true,
    IconButton(tooltip: 'Select') => true,
    _ => false,
  },
);

/// A button of the selection bar, as a word or an icon; the page's title has a
/// Check of its own.
Finder _button(String label) {
  Finder inBar(Finder what) =>
      find.descendant(of: find.byType(SelectionBar), matching: what);
  final icon = inBar(find.byTooltip(label));
  return icon.evaluate().isNotEmpty
      ? icon
      : inBar(
          find.ancestor(
            of: find.text(label),
            matching: find.bySubtype<ButtonStyleButton>(),
          ),
        );
}

/// A button of the open dialog.
Finder _answer(String label) => find.descendant(
  of: find.byType(AlertDialog),
  matching: find.widgetWithText(OutlinedButton, label),
);

/// An action in a phone's bottom bar.
Finder _tab(String label) => find.ancestor(
  of: find.descendant(
    of: find.byType(SelectionActions),
    matching: find.text(label.replaceFirst('-', '-\n')),
  ),
  matching: find.byType(InkWell),
);

const _tabs = ['Download', 'Auto-download', 'Folders', 'Check', 'Remove'];

bool _enabled(WidgetTester tester, String label) =>
    tester.widget<ButtonStyleButton>(_button(label)).onPressed != null;

Future<void> _press(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await settle(tester);
}

/// A release with a file for every system.
final _downloadable = Release(
  tag: 'v1',
  publishedAt: fixedNow.subtract(const Duration(days: 9)),
  assets: [
    for (final f in [
      'x64-setup.exe',
      'x86_64.AppImage',
      'universal.dmg',
      'universal.apk',
    ])
      Asset(fileName: 'app-$f', sizeBytes: 10, url: 'https://dl/$f'),
  ],
);

/// Presses Select, then taps each of [names].
Future<void> _pick(WidgetTester tester, List<String> names) async {
  await _press(tester, _select);
  for (final name in names) {
    await tester.ensureVisible(card(name));
    await tester.pump();
    await _press(tester, card(name));
  }
}

bool? _ticked(WidgetTester tester, String name) => tester
    .widget<Checkbox>(
      find.descendant(of: card(name), matching: find.byType(Checkbox)),
    )
    .value;

void main() {
  final close = find.byTooltip('Stop selecting');

  testWidgets('on desktop Select turns the toolbar into the selection bar', (
    tester,
  ) async {
    await pumpApp(tester, _desktop);
    expect(find.byType(Checkbox), findsNothing);
    final field = find.byType(TextField).hitTestable();
    expect(field, findsOneWidget);

    await _press(tester, _select);
    expect(field, findsNothing);
    expect(_select.hitTestable(), findsNothing);
    expect(find.text('0 selected'), findsOneWidget);
    expect(_enabled(tester, 'Select all'), isTrue);
    for (final action in ['Check', 'Download', 'Move to', 'Remove']) {
      expect(_enabled(tester, action), isFalse, reason: action);
    }

    await tester.ensureVisible(card('tunebox'));
    await _press(tester, card('tunebox'));
    expect(find.byType(ProjectDetails), findsNothing);
    expect(find.text('1 selected'), findsOneWidget);
    expect(_ticked(tester, 'tunebox'), isTrue);
    expect(_ticked(tester, 'orbit-notes'), isFalse);
    await _press(tester, card('tunebox'));
    expect(find.text('0 selected'), findsOneWidget);

    await tester.ensureVisible(close);
    await _press(tester, close);
    expect(field, findsOneWidget);
    expect(find.byType(Checkbox), findsNothing);
  });

  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('on a phone at text size $scale Select swaps the header for '
        'one line and the tabs for actions', (tester) async {
      await tester.runAsync(loadAppFont);
      asAndroid();
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpApp(tester, _smallPhone);
      final top = tester.getTopLeft(card('pixelforge')).dy;
      await _press(tester, _select);
      expect(tester.takeException(), isNull);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(TextField).hitTestable(), findsNothing);
      expect(find.text('0 selected'), findsOneWidget);
      expect(tester.getTopLeft(card('pixelforge')).dy, lessThan(top));
      for (final tab in _tabs) {
        expect(tester.widget<InkWell>(_tab(tab)).onTap, isNull, reason: tab);
      }
      expect({
        for (final tab in _tabs) tester.getSize(_tab(tab)),
      }, hasLength(1));

      await _press(tester, card('pixelforge'));
      expect(find.text('1 selected'), findsOneWidget);
      expect(_ticked(tester, 'pixelforge'), isTrue);

      await _press(tester, close);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(SelectionActions), findsNothing);
      expect(find.byType(Checkbox), findsNothing);
    });
  }

  for (final (name, grid) in [('list', false), ('grid', true)]) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('$name at text size $scale: nothing jumps, and the buttons '
          'share a height', (tester) async {
        await tester.runAsync(loadAppFont);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pumpApp(
          tester,
          _desktop,
          state: stateWith(
            data: LibraryData(
              folders: fixtureFolders,
              projects: fixtureProjects,
              settings: Settings(gridView: grid),
            ),
          ),
        );
        expect(
          tester.getSize(_select).height,
          tester.getSize(find.byType(TextField)).height,
        );
        Map<String, Rect> places() => {
          for (final p in fixtureProjects)
            if (card(p.name).evaluate().isNotEmpty)
              p.name: tester.getRect(card(p.name)),
        };
        final before = places();
        expect(before.length, greaterThan(1));
        await _press(tester, _select);
        expect(places(), before);
        expect(tester.takeException(), isNull);
        final heights = {
          for (final b in [close, for (final b in _barButtons) _button(b)])
            tester.getSize(b).height,
        };
        expect(heights, hasLength(1));
        for (final line in [_barButtons.take(1), _barButtons.skip(1)]) {
          expect({
            for (final b in line) tester.getTopLeft(_button(b)).dy,
          }, hasLength(1));
        }
        await _press(tester, card('pixelforge'));
        expect(_ticked(tester, 'pixelforge'), isTrue);
      });
    }
  }

  /// [count] projects from p10 on, in the tools folder.
  AppState longLibrary({bool grid = false, FakeHost? host, int count = 40}) =>
      stateWith(
        host: host,
        data: LibraryData(
          folders: fixtureFolders,
          projects: [
            for (var i = 10; i < 10 + count; i++)
              fixtureProject('p$i', folderIds: const ['tools']),
          ],
          settings: Settings(gridView: grid, sort: LibrarySort.name),
        ),
      );

  final page = find.byType(CustomScrollView);
  Future<void> scrollTo(WidgetTester tester, String name) async {
    await tester.dragUntilVisible(card(name), page, const Offset(0, -300));
    await settle(tester);
  }

  for (final (name, size, grid, folder, panel) in [
    ('desktop list', _desktop, false, false, false),
    ('desktop grid', _desktop, true, false, false),
    ('desktop folder beside a panel', _desktop, false, true, true),
    ('tablet', const Size(700, 900), false, false, false),
    ('phone list', _phone, false, false, false),
    ('phone cards', _phone, true, false, false),
  ]) {
    testWidgets('$name: the bar stays and works at the end of a long list', (
      tester,
    ) async {
      if (size == _phone) asAndroid();
      final host = FakeHost({});
      final state = await pumpApp(
        tester,
        size,
        state: longLibrary(grid: grid, host: host),
      );
      if (folder) {
        await _press(tester, find.byKey(const ValueKey('folder-tools')));
      }
      if (panel) await openProject(tester, 'p10');
      await _press(tester, _select);
      await scrollTo(tester, 'p49');
      await _press(tester, card('p49'));
      expect(find.text('1 selected').hitTestable(), findsOneWidget);
      final phone = size == _phone;
      await _press(tester, phone ? _tab('Check') : _button('Check'));
      expect(host.asked, ['p49']);
      await _press(tester, phone ? _tab('Folders') : _button('Move to'));
      await _press(
        tester,
        phone
            ? find.widgetWithText(CheckboxListTile, 'Games')
            : find.widgetWithText(CheckboxMenuButton, 'Games'),
      );
      if (phone) {
        await tester.tapAt(const Offset(10, 10));
        await settle(tester);
      }
      expect(
        state.byId('github:acme/p49')!.folderIds,
        unorderedEquals(['tools', 'games']),
      );
      final at = tester.getRect(card('p49'));
      await _press(tester, find.text('Select all'));
      expect(find.text('40 selected'), findsOneWidget);
      expect(tester.getRect(card('p49')), at);

      // Then the page's top scrolls as before, and the list stays put.
      await _press(tester, close);
      expect(find.byType(SelectionTitle), findsNothing);
      expect(find.byType(TextField).hitTestable(), findsNothing);
      // A phone's tabs and actions differ a little in height, which shows at
      // the very end of a list.
      expect(tester.getRect(card('p49')).top, closeTo(at.top, phone ? 20 : 0));
    });
  }

  testWidgets('selecting from the end of a short list leaves no jump', (
    tester,
  ) async {
    asAndroid();
    await pumpApp(tester, _phone, state: longLibrary(count: 9));
    final select = tester.widget<OutlinedButton>(_select).onPressed!;
    await tester.drag(page, const Offset(0, -2000));
    await settle(tester);
    final before = tester.getRect(card('p18')).top;
    select();
    await settle(tester);
    expect(find.text('0 selected'), findsOneWidget);
    expect(tester.getRect(card('p18')).top, closeTo(before, 20));
  });

  testWidgets('at large text a narrow window gets icons with a tooltip', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpApp(tester, const Size(620, 900));
    await _press(tester, _select);
    for (final action in ['Check', 'Download', 'Move to', 'Remove']) {
      expect(find.byTooltip(action), findsOneWidget, reason: action);
    }
  });

  testWidgets('Select all takes only what the search shows', (tester) async {
    await pumpApp(tester, _desktop);
    await tester.enterText(find.byType(TextField).first, 'tune');
    await settle(tester);
    await _press(tester, _select);
    await _press(tester, _button('Select all'));
    expect(find.text('1 selected'), findsOneWidget);
    expect(_enabled(tester, 'Select all'), isFalse);

    // The search is still there afterwards.
    await _press(tester, close);
    expect(find.text('tune'), findsOneWidget);
    expect(card('orbit-notes'), findsNothing);
  });

  testWidgets('Select all follows the filters and the open folder', (
    tester,
  ) async {
    await pumpApp(tester, _desktop);
    final updates = find.widgetWithText(FilterChip, 'Updates');
    await _press(tester, updates);
    await _press(tester, _select);
    await _press(tester, _button('Select all'));
    // Only pixelforge has one.
    expect(find.text('1 selected'), findsOneWidget);
    await _press(tester, close);

    await _press(tester, updates);
    await _press(tester, find.byKey(const ValueKey('folder-tools')));
    await _press(tester, _select);
    await _press(tester, _button('Select all'));
    expect(find.text('2 selected'), findsOneWidget);
  });

  testWidgets('with nothing to pick, Select is off', (tester) async {
    await pumpApp(tester, _desktop);
    await tester.enterText(find.byType(TextField).first, 'zzz');
    await settle(tester);
    expect(tester.widget<OutlinedButton>(_select).onPressed, isNull);
  });

  testWidgets('Escape leaves select mode before it closes the panel', (
    tester,
  ) async {
    await pumpApp(tester, _desktop);
    await openProject(tester, 'tunebox');
    await _press(tester, _select);
    expect(find.text('0 selected'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.textContaining('selected'), findsNothing);
    expect(find.byType(ProjectDetails), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byType(ProjectDetails), findsNothing);
  });

  testWidgets('system back leaves select mode first, then the folder', (
    tester,
  ) async {
    asAndroid();
    await pumpApp(tester, const Size(700, 900));
    await _press(tester, find.byKey(const ValueKey('folder-tools')));
    await _pick(tester, ['agentdeck']);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.textContaining('selected'), findsNothing);
    expect(find.text('Search in Tools'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('Search in Tools'), findsNothing);
  });

  testWidgets('Tab and the arrows still go from project to project', (
    tester,
  ) async {
    await pumpApp(tester, _desktop);
    await _pick(tester, ['orbit-notes']);
    // Past the row's own dots, then on to the next row.
    for (final on in [
      isNot(isA<ProjectFocusNode>()),
      isA<ProjectFocusNode>(),
    ]) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await settle(tester);
      expect(primaryFocus, on);
    }
    expect(primaryFocus!.debugLabel, 'tunebox');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await settle(tester);
    expect((primaryFocus! as ProjectFocusNode).debugLabel, 'orbit-notes');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await settle(tester);
    expect((primaryFocus! as ProjectFocusNode).debugLabel, 'tunebox');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(_ticked(tester, 'tunebox'), isTrue);
    expect(find.text('2 selected'), findsOneWidget);
  });

  testWidgets('Check asks about the picked projects only', (tester) async {
    final host = FakeHost({});
    await pumpApp(
      tester,
      _desktop,
      state: stateWith(data: fullLibrary, host: host),
    );
    await _pick(tester, ['tunebox', 'agentdeck']);
    await _press(tester, _button('Check'));
    expect(host.asked.toSet(), {'tunebox', 'agentdeck'});
    expect(find.text('2 selected'), findsOneWidget);
  });

  testWidgets('Download fetches what is missing, and is off without any', (
    tester,
  ) async {
    final state = await pumpApp(
      tester,
      _desktop,
      state: stateWith(
        data: LibraryData(
          projects: [
            fixtureProject('bare', state: ProjectState.noReleases),
            fixtureProject('one', release: _downloadable),
            fixtureProject('two', release: _downloadable),
            fixtureProject('unpicked', release: _downloadable),
          ],
        ),
        // Never answered, so the downloads keep running.
        downloads: DownloadService(
          newClient: () => MockClient((_) => Completer<Response>().future),
        ),
      ),
    );
    await _pick(tester, ['bare']);
    expect(_enabled(tester, 'Download'), isFalse);
    await _press(tester, card('one'));
    await _press(tester, card('two'));
    expect(_enabled(tester, 'Download'), isTrue);
    await _press(tester, _button('Download'));
    expect(
      [
        for (final p in state.projects)
          if (state.downloads.of(p.id) != null) p.name,
      ],
      ['one', 'two'],
    );
    expect(_enabled(tester, 'Download'), isFalse, reason: 'on their way');
  });

  testWidgets('on Android the card, the sheet and the bar all download', (
    tester,
  ) async {
    asAndroid();
    final state = await pumpApp(
      tester,
      _phone,
      state: stateWith(
        data: LibraryData(
          projects: [
            for (final n in ['card', 'sheet', 'bar'])
              fixtureProject(
                n,
                state: ProjectState.updateAvailable,
                release: _downloadable,
              ),
          ],
          settings: const Settings(gridView: true),
        ),
        downloads: DownloadService(
          newClient: () => MockClient((_) => Completer<Response>().future),
        ),
      ),
    );
    bool started(String name) =>
        state.downloads.of('github:acme/$name') != null;

    await _press(
      tester,
      find
          .descendant(
            of: find.byKey(const ValueKey('download:github:acme/card')),
            matching: find.widgetWithText(FilledButton, 'Download'),
          )
          .hitTestable(),
    );
    expect(started('card'), isTrue);

    await tester.longPress(card('sheet'));
    await settle(tester);
    await _press(tester, find.widgetWithText(ListTile, 'Download latest'));
    expect(started('sheet'), isTrue);

    await tester.ensureVisible(_select);
    await _pick(tester, ['bar']);
    await _press(tester, _tab('Download'));
    expect(started('bar'), isTrue);
  });

  testWidgets("a phone's bar checks, files, switches and removes", (
    tester,
  ) async {
    asAndroid();
    final host = FakeHost({});
    final state = await pumpApp(
      tester,
      _smallPhone,
      state: stateWith(data: fullLibrary, host: host),
    );
    const id = 'github:acme/pixelforge';
    await _pick(tester, ['pixelforge']);
    await _press(tester, _tab('Check'));
    expect(host.asked, ['pixelforge']);

    final before = state.byId(id)!.autoDownload;
    await _press(tester, _tab('Auto-download'));
    expect(state.byId(id)!.autoDownload, !before);
    expect(
      find.text('Auto-download ${before ? 'off' : 'on'} for 1 project.'),
      findsOneWidget,
    );

    await _press(tester, _tab('Folders'));
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('Folders'),
      ),
      findsOneWidget,
    );
    await _press(tester, find.widgetWithText(CheckboxListTile, 'Games'));
    expect(state.byId(id)!.folderIds, ['games']);
    await tester.tapAt(const Offset(10, 10));
    await settle(tester);

    await _press(tester, _tab('Remove'));
    await _press(tester, _answer('Remove'));
    expect(state.byId(id), isNull);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Move to puts every picked project in the folder', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    await _pick(tester, ['tunebox', 'agentdeck']);
    await _press(tester, _button('Move to'));
    await _press(tester, find.widgetWithText(CheckboxMenuButton, 'Games'));
    for (final id in [_tunebox, _agentdeck]) {
      expect(state.byId(id)!.folderIds, contains('games'), reason: id);
    }
    expect(find.text('2 selected'), findsOneWidget);
  });

  testWidgets('Escape on the Move to menu keeps the selection', (tester) async {
    await pumpApp(tester, _desktop);
    await _pick(tester, ['tunebox']);
    await _press(tester, _button('Move to'));
    expect(find.byType(CheckboxMenuButton), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byType(CheckboxMenuButton), findsNothing);
    expect(find.text('1 selected'), findsOneWidget);
  });

  testWidgets('Move to says when there are no folders', (tester) async {
    await pumpApp(
      tester,
      _desktop,
      state: stateWith(data: LibraryData(projects: [fixtureProject('solo')])),
    );
    await _pick(tester, ['solo']);
    await _press(tester, _button('Move to'));
    expect(find.text('No folders yet'), findsOneWidget);
  });

  testWidgets('Remove asks once with the count, then ends select mode', (
    tester,
  ) async {
    final AppState state = await pumpApp(tester, _desktop);
    await _pick(tester, ['tunebox', 'agentdeck']);
    await _press(tester, _button('Remove'));
    expect(find.text('Remove 2 projects?'), findsOneWidget);
    await _press(tester, _answer('Cancel'));
    expect(state.byId(_tunebox), isNotNull);
    expect(find.text('2 selected'), findsOneWidget);

    await _press(tester, _button('Remove'));
    await _press(tester, _answer('Remove'));
    expect(state.byId(_tunebox), isNull);
    expect(state.byId(_agentdeck), isNull);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining('selected'), findsNothing);
  });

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

  const shift = LogicalKeyboardKey.shiftLeft;
  const ctrl = LogicalKeyboardKey.controlLeft;
  final counted = find.textContaining(RegExp(r'^\d+ selected$'));

  group('select mode ends', () {
    testWidgets('when the last project goes, so the next one opens', (
      tester,
    ) async {
      final state = await pumpApp(
        tester,
        _desktop,
        state: stateWith(
          host: FakeHost({'next': repoInfo([])}),
          data: LibraryData(projects: [fixtureProject('solo')]),
        ),
      );
      await _press(tester, _select);
      // As from the panel or a row's own menu, which know nothing of it.
      await state.remove('github:acme/solo');
      await settle(tester);
      expect(counted, findsNothing);

      await state.addLinks('github.com/acme/next');
      await settle(tester);
      expect(counted, findsNothing);
      await openProject(tester, 'next');
      expect(find.byType(ProjectDetails), findsOneWidget);
    });

    testWidgets('when another folder opens', (tester) async {
      await pumpApp(tester, _desktop);
      await _pick(tester, ['tunebox', 'agentdeck']);
      await _press(tester, find.byKey(const ValueKey('folder-tools')));
      expect(counted, findsNothing);
      await _press(tester, find.byKey(const ValueKey('nav-Library')));
      expect(counted, findsNothing);
    });

    testWidgets('when the open folder is deleted, and can start again', (
      tester,
    ) async {
      final state = await pumpApp(tester, _desktop);
      await _press(tester, find.byKey(const ValueKey('folder-tools')));
      await _pick(tester, ['agentdeck']);
      await state.deleteFolder('tools');
      await settle(tester);
      expect(counted, findsNothing);

      await _pick(tester, ['tunebox']);
      await state.createFolder('New');
      await settle(tester);
      expect(find.text('1 selected'), findsOneWidget);
    });

    testWidgets('when a filter leaves nothing to pick', (tester) async {
      final state = await pumpApp(tester, _desktop);
      await _press(tester, find.widgetWithText(FilterChip, 'Updates'));
      await _press(tester, _select);
      expect(find.text('0 selected'), findsOneWidget);
      await state.markSeen('github:acme/pixelforge');
      await settle(tester);
      expect(counted, findsNothing);
      expect(find.text('Clear filters'), findsOneWidget);
    });

    testWidgets('when a tapped notification opens Updates', (tester) async {
      final state = await pumpApp(tester, _desktop);
      await _pick(tester, ['tunebox']);
      state.handleNote(NoteAction.open, 'github:acme/pixelforge');
      await settle(tester);
      expect(find.byType(LibraryScreen), findsNothing);
      expect(find.byType(SelectionBar, skipOffstage: false), findsNothing);
    });

    testWidgets('on the way to another page', (tester) async {
      await pumpApp(tester, _desktop);
      await _pick(tester, ['tunebox']);
      await tapNav(tester, 'Updates');
      await tapNav(tester, 'Library');
      expect(counted, findsNothing);
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
    });
  });

  testWidgets('a pick stays, and stays shown, when it leaves the filter', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    await _press(tester, find.widgetWithText(FilterChip, 'Updates'));
    await _press(tester, _select);
    await _press(tester, _button('Select all'));
    await state.markSeen('github:acme/pixelforge');
    await settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
    expect(_ticked(tester, 'pixelforge'), isTrue);

    await _press(tester, close);
    expect(card('pixelforge'), findsNothing);
  });

  testWidgets('picks taken out of the open folder can go to another', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    await _press(tester, find.byKey(const ValueKey('folder-tools')));
    await _pick(tester, ['agentdeck']);
    for (final folder in ['Tools', 'Games']) {
      await _press(tester, _button('Move to'));
      await _press(tester, find.widgetWithText(CheckboxMenuButton, folder));
      expect(find.text('1 selected'), findsOneWidget, reason: folder);
    }
    expect(state.byId(_agentdeck)!.folderIds, ['games']);
  });

  testWidgets('a pick removed on its own leaves the others picked', (
    tester,
  ) async {
    final state = await pumpApp(tester, _desktop);
    await _pick(tester, ['tunebox', 'agentdeck']);
    await state.remove(_tunebox);
    await settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
  });

  group('Shift click', () {
    testWidgets('picks the range from the last click in select mode', (
      tester,
    ) async {
      await pumpApp(tester, _desktop);
      await _pick(tester, ['orbit-notes']);
      await clickWith(tester, shift, 'tapestry');
      // orbit-notes, tunebox, tapestry.
      expect(find.text('3 selected'), findsOneWidget);
      await clickWith(tester, shift, 'tunebox');
      expect(find.text('2 selected'), findsOneWidget);
      expect(_ticked(tester, 'orbit-notes'), isTrue);
    });

    testWidgets('after Select does not reach back to what was open', (
      tester,
    ) async {
      await pumpApp(tester, _desktop);
      await openProject(tester, 'orbit-notes');
      await _press(tester, _select);
      await clickWith(tester, shift, 'tapestry');
      expect(find.text('1 selected'), findsOneWidget);
      expect(_ticked(tester, 'tapestry'), isTrue);
    });

    testWidgets('does not reach back to a selection that ended', (
      tester,
    ) async {
      await pumpApp(tester, _desktop);
      await _pick(tester, ['orbit-notes']);
      await _press(tester, close);
      await clickWith(tester, shift, 'tapestry');
      expect(find.text('1 selected'), findsOneWidget);
    });

    testWidgets('with no click before it picks that project', (tester) async {
      await pumpApp(tester, _desktop);
      await clickWith(tester, shift, 'tunebox');
      expect(find.byType(ProjectDetails), findsNothing);
      expect(find.text('1 selected'), findsOneWidget);
      await clickWith(tester, shift, 'tapestry');
      expect(find.text('2 selected'), findsOneWidget);
    });
  });

  group('started while scrolled down', () {
    testWidgets('the bar shows at once and the list stays put', (tester) async {
      await pumpApp(tester, _desktop, state: longLibrary());
      await scrollTo(tester, 'p49');
      final at = tester.getRect(card('p49'));
      await clickWith(tester, ctrl, 'p49');
      expect(find.text('1 selected').hitTestable(), findsOneWidget);
      expect(tester.getRect(card('p49')), at);
    });

    testWidgets('a clicked row the bar would cover comes out from under it', (
      tester,
    ) async {
      await pumpApp(tester, _desktop, state: longLibrary());
      await tester.drag(page, const Offset(0, -900));
      await settle(tester);
      final top = tester.getTopLeft(page).dy;
      final name = [
        for (var i = 10; i < 50; i++)
          if (card('p$i').evaluate().isNotEmpty &&
              tester.getTopLeft(card('p$i')).dy >= top)
            'p$i',
      ].first;
      await clickWith(tester, ctrl, name);
      expect(_ticked(tester, name), isTrue);
      expect(
        tester.getTopLeft(card(name)).dy,
        moreOrLessEquals(
          tester.getBottomLeft(find.byType(SelectionBar)).dy + UiSpace.lg,
        ),
      );
    });
  });

  testWidgets('Shift+Tab goes up through every project, then into the bar', (
    tester,
  ) async {
    await pumpApp(tester, _desktop, state: longLibrary());
    await _press(tester, _select);
    await scrollTo(tester, 'p30');
    await _press(tester, card('p30'));
    bool inBar() =>
        primaryFocus!.context!.findAncestorWidgetOfExactType<SelectionBar>() !=
        null;
    final seen = <String>[];
    await tester.sendKeyDownEvent(shift);
    for (var i = 0; i < 100 && !inBar(); i++) {
      if (primaryFocus case ProjectFocusNode(:final debugLabel?)) {
        seen.add(debugLabel);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await settle(tester);
    }
    await tester.sendKeyUpEvent(shift);
    expect(inBar(), isTrue);
    expect(seen, [for (var i = 30; i >= 10; i--) 'p$i']);
  });

  testWidgets('beside a wide panel, rows show and answer right below the bar', (
    tester,
  ) async {
    // Leaves the list so narrow that the filters take three lines.
    final state = longLibrary();
    await state.updateSettings(state.settings.copyWith(panelWidth: 700));
    await pumpApp(tester, _desktop, state: state);
    await openProject(tester, 'p10');
    await _press(tester, _select);
    await tester.drag(page, const Offset(0, -900));
    await settle(tester);
    final bar = tester.getRect(find.byType(SelectionBar));
    await tester.tapAt(bar.bottomCenter + const Offset(0, UiSpace.lg + 4));
    await settle(tester);
    expect(find.text('1 selected'), findsOneWidget);
  });

  testWidgets('the arrows never leave the focus under the bar', (tester) async {
    await pumpApp(tester, _desktop, state: longLibrary());
    await _press(tester, _select);
    await scrollTo(tester, 'p49');
    await _press(tester, card('p49'));
    for (var i = 0; i < 25; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await settle(tester);
    }
    expect(primaryFocus!.debugLabel, 'p24');
    expect(
      tester.getTopLeft(card('p24')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.byType(SelectionBar)).dy),
    );
  });

  testWidgets('a card drops its download button while selecting', (
    tester,
  ) async {
    await pumpApp(
      tester,
      _desktop,
      state: stateWith(
        data: LibraryData(
          projects: [fixtureProject('p', release: _downloadable)],
        ),
      ),
    );
    final controls = find.descendant(
      of: find.byType(DownloadFrame),
      matching: find.byIcon(Icons.download),
    );
    expect(controls, findsWidgets);
    await _press(tester, _select);
    expect(controls, findsNothing);
  });

  testWidgets('Ctrl click on the open project picks it', (tester) async {
    await pumpApp(tester, _desktop);
    await openProject(tester, 'tunebox');
    await clickWith(tester, ctrl, 'tunebox');
    expect(find.text('1 selected'), findsOneWidget);
    expect(_ticked(tester, 'tunebox'), isTrue);
  });

  testWidgets('right-click still opens the menu for all picked', (
    tester,
  ) async {
    await pumpApp(tester, _desktop);
    await _pick(tester, ['tunebox', 'agentdeck']);
    await tester.tap(card('tunebox'), buttons: kSecondaryButton);
    await settle(tester);
    expect(find.text('2 projects'), findsOneWidget);
  });
}
