import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/services/library_store.dart';

import '../fixtures.dart';
import '../pump.dart';

const _desktop = Size(1280, 900);

LibraryData get _library => LibraryData(
  projects: [
    fixtureProject('tunebox', seen: 'v1'),
    fixtureProject('emuhub', seen: 'v1'),
  ],
);

void main() {
  testWidgets('the button shows progress while a check runs', (tester) async {
    final gate = Completer<void>();
    final state = await pumpApp(
      tester,
      _desktop,
      state: stateWith(data: _library, host: SlowHost(gate, const {})),
    );

    unawaited(state.checkAll());
    await tester.pump();
    await tester.pump();

    expect(find.text('Checking 1 of 2'), findsOneWidget);

    gate.complete();
    await settle(tester);
    expect(find.text('Checking 1 of 2'), findsNothing);
  });

  testWidgets('the result opens the report, and the line reopens it', (
    tester,
  ) async {
    final host = FakeHost({
      'tunebox': repoInfo([rel('v2', const Duration(days: 3))]),
    });
    final state = await pumpApp(
      tester,
      _desktop,
      state: stateWith(data: _library, host: host),
    );

    await state.checkAll();
    await settle(tester);

    final handle = tester.ensureSemantics();
    expect(
      tester.getSemantics(
        find.textContaining('Checked at').hitTestable().first,
      ),
      isSemantics(isButton: true, hasTapAction: true),
    );
    handle.dispose();
    expect(find.text('2 checked: 1 new release, 1 error'), findsOneWidget);
    await tester.tap(find.text('Details'));
    await settle(tester);
    expect(find.text('Check report'), findsOneWidget);
    expect(
      find.text('Repository not found. It may be private, renamed or removed.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Close'));
    await settle(tester);
    await tester.tap(find.textContaining('1 error').first);
    await settle(tester);
    expect(find.text('Check report'), findsOneWidget);
  });

  testWidgets('a check nobody asked for shows no popup', (tester) async {
    final state = await pumpApp(
      tester,
      _desktop,
      state: stateWith(data: _library, host: FakeHost({})),
    );

    await state.autoCheck();
    await settle(tester);

    expect(find.text('Details'), findsNothing);
    expect(state.lastReport, isNotNull);
  });
}
