import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/screens/add_dialog.dart';
import 'package:repo_updater/screens/setup_wizard.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/widgets/phone_sheet.dart';

import 'fixtures.dart';
import 'pump.dart';

const _phone = Size(400, 800);

/// A state whose next shared text is [text], handed over once.
AppState _sharing(List<String?> text) => stateWith(
  data: fullLibrary,
  host: FakeHost({
    'newrepo': repoInfo([rel('v1', const Duration(days: 3))]),
  }),
  takeShared: () async => text.isEmpty ? null : text.removeAt(0),
);

/// The links field; the Library behind has a search field of its own.
TextField _linksField(WidgetTester tester) => tester.widget(
  find.descendant(
    of: find.byWidgetPredicate((w) => w is PhoneSheet || w is AlertDialog),
    matching: find.byType(TextField),
  ),
);

String _field(WidgetTester tester) => _linksField(tester).controller!.text;

Future<void> _resume(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await settle(tester);
}

void main() {
  testWidgets('text shared at launch opens Add repositories with its link', (
    tester,
  ) async {
    final state = await pumpApp(
      tester,
      _phone,
      state: _sharing(['New Repo https://github.com/acme/newrepo/releases']),
    );
    await settle(tester);
    expect(find.text('Add repositories'), findsOneWidget);
    expect(_field(tester), 'https://github.com/acme/newrepo/releases');
    // The keyboard would cover Add and the folder.
    expect(_linksField(tester).autofocus, isFalse);

    await tester.tap(find.widgetWithText(FilledButton, 'Add'));
    await tester.pumpAndSettle();
    expect(state.byId('github:acme/newrepo'), isNotNull);
    expect(find.text('Add repositories'), findsNothing);
  });

  testWidgets('text shared while open replaces the dialog that was up', (
    tester,
  ) async {
    final shared = <String?>[];
    await pumpApp(tester, _phone, state: _sharing(shared));
    await settle(tester);
    expect(find.text('Add repositories'), findsNothing);

    shared.add('github.com/acme/newrepo');
    await _resume(tester);
    expect(_field(tester), 'github.com/acme/newrepo');

    shared.add('https://codeberg.org/fern/other');
    await _resume(tester);
    expect(find.text('Add repositories'), findsOneWidget);
    expect(_field(tester), 'https://codeberg.org/fern/other');
  });

  testWidgets('text without a link says so and opens nothing', (tester) async {
    await pumpApp(tester, _phone, state: _sharing(['hello there']));
    await settle(tester);
    expect(find.text('Add repositories'), findsNothing);
    expect(find.text('No repository link in what was shared.'), findsOneWidget);
  });

  testWidgets('during first setup the sheet opens above the wizard', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('share_setup');
    addTearDown(() => tester.runAsync(() => deleteWhenFree(dir)));
    final state = stateWith(
      store: LibraryStore(File(p.join(dir.path, LibraryStore.fileName))),
      takeShared: () async => 'github.com/acme/newrepo',
    );
    await tester.runAsync(state.load);
    expect(state.firstRun, isTrue);
    await pumpApp(tester, _phone, state: state);
    await settle(tester);
    expect(find.byType(SetupWizard), findsOneWidget);
    expect(_field(tester), 'github.com/acme/newrepo');
  });

  testWidgets('the Add dialog opens empty and focused without links', (
    tester,
  ) async {
    final state = _sharing([]);
    await openWith(tester, (context) => showAddDialog(context, state));
    expect(_field(tester), isEmpty);
    expect(_linksField(tester).autofocus, isTrue);
  });
}
