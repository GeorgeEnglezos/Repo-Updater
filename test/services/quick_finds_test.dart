import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/app_state.dart';
import 'package:repo_updater/services/downloads.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/library_store.dart';
import 'package:repo_updater/services/quick_finds.dart';

import '../fixtures.dart';

/// The copy that came with the app: file name to text.
class _Shipped extends CachingAssetBundle {
  _Shipped(this.files);

  final Map<String, String> files;

  @override
  Future<ByteData> load(String key) async {
    final text = files[key.split('/').last];
    if (text == null) throw StateError('no $key');
    return ByteData.sublistView(utf8.encode(text));
  }
}

String _group(String name, {String repo = 'acme/one'}) => jsonEncode({
  'name': name,
  'platforms': ['windows'],
  'repos': [
    {
      'repo': repo,
      'platforms': ['windows'],
    },
  ],
});

String _index(List<Object> files) => jsonEncode({'groups': files});

void main() {
  group('the lists in this repository', () {
    String read(String file) => File('quick-finds/$file').readAsStringSync();
    final ids = parseQuickIndex(read('index.json'));

    test('are all in the index, and the index names no other', () {
      final files = [
        for (final f in Directory('quick-finds').listSync().whereType<File>())
          f.uri.pathSegments.last,
      ];
      expect([
        ...ids.map((id) => '$id.json'),
        'index.json',
      ], unorderedEquals(files));
    });

    test('every logo belongs to a project in them', () {
      final wanted = {
        for (final id in ids)
          for (final f in QuickGroup.parse(id, read('$id.json'))!.finds) f.logo,
      };
      for (final f in Directory('quick-finds/logos').listSync()) {
        expect(wanted, contains(f.path.replaceAll(r'\', '/')));
      }
    });

    for (final id in ids) {
      test('$id loses nothing when the app reads it', () {
        final json = jsonDecode(read('$id.json')) as Map;
        final group = QuickGroup.parse(id, read('$id.json'))!;
        final repos = (json['repos'] as List).cast<Map<Object?, Object?>>();
        // A bad link, a repeat or an unknown platform would go missing.
        expect(
          [for (final f in group.finds) f.link],
          [for (final r in repos) r['repo']],
        );
        expect(group.platforms, unorderedEquals(json['platforms'] as List));
        for (final (i, f) in group.finds.indexed) {
          expect(f.platforms, unorderedEquals(repos[i]['platforms']! as List));
          expect(
            f.platforms.any(group.platforms.contains),
            isTrue,
            reason: '${f.link} never shows in $id',
          );
        }
      });
    }
  });

  group('reading a file', () {
    test('shows what the project says, or our words when that is long', () {
      final long = 'word ' * 13;
      final finds = QuickGroup.parse(
        'x',
        jsonEncode({
          'name': 'Tools',
          'platforms': ['windows'],
          'repos': [
            for (final (name, about, description) in [
              ('short', 'ours', ':art:  Their\nwords '),
              ('long', 'ours', long),
              ('only', '', long),
              ('none', 'ours', ''),
            ])
              {
                'repo': 'acme/$name',
                'about': about,
                'description': description,
                'stars': 1200,
                'platforms': ['windows'],
              },
          ],
        }),
      )!.finds;
      expect(
        [for (final f in finds) f.about],
        ['Their words', 'ours', long.trim(), 'ours'],
      );
      expect(finds[1].description, long.trim());
      expect(finds.first.stars, 1200);
    });

    test('skips what it does not know and keeps the rest', () {
      final group = QuickGroup.parse(
        'x',
        jsonEncode({
          'name': ' Tools ',
          'platforms': ['windows', 'toaster'],
          'colour': 'red',
          'repos': [
            {
              'repo': 'acme/good',
              'platforms': ['windows', 'toaster'],
              'new': 1,
            },
            {
              'repo': 'ACME/Good',
              'platforms': ['windows'],
            },
            {
              'repo': 'https://codeberg.org/acme/berg',
              'name': 'Berg',
              'platforms': ['linux'],
            },
            {'repo': 'acme/nowhere', 'platforms': <String>[]},
            {
              'repo': 'acme/a acme/b',
              'platforms': ['windows'],
            },
            {
              'repo': 'not a link',
              'platforms': ['windows'],
            },
            {'repo': 5},
            'text',
          ],
        }),
      )!;
      expect(group.name, 'Tools');
      expect(group.platforms, ['windows']);
      expect([for (final f in group.finds) f.name], ['good', 'Berg']);
      expect(group.finds.first.url, 'https://github.com/acme/good');
      expect(group.finds.last.url, 'https://codeberg.org/acme/berg');
      expect(group.finds.last.ref.host, Host.codeberg);
    });

    test('that is no group gives none', () {
      for (final text in [null, '', '[]', '{}', '{"name": "A"}', '<html>']) {
        expect(QuickGroup.parse('x', text), isNull, reason: '$text');
      }
    });

    test('the index takes plain file names only', () {
      expect(
        parseQuickIndex(
          _index(['a-1.json', 'a-1.json', '../b.json', 'c.txt', 7, 'D.json']),
        ),
        ['a-1'],
      );
      expect(parseQuickIndex('404: Not Found'), isEmpty);
      expect(parseQuickIndex(null), isEmpty);
    });
  });

  group('loading', () {
    final shipped = _Shipped({
      'index.json': _index(['a.json', 'b.json']),
      'a.json': _group('Old A'),
      'b.json': _group('Old B'),
    });
    MockClient online(Map<String, String> files) => MockClient((req) async {
      expect(req.headers.keys, isNot(contains('authorization')));
      final text = files[req.url.pathSegments.last];
      return text == null
          ? http.Response('404: Not Found', 404)
          : http.Response.bytes(utf8.encode(text), 200);
    });
    List<String> names(QuickList l) => [for (final g in l.groups) g.name];

    test('prefers what is online, in the order of its index', () async {
      final got = await loadQuickFinds(
        online({
          'index.json': _index(['c.json', 'a.json']),
          'a.json': _group('New A'),
          'c.json': _group('Pokémon'),
        }),
        shipped,
      );
      expect(names(got), ['Pokémon', 'New A']);
      expect(got.builtIn, false);
    });

    test('fills one unread group from the app', () async {
      final got = await loadQuickFinds(
        online({
          'index.json': _index(['a.json', 'b.json', 'gone.json']),
          'a.json': _group('New A'),
        }),
        shipped,
      );
      expect(names(got), ['New A', 'Old B']);
      expect(got.builtIn, false);
    });

    test('offline, or before the lists are online, uses the app\'s', () async {
      for (final client in [
        online({}),
        online({
          'index.json': _index(['a.json']),
        }),
        MockClient((_) async => throw http.ClientException('offline')),
      ]) {
        final got = await loadQuickFinds(client, shipped);
        expect(names(got), ['Old A', 'Old B']);
        expect(got.builtIn, true);
      }
    });

    test('does not wait on a server that never answers', () async {
      final got = await loadQuickFinds(
        MockClient((_) => Completer<http.Response>().future),
        shipped,
        wait: const Duration(milliseconds: 10),
      );
      expect(got.builtIn, isTrue);
    });
  });

  group('adding', () {
    final info = repoInfo([rel('v1.0.0', const Duration(days: 9))]);
    const limit = HostError(HostErrorKind.rateLimited, 'limit reached');

    FakeHost host({Map<String, HostError> fail = const {}}) => FakeHost({
      for (final n in ['alpha', 'both', 'penguin', 'player', 'pocket']) n: info,
    }, fail: fail);

    Future<AppState> make({
      FakeHost? on,
      LibraryData data = const LibraryData(),
      QuickList Function()? list,
    }) async {
      final state = stateWith(
        data: data,
        host: on ?? host(),
        fetchQuickFinds: () async =>
            list?.call() ?? (groups: quickGroups, builtIn: false),
      );
      await state.quickFinds.load();
      state.quickFinds.showOs('windows');
      return state;
    }

    void pickAll(QuickFinds f, [int groups = 2]) {
      for (final g in quickGroups.take(groups)) {
        f.pick(g, f.shown(g), on: true);
      }
    }

    Set<String> inFolder(AppState s, String name) => {
      for (final p in s.inFolder(
        s.folders.singleWhere((f) => f.name == name).id,
      ))
        p.name,
    };

    test(
      'puts each pick in its group\'s folder, one in two into both',
      () async {
        final asked = host();
        final state = await make(on: asked);
        final f = state.quickFinds;
        pickAll(f);
        expect(f.count, 3);
        expect(f.pickedGroups, ['PC tools', 'Media']);
        await f.add();
        expect(inFolder(state, 'PC tools'), {'alpha', 'both'});
        expect(inFolder(state, 'Media'), {'both', 'player'});
        expect(asked.asked, unorderedEquals(['alpha', 'both', 'player']));
        expect(f.progress, (3, 3));
        expect(f.count, 0);
        expect(f.summary, '3 added to PC tools and Media.');
        expect(f.batch.map(f.outcomeOf), everyElement(FindOutcome.added));
      },
    );

    test('uses a folder that has the name', () async {
      final state = await make(
        data: const LibraryData(
          folders: [
            Folder(id: 'x', name: 'pc TOOLS', source: FolderSource.local),
          ],
        ),
      );
      pickAll(state.quickFinds, 1);
      await state.quickFinds.add();
      expect(state.folders.single.id, 'x');
      expect(state.inFolder('x'), hasLength(2));
    });

    test('keeps no folder that nothing went into', () async {
      const gone = HostError(HostErrorKind.notFound, "can't see this");
      final state = await make(on: host(fail: {'alpha': gone, 'both': gone}));
      final f = state.quickFinds;
      pickAll(f, 1);
      await f.add();
      expect(state.folders, isEmpty);
      expect(state.projects, isEmpty);
      expect(f.batch.map(f.outcomeOf), everyElement(FindOutcome.failed));
      expect(f.summary, 'Nothing was added. 2 could not be added.');
      expect(f.downloadable, isEmpty);
    });

    test('past the limit still adds, and stops asking', () async {
      final asked = host(
        fail: {'alpha': limit, 'both': limit, 'player': limit},
      );
      final state = await make(on: asked);
      final f = state.quickFinds;
      pickAll(f);
      await f.add();
      expect(state.projects, hasLength(3));
      expect(f.batch.map(f.outcomeOf), everyElement(FindOutcome.later));
      expect(f.downloadable, isEmpty);
      expect(f.noteOf(f.batch.first), "GitHub's limit was reached");
    });

    test('one refusal is enough, across groups too', () async {
      final names = [for (var i = 0; i < 20; i++) 'r$i'];
      QuickGroup of(String id, Iterable<String> repos) => QuickGroup.parse(
        id,
        jsonEncode({
          'name': id,
          'platforms': ['windows'],
          'repos': [
            for (final n in repos)
              {
                'repo': 'acme/$n',
                'platforms': ['windows'],
              },
          ],
        }),
      )!;
      final groups = [of('One', names.take(10)), of('Two', names.skip(10))];
      final asked = FakeHost({}, fail: {for (final n in names) n: limit});
      final state = await make(
        on: asked,
        list: () => (groups: groups, builtIn: false),
      );
      final f = state.quickFinds;
      for (final g in groups) {
        f.pick(g, g.finds, on: true);
      }
      await f.add();
      expect(state.projects, hasLength(20));
      expect(asked.asked.length, lessThanOrEqualTo(4));
    });

    test('two groups of one name share its folder', () async {
      final twins = [
        for (final n in ['alpha', 'player'])
          QuickGroup.parse(n, _group('Tools', repo: 'acme/$n'))!,
      ];
      final state = await make(list: () => (groups: twins, builtIn: false));
      final f = state.quickFinds;
      for (final g in twins) {
        f.pick(g, g.finds, on: true);
      }
      await f.add();
      expect(inFolder(state, 'Tools'), {'alpha', 'player'});
      expect(f.summary, '2 added to Tools.');
    });

    test(
      'a Stop still puts an app that is in into its second folder',
      () async {
        final state = await make();
        await state.addToFolders({
          'A': ['acme/both'],
          'B': ['acme/both', 'acme/player'],
        }, stop: () => state.byId('github:acme/both') != null);
        expect(inFolder(state, 'A'), {'both'});
        expect(inFolder(state, 'B'), {'both'});
      },
    );

    test('the report names only folders that got something', () async {
      const gone = HostError(HostErrorKind.notFound, "can't see this");
      final state = await make(on: host(fail: {'player': gone, 'both': gone}));
      final f = state.quickFinds;
      pickAll(f);
      await f.add();
      expect(f.summary, '1 added to PC tools. 2 could not be added.');
    });

    test('a Stop keeps the rest picked', () async {
      final gate = Completer<void>();
      final state = await make(on: SlowHost(gate, host().byName));
      final f = state.quickFinds;
      pickAll(f);
      final run = f.add();
      f.stop();
      gate.complete();
      await run;
      expect((f.busy, f.stopping), (false, true));
      expect(state.projects.length + f.count, 3);
      expect(f.count, greaterThan(0));
      expect(f.picked(quickGroups[1], quickGroups[1].finds.last), isTrue);
    });

    test('Download fetches what is ready and puts the result away', () async {
      final dir = Directory.systemTemp.createTempSync('quick_finds');
      addTearDown(() => deleteWhenFree(dir));
      final ready = repoInfo([downloadableRelease()]);
      final fetched = <String>[];
      final state = stateWith(
        host: FakeHost({
          'alpha': ready,
          'player': ready,
          // Nothing here runs on a PC.
          'both': repoInfo([
            rel('v1', const Duration(days: 9), ['app.apk']),
          ]),
        }),
        defaultDownloadRoot: dir.path,
        downloads: DownloadService(
          newClient: () => MockClient((req) async {
            fetched.add(req.url.path);
            return http.Response('data', 200);
          }),
        ),
        fetchQuickFinds: () async => (groups: quickGroups, builtIn: false),
      );
      final f = state.quickFinds;
      await f.load();
      f.showOs('windows');
      pickAll(f);
      await f.add();
      expect(f.downloadable.map((p) => p.name), ['alpha', 'player']);
      f.download();
      expect(f.report, isNull);
      await until(
        () => [
          'alpha',
          'player',
        ].every((n) => state.byId('github:acme/$n')!.downloadedTag == 'v1.0.0'),
      );
      expect(fetched, hasLength(2));
    });

    test('one that is in the library can\'t be picked', () async {
      final state = await make(
        data: LibraryData(projects: [fixtureProject('alpha')]),
      );
      pickAll(state.quickFinds, 1);
      expect(state.quickFinds.count, 1);
    });

    test('a list read again drops picks it no longer has', () async {
      var groups = quickGroups;
      var builtIn = false;
      final state = await make(list: () => (groups: groups, builtIn: builtIn));
      final f = state.quickFinds;
      pickAll(f);
      builtIn = true;
      groups = [];
      await f.load();
      expect(
        f.count,
        3,
        reason: 'the app\'s copy does not replace a fresh one',
      );
      builtIn = false;
      groups = [quickGroups[1]];
      await f.load();
      expect(f.count, 2);
      expect(f.pickedGroups, ['Media']);
    });

    test('platforms and words narrow what shows', () async {
      final f = (await make()).quickFinds;
      List<String> names(int g, [String q = '']) => [
        for (final x in f.shown(quickGroups[g], q)) x.name,
      ];
      expect(names(0), ['alpha', 'Both Ways']);
      expect(names(2), isEmpty);
      expect(names(0, 'FILES alpha'), ['alpha']);
      expect(names(0, 'files both'), isEmpty);
      f.showOs('linux');
      expect(names(0), ['Both Ways', 'penguin']);
      expect(names(1), isEmpty);
      f.showOs(null);
      expect(names(0), hasLength(3));
      expect(names(2), hasLength(1));
    });
  });

  group('a search', () {
    final info = repoInfo([downloadableRelease()]);
    SearchResult found(List<RepoHit> hits) => (hits: hits, error: null);

    Future<(QuickFinds, AppState, SearchHost)> make(
      Map<String, FutureOr<SearchResult>> answers,
    ) async {
      final host = SearchHost(answers, {
        for (final n in ['alpha', 'one', 'two']) n: info,
      });
      final state = stateWith(
        host: host,
        fetchQuickFinds: () async => (groups: quickGroups, builtIn: false),
      );
      await state.quickFinds.load();
      state.quickFinds.showOs('windows');
      return (state.quickFinds, state, host);
    }

    test('says what each result has files for', () async {
      final (f, _, _) = await make({
        'x': found([
          hit('win'),
          hit('phone', files: ['a.apk', 'sources.zip']),
          hit('zip', files: ['player_V2_x64.zip']),
          hit('none', files: []),
          hit('unknown', files: null),
        ]),
      });
      await f.search('x');
      expect(
        [
          for (final h in f.hitsOn(Host.github))
            (h.name, h.fits('windows'), h.fits(null)),
        ],
        [
          ('win', true, true),
          ('phone', false, true),
          ('zip', true, true),
          ('none', false, false),
          ('unknown', true, true),
        ],
      );
    });

    test('keeps the picks through another search, a reload and leaving, '
        'and adds them without a folder', () async {
      final (f, state, _) = await make({
        'x': found([hit('one'), hit('two')]),
        'y': found([hit('three')]),
      });
      await f.search('x');
      f.pick(f.found, [f.hitsOn(Host.github).first], on: true);
      await f.search('y');
      expect(f.hitsOn(Host.github).single.name, 'three');
      await f.load();
      f.leave();
      expect(f.asked, isNull);
      expect(f.hitsOn(Host.github), isEmpty);
      expect([for (final p in f.picks) p.name], ['one']);
      expect(f.pickedGroups, ['your library']);

      f.pick(quickGroups[0], [quickGroups[0].finds[0]], on: true);
      expect(f.pickedGroups, ['PC tools', 'your library']);
      await f.add();
      expect(f.count, 0);
      expect(f.into, 'PC tools and your library');
      expect([for (final x in state.folders) x.name], ['PC tools']);
      expect(
        {for (final p in state.projects) p.name: p.folderIds.length},
        {'alpha': 1, 'one': 0},
      );
    });

    test('files that went unread are asked for again', () async {
      final (f, _, host) = await make({
        'x': found([hit('one', files: null)]),
      });
      await f.search('x');
      expect(f.filesUnread, isTrue);
      await f.search('x');
      expect(host.searches, ['x', 'x']);
    });

    test('only the last search counts', () async {
      final slow = Completer<SearchResult>();
      final (f, _, host) = await make({
        'x': slow.future,
        'y': found([hit('two')]),
      });
      final first = f.search('x');
      unawaited(f.search('x'));
      expect(host.searches, ['x'], reason: 'it is already being asked');
      await f.search('y');
      slow.complete(found([hit('one')]));
      await first;
      expect((f.asked, f.searching()), ('y', false));
      expect(f.hitsOn(Host.github).single.name, 'two');
      await f.search('y');
      expect(host.searches, ['x', 'y'], reason: 'it is answered');
    });

    test(
      'each host answers on its own, and only a failed one is asked again',
      () async {
        final slow = Completer<SearchResult>();
        const down = HostError(HostErrorKind.outage, 'host answered 500');
        final hosts = {
          Host.github: SearchHost({
            'x': found([hit('one')]),
          }),
          Host.gitlab: SearchHost({
            'x': found([hit('two', host: Host.gitlab)]),
          }),
          Host.codeberg: SearchHost({'x': slow.future}),
        };
        final f = stateWith(hosts: () => hosts).quickFinds;
        final search = f.search('x');
        await pumpEventQueue();
        expect(f.searching(Host.gitlab), isFalse);
        expect(f.searching(Host.codeberg), isTrue);
        final lab = f.hitsOn(Host.gitlab).single;
        expect(lab.link, 'https://gitlab.com/acme/two');
        f.pick(f.found, [lab], on: true);
        slow.complete((hits: const <RepoHit>[], error: down));
        await search;
        expect(f.errorOn(Host.codeberg), down);
        await f.search('x');
        expect([for (final h in hosts.values) h.searches.length], [1, 1, 2]);
        expect(f.picks.single.ref, lab.ref);
      },
    );
  });
}
