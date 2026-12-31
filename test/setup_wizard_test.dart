import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/screens/settings_screen.dart';
import 'package:repo_updater/screens/setup_wizard.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/quick_finds.dart';
import 'package:repo_updater/widgets/setting_rows.dart';

import 'fixtures.dart';
import 'pump.dart';

void main() {
  AppState make({String? cliToken, TokenCheck? answer}) => stateWith(
    readCliToken: () async => cliToken,
    checkToken: (_, _) async => answer ?? (login: 'me', error: null),
  );

  Future<void> open(WidgetTester tester, AppState state) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await openWith(tester, (context) => showSetupWizard(context, state));
  }

  Future<void> next(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(FilledButton, 'Next'));
    await tester.pumpAndSettle();
  }

  /// The footer's main button.
  FilledButton main(WidgetTester tester) =>
      tester.widget<FilledButton>(find.byType(FilledButton));

  String mainLabel(WidgetTester tester) =>
      ((main(tester).child! as Text).data)!;

  group('notifications', () {
    late int asked;
    late bool grant;

    AppState asking() => AppState(
      checkerFor: (_) => throw UnimplementedError(),
      askNotifications: () async => asked++,
      notificationsAllowed: () async => asked > 0 && grant,
    );

    setUp(() => asked = 0);

    Future<void> toLast(WidgetTester tester) async {
      while (find.widgetWithText(FilledButton, 'Next').evaluate().isNotEmpty) {
        await next(tester);
      }
    }

    testWidgets('are asked for in their own last step, then say so', (
      tester,
    ) async {
      grant = true;
      await open(tester, asking());
      await toLast(tester);
      expect(find.textContaining('Notifications'), findsWidgets);
      expect(asked, 0, reason: 'nothing asked before the step explains');

      await tester.tap(find.text('Allow notifications'));
      await tester.pumpAndSettle();
      expect(asked, 1);
      expect(find.text('Notifications are on.'), findsOneWidget);
    });

    testWidgets('a no points to Settings, and Finish still works', (
      tester,
    ) async {
      grant = false;
      await open(tester, asking());
      await toLast(tester);
      await tester.tap(find.text('Allow notifications'));
      await tester.pumpAndSettle();
      expect(find.textContaining('turn them on in Settings'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Finish'));
      await tester.pumpAndSettle();
      expect(find.byType(SetupWizard), findsNothing);
    });

    testWidgets('setup run again after a yes just says they are on', (
      tester,
    ) async {
      grant = true;
      asked = 1;
      await open(tester, asking());
      await toLast(tester);
      expect(find.text('Notifications are on.'), findsOneWidget);
      expect(find.text('Allow notifications'), findsNothing);
    });

    testWidgets('a system that needs no asking gets no step', (tester) async {
      await open(tester, make());
      await toLast(tester);
      expect(find.text('Allow notifications'), findsNothing);
    });
  });

  testWidgets('a GitHub CLI sign-in is offered, and kept only on a yes', (
    tester,
  ) async {
    final state = make(cliToken: 't');
    await open(tester, state);
    expect(state.accounts.of(Host.github), isNull);
    expect(find.text('Connect another way'), findsOneWidget);
    await tester.tap(find.text('Connect with GitHub CLI'));
    await tester.pumpAndSettle();
    expect(state.accounts.of(Host.github)?.login, 'me');
    expect(find.text('Connected to GitHub as @me'), findsOneWidget);
    expect(find.text('Use a different account'), findsOneWidget);
  });

  testWidgets('not connected, there are no stars to tick and it says why', (
    tester,
  ) async {
    await open(tester, make());
    expect(find.text('Connect GitHub'), findsOneWidget);
    await next(tester);
    expect(find.textContaining('All my stars'), findsNothing);
    expect(
      find.text('Connect GitHub to import your stars and star lists.'),
      findsOneWidget,
    );
  });

  testWidgets('a bad link shows why under the field', (tester) async {
    await open(tester, make());
    await next(tester);
    await tester.enterText(find.byType(TextField), 'nonsense');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add 1 link'));
    await tester.pumpAndSettle();
    expect(find.text('Not a repository link: nonsense'), findsOneWidget);
    expect(find.text('Nothing added yet.'), findsOneWidget);
    // The bad link stays to be fixed, so the button still offers to add it.
    expect(mainLabel(tester), 'Add 1 link');
  });

  testWidgets('links pasted one per line grow the field and Ctrl+Enter adds '
      'them all', (tester) async {
    final state = stateWith(
      host: FakeHost({
        'fresh': repoInfo([rel('v1', const Duration(days: 2))]),
        'other': repoInfo([rel('v1', const Duration(days: 2))]),
      }),
      readCliToken: () async => null,
    );
    await open(tester, state);
    await next(tester);
    final field = find.byType(TextField);
    final oneLine = tester.getSize(field).height;
    await tester.enterText(field, 'me/fresh\nme/other');
    await tester.pump();
    expect(tester.getSize(field).height, greaterThan(oneLine));
    expect(mainLabel(tester), 'Add 2 links');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pumpAndSettle();
    expect(find.text('Added (2)'), findsOneWidget);
    // Added, so the step can be left now.
    expect(mainLabel(tester), 'Next');
  });

  testWidgets('only projects added in this run are listed and removable', (
    tester,
  ) async {
    final state = stateWith(
      host: FakeHost({
        'fresh': repoInfo([rel('v1', const Duration(days: 2))]),
      }),
      readCliToken: () async => null,
      checkToken: (_, _) async => (login: 'me', error: null),
      data: LibraryData(projects: [fixtureProject('tunebox')]),
    );
    final old = '${state.projects.single.owner}/tunebox';
    await open(tester, state);
    await next(tester);
    expect(find.text('Added (0)'), findsOneWidget);
    expect(find.text('Nothing added yet.'), findsOneWidget);
    expect(find.text(old), findsNothing);

    await tester.enterText(find.byType(TextField), 'me/fresh');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add 1 link'));
    await tester.pumpAndSettle();
    // Leaving the step and coming back keeps what this run added.
    await next(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Back'));
    await tester.pumpAndSettle();
    expect(find.text('Added (1)'), findsOneWidget);
    expect(find.text('me/fresh'), findsOneWidget);
    expect(find.text(old), findsNothing);

    await tester.ensureVisible(find.byTooltip('Remove fresh'));
    await tester.tap(find.byTooltip('Remove fresh'));
    await tester.pumpAndSettle();
    expect(find.text('Added (0)'), findsOneWidget);
    expect(state.projects.single.name, 'tunebox');
  });

  testWidgets('steps go back and forth, and the last one finishes', (
    tester,
  ) async {
    final state = make();
    await open(tester, state);
    await next(tester);
    await next(tester);
    expect(find.text('Step 3 of 4 · Downloads'), findsOneWidget);
    await next(tester);
    expect(find.text('Step 4 of 4 · Checking'), findsOneWidget);
    expect(find.text('Skip setup'), findsNothing);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Back'));
    await tester.pumpAndSettle();
    expect(find.text('Step 3 of 4 · Downloads'), findsOneWidget);
    await next(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Finish'));
    await tester.pumpAndSettle();
    expect(find.byType(SetupWizard), findsNothing);
    expect(state.firstRun, isFalse);
  });

  testWidgets('while adding, the main button waits and Stop is offered', (
    tester,
  ) async {
    final gate = Completer<void>();
    await open(
      tester,
      stateWith(host: SlowHost(gate, {}), readCliToken: () async => null),
    );
    await next(tester);
    await tester.enterText(find.byType(TextField), 'acme/slow');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add 1 link'));
    await tester.pump();
    expect(mainLabel(tester), 'Adding...');
    expect(main(tester).onPressed, isNull);
    expect(find.text('Stop'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('closing the wizard ends the add that is running', (
    tester,
  ) async {
    // More than go out at once, so some would start after it closed.
    final names = [for (var i = 0; i < 14; i++) 'r$i'];
    final gate = Completer<void>();
    final state = stateWith(
      host: SlowHost(gate, {
        for (final n in names)
          n: repoInfo([rel('v1', const Duration(days: 3))]),
      }),
    );
    await open(tester, state);
    await next(tester);
    await tester.enterText(
      find.byType(TextField),
      names.map((n) => 'github.com/acme/$n').join('\n'),
    );
    await tester.pump();
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    await tester.tap(find.byTooltip('Close'));
    await settle(tester);
    gate.complete();
    await tester.pumpAndSettle();
    expect(state.projects, hasLength(4));
  });

  testWidgets('Escape leaves the wizard open, with its links and its add', (
    tester,
  ) async {
    final gate = Completer<void>();
    final state = stateWith(
      host: SlowHost(gate, {
        'slow': repoInfo([rel('v1', const Duration(days: 3))]),
      }),
    );
    await open(tester, state);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SetupWizard), findsOneWidget);
    await next(tester);
    await tester.enterText(find.byType(TextField), 'acme/slow');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(SetupWizard), findsOneWidget);
    expect(mainLabel(tester), 'Add 1 link');

    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byType(SetupWizard), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(state.projects, hasLength(1));
  });

  testWidgets('skipping closes the wizard and saves the library', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('skip_setup');
    addTearDown(() => tester.runAsync(() => deleteWhenFree(dir)));
    final file = File(p.join(dir.path, LibraryStore.fileName));
    final state = stateWith(store: LibraryStore(file));
    await tester.runAsync(state.load);
    expect(state.firstRun, isTrue);
    await open(tester, state);
    expect(file.existsSync(), isFalse);
    await tester.tap(find.text('Skip setup'));
    await tester.pumpAndSettle();
    expect(find.byType(SetupWizard), findsNothing);
    await pumpUntil(tester, file.existsSync);
  });

  testWidgets('a refused GitHub CLI token says so', (tester) async {
    await open(
      tester,
      make(
        cliToken: 't',
        answer: (
          login: null,
          error: const HostError(HostErrorKind.unauthorized, 'no'),
        ),
      ),
    );
    await tester.tap(find.text('Connect with GitHub CLI'));
    await tester.pumpAndSettle();
    expect(find.textContaining('could not be used'), findsOneWidget);
    expect(find.text('Connect GitHub'), findsOneWidget);
  });

  testWidgets('stars and lists are ticked, and the main button counts them', (
    tester,
  ) async {
    final lists = {
      'data': {
        'user': {
          'starredRepositories': {'totalCount': 41},
          'lists': {
            'nodes': [
              {
                'id': 'L1',
                'name': 'Emulators',
                'slug': 'emulators',
                'items': {'totalCount': 12},
              },
              {
                'id': 'L2',
                'name': 'Games',
                'slug': 'games',
                'items': {'totalCount': 8},
              },
            ],
          },
        },
      },
    };
    final state = stateWith(
      host: GitHubApi(
        MockClient((_) async => http.Response(jsonEncode(lists), 200)),
        token: 't',
        readCliToken: () async => null,
      ),
      readCliToken: () async => 't',
      checkToken: (_, _) async => (login: 'me', error: null),
    );
    await open(tester, state);
    await tester.tap(find.text('Connect with GitHub CLI'));
    await tester.pumpAndSettle();
    await next(tester);
    expect(find.text('All my stars (41)'), findsOneWidget);
    expect(find.text('Emulators (12)'), findsOneWidget);
    expect(find.text('Games (8)'), findsOneWidget);
    expect(mainLabel(tester), 'Next');

    await tester.tap(find.text('Games (8)'));
    await tester.pump();
    expect(mainLabel(tester), 'Add 1 list');
    await tester.tap(find.text('Emulators (12)'));
    await tester.tap(find.text('All my stars (41)'));
    await tester.enterText(find.byType(TextField), 'acme/solo');
    await tester.pump();
    expect(mainLabel(tester), 'Add all stars, 2 lists, 1 link');
  });

  /// GitHub with 2 stars (acme/s1 listed) and one list, Games, holding
  /// acme/game. Repo answers wait for [gate] when given.
  MockClient github({Completer<void>? gate}) => MockClient((req) async {
    final path = req.url.path;
    Object? body;
    if (path == '/graphql') {
      final vars = (jsonDecode(req.body) as Map)['variables'] as Map;
      body = vars.containsKey('login')
          ? {
              'data': {
                'user': {
                  'starredRepositories': {'totalCount': 2},
                  'lists': {
                    'nodes': [
                      {
                        'id': 'L1',
                        'name': 'Games',
                        'slug': 'games',
                        'items': {'totalCount': 1},
                      },
                    ],
                  },
                },
              },
            }
          : {
              'data': {
                'node': {
                  'items': {
                    'pageInfo': {'hasNextPage': false},
                    'nodes': [
                      {'url': 'https://github.com/acme/game'},
                    ],
                  },
                },
              },
            };
    } else if (path.endsWith('/starred')) {
      body = req.url.queryParameters['page'] == '1'
          ? [
              {'html_url': 'https://github.com/acme/s1'},
            ]
          : [];
    } else {
      await gate?.future;
      body = path.endsWith('/releases')
          ? []
          : {
              'stargazers_count': 1,
              'owner': {'login': 'acme'},
            };
    }
    return http.Response(jsonEncode(body), 200);
  });

  AppState withFinds({FakeHost? host}) => stateWith(
    host:
        host ??
        FakeHost({
          'alpha': repoInfo([rel('v1.0.0', const Duration(days: 9))]),
        }),
    fetchQuickFinds: () async => (groups: quickGroups, builtIn: false),
  )..quickFinds.showOs('windows');

  testWidgets('Quick finds picks go in with the main button', (tester) async {
    final state = withFinds();
    await open(tester, state);
    await next(tester);
    await tester.tap(find.byKey(const ValueKey('group-pc-tools')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('group-media')), findsNothing);
    await tester.tap(find.text('Select all 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back to all groups'));
    await tester.pumpAndSettle();
    expect(find.text('2 picked'), findsOneWidget);
    expect(mainLabel(tester), 'Add 2 apps');
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(state.projects.single.name, 'alpha');
    expect(state.folders.single.name, 'PC tools');
    expect(find.textContaining('1 added to PC tools.'), findsOneWidget);
    expect(find.textContaining('acme/both: '), findsOneWidget);
    expect(state.quickFinds.report, isNull);
  });

  for (final size in const [Size(1000, 700), Size(390, 800)]) {
    testWidgets('a long group in setup scrolls to its end at $size', (
      tester,
    ) async {
      final repos = [
        for (var i = 0; i < 40; i++)
          '{"repo": "acme/r$i", "platforms": ["windows"]}',
      ];
      final many = QuickGroup.parse(
        'many',
        '{"name": "Many", "platforms": ["windows"], "repos": [${repos.join(',')}]}',
      )!;
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final state = stateWith(
        fetchQuickFinds: () async => (groups: [many], builtIn: false),
      )..quickFinds.showOs('windows');
      await open(tester, state);
      await next(tester);
      await tester.tap(find.byKey(const ValueKey('group-many')));
      await tester.pumpAndSettle();
      final last = find.byKey(const ValueKey('find-many-acme/r39'));
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(state.quickFinds.count, 1);
      expect(tester.takeException(), isNull);
    });
  }

  for (final own in [true, false]) {
    testWidgets('closing setup, own Quick finds add: $own', (tester) async {
      final gate = Completer<void>();
      final info = repoInfo([rel('v1.0.0', const Duration(days: 9))]);
      final state = withFinds(
        host: SlowHost(gate, {'alpha': info, 'both': info}),
      );
      final finds = state.quickFinds;
      await open(tester, state);
      await next(tester);
      finds.pick(quickGroups[0], finds.shown(quickGroups[0]), on: true);
      await tester.pump();
      if (own) {
        await tester.tap(find.byType(FilledButton));
      } else {
        unawaited(finds.add());
      }
      await tester.pump();
      expect(finds.busy, isTrue);
      await tester.tap(find.byTooltip('Close'));
      // One frame starts the closing, one ends it, one takes setup away.
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.byType(SetupWizard), findsNothing);
      expect(finds.stopping, own);
      gate.complete();
      await tester.pumpAndSettle();
      expect(finds.busy, isFalse);
    });
  }

  /// Signed in through the GitHub CLI as me; the token "bob" is bob.
  AppState signedIn(MockClient client) => stateWith(
    host: GitHubApi(client, token: 't', readCliToken: () async => null),
    readCliToken: () async => 't',
    checkToken: (_, token) async =>
        (login: token == 'bob' ? 'bob' : 'me', error: null),
  );

  Future<void> toProjects(WidgetTester tester, AppState state) async {
    await open(tester, state);
    await tester.tap(find.text('Connect with GitHub CLI'));
    await tester.pumpAndSettle();
    await next(tester);
  }

  bool ticked(WidgetTester tester, String key) =>
      tester.widget<CheckTile>(find.byKey(ValueKey(key))).value;

  testWidgets('the main button adds a ticked list and a pasted link at once', (
    tester,
  ) async {
    await toProjects(tester, signedIn(github()));
    await tester.tap(find.text('Games (1)'));
    await tester.enterText(find.byType(TextField), 'acme/solo');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add 1 list, 1 link'));
    await tester.pumpAndSettle();

    // Still on the step, to look over what came in.
    expect(find.text('Step 2 of 4 · Add projects'), findsOneWidget);
    expect(find.text('Added (2)'), findsOneWidget);
    expect(find.text('acme/game'), findsOneWidget);
    expect(find.text('acme/solo'), findsOneWidget);
    expect(mainLabel(tester), 'Next');
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('ticks survive Back and Next, but not another account', (
    tester,
  ) async {
    final state = signedIn(github());
    await toProjects(tester, state);
    await tester.tap(find.text('Games (1)'));
    await tester.pump();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Next'));
    await tester.pumpAndSettle();
    expect(ticked(tester, 'list-games'), isTrue);
    expect(mainLabel(tester), 'Add 1 list');

    await tester.tap(find.widgetWithText(OutlinedButton, 'Back'));
    await tester.pumpAndSettle();
    await state.accounts.connect(Host.github, 'bob');
    await tester.pumpAndSettle();
    await next(tester);
    // Bob has a Games list too, but it isn't the one that was ticked.
    expect(ticked(tester, 'list-games'), isFalse);
    expect(mainLabel(tester), 'Next');
  });

  testWidgets('Stop keeps what it held back ticked', (tester) async {
    final gate = Completer<void>();
    await toProjects(tester, signedIn(github(gate: gate)));
    await tester.tap(find.text('All my stars (2)'));
    await tester.tap(find.text('Games (1)'));
    await tester.pump();
    await tester.tap(
      find.widgetWithText(FilledButton, 'Add all stars, 1 list'),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Back'))
          .onPressed,
      isNull,
      reason: 'no account change mid-add',
    );
    await tester.tap(find.text('Stop'));
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();

    // The stars went out before Stop; the list never started.
    expect(ticked(tester, 'all-stars'), isFalse);
    expect(ticked(tester, 'list-games'), isTrue);
    expect(mainLabel(tester), 'Add 1 list');
  });

  testWidgets('a mixed paste keeps only the link that went wrong', (
    tester,
  ) async {
    await open(
      tester,
      stateWith(
        host: FakeHost({
          'solo': repoInfo([rel('v1', const Duration(days: 2))]),
        }),
        readCliToken: () async => null,
      ),
    );
    await next(tester);
    await tester.enterText(find.byType(TextField), 'nonsense\nme/solo');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Add 2 links'));
    await tester.pumpAndSettle();
    expect(find.text('Added (1)'), findsOneWidget);
    expect(find.text('Not a repository link: nonsense'), findsOneWidget);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'nonsense');
  });

  testWidgets('the Downloads step sets grouping and shortcuts', (tester) async {
    final state = make();
    await open(tester, state);
    await next(tester);
    await next(tester);
    await tester.tap(find.text('Group downloads by library folder'));
    await tester.pumpAndSettle();
    expect(state.settings.groupByFolder, isTrue);
    final shortcut = state.settings.desktopShortcut;
    await tester.tap(find.text('Desktop shortcut for portable apps'));
    await tester.pumpAndSettle();
    expect(state.settings.desktopShortcut, !shortcut);
  });

  testWidgets('the Downloads step reads the same as Settings', (tester) async {
    Map<String, String?> notes() => {
      for (final w in tester.widgetList(
        find.byWidgetPredicate((w) => w is SettingRow || w is SettingSwitch),
      ))
        if (w is SettingRow)
          w.label: w.note
        else if (w is SettingSwitch)
          w.label: w.note,
    };
    await open(tester, make());
    await next(tester);
    await next(tester);
    final setup = notes();
    expect(setup, isNotEmpty);
    await pumpApp(tester, const Size(1280, 4000), state: make());
    await tapSettingsPage(tester, SettingsPage.downloads);
    final settings = notes();
    for (final MapEntry(key: label, value: note) in setup.entries) {
      expect(settings, containsPair(label, note));
    }
  });

  testWidgets('the Checking step sets start checks and maturity', (
    tester,
  ) async {
    final state = make();
    await open(tester, state);
    for (var i = 0; i < 3; i++) {
      await next(tester);
    }
    final onStart = state.settings.checkOnStart;
    await tester.tap(find.text('Check on app start'));
    await tester.pumpAndSettle();
    expect(state.settings.checkOnStart, !onStart);

    await tester.enterText(find.byKey(const ValueKey('maturity-hours')), '48');
    // Saved once typing pauses.
    await tester.pump(const Duration(milliseconds: 600));
    expect(state.settings.maturityHours, 48);

    final pre = state.settings.includePrereleases;
    await tester.ensureVisible(find.text('Include pre-releases'));
    await tester.tap(find.text('Include pre-releases'));
    await tester.pumpAndSettle();
    expect(state.settings.includePrereleases, !pre);
  });

  group('on a phone', () {
    Future<void> openPhone(WidgetTester tester, AppState state) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.padding = const FakeViewPadding(top: 30, bottom: 48);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await openWith(tester, (context) => showSetupWizard(context, state));
    }

    testWidgets('it fills the screen, and + adds the projects', (tester) async {
      final handle = tester.ensureSemantics();
      final state = stateWith(host: FakeHost({'solo': repoInfo([])}));
      await openPhone(tester, state);
      expect(tester.getSize(find.byType(Scaffold).last), const Size(360, 740));
      expect(find.text('Connect GitHub'), findsWidgets);
      expect(find.text('Skip setup'), findsOneWidget);
      expect(find.byTooltip('Add repositories'), findsNothing);
      await next(tester);

      expect(find.bySemanticsLabel('Step 2 of 4'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Connect GitHub to import them'), findsOneWidget);
      expect(
        tester.getSize(find.widgetWithText(OutlinedButton, 'Back')),
        tester.getSize(find.widgetWithText(FilledButton, 'Next')),
      );

      await tester.tap(find.byTooltip('Add repositories'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      Navigator.of(tester.element(find.byType(TextField))).pop();
      await state.addLinks('github.com/acme/solo');
      await tester.pumpAndSettle();
      expect(find.text('Added (1)'), findsOneWidget);
      expect(find.text('solo'), findsOneWidget);
      await tester.tap(find.byTooltip('Remove solo'));
      await tester.pumpAndSettle();
      expect(find.text('Added (0)'), findsOneWidget);
      expect(tester.takeException(), isNull);
      handle.dispose();
    });

    testWidgets('connecting on the projects step brings the lists in', (
      tester,
    ) async {
      final state = signedIn(github());
      await state.accounts.disconnect(Host.github);
      await openPhone(tester, state);
      await next(tester);
      await state.accounts.connect(Host.github, 't0k');
      await tester.pumpAndSettle();
      expect(find.text('Games (1)'), findsOneWidget);
      expect(find.text('Connect GitHub to import them'), findsNothing);
    });
  });
}
