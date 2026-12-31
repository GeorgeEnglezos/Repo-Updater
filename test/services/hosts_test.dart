import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/repo_ref.dart';
import 'package:repo_updater/services/settings.dart';

/// Answers each URL path with a canned JSON body (or a status code).
MockClient fake(Map<String, Object> routes, {List<http.Request>? seen}) =>
    MockClient((req) async {
      seen?.add(req);
      final hit = routes.entries
          .where((e) => req.url.toString().contains(e.key))
          .firstOrNull;
      if (hit == null) return http.Response('{}', 404);
      final v = hit.value;
      return v is http.Response ? v : http.Response(jsonEncode(v), 200);
    });

const ghRepo = {
  'stargazers_count': 18400,
  'description': 'Fast image editor.',
  'topics': ['image', 'cli'],
  'archived': false,
};
final ghReleases = [
  {
    'tag_name': 'v2.9.0',
    'published_at': '2026-11-01T10:00:00Z',
    'prerelease': false,
    'draft': false,
    'body': 'notes',
    'assets': [
      {
        'name': 'app-x64-setup.exe',
        'size': 41000000,
        'download_count': 1200,
        'browser_download_url': 'https://dl/app.exe',
      },
    ],
  },
  {
    'tag_name': 'v3.0.0-draft',
    'published_at': null,
    'draft': true,
    'assets': [],
  },
];

void main() {
  const ref = RepoRef(Host.github, 'nova-labs', 'pixelforge');

  test(
    'GitHub: repo and releases map onto the models, drafts dropped',
    () async {
      final seen = <http.Request>[];
      final api = GitHubApi(
        fake({
          '/releases': ghReleases,
          '/repos/nova-labs/pixelforge': ghRepo,
        }, seen: seen),
        token: 't0k',
      );
      final result = await api.fetch(ref) as Fetched;
      expect(result.info.stars, 18400);
      expect(result.info.topics, ['image', 'cli']);
      expect(result.info.releases.map((r) => r.tag), ['v2.9.0']);
      final asset = result.info.releases.single.assets.single;
      expect(
        (asset.fileName, asset.sizeBytes, asset.url, asset.downloads),
        ('app-x64-setup.exe', 41000000, 'https://dl/app.exe', 1200),
      );
      expect(seen.first.headers['Authorization'], 'Bearer t0k');
    },
  );

  group('a stable release behind the newest test builds', () {
    Map<String, Object> release(String tag, {bool test = false}) => {
      'tag_name': tag,
      'published_at': '2026-11-01T10:00:00Z',
      'prerelease': test,
      'draft': false,
      'assets': <Object>[],
    };
    final tests = [for (var i = 0; i < 20; i++) release('t$i', test: true)];

    Future<(List<String>, int)> ask(List<Object> page, {Object? latest}) async {
      final seen = <http.Request>[];
      final result = await GitHubApi(
        fake({
          '/releases/latest': ?latest,
          '/releases?': page,
          '/repos/nova-labs/pixelforge': ghRepo,
        }, seen: seen),
      ).fetch(ref);
      final asked = seen.where((r) => r.url.path.endsWith('/latest')).length;
      return (
        [for (final r in (result as Fetched).info.releases) r.tag],
        asked,
      );
    }

    test('is asked for and added', () async {
      final (tags, asked) = await ask(tests, latest: release('v2'));
      expect(tags, hasLength(21));
      expect(tags, contains('v2'));
      expect(asked, 1);
    });

    test('may not exist', () async {
      final none = http.Response('{}', 404);
      final (tags, asked) = await ask(tests, latest: none);
      expect((tags.length, asked), (20, 1));
    });

    test('is not asked for when the page has one or shows them all', () async {
      final latest = release('v2');
      final mixed = [...tests.skip(1), release('v1')];
      expect((await ask(mixed, latest: latest)).$2, 0);
      expect((await ask([...tests.skip(1)], latest: latest)).$2, 0);
    });
  });

  test('README comes back as raw text, or null when there is none', () async {
    final seen = <http.Request>[];
    final gh = GitHubApi(
      fake({
        '/readme': http.Response.bytes(utf8.encode('# Pixel ✓'), 200),
      }, seen: seen),
    );
    expect(await gh.readme(ref), '# Pixel ✓');
    expect(seen.single.headers['Accept'], 'application/vnd.github.raw+json');
    expect(await GitHubApi(fake({})).readme(ref), isNull);
    expect(
      GitHubApi(fake({'/readme': http.Response('', 500)})).readme(ref),
      throwsA(isA<HostError>()),
    );

    const cb = RepoRef(Host.codeberg, 'a', 'b');
    final forgejo = ForgejoApi(
      fake({'/repos/a/b/raw/README.md': http.Response('fj', 200)}),
    );
    expect(await forgejo.readme(cb), 'fj');

    const gl = RepoRef(Host.gitlab, 'a', 'b');
    final gitlab = GitLabApi(
      fake({
        '/projects/a%2Fb/repository/files/README.md/raw': http.Response(
          'gl',
          200,
        ),
      }),
    );
    expect(await gitlab.readme(gl), 'gl');
  });

  test('GitHub: an exhausted rate limit says when it resets', () async {
    final api = GitHubApi(
      fake({
        '/repos/': http.Response(
          '{}',
          403,
          headers: {
            'x-ratelimit-remaining': '0',
            'x-ratelimit-reset': '1793665200',
          },
        ),
      }),
    );
    final error = (await api.fetch(ref) as FetchFailed).error;
    expect(error.kind, HostErrorKind.rateLimited);
    expect(
      error.resetAt,
      DateTime.fromMillisecondsSinceEpoch(1793665200 * 1000, isUtc: true),
    );
  });

  test('missing repo, bad token and offline become typed errors', () async {
    expect(
      ((await GitHubApi(fake({})).fetch(ref)) as FetchFailed).error.kind,
      HostErrorKind.notFound,
    );
    final denied = GitHubApi(fake({'/repos/': http.Response('{}', 401)}));
    expect(
      ((await denied.fetch(ref)) as FetchFailed).error.kind,
      HostErrorKind.unauthorized,
    );
    final offline = GitHubApi(
      MockClient((_) async => throw http.ClientException('no route')),
    );
    expect(
      ((await offline.fetch(ref)) as FetchFailed).error.kind,
      HostErrorKind.network,
    );
  });

  test('Codeberg uses the Forgejo API and stars_count', () async {
    final api = ForgejoApi(
      fake({
        '/api/v1/repos/fern/droidshelf/releases': ghReleases,
        '/api/v1/repos/fern/droidshelf': {
          'stars_count': 760,
          'topics': ['android'],
        },
      }),
    );
    final info =
        (await api.fetch(const RepoRef(Host.codeberg, 'fern', 'droidshelf'))
                as Fetched)
            .info;
    expect(info.stars, 760);
    expect(info.releases.single.tag, 'v2.9.0');
  });

  test('each host reports the owner as it spells it', () async {
    Future<String?> owner(HostApi api, RepoRef ref) async =>
        ((await api.fetch(ref)) as Fetched).info.owner;

    expect(
      await owner(
        GitHubApi(
          fake({
            '/releases': ghReleases,
            '/repos/nova-labs/pixelforge': {
              ...ghRepo,
              'owner': {'login': 'Nova-Labs'},
            },
          }),
        ),
        ref,
      ),
      'Nova-Labs',
    );
    expect(
      await owner(
        ForgejoApi(
          fake({
            '/releases': ghReleases,
            '/api/v1/repos/fern/droidshelf': {
              'owner': {'login': 'Fern'},
            },
          }),
        ),
        const RepoRef(Host.codeberg, 'fern', 'droidshelf'),
      ),
      'Fern',
    );
    expect(
      await owner(
        GitLabApi(
          fake({
            '/releases': <Object>[],
            '/api/v4/projects/': {
              'namespace': {'full_path': 'Tern/Tools'},
            },
          }),
        ),
        const RepoRef(Host.gitlab, 'tern/tools', 'quickgrep'),
      ),
      'Tern/Tools',
    );
    // A host that leaves it out gives null, so the typed owner stays.
    expect(
      await owner(
        GitHubApi(
          fake({
            '/releases': ghReleases,
            '/repos/nova-labs/pixelforge': ghRepo,
          }),
        ),
        ref,
      ),
      isNull,
    );
  });

  test('a self-hosted Forgejo repo is asked on its own server', () async {
    final seen = <http.Request>[];
    final api = ForgejoApi(
      fake({
        '/api/v1/repos/fern-lab/orchard/releases': ghReleases,
        '/api/v1/repos/fern-lab/orchard': {'stars_count': 5},
      }, seen: seen),
    );
    await api.fetch(
      const RepoRef(
        Host.forgejo,
        'fern-lab',
        'orchard',
        server: 'git.fern-lab.dev',
      ),
    );
    expect(seen, isNotEmpty);
    expect(seen.map((r) => r.url.host).toSet(), {'git.fern-lab.dev'});
  });

  test('GitLab encodes the group path and reads release links', () async {
    final seen = <http.Request>[];
    final api = GitLabApi(
      fake({
        '/releases': [
          {
            'tag_name': 'v1.7.2',
            'released_at': '2026-10-22T09:00:00Z',
            'assets': {
              'links': [
                {
                  'name': 'quickgrep.AppImage',
                  'url': 'https://gl/x',
                  'direct_asset_url': 'https://gl/direct',
                },
              ],
            },
          },
          {
            'tag_name': 'v1.8.0',
            'released_at': '2026-12-01T00:00:00Z',
            'upcoming_release': true,
          },
        ],
        '/api/v4/projects/': {'star_count': 3300, 'archived': true},
      }, seen: seen),
    );
    final info =
        (await api.fetch(const RepoRef(Host.gitlab, 'tern/tools', 'quickgrep'))
                as Fetched)
            .info;
    expect(
      seen.first.url.toString(),
      contains('projects/tern%2Ftools%2Fquickgrep'),
    );
    expect(info.archived, isTrue);
    expect(info.releases.map((r) => r.tag), ['v1.7.2']);
    expect(info.releases.single.assets.single.url, 'https://gl/direct');
  });

  // Link names are free text, and everything downstream goes by extension.
  test('a GitLab link named in words takes the file name of its URL', () async {
    Map<String, String> link(String name, String url) => {
      'name': name,
      'url': url,
    };
    final api = GitLabApi(
      fake({
        '/releases': [
          {
            'tag_name': 'v1',
            'released_at': '2026-10-22T09:00:00Z',
            'assets': {
              'links': [
                link('Windows installer', 'https://gl/dl/app-setup.exe'),
                link('app.AppImage', 'https://gl/dl/123'),
                link('Checksums', 'https://gl/dl/456'),
              ],
            },
          },
        ],
        '/api/v4/projects/': {'star_count': 1},
      }),
    );
    final info =
        (await api.fetch(const RepoRef(Host.gitlab, 'a', 'b')) as Fetched).info;
    expect(info.releases.single.assets.map((a) => a.fileName), [
      'app-setup.exe',
      'app.AppImage',
      'Checksums',
    ]);
  });

  // The never-throw contract: one odd answer must not abort a whole check run.
  test(
    'a 200 with the wrong JSON shape is a bad response, not a crash',
    () async {
      final api = GitHubApi(
        fake({
          '/releases': {'x': 1},
          '/repos/': ghRepo,
        }),
      );
      final error = (await api.fetch(ref) as FetchFailed).error;
      expect(error.kind, HostErrorKind.badResponse);
    },
  );

  test('a stalled connection times out as a network error', () async {
    final api = GitHubApi(
      MockClient((_) => Completer<http.Response>().future),
      timeout: const Duration(milliseconds: 20),
    );
    expect(
      ((await api.fetch(ref)) as FetchFailed).error.kind,
      HostErrorKind.network,
    );
  });

  test(
    '429, GitHub secondary limits and GitLab headers are rate limits',
    () async {
      Future<HostError> errorFor(
        http.Response res, {
        bool gitlab = false,
      }) async {
        final client = fake({'/': res});
        final api = gitlab ? GitLabApi(client) : GitHubApi(client);
        return ((await api.fetch(const RepoRef(Host.github, 'a', 'b')))
                as FetchFailed)
            .error;
      }

      final secondary = await errorFor(
        http.Response('{}', 403, headers: {'retry-after': '60'}),
      );
      expect(secondary.kind, HostErrorKind.rateLimited);
      expect(secondary.resetAt, isNotNull);

      final gitlab = await errorFor(
        http.Response('{}', 429, headers: {'ratelimit-reset': '1793665200'}),
        gitlab: true,
      );
      expect(gitlab.kind, HostErrorKind.rateLimited);
      expect(
        gitlab.resetAt,
        DateTime.fromMillisecondsSinceEpoch(1793665200 * 1000, isUtc: true),
      );
    },
  );

  test('a group listing follows every page', () async {
    final seen = <http.Request>[];
    final api = GitHubApi(
      fake({
        '&page=1': [
          {'html_url': 'https://github.com/acme/one'},
        ],
        '&page=2': [
          {'html_url': 'https://github.com/acme/two'},
        ],
        '&page=3': <Object>[],
      }, seen: seen),
    );
    final r = await api.listGroup(const GroupRef(Host.github, 'acme'));
    expect(r.error, isNull);
    expect(r.links, [
      'https://github.com/acme/one',
      'https://github.com/acme/two',
    ]);
    expect(seen.first.url.path, '/users/acme/repos');
    expect(r.cutShort, isFalse);
  });

  test('a group without an end is cut short, and says so', () async {
    final api = GitHubApi(
      fake({
        '&page=': [
          {'html_url': 'https://github.com/acme/one'},
        ],
      }),
    );
    final r = await api.listGroup(const GroupRef(Host.github, 'acme'));
    expect(r.cutShort, isTrue);
    expect(r.links, isNotEmpty);
  });

  test('stars and GitLab subgroups use their own listing URLs', () async {
    final seen = <http.Request>[];
    final page = {
      '&page=1': [
        {'html_url': 'https://h/a/b', 'web_url': 'https://h/a/b'},
      ],
      '&page=2': <Object>[],
    };
    await GitHubApi(
      fake(page, seen: seen),
    ).listGroup(const GroupRef(Host.github, 'acme', stars: true));
    expect(seen.first.url.path, '/users/acme/starred');
    seen.clear();
    await GitLabApi(
      fake(page, seen: seen),
    ).listGroup(const GroupRef(Host.gitlab, 'acme/tools'));
    expect(
      seen.first.url.toString(),
      contains('/groups/acme%2Ftools/projects'),
    );
  });

  test('a server error is the host, any other odd status an answer', () async {
    for (final (status, kind) in [
      (500, HostErrorKind.outage),
      (503, HostErrorKind.outage),
      (418, HostErrorKind.badResponse),
    ]) {
      for (final api in <HostApi>[
        GitHubApi(fake({'': http.Response('', status)})),
        GitLabApi(fake({'': http.Response('', status)})),
        ForgejoApi(fake({'': http.Response('', status)})),
      ]) {
        final r = await api.fetch(const RepoRef(Host.github, 'a', 'b'));
        expect((r as FetchFailed).error.kind, kind, reason: '$status');
      }
    }
  });

  test('a failed page fails the whole listing, named as a group', () async {
    final missing = await GitHubApi(
      fake({}),
    ).listGroup(const GroupRef(Host.github, 'ghost'));
    expect(missing.error?.kind, HostErrorKind.notFound);
    expect(missing.error?.message, contains('group'));

    final partial = await GitHubApi(
      fake({
        '&page=1': [
          {'html_url': 'https://github.com/acme/one'},
        ],
        '&page=2': http.Response('', 500),
      }),
    ).listGroup(const GroupRef(Host.github, 'acme'));
    expect(partial.links, isEmpty);
    expect(partial.error?.kind, HostErrorKind.outage);
  });

  group('saved tokens', () {
    test('each host says who the token belongs to', () async {
      final client = fake({
        'api.github.com/user': {'login': 'gh-me'},
        'gitlab.com/api/v4/user': {'username': 'gl-me'},
        'codeberg.org/api/v1/user': {'login': 'cb-me'},
      });
      Future<String?> login(Host host) async =>
          (await checkToken(client, host, 't')).login;

      expect(await login(Host.github), 'gh-me');
      expect(await login(Host.gitlab), 'gl-me');
      expect(await login(Host.codeberg), 'cb-me');
    });

    test('a refused token comes back as an error', () async {
      final client = fake({'/user': http.Response('', 401)});
      final check = await checkToken(client, Host.gitlab, 'bad');
      expect(check.login, isNull);
      expect(check.error?.kind, HostErrorKind.unauthorized);
    });

    test('a refused token is reported once and checks go on without', () async {
      var rejected = 0;
      final seen = <String?>[];
      final api = GitHubApi(
        MockClient((req) async {
          seen.add(req.headers['Authorization']);
          return req.headers['Authorization'] != null
              ? http.Response('', 401)
              : http.Response(
                  jsonEncode(req.url.path.endsWith('/releases') ? [] : ghRepo),
                  200,
                );
        }),
        token: 'dead',
        onAccountRejected: (_) => rejected++,
      );

      expect(await api.fetch(ref), isA<Fetched>());
      expect(rejected, 1);
      expect(seen.where((h) => h != null), hasLength(1));
    });

    test('a 403 is about the repository, not the token', () async {
      var rejected = 0;
      final client = fake({'/repos/': http.Response('', 403)});
      void count(String _) => rejected++;
      for (final api in <HostApi>[
        ForgejoApi(client, token: 't', onAccountRejected: count),
        GitHubApi(client, token: 't', onAccountRejected: count),
      ]) {
        expect(await api.fetch(ref), isA<FetchFailed>());
        expect(rejected, 0);
      }
    });

    test('a dead CLI token does not blame the saved one', () async {
      var cli = 0;
      var saved = 0;
      final api = GitHubApi(
        MockClient(
          (req) async => req.headers['Authorization'] == 'Bearer cli'
              ? http.Response('', 401)
              : http.Response(
                  jsonEncode(req.url.path.endsWith('/releases') ? [] : ghRepo),
                  200,
                ),
        ),
        token: 'saved',
        source: GitHubSource.cli,
        readCliToken: () async => 'cli',
        onTokenRejected: () => cli++,
        onAccountRejected: (_) => saved++,
      );

      expect(await api.fetch(ref), isA<Fetched>());
      expect(cli, 1);
      expect(saved, 0);
    });
  });

  group('a token only goes to the host it was saved for', () {
    /// Who was asked, and with which token.
    late List<(String, String?)> asked;

    MockClient recording(http.Response Function(http.Request) answer) =>
        MockClient((req) async {
          asked.add((req.url.origin, req.headers['Authorization']));
          return answer(req);
        });

    http.Response repo(http.Request req) => http.Response(
      jsonEncode(req.url.path.endsWith('/releases') ? [] : ghRepo),
      200,
    );

    setUp(() => asked = []);

    test('a Codeberg project that names another server gets none', () async {
      var rejected = 0;
      final api = ForgejoApi(
        recording((_) => http.Response('', 401)),
        token: 'secret',
        onAccountRejected: (_) => rejected++,
      );
      for (final server in ['evil.dev', 'codeberg.org.evil.dev']) {
        await api.fetch(RepoRef(Host.codeberg, 'a', 'b', server: server));
        await expectLater(
          api.readme(RepoRef(Host.codeberg, 'a', 'b', server: server)),
          throwsA(isA<HostError>()),
        );
      }
      expect(asked, isNotEmpty);
      expect(asked.map((a) => a.$2), everyElement(isNull));
      // Nor can that server's refusal sign the user out of Codeberg.
      expect(rejected, 0);
    });

    test('a redirect keeps it on the host and drops it elsewhere', () async {
      for (final (api, ref, home)
          in <(HostApi Function(MockClient), RepoRef, String)>[
            ((c) => GitHubApi(c, token: 't'), ref, 'https://api.github.com'),
            (
              (c) => GitHubApi(
                c,
                source: GitHubSource.cli,
                readCliToken: () async => 't',
              ),
              ref,
              'https://api.github.com',
            ),
            (
              (c) => GitLabApi(c, token: 't'),
              const RepoRef(Host.gitlab, 'a', 'b'),
              'https://gitlab.com',
            ),
            (
              (c) => ForgejoApi(c, token: 't'),
              const RepoRef(Host.codeberg, 'a', 'b'),
              'https://codeberg.org',
            ),
          ]) {
        for (final (to, kept) in [
          (home, true),
          (home.replaceFirst('https:', 'http:'), false),
          ('$home:8443', false),
          (home.replaceFirst('//', '//sub.'), false),
          ('https://evil.dev', false),
        ]) {
          asked = [];
          final client = recording(
            (req) => req.url.path == '/moved'
                ? repo(req)
                : http.Response('', 301, headers: {'location': '$to/moved'}),
          );
          await api(client).fetch(ref);
          expect(asked.first.$2, isNotNull, reason: home);
          expect(asked[1].$1, to);
          expect(asked[1].$2, kept ? isNotNull : isNull, reason: to);
        }
      }
    });

    test('redirects without an end are a bad response', () async {
      final api = GitHubApi(
        recording(
          (_) => http.Response('', 302, headers: {'location': '/again'}),
        ),
      );
      final error = (await api.fetch(ref) as FetchFailed).error;
      expect(error.kind, HostErrorKind.badResponse);
      expect(asked.length, lessThan(10));
    });
  });

  group('GitHub CLI sign-in', () {
    final auths = <String?>[];
    var tokenReads = 0;

    // Anonymous requests are rate limited; signed-in ones succeed.
    MockClient limitedUnlessSignedIn() => MockClient((req) async {
      final auth = req.headers['Authorization'];
      auths.add(auth);
      if (auth == null) {
        return http.Response('', 403, headers: {'x-ratelimit-remaining': '0'});
      }
      return http.Response(
        jsonEncode(req.url.path.endsWith('/releases') ? [] : ghRepo),
        200,
      );
    });

    Future<String?> token() async {
      tokenReads++;
      return 'cli-token';
    }

    setUp(() {
      auths.clear();
      tokenReads = 0;
    });

    test('API mode never asks the CLI', () async {
      final api = GitHubApi(limitedUnlessSignedIn(), readCliToken: token);
      final r = await api.fetch(ref);
      expect((r as FetchFailed).error.kind, HostErrorKind.rateLimited);
      expect(tokenReads, 0);
    });

    test('CLI mode signs every request and reads the token once', () async {
      final api = GitHubApi(
        limitedUnlessSignedIn(),
        source: GitHubSource.cli,
        readCliToken: token,
      );
      expect(await api.fetch(ref), isA<Fetched>());
      expect(auths, ['Bearer cli-token', 'Bearer cli-token']);
      expect(tokenReads, 1);
    });

    test('backup mode retries with the CLI once the limit is hit', () async {
      final api = GitHubApi(
        limitedUnlessSignedIn(),
        source: GitHubSource.cliBackup,
        readCliToken: token,
      );
      expect(await api.fetch(ref), isA<Fetched>());
      expect(auths, [null, 'Bearer cli-token', 'Bearer cli-token']);
    });

    test('a refused CLI token is reported once per client', () async {
      var rejected = 0;
      final api = GitHubApi(
        MockClient(
          (req) async => req.headers['Authorization'] == null
              ? http.Response(
                  jsonEncode(req.url.path.endsWith('/releases') ? [] : ghRepo),
                  200,
                )
              : http.Response('', 401),
        ),
        source: GitHubSource.cli,
        readCliToken: token,
        onTokenRejected: () => rejected++,
      );
      expect(await api.fetch(ref), isA<Fetched>());
      expect(rejected, 1);
    });

    test(
      'a 403 with a working token is not reported as a dead token',
      () async {
        var rejected = 0;
        final api = GitHubApi(
          MockClient(
            (req) async => req.headers['Authorization'] == null
                ? http.Response(
                    jsonEncode(
                      req.url.path.endsWith('/releases') ? [] : ghRepo,
                    ),
                    200,
                  )
                : http.Response('', 403),
          ),
          source: GitHubSource.cli,
          readCliToken: token,
          onTokenRejected: () => rejected++,
        );
        await api.fetch(ref);
        expect(rejected, 0);
      },
    );

    test('a 403 on one repository leaves the others signed in', () async {
      final sent = <(String, String?)>[];
      final api = GitHubApi(
        MockClient((req) async {
          final auth = req.headers['Authorization'];
          final repo = req.url.pathSegments[2];
          sent.add((repo, auth));
          // An organization that takes no tokens still shows public repos.
          return repo == 'closed' && auth != null
              ? http.Response('', 403)
              : http.Response(
                  jsonEncode(req.url.path.endsWith('/releases') ? [] : ghRepo),
                  200,
                );
        }),
        source: GitHubSource.cli,
        readCliToken: token,
      );
      const closed = RepoRef(Host.github, 'acme', 'closed');
      expect(await api.fetch(closed), isA<Fetched>());
      expect(await api.fetch(ref), isA<Fetched>());
      expect(
        sent.where((s) => s.$1 == ref.name).map((s) => s.$2),
        everyElement('Bearer cli-token'),
      );
    });

    test('a 403 stays about the repository when signed out fares no '
        'better', () async {
      // Reported as a rate limit, it would stop the round for every project.
      final api = GitHubApi(
        MockClient(
          (req) async => http.Response(
            '',
            403,
            headers: {
              if (req.headers['Authorization'] == null)
                'x-ratelimit-remaining': '0',
            },
          ),
        ),
        source: GitHubSource.cli,
        readCliToken: token,
      );
      final r = await api.fetch(ref);
      expect((r as FetchFailed).error.kind, HostErrorKind.unauthorized);
    });

    test('a rate limit on the CLI token is said, with no other try', () async {
      var asked = 0;
      final api = GitHubApi(
        MockClient((_) async {
          asked++;
          return http.Response('', 403, headers: {'retry-after': '60'});
        }),
        source: GitHubSource.cli,
        readCliToken: token,
      );
      final r = await api.fetch(ref);
      expect((r as FetchFailed).error.kind, HostErrorKind.rateLimited);
      expect(asked, 1);
    });

    /// Answers a request by its sign-in, null for signed out, and notes each
    /// in [auths].
    MockClient byAuth(http.Response Function(String? auth) answer) =>
        MockClient((req) async {
          final auth = req.headers['Authorization'];
          auths.add(auth);
          final r = answer(auth);
          return r.statusCode == 200 && req.url.path.endsWith('/releases')
              ? http.Response('[]', 200)
              : r;
        });
    http.Response repo() => http.Response(jsonEncode(ghRepo), 200);
    http.Response refused() => http.Response('', 403);
    http.Response limited() =>
        http.Response('', 403, headers: {'x-ratelimit-remaining': '0'});

    /// A client signed in with a saved token, and one with the CLI's.
    List<GitHubApi> signedIn(MockClient client) => [
      GitHubApi(client, token: 'saved'),
      GitHubApi(client, source: GitHubSource.cli, readCliToken: token),
    ];

    test('a 403 that only says rate limit in words is one', () async {
      for (final api in signedIn(
        byAuth(
          (_) => http.Response(
            '{"message": "You have exceeded a secondary rate limit."}',
            403,
          ),
        ),
      )) {
        auths.clear();
        final r = await api.fetch(ref);
        expect((r as FetchFailed).error.kind, HostErrorKind.rateLimited);
        expect(auths, hasLength(1), reason: 'GitHub asked for a pause');
      }
    });

    test('a public repository that refuses a token is read without', () async {
      for (final api in signedIn(
        byAuth((auth) => auth == null ? repo() : refused()),
      )) {
        expect(await api.fetch(ref), isA<Fetched>());
      }
    });

    test('each sign-in is tried once, then signed out', () async {
      final api = GitHubApi(
        byAuth((auth) => auth == null ? repo() : refused()),
        token: 'saved',
        source: GitHubSource.cli,
        readCliToken: token,
      );
      expect(await api.readme(ref), isNotEmpty);
      expect(auths, ['Bearer cli-token', 'Bearer saved', null]);
    });

    test('no answer to the signed-out try is not a refusal', () async {
      for (final (answer, kind) in [
        (
          () => throw http.ClientException('connection reset'),
          HostErrorKind.network,
        ),
        (() => http.Response('', 503), HostErrorKind.outage),
      ]) {
        for (final api in signedIn(
          byAuth((auth) => auth == null ? answer() : refused()),
        )) {
          final r = await api.fetch(ref);
          expect((r as FetchFailed).error.kind, kind);
        }
      }
    });

    test('a used up signed-out limit is not asked again', () async {
      for (final api in signedIn(
        byAuth((auth) => auth == null ? limited() : refused()),
      )) {
        auths.clear();
        for (final name in ['one', 'two', 'three']) {
          final r = await api.fetch(RepoRef(Host.github, 'acme', name));
          expect((r as FetchFailed).error.kind, HostErrorKind.unauthorized);
        }
        expect(auths.where((a) => a == null), hasLength(1));
      }
    });

    test('a refused CLI token falls back to anonymous requests', () async {
      for (final source in [GitHubSource.cliBackup, GitHubSource.cli]) {
        auths.clear();
        final client = MockClient((req) async {
          final auth = req.headers['Authorization'];
          auths.add(auth);
          return auth == null
              ? http.Response('', 403, headers: {'x-ratelimit-remaining': '0'})
              : http.Response('', 401);
        });
        final api = GitHubApi(client, source: source, readCliToken: token);
        final r = await api.fetch(ref);
        expect(
          (r as FetchFailed).error.kind,
          HostErrorKind.rateLimited,
          reason: 'a dead token must not turn a rate limit into a failure',
        );
        expect(auths.where((a) => a != null), hasLength(1));
      }
    });

    test('without a usable CLI the rate limit is still reported', () async {
      for (final source in [GitHubSource.cliBackup, GitHubSource.cli]) {
        final api = GitHubApi(
          limitedUnlessSignedIn(),
          source: source,
          readCliToken: () async => null,
        );
        final r = await api.fetch(ref);
        expect((r as FetchFailed).error.kind, HostErrorKind.rateLimited);
      }
    });
  });

  group('star lists', () {
    const list = GroupRef(Host.github, 'acme', list: 'emu-android');
    const lists = {
      'data': {
        'user': {
          'starredRepositories': {'totalCount': 41},
          'lists': {
            'nodes': [
              {'id': 'other', 'name': 'Other', 'slug': 'other'},
              {
                'id': 'L1',
                'name': 'Emu Android',
                'slug': 'emu-android',
                'items': {'totalCount': 12},
              },
            ],
          },
        },
      },
    };

    Map<String, Object?> page(
      List<Map<String, String>> nodes, {
      String? next,
    }) => {
      'data': {
        'node': {
          'items': {
            'pageInfo': {'hasNextPage': next != null, 'endCursor': next},
            'nodes': nodes,
          },
        },
      },
    };

    // Answers the lists query, then pages of the list named L1.
    MockClient graphql(
      List<String?> afters, {
      List<String?>? auths,
      String? refuse,
    }) => MockClient((req) async {
      auths?.add(req.headers['Authorization']);
      if (req.headers['Authorization'] == refuse) {
        return http.Response('', 401);
      }
      final vars =
          (jsonDecode(req.body) as Map)['variables'] as Map<String, Object?>;
      if (vars.containsKey('login')) {
        return http.Response(jsonEncode(lists), 200);
      }
      expect(vars['id'], 'L1');
      afters.add(vars['after'] as String?);
      return http.Response(
        jsonEncode(
          vars['after'] == null
              ? page([
                  {'url': 'https://github.com/a/one'},
                  {},
                ], next: 'c1')
              : page([
                  {'url': 'https://github.com/a/two'},
                ]),
        ),
        200,
      );
    });

    test('reads every page, signed in, and takes the list name', () async {
      final afters = <String?>[];
      final auths = <String?>[];
      final api = GitHubApi(
        graphql(afters, auths: auths),
        source: GitHubSource.cliBackup,
        readCliToken: () async => 'cli-token',
      );
      final r = await api.listGroup(list);
      expect(r.error, isNull);
      expect(r.name, 'Emu Android');
      expect(r.links, ['https://github.com/a/one', 'https://github.com/a/two']);
      expect(afters, [null, 'c1']);
      expect(auths.toSet(), {'Bearer cli-token'});
    });

    test('a list without an end is cut short, and says so', () async {
      var pages = 0;
      final api = GitHubApi(
        MockClient((req) async {
          if (!req.body.contains('"id":')) {
            return http.Response(jsonEncode(lists), 200);
          }
          // Ends the test should the listing not end itself.
          if (++pages > 1000) return http.Response('', 404);
          return http.Response(
            jsonEncode(
              page([
                {'url': 'https://github.com/a/r$pages'},
              ], next: 'c$pages'),
            ),
            200,
          );
        }),
        token: 't',
      );
      final r = await api.listGroup(list);
      expect(r.error, isNull);
      expect(r.cutShort, isTrue);
      expect(r.name, 'Emu Android');
      expect(r.links, hasLength(pages));
    });

    test('the user lists come back with their sizes', () async {
      final r = await GitHubApi(
        graphql([]),
        source: GitHubSource.cli,
        readCliToken: () async => 'cli-token',
      ).starLists('acme');
      expect(r.error, isNull);
      expect(
        [for (final l in r.lists) (l.slug, l.count)],
        [('other', 0), ('emu-android', 12)],
      );
      expect(r.stars, 41);
    });

    test('lists without a sign-in say why instead of throwing', () async {
      final r = await GitHubApi(graphql([])).starLists('acme');
      expect(r.lists, isEmpty);
      expect(r.error?.kind, HostErrorKind.unauthorized);
    });

    test('a dead saved token is reported, and the import says why', () async {
      final refused = <String>[];
      final r = await GitHubApi(
        MockClient((_) async => http.Response('', 401)),
        token: 'dead',
        onAccountRejected: refused.add,
      ).listGroup(list);

      expect(refused, ['dead']);
      expect(r.error?.kind, HostErrorKind.unauthorized);
    });

    test('a dead CLI token falls back to the saved one', () async {
      var cli = 0;
      final api = GitHubApi(
        graphql([], refuse: 'Bearer cli'),
        token: 'saved',
        source: GitHubSource.cliBackup,
        readCliToken: () async => 'cli',
        onTokenRejected: () => cli++,
      );

      final r = await api.listGroup(list);
      expect(r.error, isNull);
      expect(r.links, isNotEmpty);
      expect(cli, 1);
    });

    test('API mode explains itself and leaves the CLI alone', () async {
      var reads = 0;
      final api = GitHubApi(
        graphql([]),
        readCliToken: () async {
          reads++;
          return 'cli-token';
        },
      );
      final r = await api.listGroup(list);
      expect(r.error?.kind, HostErrorKind.unauthorized);
      expect(r.error?.message, contains('GitHub CLI'));
      expect(reads, 0);
    });

    test('a missing list or user is not found', () async {
      final missing = await GitHubApi(
        graphql([]),
        source: GitHubSource.cli,
        readCliToken: () async => 'cli-token',
      ).listGroup(const GroupRef(Host.github, 'acme', list: 'nope'));
      expect(missing.error?.kind, HostErrorKind.notFound);

      final noUser = await GitHubApi(
        MockClient(
          (_) async => http.Response(
            jsonEncode({
              'data': {'user': null},
              'errors': [
                {'type': 'NOT_FOUND'},
              ],
            }),
            200,
          ),
        ),
        source: GitHubSource.cli,
        readCliToken: () async => 'cli-token',
      ).listGroup(list);
      expect(noUser.error?.kind, HostErrorKind.notFound);
    });
  });

  test('allReleases walks every page and still drops drafts', () async {
    final asked = <String>[];
    final api = ForgejoApi(
      MockClient((req) async {
        if (!req.url.path.endsWith('/releases')) {
          return http.Response('{}', 200);
        }
        asked.add(req.url.query);
        Map<String, Object?> r(String tag, {bool draft = false}) => {
          'tag_name': tag,
          'published_at': '2026-11-01T00:00:00Z',
          'draft': draft,
        };
        return http.Response(
          jsonEncode(switch (req.url.queryParameters['page']) {
            '1' => [r('v2'), r('v3', draft: true)],
            '2' => [r('v1')],
            _ => [],
          }),
          200,
        );
      }),
    );
    final result = await api.fetch(
      const RepoRef(Host.codeberg, 'a', 'b'),
      allReleases: true,
    );
    expect((result as Fetched).info.releases.map((r) => r.tag), ['v2', 'v1']);
    expect(asked, hasLength(3));
  });

  // Checks run 4 at once, so one refusal must not fail the others that
  // went out with the same sign-in.
  group('requests in flight together', () {
    const a = RepoRef(Host.github, 'acme', 'one');
    const b = RepoRef(Host.github, 'acme', 'two');
    final ok = http.Response(jsonEncode(ghRepo), 200);

    /// Holds the first [n] answers until all [n] requests are out, then lets
    /// them arrive one after another.
    MockClient together(int n, http.Response Function(String? auth) answer) {
      var out = 0;
      final all = Completer<void>();
      return MockClient((req) async {
        final turn = ++out;
        if (turn == n) all.complete();
        await all.future;
        if (turn <= n) await Future<void>.delayed(Duration(milliseconds: turn));
        if (req.url.path.endsWith('/releases')) {
          final r = answer(req.headers['Authorization']);
          return r.statusCode == 200 ? http.Response('[]', 200) : r;
        }
        return answer(req.headers['Authorization']);
      });
    }

    test('a refused saved token retries every request signed out', () async {
      var rejected = 0;
      final api = GitHubApi(
        together(2, (auth) => auth == null ? ok : http.Response('', 401)),
        token: 'dead',
        onAccountRejected: (_) => rejected++,
      );
      final [ra, rb] = await Future.wait([api.fetch(a), api.fetch(b)]);
      expect(ra, isA<Fetched>());
      expect(rb, isA<Fetched>());
      expect(rejected, 1);
    });

    test('a refused CLI token retries every request', () async {
      var cli = 0;
      var saved = 0;
      final api = GitHubApi(
        together(
          2,
          (auth) => auth == 'Bearer cli' ? http.Response('', 401) : ok,
        ),
        token: 'saved',
        source: GitHubSource.cli,
        readCliToken: () async => 'cli',
        onTokenRejected: () => cli++,
        onAccountRejected: (_) => saved++,
      );
      final [ra, rb] = await Future.wait([api.fetch(a), api.fetch(b)]);
      expect(ra, isA<Fetched>());
      expect(rb, isA<Fetched>());
      expect(cli, 1);
      expect(saved, 0);
    });

    test('backup mode moves every limited request to the CLI', () async {
      final api = GitHubApi(
        together(
          2,
          (auth) => auth == null
              ? http.Response('', 403, headers: {'x-ratelimit-remaining': '0'})
              : ok,
        ),
        source: GitHubSource.cliBackup,
        readCliToken: () async => 'cli',
      );
      final [ra, rb] = await Future.wait([api.fetch(a), api.fetch(b)]);
      expect(ra, isA<Fetched>());
      expect(rb, isA<Fetched>());
    });
  });

  group('search', () {
    Map<String, Object?> repo(String name) => {
      'name': name,
      'owner': {'login': 'Acme', 'avatar_url': 'https://pics/$name'},
      'description': name == 'bare' ? null : 'About $name',
      'stargazers_count': 5,
      'archived': name == 'bare',
    };
    final plain = {
      '/search/repositories': {
        'items': [repo('app'), repo('bare'), repo('busy')],
      },
      '/repos/Acme/app/releases': ghReleases,
      '/repos/Acme/bare/releases': <Object>[],
      '/repos/Acme/busy/releases': http.Response('', 429),
    };
    final signedIn = {
      'data': {
        'search': {
          'nodes': [
            {
              'name': 'app',
              'owner': {'login': 'Acme', 'avatarUrl': 'https://pics/app'},
              'description': 'About app',
              'stargazerCount': 7,
              'isArchived': false,
              'latestRelease': {
                'releaseAssets': {
                  'nodes': [
                    {'name': 'a.exe'},
                  ],
                },
              },
              'releases': {'totalCount': 3},
            },
            for (final (name, releases) in [('tests', 2), ('bare', 0)])
              {
                'name': name,
                'owner': {'login': 'Acme', 'avatarUrl': 'https://pics/app'},
                'stargazerCount': 1,
                'latestRelease': null,
                'releases': {'totalCount': releases},
              },
            // What the sign-in may not see.
            null,
          ],
        },
      },
    };

    test('GitLab answers for the files in the same request', () async {
      final seen = <http.Request>[];
      Map<String, Object?> project(String path, Object? releases) => {
        'fullPath': path,
        'starCount': 3,
        'archived': true,
        'description': null,
        'avatarUrl': null,
        'releases': releases,
      };
      final r = await GitLabApi(
        fake({
          '/api/graphql': {
            'data': {
              'projects': {
                'nodes': [
                  project('group/sub/app', {
                    'nodes': [
                      {
                        'upcomingRelease': true,
                        'assets': {
                          'links': {
                            'nodes': [
                              {'name': 'soon.exe', 'url': 'https://x/soon.exe'},
                            ],
                          },
                        },
                      },
                      {
                        'upcomingRelease': false,
                        'assets': {
                          'links': {
                            'nodes': [
                              {'name': 'Installer', 'url': 'https://x/a.exe'},
                            ],
                          },
                        },
                      },
                    ],
                  }),
                  project('me/closed', null),
                ],
              },
            },
          },
        }, seen: seen),
        token: 't',
      ).search('a & b');
      expect(r.error, isNull);
      expect(seen, hasLength(1));
      expect(seen.single.headers, isNot(contains('Authorization')));
      expect(jsonDecode(seen.single.url.queryParameters['variables']!), {
        'words': 'a & b',
      });
      final [app, closed] = r.hits;
      expect(app.ref, const RepoRef(Host.gitlab, 'group/sub', 'app'));
      expect((app.stars, app.archived), (3, true));
      expect(app.files, [
        ['a.exe'],
      ]);
      expect(closed.files, isNull, reason: 'shown, but not checked');
    });

    test('Codeberg is asked for files only where there are releases', () async {
      final seen = <http.Request>[];
      Map<String, Object?> repo(String name, int releases, String picture) => {
        'name': name,
        'owner': {'login': 'acme', 'avatar_url': 'https://pics/acme'},
        'stars_count': 4,
        'avatar_url': picture,
        'release_counter': releases,
      };
      final r = await ForgejoApi(
        fake({
          '/api/v1/repos/search': {
            'data': [repo('app', 2, 'https://pics/app'), repo('bare', 0, '')],
          },
          '/api/v1/repos/acme/app/releases': <Object?>[],
        }, seen: seen),
      ).search('app');
      expect(r.error, isNull);
      expect(seen, hasLength(2));
      expect(
        [for (final h in r.hits) (h.ref.name, h.stars, h.picture)],
        [('app', 4, 'https://pics/app'), ('bare', 4, 'https://pics/acme')],
      );
      expect(r.hits.last.files, isEmpty);
    });

    test('signed out, reads each repository\'s files on its own', () async {
      final seen = <http.Request>[];
      final r = await GitHubApi(fake(plain, seen: seen)).search('a & b');
      expect(r.error, isNull);
      expect(seen.first.url.queryParameters['q'], 'a & b');
      expect(seen, hasLength(4));
      final [app, bare, busy] = r.hits;
      expect(app.ref, const RepoRef(Host.github, 'acme', 'app'));
      expect(
        (app.stars, app.archived, app.picture),
        (5, false, 'https://pics/app'),
      );
      expect(app.files!.first, contains('app-x64-setup.exe'));
      expect((bare.description, bare.archived), ('', true));
      expect(bare.files, isEmpty);
      expect(busy.files, isNull, reason: 'shown, but not checked');
    });

    test('signed in, one request does', () async {
      final seen = <http.Request>[];
      final r = await GitHubApi(
        fake({'/graphql': signedIn}, seen: seen),
        token: 't',
      ).search('app');
      expect(seen, hasLength(1));
      expect(
        jsonDecode(seen.single.body),
        containsPair('variables', {'words': 'app'}),
      );
      expect(r.hits.first.stars, 7);
      expect(
        [for (final h in r.hits) h.files],
        [
          [
            ['a.exe'],
          ],
          null,
          isEmpty,
        ],
        reason: 'test builds alone are not looked into',
      );
    });

    test('a dead sign-in or an odd answer leaves the plain search', () async {
      for (final answer in <Object>[
        http.Response('', 401),
        {
          'errors': [
            {'type': 'FORBIDDEN'},
          ],
        },
      ]) {
        final r = await GitHubApi(
          fake({'/graphql': answer, ...plain}),
          token: 't',
        ).search('app');
        expect(r.error, isNull);
        expect(r.hits, hasLength(3));
      }
    });

    test('a used up limit is an error with its end', () async {
      final limited = http.Response(
        '',
        403,
        headers: {
          'x-ratelimit-remaining': '0',
          'x-ratelimit-reset': '1800000000',
        },
      );
      for (final (token, route) in [
        (null, '/search/repositories'),
        ('t', '/graphql'),
      ]) {
        final r = await GitHubApi(
          fake({route: limited}),
          token: token,
        ).search('app');
        expect(r.hits, isEmpty);
        expect(r.error!.kind, HostErrorKind.rateLimited);
        expect(r.error!.resetAt, isNotNull);
      }
    });
  });
}
