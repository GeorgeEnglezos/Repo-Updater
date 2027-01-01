import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/screens/project_detail_screen.dart';
import 'package:repo_updater/screens/quick_finds_screen.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/quick_finds.dart';

import 'fixtures.dart';
import 'pump.dart';

const _desktop = Size(1300, 900);
const _phone = Size(390, 800);

void main() {
  setUpAll(loadAppFont);

  final info = repoInfo([downloadableRelease()]);

  AppState make({
    LibraryData data = const LibraryData(),
    FakeHost? host,
    Map<Host, HostApi> others = const {},
    Future<QuickList> Function()? list,
    bool builtIn = false,
  }) {
    final github =
        host ??
        FakeHost({
          for (final n in ['alpha', 'both', 'player', 'pocket']) n: info,
        });
    final nothing = SearchHost(const {});
    final state = stateWith(
      data: data,
      hosts: () => {
        Host.github: github,
        Host.gitlab: nothing,
        Host.codeberg: nothing,
        ...others,
      },
      fetchQuickFinds:
          list ?? () async => (groups: quickGroups, builtIn: builtIn),
    );
    state.quickFinds.device = 'windows';
    return state;
  }

  Future<AppState> open(
    WidgetTester tester, {
    AppState? state,
    Size size = _desktop,
    bool only = true,
  }) async {
    final s = await pumpApp(tester, size, state: state ?? make());
    if (size == _desktop) {
      await tapNav(tester, 'Discover');
    } else {
      await tester.tap(find.text('Discover apps'));
      await settle(tester);
    }
    if (only) {
      await tester.tap(find.text('Only list apps for Windows'));
      await settle(tester);
    }
    return s;
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await settle(tester);
  }

  Finder key(String k) => find.byKey(ValueKey(k));
  bool picked(AppState s, int group, int app) {
    final g = quickGroups[group];
    return s.quickFinds.picked(g, g.finds[app]);
  }

  /// More apps than a group shows at first, and than the hourly limit.
  final many = QuickGroup.parse(
    'many',
    '{"name": "Many", "platforms": ["windows"], "repos": ['
        '${[for (var i = 0; i < 31; i++) '{"repo": "acme/r$i", "platforms": ["windows", "linux", "macos", "android"]}'].join(',')}'
        ']}',
  )!;

  Finder field() => find.descendant(
    of: find.byType(QuickFindsScreen),
    matching: find.byType(TextField),
  );

  testWidgets('apps show at once, are picked and added', (tester) async {
    final state = await open(tester);
    final page = find.byType(QuickFindsScreen);
    expect(
      find.descendant(of: page, matching: find.text('Discover')),
      findsNothing,
      reason: 'the sidebar says it',
    );
    expect(
      tester.getTopLeft(key('finds-only')).dx - tester.getTopRight(field()).dx,
      lessThan(24),
      reason: 'the search and the tick box are together at the start',
    );
    expect(find.text('Not checked for safety'), findsNothing);
    expect(find.textContaining('picked'), findsNothing);
    expect(key('find-phone-acme/pocket'), findsNothing);
    // One group at a time.
    expect(key('find-media-acme/player'), findsNothing);

    await tap(tester, key('find-pc-tools-acme/alpha'));
    expect(picked(state, 0, 0), isTrue);
    expect(find.text('1 app picked'), findsOneWidget);
    expect(find.text('Into PC tools'), findsOneWidget);
    expect(find.text('Not checked for safety'), findsOneWidget);
    await tap(tester, find.text('Media'));
    expect(key('find-pc-tools-acme/alpha'), findsNothing);
    await tap(tester, key('find-media-acme/player'));
    expect(find.text('Into PC tools, Media'), findsOneWidget);
    await tap(tester, find.text('Add 2 apps'));
    expect(find.text('2 apps are in your library'), findsOneWidget);
    expect(
      find.text('Nothing is installed yet. They are in PC tools and Media.'),
      findsOneWidget,
    );
    expect(find.text('Added'), findsNWidgets(2));
    expect(find.text('Download 2 apps'), findsOneWidget);
    await tap(tester, find.text('Done'));
    // It comes back to the group it left.
    expect(find.text('In your library'), findsOneWidget);
    await tap(tester, find.text('PC tools').last);
    expect(find.text('In your library'), findsOneWidget);
    await tap(tester, key('find-pc-tools-acme/alpha'));
    expect(state.quickFinds.count, 0);
    expect(state.folders, hasLength(2));
  });

  testWidgets('a whole group is picked from its end', (tester) async {
    final state = await open(
      tester,
      state: make(list: () async => (groups: [many], builtIn: false)),
    );
    Future<void> all(String label) async {
      await tester.scrollUntilVisible(
        find.text(label),
        200,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView).last,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tap(tester, find.text(label));
    }

    await all('Select all 31');
    expect(state.quickFinds.count, 31);
    expect(find.textContaining('about 30 new apps an hour'), findsOneWidget);
    // One fewer is back under the limit.
    await tester.ensureVisible(key('find-many-acme/r9'));
    await settle(tester);
    await tap(tester, key('find-many-acme/r9'));
    expect(find.textContaining('about 30 new apps an hour'), findsNothing);
    await all('Select all 31');
    await all('Clear all');
    expect(state.quickFinds.count, 0);
  });

  testWidgets('the button to a page waits for the mouse or the keyboard', (
    tester,
  ) async {
    await open(tester);
    double shown() => tester
        .widget<Opacity>(
          find
              .ancestor(
                of: find.byTooltip('Open alpha on GitHub'),
                matching: find.byType(Opacity),
              )
              .first,
        )
        .opacity;
    expect(shown(), 0);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(key('find-pc-tools-acme/alpha')));
    await settle(tester);
    expect(shown(), 1);
    await mouse.moveTo(
      tester.getCenter(find.byTooltip('Open alpha on GitHub')),
    );
    await settle(tester);
    expect(shown(), 1);
    await mouse.moveTo(Offset.zero);
    await settle(tester);
    expect(shown(), 0);
    Focus.of(
      tester.element(
        find.descendant(
          of: key('find-pc-tools-acme/alpha'),
          matching: find.text('alpha'),
        ),
      ),
    ).requestFocus();
    await settle(tester);
    expect(shown(), 1);
  });

  testWidgets('a running add shows its progress and can be stopped', (
    tester,
  ) async {
    final gate = Completer<void>();
    final state = await open(
      tester,
      state: make(host: SlowHost(gate, {'alpha': info, 'both': info})),
    );
    state.quickFinds.pick(
      quickGroups[0],
      state.quickFinds.shown(quickGroups[0]),
      on: true,
    );
    await settle(tester);
    await tester.tap(find.text('Add 2 apps'));
    await tester.pump();
    expect(find.text('Adding 1 of 2'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Checking'), findsOneWidget);
    expect(find.text('Waiting'), findsOneWidget);
    // Leaving does not end it.
    await tapNav(tester, 'Library');
    expect(find.byType(QuickFindsScreen), findsNothing);
    await tapNav(tester, 'Discover');
    await tester.tap(find.text('Stop'));
    await tester.pump();
    expect(find.text('Stopping...'), findsOneWidget);
    gate.complete();
    await settle(tester);
    expect(state.quickFinds.busy, isFalse);
    expect(find.text('Stopping...'), findsNothing);
  });

  for (final size in [_desktop, _phone]) {
    testWidgets('an added app opens its details and its menu at $size', (
      tester,
    ) async {
      final state = await open(tester, size: size);
      await tap(tester, key('find-pc-tools-acme/alpha'));
      await tap(tester, find.text('Add 1 app'));
      final row = key('added-${state.projects.single.id}');
      if (size == _desktop) {
        await tester.tap(row, buttons: kSecondaryButton);
      } else {
        await tester.longPress(row);
      }
      await settle(tester);
      expect(find.text('Remove'), findsOneWidget);
      expect(find.byType(ProjectDetails), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      if (size == _phone) await tap(tester, find.byType(ModalBarrier).last);
      await tap(tester, row);
      expect(find.byType(ProjectDetails), findsOneWidget);
      if (size == _desktop) {
        expect(find.text('1 app is in your library'), findsOneWidget);
      }
    });
  }

  testWidgets('problems come first and the rest is folded away', (
    tester,
  ) async {
    const gone = HostError(HostErrorKind.notFound, "can't see this repository");
    const limit = HostError(HostErrorKind.rateLimited, 'limit reached');
    await open(
      tester,
      state: make(
        host: FakeHost({'both': info}, fail: {'alpha': gone, 'player': limit}),
      ),
    );
    await tap(tester, key('find-pc-tools-acme/alpha'));
    await tap(tester, find.text('Media'));
    await tap(tester, key('find-media-acme/both'));
    await tap(tester, key('find-media-acme/player'));
    await tap(tester, find.text('Add 3 apps'));
    expect(find.text('2 of 3 are in your library'), findsOneWidget);
    expect(
      find.text('Nothing is installed yet. 1 is ready to download.'),
      findsOneWidget,
    );
    expect(find.text('Not found'), findsOneWidget);
    expect(find.text('It may be private, renamed or removed'), findsOneWidget);
    expect(find.text("GitHub's limit was reached"), findsOneWidget);
    expect(find.text('Checked later'), findsOneWidget);
    expect(find.text('Added'), findsNothing);
    expect(find.text('Download 1 app'), findsOneWidget);
    await tap(tester, find.text('Show the 1 that worked'));
    expect(find.text('Added'), findsOneWidget);
  });

  testWidgets('a search opens what matches and keeps the picks', (
    tester,
  ) async {
    final state = await open(tester);
    await tap(tester, key('find-pc-tools-acme/alpha'));
    await tester.enterText(field(), 'music');
    await settle(tester);
    expect(key('find-media-acme/player'), findsOneWidget);
    expect(key('find-pc-tools-acme/alpha'), findsNothing);
    expect(find.text('1 app picked'), findsOneWidget);
    await tester.enterText(field(), 'zzz');
    await settle(tester);
    expect(find.text('None of our picks match.'), findsOneWidget);
    expect(
      find.text('Search GitHub, GitLab and Codeberg for "zzz"'),
      findsOneWidget,
    );
    await tap(tester, find.byTooltip('Clear search').last);
    expect(picked(state, 0, 0), isTrue);
    expect(key('find-pc-tools-acme/alpha'), findsOneWidget);
  });

  final answers = <String, FutureOr<SearchResult>>{
    'a': (
      hits: [
        // Ours already, and shown there.
        hit('alpha'),
        hit('winner', owner: 'someone', stars: 34300),
        hit('mystery', files: null),
        hit('old', archived: true),
        hit('robot', files: ['robot.apk']),
        hit('library', files: []),
      ],
      error: null,
    ),
    'none': (hits: const <RepoHit>[], error: null),
    'late': (
      hits: const <RepoHit>[],
      error: HostError(
        HostErrorKind.rateLimited,
        'limit reached',
        resetAt: DateTime.now().add(const Duration(seconds: 40)),
      ),
    ),
    'down': (
      hits: const <RepoHit>[],
      error: const HostError(HostErrorKind.outage, 'host answered 500'),
    ),
  };

  Future<void> ask(WidgetTester tester, String words) async {
    await tester.enterText(field(), words);
    await settle(tester);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
  }

  for (final size in [_desktop, _phone]) {
    testWidgets('Enter searches GitHub under our picks at $size', (
      tester,
    ) async {
      final host = SearchHost(answers, {'winner': info, 'alpha': info});
      final state = await open(
        tester,
        size: size,
        state: make(host: host),
      );
      await tester.enterText(field(), 'a');
      await settle(tester);
      expect(find.text('Our picks'), findsOneWidget);
      expect(
        find.text('Search GitHub, GitLab and Codeberg for "a"'),
        findsOneWidget,
      );
      expect(host.searches, isEmpty, reason: 'only when asked');

      await ask(tester, 'a');
      expect(host.searches, ['a']);
      expect(key('ask-hosts'), findsNothing);
      expect(find.text('From GitHub'), findsOneWidget);
      expect(find.text('alpha'), findsOneWidget, reason: 'once, as our pick');
      expect(find.text('by someone'), findsOneWidget);
      final row = tester.getCenter(find.text('winner')).dy;
      expect(
        tester.getCenter(find.text('34.3k')).dy,
        closeTo(row, 4),
        reason: 'on the row of the name',
      );
      expect(find.text('by acme · archived'), findsOneWidget);
      expect(find.text('by acme · files not checked'), findsOneWidget);
      expect(key('find-found:-acme/robot'), findsNothing);
      expect(key('find-found:-acme/library'), findsNothing);
      expect(find.text('3 results'), findsOneWidget);
      await tester.ensureVisible(key('finds-only'));
      await tap(tester, key('finds-only'));
      expect(host.searches, ['a'], reason: 'the answer is already here');
      expect(find.text('5 results'), findsOneWidget);
      await tester.drag(
        find.byType(CustomScrollView).last,
        const Offset(0, -400),
      );
      await settle(tester);
      expect(find.text('No app found'), findsOneWidget);
      expect(
        tester.getTopLeft(key('find-found:-acme/library')).dy,
        greaterThanOrEqualTo(
          tester.getTopLeft(key('find-found:-acme/robot')).dy,
        ),
        reason: 'what has nothing to install comes last',
      );
      await tester.ensureVisible(key('find-found:-acme/robot'));
      await tap(tester, key('find-found:-acme/robot'));
      expect(state.quickFinds.count, 1, reason: 'an older one may do');
      await tap(tester, key('find-found:-acme/robot'));
      await tester.ensureVisible(key('find-found:-someone/winner'));
      await tap(tester, key('find-found:-someone/winner'));
      expect(find.text('Into your library'), findsOneWidget);

      // Other words ask again, and the pick stays.
      await tester.enterText(field(), 'al');
      await settle(tester);
      expect(find.text('From GitHub'), findsNothing);
      expect(key('ask-hosts'), findsOneWidget);
      await tap(tester, find.text('Add 1 app'));
      expect(find.text('1 app is in your library'), findsOneWidget);
      expect(find.text('Nothing is installed yet.'), findsOneWidget);
      expect(state.folders, isEmpty);
    });
  }

  testWidgets('a GitHub search that finds nothing says why', (tester) async {
    final host = SearchHost(answers);
    await open(tester, state: make(host: host));
    await ask(tester, 'none');
    expect(find.text('GitHub found nothing for "none".'), findsOneWidget);
    expect(find.text('Add by link'), findsOneWidget);
    await ask(tester, 'late');
    expect(find.text('GitHub needs a short break'), findsOneWidget);
    expect(find.textContaining('Without a sign-in'), findsOneWidget);
    expect(find.text('Connect GitHub'), findsOneWidget);
    await tap(tester, find.text('Try again'));
    expect(host.searches, ['none', 'late', 'late']);
    await ask(tester, 'down');
    expect(find.text('The search did not work'), findsOneWidget);
    expect(find.text('Connect GitHub'), findsNothing);
    expect(
      FocusManager.instance.primaryFocus!.debugLabel,
      'Discover search',
      reason: 'Enter leaves the field ready for other words',
    );
  });

  testWidgets('the first host with results shows them, a retry stays put', (
    tester,
  ) async {
    const down = HostError(HostErrorKind.outage, 'host answered 500');
    final answers = [Completer<SearchResult>(), Completer<SearchResult>()];
    final berg = _InTurn(answers);
    await open(
      tester,
      size: _phone,
      state: make(
        host: SearchHost({
          'r': (hits: [for (var i = 0; i < 20; i++) hit('hit$i')], error: null),
        }),
        others: {Host.codeberg: berg},
        list: () async => (groups: [many], builtIn: false),
      ),
    );
    Future<void> frames() async {
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    await tester.enterText(field(), 'r');
    await settle(tester);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await frames();
    expect(find.text('hit0').hitTestable(), findsOneWidget);
    answers[0].complete((hits: const <RepoHit>[], error: down));
    await frames();
    expect(find.text('hit0').hitTestable(), findsOneWidget);

    final page = tester.state<ScrollableState>(
      find
          .ancestor(of: find.text('hit0'), matching: find.byType(Scrollable))
          .first,
    );
    page.position.jumpTo(page.position.maxScrollExtent);
    await frames();
    page.position.jumpTo(page.position.maxScrollExtent);
    await frames();
    await tester.tap(find.text('Try Codeberg again'));
    await frames();
    page.position.jumpTo(0);
    answers[1].complete((hits: const <RepoHit>[], error: null));
    await frames();
    expect(page.position.pixels, 0);
  });

  testWidgets('each host has its own results', (tester) async {
    const busy = HostError(HostErrorKind.rateLimited, 'limit reached');
    final berg = SearchHost({'a': (hits: const <RepoHit>[], error: busy)});
    final state = await open(
      tester,
      state: make(
        host: SearchHost(answers),
        others: {
          Host.gitlab: SearchHost(
            {
              'a': (
                hits: [
                  hit('lab', owner: 'group/sub', host: Host.gitlab),
                  hit('labphone', files: ['a.apk'], host: Host.gitlab),
                ],
                error: null,
              ),
            },
            {'lab': info},
          ),
          Host.codeberg: berg,
        },
      ),
    );
    await ask(tester, 'a');
    expect(find.text('From GitLab'), findsOneWidget);
    expect(find.text('by group/sub'), findsOneWidget);
    expect(find.byTooltip('Open lab on GitLab'), findsOneWidget);
    expect(find.text('labphone'), findsNothing);
    expect(find.text('Connect GitHub'), findsNothing);
    final again = find.text('Try Codeberg again');
    await tester.ensureVisible(again);
    expect(
      find.text('Codeberg is too busy for searches right now.'),
      findsOneWidget,
    );
    await tap(tester, again);
    expect(berg.searches, ['a', 'a']);
    final lab = key('find-found:-https://gitlab.com/group/sub/lab');
    await tester.ensureVisible(lab);
    expect(
      find.descendant(of: lab, matching: find.byType(Image)),
      findsNothing,
      reason: 'the logo of that name may be of another project',
    );
    await tap(tester, lab);
    await tap(tester, find.text('Add 1 app'));
    expect(state.projects.single.host, Host.gitlab);
  });

  testWidgets('one of ours that GitHub finds too is one pick', (tester) async {
    final state = await open(
      tester,
      state: make(
        host: SearchHost({
          'other words': (hits: [hit('alpha')], error: null),
          'unread': (hits: [hit('x', files: null)], error: null),
        }),
      ),
    );
    await tap(tester, key('find-pc-tools-acme/alpha'));
    await ask(tester, 'other words');
    expect(find.text('From GitHub'), findsOneWidget);
    await tap(tester, key('find-pc-tools-acme/alpha'));
    expect(state.quickFinds.count, 0);
    await tap(tester, key('find-pc-tools-acme/alpha'));
    expect(find.text('Into PC tools'), findsOneWidget);
    expect(find.textContaining('hourly limit'), findsNothing);
    await ask(tester, 'unread');
    expect(find.textContaining('hourly limit'), findsOneWidget);
  });

  testWidgets('results come into view below a page of our own', (tester) async {
    final slow = Completer<SearchResult>();
    await open(
      tester,
      size: _phone,
      state: make(
        host: SearchHost({'r': slow.future}),
        list: () async => (groups: [many], builtIn: false),
      ),
    );
    await tester.enterText(field(), 'r');
    await settle(tester);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    // The scroll starts a frame after the search does.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Searching...').hitTestable(), findsOneWidget);
    slow.complete((
      hits: [for (var i = 0; i < 20; i++) hit('hit$i')],
      error: null,
    ));
    await settle(tester);
    await settle(tester);
    expect(find.text('From GitHub').hitTestable(), findsOneWidget);
    expect(find.text('hit0').hitTestable(), findsOneWidget);
    expect(find.textContaining('Anyone can publish'), findsOneWidget);
    // Other words start at the top again.
    await tester.enterText(field(), 'acme');
    await settle(tester);
    expect(find.text('Our picks').hitTestable(), findsOneWidget);
  });

  testWidgets('the title keeps to one line on a phone', (tester) async {
    await open(tester, size: const Size(360, 730));
    final title = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byType(QuickFindsScreen),
        matching: find.text('Discover'),
      ),
    );
    expect(title.size.height, lessThan(title.text.style!.fontSize! * 2));
  });

  testWidgets('Ctrl+F goes to its own search field', (tester) async {
    await open(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester);
    expect(find.byType(QuickFindsScreen), findsOneWidget);
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Discover search');
  });

  for (final size in [_desktop, _phone]) {
    testWidgets('every device shows until the box is ticked at $size', (
      tester,
    ) async {
      final state = await open(tester, size: size, only: false);
      expect(key('find-pc-tools-acme/alpha'), findsOneWidget);
      expect(key('find-pc-tools-acme/penguin'), findsOneWidget);
      await tester.ensureVisible(find.text('Phone apps'));
      await tap(tester, find.text('Phone apps'));
      expect(key('find-phone-acme/pocket'), findsOneWidget);

      await tap(tester, find.text('Only list apps for Windows'));
      expect(find.text('Phone apps'), findsNothing);
      expect(key('find-pc-tools-acme/alpha'), findsOneWidget);
      expect(key('find-pc-tools-acme/penguin'), findsNothing);
      await tap(tester, find.byType(Checkbox));
      expect(find.text('Phone apps'), findsOneWidget);

      // Setup lists this device's.
      if (size == _desktop) {
        await tapNav(tester, 'Library');
      } else {
        await tap(tester, find.byTooltip('Back'));
      }
      expect(state.quickFinds.os, 'windows');
    });
  }

  testWidgets("this device's groups come first", (tester) async {
    final state = make()..quickFinds.device = 'android';
    await open(tester, state: state, only: false);
    final tabs = tester.widgetList<Tab>(find.byType(Tab)).map((t) => t.text);
    expect(tabs, ['Phone apps', 'PC tools', 'Media']);
    expect(key('find-phone-acme/pocket'), findsOneWidget);
    expect(find.text('Only list apps for Android'), findsOneWidget);
  });

  testWidgets('a host with nothing for this device says so', (tester) async {
    await open(
      tester,
      state: make(
        host: SearchHost({
          'x': (
            hits: [
              hit('robot', files: ['a.apk']),
            ],
            error: null,
          ),
        }),
      ),
    );
    await ask(tester, 'x');
    expect(find.text('GitHub found no Windows app for "x".'), findsOneWidget);
    expect(find.text('robot'), findsNothing);
  });

  testWidgets('a right click offers the project page', (tester) async {
    await open(tester);
    await tester.tap(
      key('find-pc-tools-acme/alpha'),
      buttons: kSecondaryButton,
    );
    await settle(tester);
    expect(find.text('Open on GitHub'), findsOneWidget);
    // Closing it on the tile does not pick the tile.
    await tester.tapAt(
      tester.getTopLeft(key('find-pc-tools-acme/alpha')) + const Offset(20, 20),
    );
    await settle(tester);
    expect(find.text('Open on GitHub'), findsNothing);
    expect(find.textContaining('picked'), findsNothing);
  });

  testWidgets('the copy in the app says so until the next visit', (
    tester,
  ) async {
    var tries = 0;
    await open(
      tester,
      state: make(
        list: () async => (groups: quickGroups, builtIn: tries++ == 0),
      ),
    );
    expect(find.textContaining('could not be loaded'), findsOneWidget);
    await tapNav(tester, 'Library');
    await tapNav(tester, 'Discover');
    expect(find.textContaining('could not be loaded'), findsNothing);
  });

  for (final size in [_desktop, _phone]) {
    testWidgets('a button opens the page at its source at $size', (
      tester,
    ) async {
      final group = QuickGroup.parse(
        'mixed',
        '{"name": "Mixed", "platforms": ["windows"], "repos": ['
            '{"repo": "https://codeberg.org/acme/berg", '
            '"platforms": ["windows", "android"]}, '
            '{"repo": "https://git.acme.dev/acme/own", '
            '"platforms": ["windows"]}]}',
      )!;
      final opened = <Object?>[];
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'launch') opened.add((call.arguments as Map)['url']);
        return true;
      });
      final state = await open(
        tester,
        size: size,
        state: make(list: () async => (groups: [group], builtIn: false)),
      );
      if (size == _desktop) {
        // A finger where the hidden button is picks the app.
        await tester.tap(
          find.byTooltip('Open berg on Codeberg'),
          warnIfMissed: false,
        );
        await settle(tester);
        expect(opened, isEmpty);
        expect(state.quickFinds.count, 1);
        state.quickFinds.clear();
      }
      Future<void> tap(WidgetTester tester, Finder what) async {
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: tester.getCenter(what));
        await settle(tester);
        await mouse.down(tester.getCenter(what));
        await mouse.up();
        await settle(tester);
        await mouse.removePointer();
      }

      await tap(tester, find.byTooltip('Open berg on Codeberg'));
      await tap(tester, find.byTooltip('Open own on git.acme.dev'));
      expect(opened, [
        'https://codeberg.org/acme/berg',
        'https://git.acme.dev/acme/own',
      ]);
      expect(state.quickFinds.count, 0);
      expect(
        find.descendant(
          of: key('find-mixed-https://codeberg.org/acme/berg'),
          matching: key('os-android'),
        ),
        findsOneWidget,
      );
    });
  }

  testWidgets('a tile reads as one button and says when it is picked', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await open(tester);
    await tap(tester, key('find-pc-tools-acme/alpha'));
    final data = tester
        .getSemantics(
          find.descendant(
            of: key('find-pc-tools-acme/alpha'),
            matching: find.byType(MergeSemantics),
          ),
        )
        .getSemanticsData();
    expect(data.label, contains('alpha'));
    expect(data.label, contains('Finds files'));
    expect(data.label, contains('For Windows'));
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.flagsCollection.isSelected, Tristate.isTrue);
    handle.dispose();
  });

  testWidgets('a search starts at its top and ends where it began', (
    tester,
  ) async {
    await open(
      tester,
      state: make(list: () async => (groups: [many], builtIn: false)),
    );
    tester.view.physicalSize = const Size(1300, 560);
    await settle(tester);
    await tester.drag(
      find.byType(CustomScrollView).last,
      const Offset(0, -500),
    );
    await settle(tester);
    await tester.enterText(field(), 'r');
    await settle(tester);
    expect(key('find-many-acme/r0').hitTestable(), findsOneWidget);
    await tester.enterText(field(), '');
    await settle(tester);
    expect(key('find-many-acme/r0').hitTestable(), findsNothing);
  });

  testWidgets('a pick made while an add runs is kept', (tester) async {
    final gate = Completer<void>();
    final state = await open(
      tester,
      state: make(host: SlowHost(gate, {'alpha': info})),
    );
    final finds = state.quickFinds;
    finds.pick(quickGroups[0], [quickGroups[0].finds[0]], on: true);
    final run = finds.add();
    finds.pick(quickGroups[1], [quickGroups[1].finds[1]], on: true);
    gate.complete();
    await run;
    expect(picked(state, 1, 1), isTrue);
    expect(finds.landed, 1);
    await settle(tester);
  });

  testWidgets('small windows, a keyboard and large text fit', (tester) async {
    final state = await open(
      tester,
      state: make(list: () async => (groups: [many], builtIn: true)),
    );
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final picks in [0, 2, 31]) {
      state.quickFinds.clear();
      state.quickFinds.pick(many, many.finds.take(picks), on: true);
      for (final (size, text) in const [
        (Size(600, 700), 1.0),
        (Size(640, 360), 1.0),
        (Size(700, 700), 1.5),
        (Size(700, 700), 2.0),
        (Size(1000, 700), 2.0),
        (Size(360, 360), 1.0),
        (Size(320, 640), 1.0),
        (Size(320, 640), 1.5),
        (Size(320, 640), 2.0),
      ]) {
        tester.platformDispatcher.textScaleFactorTestValue = text;
        tester.view.physicalSize = size;
        await settle(tester);
        final why = '$size at $text with $picks picks';
        expect(tester.takeException(), isNull, reason: why);
        expect(
          tester.getSize(find.text('Discover').last).width,
          greaterThan(60),
          reason: why,
        );
        if (find.text('r0').evaluate().isNotEmpty) {
          final name = tester.renderObject<RenderParagraph>(find.text('r0'));
          expect(name.didExceedMaxLines, isFalse, reason: why);
        }
      }
    }
  });

  testWidgets('GitHub results fit small windows and large text', (
    tester,
  ) async {
    await open(tester, state: make(host: SearchHost(answers)));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final words in ['a', 'late', 'other']) {
      await ask(tester, words == 'other' ? 'none' : words);
      if (words == 'other') {
        await tester.enterText(field(), 'some rather long words to look for');
      }
      for (final (size, text) in const [
        (Size(1300, 900), 1.0),
        (Size(800, 700), 1.5),
        (Size(640, 360), 1.0),
        (Size(320, 1600), 1.0),
        (Size(320, 1600), 2.0),
      ]) {
        tester.platformDispatcher.textScaleFactorTestValue = text;
        tester.view.physicalSize = size;
        await settle(tester);
        expect(tester.takeException(), isNull, reason: '$words $size $text');
      }
      tester.platformDispatcher.textScaleFactorTestValue = 1;
      tester.view.physicalSize = _desktop;
      await settle(tester);
    }
  });

  testWidgets('the search keeps its focus when a keyboard takes the room', (
    tester,
  ) async {
    await open(tester, size: _phone);
    await tap(tester, field());
    tester.view.physicalSize = const Size(390, 420);
    await settle(tester);
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Discover search');
    await tester.enterText(field(), 'music');
    await settle(tester);
    expect(key('find-media-acme/player'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'Discover search');
  });

  testWidgets('tabs on a short page keep the focus and the place', (
    tester,
  ) async {
    final state = await open(tester, size: const Size(700, 400));
    state.quickFinds.showOs(null);
    await settle(tester);
    final tab = find.widgetWithText(Tab, 'Media');
    Focus.of(tester.element(tab)).requestFocus();
    await settle(tester);
    final focused = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(key('find-media-acme/player'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, focused);

    tester.view.physicalSize = const Size(320, 400);
    await settle(tester);
    await tester.drag(find.byType(TabBar), const Offset(-80, 0));
    await settle(tester);
    await tap(tester, find.text('Phone apps'));
    await tap(tester, find.widgetWithText(Tab, 'Media'));
    final page = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(CustomScrollView).last,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(page.position.pixels, 0);
  });

  testWidgets('Add offers it and closes for it', (tester) async {
    await pumpApp(
      tester,
      _desktop,
      state: make(data: LibraryData(projects: [fixtureProject('solo')])),
    );
    await tap(tester, find.byTooltip('Add repositories'));
    await tap(tester, find.text('Browse'));
    expect(find.byType(QuickFindsScreen), findsOneWidget);
    expect(find.text('Paste links, one per line'), findsNothing);
  });

  testWidgets('a phone has a way back in place of the bottom bar', (
    tester,
  ) async {
    await open(
      tester,
      size: _phone,
      state: make(list: () async => (groups: [many], builtIn: false)),
    );
    expect(find.byType(NavigationBar), findsNothing);
    await tap(tester, find.byTooltip('Back'));
    expect(find.byType(QuickFindsScreen), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);

    await tap(tester, find.text('Discover apps'));
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(QuickFindsScreen), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
  });

  testWidgets('it survives every window size and large text', (tester) async {
    await open(tester);
    await tap(tester, key('find-pc-tools-acme/alpha'));
    await tap(tester, key('find-pc-tools-acme/both'));
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final size in const [_phone, Size(800, 900), _desktop, _phone]) {
      tester.view.physicalSize = size;
      await settle(tester);
      expect(find.byType(QuickFindsScreen), findsOneWidget, reason: '$size');
      expect(find.text('2 apps picked'), findsOneWidget, reason: '$size');
      expect(tester.takeException(), isNull, reason: '$size');
    }
  });
}

/// Gives [answers] one search after another.
class _InTurn extends SearchHost {
  _InTurn(this.answers) : super(const {});

  final List<Completer<SearchResult>> answers;

  @override
  Future<SearchResult> search(String words) {
    searches.add(words);
    return answers[searches.length - 1].future;
  }
}
