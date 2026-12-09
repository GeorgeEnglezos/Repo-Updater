import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../models/project.dart';
import 'device.dart';
import 'repo_ref.dart';
import 'settings.dart';

/// The signed-in GitHub CLI's token, or null when `gh` is missing or signed
/// out. Sent only to api.github.com, and saved on this device only when the
/// user takes it as their sign-in during setup.
Future<String?> readGhToken() async {
  try {
    final r = await Process.run('gh', [
      'auth',
      'token',
      '--hostname',
      'github.com',
    ]).timeout(const Duration(seconds: 20));
    final token = (r.stdout as String).trim();
    return r.exitCode == 0 && token.isNotEmpty ? token : null;
  } on ProcessException {
    return null;
  } on TimeoutException {
    return null;
  }
}

const _rateLimit = 'rate limit reached';
const _badResponse = HostError(
  HostErrorKind.badResponse,
  'unexpected response from the host',
);

/// How GitLab's API names a project: its path, encoded.
String _projectId(RepoRef ref) =>
    Uri.encodeComponent('${ref.owner}/${ref.name}');

/// A GitLab release link is named in free text ("Windows installer"), and
/// picking, saving and installing all go by the file extension. A name
/// without one gives way to the file name in the link itself.
String _linkFileName(String name, String url) {
  final extension = RegExp(r'\.[A-Za-z0-9]{1,8}$');
  if (extension.hasMatch(name)) return name;
  final inUrl = Uri.tryParse(url)?.pathSegments.lastOrNull ?? '';
  return extension.hasMatch(inUrl) ? inUrl : name;
}

/// Who a token signs in as, or why it can't be used.
typedef TokenCheck = ({String? login, HostError? error});

/// Asks [host] who [token] belongs to.
Future<TokenCheck> checkToken(http.Client client, Host host, String token) =>
    switch (host) {
      Host.github => GitHubApi(client, token: token),
      Host.gitlab => GitLabApi(client, token: token),
      Host.codeberg => ForgejoApi(client, token: token),
      Host.forgejo => throw UnsupportedError('no sign-in for self-hosted'),
    }.whoAmI();

/// What a host reports about a repository.
class RepoInfo {
  const RepoInfo({
    required this.stars,
    required this.releases,
    this.description,
    this.topics = const [],
    this.archived = false,
    this.owner,
  });

  final int stars;
  final String? description;
  final List<String> topics;
  final bool archived;

  /// The owner as the host spells it, when it says.
  final String? owner;

  /// Published releases (drafts removed), any order.
  final List<Release> releases;
}

enum HostErrorKind { notFound, unauthorized, rateLimited, network, badResponse }

/// A failed fetch, with what the UI needs to explain it.
class HostError {
  const HostError(this.kind, this.message, {this.resetAt});

  final HostErrorKind kind;
  final String message;

  /// When a rate limit lifts, if the host said.
  final DateTime? resetAt;

  /// What happened and what to do, for the user. [message] is the raw text,
  /// kept for details.
  String get plain => switch (kind) {
    HostErrorKind.network =>
      "Couldn't reach the host. Check your connection, then try again.",
    HostErrorKind.rateLimited =>
      'Request limit reached. Wait, or connect an account in Settings.',
    HostErrorKind.notFound =>
      'Repository not found. It may be private, renamed or removed.',
    HostErrorKind.unauthorized =>
      'Access denied. Check your account in Settings.',
    HostErrorKind.badResponse =>
      "The host's answer couldn't be read. Try again later.",
  };
}

sealed class FetchResult {
  const FetchResult();
}

class Fetched extends FetchResult {
  const Fetched(this.info);
  final RepoInfo info;
}

class FetchFailed extends FetchResult {
  const FetchFailed(this.error);
  final HostError error;
}

/// A group's repository links, or why they could not be listed.
class GroupResult {
  const GroupResult({this.links = const [], this.error, this.name});

  final List<String> links;
  final HostError? error;

  /// The group's display name, when the host has one (star lists).
  final String? name;
}

/// One of a user's GitHub star lists, with how many items it holds.
class StarList {
  const StarList(this.name, this.slug, this.count);

  final String name;
  final String slug;
  final int count;
}

/// A user's star lists and how many repos they starred, or why they could
/// not be read.
class StarListsResult {
  const StarListsResult({this.lists = const [], this.stars, this.error});

  final List<StarList> lists;
  final int? stars;
  final HostError? error;
}

/// One host's API. Implementations never throw; failures are [FetchFailed]
/// or a [GroupResult] with an error.
abstract interface class HostApi {
  /// Newest releases only, unless [allReleases] walks every page.
  Future<FetchResult> fetch(RepoRef ref, {bool allReleases = false});
  Future<GroupResult> listGroup(GroupRef group);

  /// The repo's README as raw markdown, or null when there is none. Unlike
  /// the calls above, a failure throws its [HostError], so it isn't mistaken
  /// for a repo without one.
  Future<String?> readme(RepoRef ref);
}

/// Thrown inside a fetch to stop early; [_JsonApi.fetch] turns it into a
/// [FetchFailed]. Never leaves this file.
class _Stop implements Exception {
  const _Stop(this.error, {this.status});
  final HostError error;
  final int? status;
}

/// Shared HTTP plumbing: auth, timeouts, status mapping, decoding. Each
/// host only describes its URLs and JSON shape in [load].
abstract class _JsonApi implements HostApi {
  _JsonApi(
    this.client, {
    this.token,
    this.timeout = const Duration(seconds: 20),
    this.onAccountRejected,
  });

  final http.Client client;
  final String? token;
  final Duration timeout;

  /// The host refused [token]. Requests carry on signed out, so no error
  /// reaches the caller.
  final void Function(String token)? onAccountRejected;
  bool _accountRejected = false;

  /// [token], until the host refuses it.
  String? get signIn => _accountRejected ? null : token;

  Map<String, String> get headers;

  /// Where the host says who is signed in.
  String get userUrl;

  /// The name's field in [userUrl]'s answer.
  String get loginField => 'login';

  Future<TokenCheck> whoAmI() async {
    try {
      final user = await getJson(Uri.parse(userUrl)) as Map<String, Object?>;
      return (login: user[loginField]! as String, error: null);
    } on Object catch (e) {
      return (login: null, error: _failure(e));
    }
  }

  Future<RepoInfo> load(RepoRef ref, bool allReleases);

  Future<GroupResult> loadGroup(GroupRef group);

  /// Where the README's raw text is.
  Uri readmeUrl(RepoRef ref);

  /// [headers], unless the host needs another Accept for raw text.
  Map<String, String> get readmeHeaders => headers;

  @override
  Future<String?> readme(RepoRef ref) async {
    try {
      final res = await send(
        () => client.get(readmeUrl(ref), headers: readmeHeaders),
      );
      return utf8.decode(res.bodyBytes, allowMalformed: true);
    } on _Stop catch (s) {
      if (s.status == 404) return null;
      throw s.error;
    } on Object catch (e) {
      throw _failure(e);
    }
  }

  @override
  Future<FetchResult> fetch(RepoRef ref, {bool allReleases = false}) async {
    try {
      return Fetched(await load(ref, allReleases));
    } on Object catch (e) {
      return FetchFailed(_failure(e));
    }
  }

  @override
  Future<GroupResult> listGroup(GroupRef group) async {
    try {
      return await loadGroup(group);
    } on Object catch (e) {
      final error = _failure(e);
      return GroupResult(
        error: error.kind == HostErrorKind.notFound
            ? const HostError(HostErrorKind.notFound, "can't see this group")
            : error,
      );
    }
  }

  HostError _failure(Object e) => switch (e) {
    _Stop(:final error) => error,
    TimeoutException() => const HostError(
      HostErrorKind.network,
      'the host did not answer in time',
    ),
    http.ClientException(:final message) => HostError(
      HostErrorKind.network,
      'network error: $message',
    ),
    // A certificate or handshake problem is the connection, not the answer.
    TlsException(:final message) => HostError(
      HostErrorKind.network,
      'secure connection failed: $message',
    ),
    // Wrong JSON shape, bad dates, unexpected types: the host changed or
    // answered with something that is not this API.
    _ => _badResponse,
  };

  /// No listing is read past this many pages, in case a host never sends an
  /// empty one.
  static const _maxPages = 100;

  /// Reads [key] from every repo on every page of a listing. [url] already
  /// has a query. Stops at an empty page because hosts cap the page size.
  Future<GroupResult> allLinks(String url, String key) async {
    final links = <String>[];
    for (var page = 1; page <= _maxPages; page++) {
      final repos = (await getJson(Uri.parse('$url&page=$page')))! as List;
      if (repos.isEmpty) break;
      links.addAll(
        repos.cast<Map<String, Object?>>().map((r) => r[key]! as String),
      );
    }
    return GroupResult(links: links);
  }

  /// Raw release JSON. Pages stop at an empty one; 50 fits every host's cap.
  Future<List<Object?>> releaseJson(
    String base,
    bool all, {
    String size = 'per_page',
  }) async {
    if (!all) {
      return (await getJson(Uri.parse('$base/releases?$size=20')))! as List;
    }
    final releases = <Object?>[];
    for (var page = 1; page <= _maxPages; page++) {
      final batch =
          (await getJson(Uri.parse('$base/releases?$size=50&page=$page')))!
              as List;
      if (batch.isEmpty) break;
      releases.addAll(batch);
    }
    return releases;
  }

  Future<Object?> getJson(Uri uri) async =>
      jsonDecode((await send(() => client.get(uri, headers: headers))).body);

  /// Runs [request], which reads [headers] each time, so a retry signs in
  /// with whatever is still usable.
  Future<http.Response> send(Future<http.Response> Function() request) async {
    // Taken before sending: other requests in flight may change it.
    final sentWithToken = signIn != null && !_usingCli;
    final res = await request().timeout(timeout);
    // A 403 can be about one repository; only a 401 is about the token.
    if (res.statusCode == 401 && sentWithToken) {
      if (!_accountRejected) {
        _accountRejected = true;
        onAccountRejected?.call(token!);
      }
      return send(request);
    }
    final error = _statusError(res);
    if (error != null) throw _Stop(error, status: res.statusCode);
    return res;
  }

  /// A refused CLI token is not the saved token's fault.
  bool get _usingCli => false;

  HostError? _statusError(http.Response res) {
    if (res.statusCode >= 200 && res.statusCode < 300) return null;
    final h = res.headers;
    final retryAfter = int.tryParse(h['retry-after'] ?? '');
    // GitHub's primary limit (remaining 0), its secondary limit (retry-after
    // on a 403), and GitLab's 429 with ratelimit-reset.
    final limited =
        res.statusCode == 429 ||
        (res.statusCode == 403 &&
            (h['x-ratelimit-remaining'] == '0' || retryAfter != null));
    if (limited) {
      final reset = int.tryParse(
        h['x-ratelimit-reset'] ?? h['ratelimit-reset'] ?? '',
      );
      return HostError(
        HostErrorKind.rateLimited,
        _rateLimit,
        resetAt: reset != null
            ? DateTime.fromMillisecondsSinceEpoch(reset * 1000, isUtc: true)
            : retryAfter != null
            ? DateTime.now().toUtc().add(Duration(seconds: retryAfter))
            : null,
      );
    }
    return switch (res.statusCode) {
      404 => const HostError(
        HostErrorKind.notFound,
        "can't see this repository",
      ),
      401 ||
      403 => const HostError(HostErrorKind.unauthorized, 'access denied'),
      _ => HostError(
        HostErrorKind.badResponse,
        'host answered ${res.statusCode}',
      ),
    };
  }

  /// GitHub and Forgejo/Gitea share this release shape.
  List<Release> githubStyleReleases(Object? json) => [
    for (final r in (json! as List).cast<Map<String, Object?>>())
      if (r['draft'] != true && r['published_at'] != null)
        Release(
          tag: r['tag_name']! as String,
          publishedAt: DateTime.parse(r['published_at']! as String),
          isPrerelease: r['prerelease'] == true,
          notesMarkdown: r['body'] as String? ?? '',
          assets: [
            for (final a
                in (r['assets'] as List? ?? const [])
                    .cast<Map<String, Object?>>())
              Asset(
                fileName: a['name']! as String,
                sizeBytes: a['size'] as int? ?? 0,
                url: a['browser_download_url'] as String? ?? '',
                sha256: (a['digest'] as String?)?.replaceFirst('sha256:', ''),
                downloads: a['download_count'] as int? ?? 0,
              ),
          ],
        ),
  ];

  List<String> stringList(Object? v) => [
    for (final s in v as List? ?? const []) s as String,
  ];
}

/// api.github.com. 60 requests an hour anonymous, 5,000 with a token.
/// [source] decides when the GitHub CLI's token is used. Without a usable
/// CLI, requests use [token], or stay anonymous without one.
class GitHubApi extends _JsonApi {
  GitHubApi(
    super.client, {
    super.token,
    super.timeout,
    super.onAccountRejected,
    this.source = GitHubSource.api,
    this.readCliToken = readGhToken,
    this.onTokenRejected,
  });

  final GitHubSource source;
  final Future<String?> Function() readCliToken;

  /// GitHub refused the CLI's token. The requests carry on anonymously, so
  /// no error reaches the caller.
  final void Function()? onTokenRejected;

  /// Read at most once per instance. The app builds a new instance for each
  /// check, so signing in to `gh` takes effect on the next one.
  late final _cliToken = readCliToken();
  String? _bearer;

  /// `gh auth token` does not validate, so GitHub may refuse what it returns.
  bool _cliRejected = false;

  @override
  String get userUrl => 'https://api.github.com/user';

  @override
  Uri readmeUrl(RepoRef ref) =>
      Uri.parse('https://api.github.com/repos/${ref.owner}/${ref.name}/readme');

  @override
  Map<String, String> get readmeHeaders => {
    ...headers,
    'Accept': 'application/vnd.github.raw+json',
  };

  @override
  bool get _usingCli => _bearer != null;

  @override
  Map<String, String> get headers {
    final bearer = _bearer ?? signIn;
    return {
      'Accept': 'application/vnd.github+json',
      'X-GitHub-Api-Version': '2022-11-28',
      'User-Agent': 'repo-updater',
      if (bearer != null) 'Authorization': 'Bearer $bearer',
    };
  }

  @override
  Future<http.Response> send(Future<http.Response> Function() request) async {
    if (source == GitHubSource.cli && !_cliRejected) {
      _bearer = await _cliToken;
    }
    // What this request goes out with; others in flight may change _bearer.
    final sent = _bearer;
    try {
      return await super.send(request);
    } on _Stop catch (s) {
      if (s.error.kind == HostErrorKind.unauthorized && sent != null) {
        if (!_cliRejected) {
          _cliRejected = true;
          _bearer = null;
          // A 403 can be about one repository; only a 401 is the token.
          if (s.status == 401) onTokenRejected?.call();
        }
        return send(request);
      }
      if (source != GitHubSource.cliBackup ||
          s.error.kind != HostErrorKind.rateLimited ||
          sent != null ||
          _cliRejected) {
        rethrow;
      }
      _bearer ??= await _cliToken;
      if (_bearer == null) rethrow;
      return send(request);
    }
  }

  @override
  Future<GroupResult> loadGroup(GroupRef group) {
    final starList = group.list;
    if (starList != null) return _loadStarList(group.name, starList);
    final name = Uri.encodeComponent(group.name);
    final list = group.stars ? 'starred' : 'repos';
    return allLinks(
      'https://api.github.com/users/$name/$list?per_page=100',
      'html_url',
    );
  }

  /// [login]'s star lists. Never throws.
  Future<StarListsResult> starLists(String login) async {
    try {
      final (:lists, :stars) = await _starLists(login);
      return StarListsResult(
        lists: [
          for (final l in lists)
            StarList(
              l['name']! as String,
              l['slug']! as String,
              (l['items'] as Map?)?['totalCount'] as int? ?? 0,
            ),
        ],
        stars: stars,
      );
    } on Object catch (e) {
      return StarListsResult(error: _failure(e));
    }
  }

  /// Star lists exist only in GraphQL, which always needs a sign-in.
  Future<({List<Map<String, Object?>> lists, int? stars})> _starLists(
    String login,
  ) async {
    if (source != GitHubSource.api && !_cliRejected) {
      _bearer = await _cliToken;
    }
    if (_bearer == null && signIn == null) {
      // GitHub CLI can't run on a phone.
      throw _Stop(
        HostError(
          HostErrorKind.unauthorized,
          isAndroid
              ? 'star lists need a GitHub sign-in: connect GitHub in Settings'
              : 'star lists need a GitHub sign-in: connect GitHub in '
                    'Settings, or set GitHub requests to GitHub CLI and run '
                    'gh auth login',
        ),
      );
    }
    final found = <Map<String, Object?>>[];
    int? stars;
    String? after;
    for (var page = 0; page < _JsonApi._maxPages; page++) {
      final data = await _graphql(_listsQuery, {
        'login': login,
        'after': ?after,
      });
      final user = data['user']! as Map;
      stars ??= (user['starredRepositories'] as Map?)?['totalCount'] as int?;
      final lists = user['lists']! as Map;
      found.addAll((lists['nodes']! as List).cast<Map<String, Object?>>());
      final info = lists['pageInfo'] as Map?;
      if (info?['hasNextPage'] != true) break;
      after = info!['endCursor'] as String?;
    }
    return (lists: found, stars: stars);
  }

  Future<GroupResult> _loadStarList(String login, String slug) async {
    final match = (await _starLists(
      login,
    )).lists.where((l) => l['slug'] == slug).firstOrNull;
    if (match == null) {
      throw const _Stop(HostError(HostErrorKind.notFound, 'no such list'));
    }
    final links = <String>[];
    String? after;
    while (true) {
      final page = await _graphql(_listItemsQuery, {
        'id': match['id'],
        'after': after,
      });
      final items = (page['node']! as Map)['items']! as Map;
      for (final item in items['nodes']! as List) {
        // A list can also hold things that are not repositories.
        final url = (item as Map)['url'];
        if (url is String) links.add(url);
      }
      final info = items['pageInfo']! as Map;
      if (info['hasNextPage'] != true) {
        return GroupResult(links: links, name: match['name']! as String);
      }
      after = info['endCursor']! as String;
    }
  }

  Future<Map<String, Object?>> _graphql(
    String query,
    Map<String, Object?> variables,
  ) async {
    final res = await send(
      () => client.post(
        Uri.parse('https://api.github.com/graphql'),
        headers: headers,
        body: jsonEncode({'query': query, 'variables': variables}),
      ),
    );
    final json = jsonDecode(res.body) as Map<String, Object?>;
    // GraphQL reports most failures in a 200 answer.
    final errors = json['errors'] as List? ?? const [];
    if (errors.isNotEmpty) {
      throw _Stop(switch ((errors.first as Map)['type']) {
        'NOT_FOUND' => const HostError(HostErrorKind.notFound, 'not found'),
        'RATE_LIMITED' => const HostError(
          HostErrorKind.rateLimited,
          _rateLimit,
        ),
        _ => _badResponse,
      });
    }
    return (json['data']! as Map).cast<String, Object?>();
  }

  static const _listsQuery = r'''
query($login: String!, $after: String) {
  user(login: $login) {
    starredRepositories { totalCount }
    lists(first: 100, after: $after) {
      pageInfo { hasNextPage endCursor }
      nodes { id name slug items { totalCount } }
    }
  }
}''';

  static const _listItemsQuery = r'''
query($id: ID!, $after: String) {
  node(id: $id) {
    ... on UserList {
      items(first: 100, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes { ... on Repository { url } }
      }
    }
  }
}''';

  @override
  Future<RepoInfo> load(RepoRef ref, bool allReleases) async {
    final base = 'https://api.github.com/repos/${ref.owner}/${ref.name}';
    final r = await getJson(Uri.parse(base)) as Map<String, Object?>;
    final releases = await releaseJson(base, allReleases);
    return RepoInfo(
      stars: r['stargazers_count'] as int? ?? 0,
      description: r['description'] as String?,
      topics: stringList(r['topics']),
      archived: r['archived'] == true,
      owner: (r['owner'] as Map?)?['login'] as String?,
      releases: githubStyleReleases(releases),
    );
  }
}

/// codeberg.org, or the Forgejo/Gitea server a link names.
class ForgejoApi extends _JsonApi {
  ForgejoApi(
    super.client, {
    super.token,
    super.timeout,
    super.onAccountRejected,
  });

  static const _home = 'https://codeberg.org';

  /// codeberg.org, or the self-hosted server [ref] names. Give a client used
  /// for self-hosted servers no token: it would go to every one of them.
  String _base(RepoRef ref) =>
      ref.server == null ? _home : 'https://${ref.server}';

  @override
  String get userUrl => '$_home/api/v1/user';

  // README.md only, other names (README.rst, readme.md) need a
  // directory listing first.
  @override
  Uri readmeUrl(RepoRef ref) => Uri.parse(
    '${_base(ref)}/api/v1/repos/${ref.owner}/${ref.name}/raw/README.md',
  );

  @override
  Map<String, String> get headers => {
    'Accept': 'application/json',
    'User-Agent': 'repo-updater',
    if (signIn != null) 'Authorization': 'token $signIn',
  };

  @override
  Future<GroupResult> loadGroup(GroupRef group) => allLinks(
    '$_home/api/v1/users/${Uri.encodeComponent(group.name)}/repos?limit=50',
    'html_url',
  );

  @override
  Future<RepoInfo> load(RepoRef ref, bool allReleases) async {
    final base = '${_base(ref)}/api/v1/repos/${ref.owner}/${ref.name}';
    final r = await getJson(Uri.parse(base)) as Map<String, Object?>;
    final releases = await releaseJson(base, allReleases, size: 'limit');
    return RepoInfo(
      stars: r['stars_count'] as int? ?? 0,
      description: r['description'] as String?,
      topics: stringList(r['topics']),
      archived: r['archived'] == true,
      owner: (r['owner'] as Map?)?['login'] as String?,
      releases: githubStyleReleases(releases),
    );
  }
}

/// gitlab.com. Groups and subgroups are part of the project path.
class GitLabApi extends _JsonApi {
  GitLabApi(
    super.client, {
    super.token,
    super.timeout,
    super.onAccountRejected,
  });

  static const _home = 'https://gitlab.com';

  @override
  String get userUrl => '$_home/api/v4/user';

  // README.md only, like Forgejo.
  @override
  Uri readmeUrl(RepoRef ref) => Uri.parse(
    '$_home/api/v4/projects/${_projectId(ref)}'
    '/repository/files/README.md/raw',
  );

  @override
  String get loginField => 'username';

  @override
  Map<String, String> get headers => {
    'Accept': 'application/json',
    'User-Agent': 'repo-updater',
    // Not PRIVATE-TOKEN: a redirect to another host would carry it along.
    if (signIn != null) 'Authorization': 'Bearer $signIn',
  };

  @override
  Future<GroupResult> loadGroup(GroupRef group) => allLinks(
    '$_home/api/v4/groups/${Uri.encodeComponent(group.name)}/projects'
        '?include_subgroups=true&with_shared=false&per_page=100',
    'web_url',
  );

  @override
  Future<RepoInfo> load(RepoRef ref, bool allReleases) async {
    final id = _projectId(ref);
    final base = '$_home/api/v4/projects/$id';
    final r = await getJson(Uri.parse(base)) as Map<String, Object?>;
    final releases = await releaseJson(base, allReleases);
    return RepoInfo(
      stars: r['star_count'] as int? ?? 0,
      description: r['description'] as String?,
      topics: stringList(r['topics']),
      archived: r['archived'] == true,
      owner: (r['namespace'] as Map?)?['full_path'] as String?,
      releases: [
        for (final rel in releases.cast<Map<String, Object?>>())
          if (rel['upcoming_release'] != true)
            Release(
              tag: rel['tag_name']! as String,
              publishedAt: DateTime.parse(
                (rel['released_at'] ?? rel['created_at'])! as String,
              ),
              notesMarkdown: rel['description'] as String? ?? '',
              assets: [
                for (final l
                    in ((rel['assets'] as Map?)?['links'] as List? ?? const [])
                        .cast<Map<String, Object?>>())
                  Asset(
                    fileName: _linkFileName(
                      l['name']! as String,
                      l['url'] as String? ?? '',
                    ),
                    sizeBytes: 0,
                    url: (l['direct_asset_url'] ?? l['url'])! as String,
                  ),
              ],
            ),
      ],
    );
  }
}
