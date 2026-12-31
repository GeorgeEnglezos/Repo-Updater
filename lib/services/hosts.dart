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
/// user takes it as their sign-in during setup. Every check waits for this,
/// so a `gh` that hangs gets less time than other tools.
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

/// A token to ask a host with, and what to do once the host calls it dead.
typedef _SignIn = ({String token, void Function() onDead});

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

enum HostErrorKind {
  notFound,
  unauthorized,
  rateLimited,
  network,

  /// The host was reached, but has a failure of its own.
  outage,
  badResponse,
}

/// A failed fetch, with what the UI needs to explain it.
class HostError {
  const HostError(this.kind, this.message, {this.resetAt});

  final HostErrorKind kind;
  final String message;

  /// When a rate limit lifts, if the host said.
  final DateTime? resetAt;

  /// The host gave no usable answer to any question right now.
  bool get noAnswer =>
      kind == HostErrorKind.network || kind == HostErrorKind.outage;

  /// Says nothing about the repository itself, only about right now.
  bool get temporary => noAnswer || kind == HostErrorKind.rateLimited;

  /// What happened and what to do, for the user. [message] is the raw text,
  /// kept for details.
  String get plain => switch (kind) {
    HostErrorKind.network =>
      "Couldn't reach the host. Check your connection, then try again.",
    HostErrorKind.outage => 'The host is having problems. Try again later.',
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
  const GroupResult({
    this.links = const [],
    this.error,
    this.name,
    this.cutShort = false,
  });

  final List<String> links;

  /// The group is larger than what is read of one, so [links] is a part.
  final bool cutShort;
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

/// A repository a search found.
class RepoHit {
  const RepoHit({
    required this.ref,
    required this.stars,
    this.description = '',
    this.archived = false,
    this.picture,
    this.files,
  });

  final RepoRef ref;
  final int stars;
  final String description;
  final bool archived;

  /// The address of the owner's picture.
  final String? picture;

  /// The file names of each of its newest releases, or null when they could
  /// not be read.
  final List<List<String>>? files;
}

/// What a search found, or why it found nothing.
typedef SearchResult = ({List<RepoHit> hits, HostError? error});

/// A host whose repositories can be searched. Never throws.
abstract interface class RepoSearch {
  Future<SearchResult> search(String words);
}

/// Thrown inside a fetch to stop early; [_JsonApi.fetch] turns it into a
/// [FetchFailed]. Never leaves this file.
class _Stop implements Exception {
  const _Stop(this.error, {this.status, this.signedIn = false});
  final HostError error;
  final int? status;

  /// The host that answered had been given a token.
  final bool signedIn;
}

/// Shared HTTP plumbing: auth, timeouts, status mapping, decoding. Each
/// host only describes its URLs and JSON shape in [load].
abstract class _JsonApi implements HostApi, RepoSearch {
  _JsonApi(
    this.client, {
    String? token,
    this.timeout = const Duration(seconds: 20),
    this.onAccountRejected,
  }) : savedToken = token;

  final http.Client client;

  /// The user's sign-in from Settings.
  final String? savedToken;
  final Duration timeout;

  /// The host called [savedToken] dead. Requests carry on without it, so no
  /// error reaches the caller.
  final void Function(String token)? onAccountRejected;
  bool _accountRejected = false;

  /// The host's limit for requests without a sign-in is used up.
  bool _signedOutLimited = false;

  /// The sign-ins still usable, in the order [send] tries them.
  Future<List<_SignIn>> _signIns() async => [
    if (savedToken case final token? when !_accountRejected)
      (
        token: token,
        onDead: () {
          // Requests in flight together each hear of it.
          if (_accountRejected) return;
          _accountRejected = true;
          onAccountRejected?.call(token);
        },
      ),
  ];

  /// The only origin a token is sent to.
  String get home;

  /// How [home] wants its token.
  String get tokenScheme => 'Bearer';

  /// For every request. The sign-in is not among them: [_follow] adds it.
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

  Future<List<RepoHit>> _search(String words);

  @override
  Future<SearchResult> search(String words) async {
    try {
      return (hits: await _search(words), error: null);
    } on Object catch (e) {
      return (hits: const <RepoHit>[], error: _failure(e));
    }
  }

  /// The file names of each release at [url]. Null when they can't be read:
  /// the repository is worth showing anyway.
  Future<List<List<String>>?> _newestFiles(String url) async {
    try {
      return [
        for (final r in githubStyleReleases(await getJson(Uri.parse(url))))
          [for (final a in r.assets) a.fileName],
      ];
    } on Object {
      return null;
    }
  }

  Future<GroupResult> loadGroup(GroupRef group);

  /// Where the README's raw text is.
  Uri readmeUrl(RepoRef ref);

  /// The Accept for raw text, when the host needs another one for it.
  String? get readmeAccept => null;

  @override
  Future<String?> readme(RepoRef ref) async {
    try {
      final res = await send(readmeUrl(ref), accept: readmeAccept);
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
      if (repos.isEmpty) return GroupResult(links: links);
      links.addAll(
        repos.cast<Map<String, Object?>>().map((r) => r[key]! as String),
      );
    }
    return GroupResult(links: links, cutShort: true);
  }

  /// Raw release JSON. Pages stop at an empty one; 50 fits every host's cap.
  Future<List<Object?>> releaseJson(
    String base,
    bool all, {
    String size = 'per_page',
  }) async {
    if (!all) {
      final newest =
          (await getJson(Uri.parse('$base/releases?$size=$_newest')))! as List;
      final stable = await _stableBehind(base, newest);
      return [...newest, ?stable];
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

  /// How many releases a check reads.
  static const _newest = 20;

  /// The latest stable release, when a repo with frequent test builds pushed it
  /// past the [newest] ones. Null when it isn't, or there is none.
  Future<Object?> _stableBehind(String base, List<Object?> newest) async {
    // GitLab marks no pre-releases, so its releases are all stable here.
    final onlyTests = newest.cast<Map<String, Object?>>().every(
      (r) => r['prerelease'] == true || r['draft'] == true,
    );
    if (newest.length < _newest || !onlyTests) return null;
    try {
      return await getJson(Uri.parse('$base/releases/latest'));
    } on _Stop catch (s) {
      if (s.error.kind == HostErrorKind.notFound) return null;
      rethrow;
    }
  }

  Future<Object?> getJson(Uri url) async => jsonDecode((await send(url)).body);

  /// Asks [url] with each of [_signIns] in turn, then signed out. The first
  /// answer that is not about the sign-in ends it. With a [body] it posts
  /// that.
  Future<http.Response> send(Uri url, {String? accept, String? body}) async {
    _Stop? refusal;
    for (final (:token, :onDead) in await _signIns()) {
      try {
        return await _sendAs(token, url, accept: accept, body: body);
      } on _Stop catch (s) {
        if (s.signedIn && s.status == 401) {
          onDead();
        } else if (s.signedIn && s.error.kind == HostErrorKind.unauthorized) {
          // A 403 is about what was asked, as when an organization takes no
          // tokens. The token stays good for the rest.
          refusal = s;
        } else {
          throw _worthSaying(s, refusal);
        }
      }
    }
    // The signed-out limit is small: not spent on a refusal once used up.
    if (refusal != null && _signedOutLimited) throw refusal;
    try {
      return await _sendAs(null, url, accept: accept, body: body);
    } on _Stop catch (s) {
      if (s.error.kind == HostErrorKind.rateLimited) _signedOutLimited = true;
      throw _worthSaying(s, refusal);
    }
  }

  /// What to report once [last] ends a request that may have met a [refusal]
  /// first. A refusal wins: the rate limit of the sign-in tried after it, say,
  /// would stop the check for every other project. It doesn't win over no
  /// answer at all, which passes and proves nothing.
  _Stop _worthSaying(_Stop last, _Stop? refusal) =>
      refusal == null || last.error.noAnswer ? last : refusal;

  /// Asks [url] with [token]. Any answer but a good one is a [_Stop].
  Future<http.Response> _sendAs(
    String? token,
    Uri url, {
    String? accept,
    String? body,
  }) async {
    final (res, signedIn) = await _follow(
      token,
      url,
      accept: accept,
      body: body,
    ).timeout(timeout);
    final error = _statusError(res);
    if (error == null) return res;
    throw _Stop(error, status: res.statusCode, signedIn: signedIn);
  }

  /// The one place a token is attached, and only for [home]. Redirects are
  /// followed here, so every address on the way is held to that. Also says
  /// whether the last one got the token.
  Future<(http.Response, bool)> _follow(
    String? token,
    Uri url, {
    String? accept,
    String? body,
  }) async {
    var to = url;
    for (var hops = 0; ; hops++) {
      final signedIn = token != null && to.origin == home;
      final request = http.Request(body == null ? 'GET' : 'POST', to)
        ..followRedirects = false
        ..headers.addAll({
          ...headers,
          'Accept': ?accept,
          if (signedIn) 'Authorization': '$tokenScheme $token',
        });
      if (body != null) request.body = body;
      final res = await http.Response.fromStream(await client.send(request));
      final next = res.headers['location'];
      if (next == null ||
          body != null ||
          hops == 5 ||
          !const {301, 302, 303, 307, 308}.contains(res.statusCode)) {
        return (res, signedIn);
      }
      to = to.resolve(next);
    }
  }

  HostError? _statusError(http.Response res) {
    if (res.statusCode >= 200 && res.statusCode < 300) return null;
    final h = res.headers;
    final retryAfter = int.tryParse(h['retry-after'] ?? '');
    // GitHub's primary limit (remaining 0), its secondary limit (a 403 with
    // retry-after, or only words for it), and GitLab's 429 with
    // ratelimit-reset.
    final limited =
        res.statusCode == 429 ||
        (res.statusCode == 403 &&
            (h['x-ratelimit-remaining'] == '0' ||
                retryAfter != null ||
                res.body.toLowerCase().contains('rate limit')));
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
      final code => HostError(
        code >= 500 ? HostErrorKind.outage : HostErrorKind.badResponse,
        'host answered $code',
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
/// CLI, requests use [savedToken], or stay anonymous without one.
class GitHubApi extends _JsonApi {
  GitHubApi(
    super.client, {
    super.token,
    super.timeout,
    super.onAccountRejected,
    this.source = GitHubSource.api,
    this.readCliToken = readGhToken,
    this.onTokenRejected,
  }) : _cliFirst = source == GitHubSource.cli;

  final GitHubSource source;
  final Future<String?> Function() readCliToken;

  /// GitHub called the CLI's token dead. The requests carry on without it, so
  /// no error reaches the caller.
  final void Function()? onTokenRejected;

  /// Read at most once per instance. The app builds a new instance for each
  /// check, so signing in to `gh` takes effect on the next one.
  late final _readCliToken = readCliToken();

  /// `gh auth token` does not validate, so GitHub may refuse what it returns.
  bool _cliRejected = false;

  /// Whether the CLI's token is asked with, before any other. As a backup it
  /// is from the first rate limit on.
  bool _cliFirst;

  Future<String?> get _cliToken async =>
      _cliRejected ? null : await _readCliToken;

  @override
  String get home => 'https://api.github.com';

  @override
  String get userUrl => '$home/user';

  @override
  Uri readmeUrl(RepoRef ref) =>
      Uri.parse('$home/repos/${ref.owner}/${ref.name}/readme');

  @override
  String get readmeAccept => 'application/vnd.github.raw+json';

  @override
  Map<String, String> get headers => const {
    'Accept': 'application/vnd.github+json',
    'X-GitHub-Api-Version': '2022-11-28',
    'User-Agent': 'repo-updater',
  };

  @override
  Future<List<_SignIn>> _signIns() async => [
    if (_cliFirst)
      if (await _cliToken case final token?)
        (
          token: token,
          onDead: () {
            // Requests in flight together each hear of it.
            if (_cliRejected) return;
            _cliRejected = true;
            onTokenRejected?.call();
          },
        ),
    ...await super._signIns(),
  ];

  /// As a backup, the CLI's token joins once the others are rate limited.
  @override
  Future<http.Response> send(Uri url, {String? accept, String? body}) async {
    final joined = _cliFirst;
    try {
      return await super.send(url, accept: accept, body: body);
    } on _Stop catch (s) {
      if (joined ||
          source != GitHubSource.cliBackup ||
          s.error.kind != HostErrorKind.rateLimited ||
          await _cliToken == null) {
        rethrow;
      }
    }
    _cliFirst = true;
    return super.send(url, accept: accept, body: body);
  }

  @override
  Future<GroupResult> loadGroup(GroupRef group) {
    final starList = group.list;
    if (starList != null) return _loadStarList(group.name, starList);
    final name = Uri.encodeComponent(group.name);
    final list = group.stars ? 'starred' : 'repos';
    return allLinks('$home/users/$name/$list?per_page=100', 'html_url');
  }

  /// Signed in, one request answers for the repositories and their files.
  /// Without, each repository's files take one of the 60 an hour, so fewer
  /// are read.
  @override
  Future<List<RepoHit>> _search(String words) async {
    // As a backup it would only join after the many requests it can save.
    if (source != GitHubSource.api && savedToken == null) _cliFirst = true;
    if ((await _signIns()).isNotEmpty) {
      try {
        return await _searchSignedIn(words);
      } on _Stop catch (s) {
        // A sign-in that turned out dead, or can't see one of the results,
        // leaves the plain search.
        if (s.error.temporary && (await _signIns()).isNotEmpty) rethrow;
      }
    }
    final found =
        await getJson(
              Uri.parse(
                '$home/search/repositories?per_page=10'
                '&q=${Uri.encodeQueryComponent(words)}',
              ),
            )
            as Map<String, Object?>;
    return Future.wait([
      for (final r in (found['items']! as List).cast<Map<String, Object?>>())
        () async {
          final owner = r['owner']! as Map;
          final ref = RepoRef(
            Host.github,
            owner['login']! as String,
            r['name']! as String,
          );
          return RepoHit(
            ref: ref,
            stars: r['stargazers_count'] as int? ?? 0,
            description: r['description'] as String? ?? '',
            archived: r['archived'] == true,
            picture: owner['avatar_url'] as String?,
            files: await _newestFiles(
              '$home/repos/${ref.owner}/${ref.name}/releases?per_page=5',
            ),
          );
        }(),
    ]);
  }

  Future<List<RepoHit>> _searchSignedIn(String words) async {
    final data = await _graphql(_searchQuery, {'words': words});
    return [
      for (final r in ((data['search']! as Map)['nodes']! as List))
        if (r case {
          'name': final String name,
          'owner': {'login': final String owner, 'avatarUrl': final picture},
        })
          RepoHit(
            ref: RepoRef(Host.github, owner, name),
            stars: r['stargazerCount'] as int? ?? 0,
            description: r['description'] as String? ?? '',
            archived: r['isArchived'] == true,
            picture: picture as String?,
            files: switch (r['latestRelease']) {
              {'releaseAssets': {'nodes': final List<Object?> files}} => [
                [for (final f in files) (f! as Map)['name']! as String],
              ],
              // Only test builds: asking for those too takes twice as long.
              _
                  when ((r['releases'] as Map?)?['totalCount'] as int? ?? 0) >
                      0 =>
                null,
              _ => const [],
            },
          ),
    ];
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
    if (source != GitHubSource.api) _cliFirst = true;
    if ((await _signIns()).isEmpty) {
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
    final name = match['name']! as String;
    final links = <String>[];
    String? after;
    for (var page = 0; page < _JsonApi._maxPages; page++) {
      final data = await _graphql(_listItemsQuery, {
        'id': match['id'],
        'after': after,
      });
      final items = (data['node']! as Map)['items']! as Map;
      for (final item in items['nodes']! as List) {
        // A list can also hold things that are not repositories.
        final url = (item as Map)['url'];
        if (url is String) links.add(url);
      }
      final info = items['pageInfo']! as Map;
      if (info['hasNextPage'] != true) {
        return GroupResult(links: links, name: name);
      }
      after = info['endCursor']! as String;
    }
    return GroupResult(links: links, name: name, cutShort: true);
  }

  Future<Map<String, Object?>> _graphql(
    String query,
    Map<String, Object?> variables,
  ) async {
    final res = await send(
      Uri.parse('$home/graphql'),
      body: jsonEncode({'query': query, 'variables': variables}),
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

  static const _searchQuery = r'''
query($words: String!) {
  search(query: $words, type: REPOSITORY, first: 30) {
    nodes {
      ... on Repository {
        name
        owner { login avatarUrl(size: 96) }
        description
        stargazerCount
        isArchived
        latestRelease { releaseAssets(first: 100) { nodes { name } } }
        releases { totalCount }
      }
    }
  }
}''';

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
    final base = '$home/repos/${ref.owner}/${ref.name}';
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

  @override
  String get home => 'https://codeberg.org';

  @override
  String get tokenScheme => 'token';

  /// codeberg.org, or the self-hosted server [ref] names.
  String _base(RepoRef ref) =>
      ref.server == null ? home : 'https://${ref.server}';

  @override
  String get userUrl => '$home/api/v1/user';

  // README.md only, other names (README.rst, readme.md) need a
  // directory listing first.
  @override
  Uri readmeUrl(RepoRef ref) => Uri.parse(
    '${_base(ref)}/api/v1/repos/${ref.owner}/${ref.name}/raw/README.md',
  );

  @override
  Map<String, String> get headers => const {
    'Accept': 'application/json',
    'User-Agent': 'repo-updater',
  };

  @override
  Future<GroupResult> loadGroup(GroupRef group) => allLinks(
    '$home/api/v1/users/${Uri.encodeComponent(group.name)}/repos?limit=50',
    'html_url',
  );

  @override
  Future<List<RepoHit>> _search(String words) async {
    final found =
        await getJson(
              Uri.parse(
                '$home/api/v1/repos/search?sort=stars&order=desc&limit=10'
                '&q=${Uri.encodeQueryComponent(words)}',
              ),
            )
            as Map<String, Object?>;
    return Future.wait([
      for (final r in (found['data']! as List).cast<Map<String, Object?>>())
        () async {
          final owner = r['owner']! as Map;
          final login = owner['login']! as String;
          final name = r['name']! as String;
          final own = r['avatar_url'] as String? ?? '';
          return RepoHit(
            ref: RepoRef(Host.codeberg, login, name),
            stars: r['stars_count'] as int? ?? 0,
            description: r['description'] as String? ?? '',
            archived: r['archived'] == true,
            picture: own.isEmpty ? owner['avatar_url'] as String? : own,
            files: r['release_counter'] == 0
                ? const []
                : await _newestFiles(
                    '$home/api/v1/repos/$login/$name/releases?limit=5',
                  ),
          );
        }(),
    ]);
  }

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

  @override
  String get home => 'https://gitlab.com';

  @override
  String get userUrl => '$home/api/v4/user';

  // README.md only, like Forgejo.
  @override
  Uri readmeUrl(RepoRef ref) => Uri.parse(
    '$home/api/v4/projects/${_projectId(ref)}'
    '/repository/files/README.md/raw',
  );

  @override
  String get loginField => 'username';

  @override
  Map<String, String> get headers => const {
    'Accept': 'application/json',
    'User-Agent': 'repo-updater',
  };

  @override
  Future<GroupResult> loadGroup(GroupRef group) => allLinks(
    '$home/api/v4/groups/${Uri.encodeComponent(group.name)}/projects'
        '?include_subgroups=true&with_shared=false&per_page=100',
    'web_url',
  );

  /// One request answers for the projects and their files. It goes without
  /// the sign-in: GraphQL calls a token that may not read the API dead, though
  /// it is good for the rest.
  @override
  Future<List<RepoHit>> _search(String words) async {
    final answer = await _sendAs(
      null,
      Uri.parse('$home/api/graphql').replace(
        queryParameters: {
          'query': _searchQuery,
          'variables': jsonEncode({'words': words}),
        },
      ),
    );
    final json = jsonDecode(answer.body) as Map<String, Object?>;
    final projects = (json['data']! as Map)['projects']! as Map;
    return [
      for (final p in (projects['nodes']! as List).cast<Map<String, Object?>>())
        if ((p['fullPath']! as String).split('/') case [
          ...final owner,
          final name,
        ])
          RepoHit(
            ref: RepoRef(Host.gitlab, owner.join('/'), name),
            stars: p['starCount'] as int? ?? 0,
            description: p['description'] as String? ?? '',
            archived: p['archived'] == true,
            picture: p['avatarUrl'] as String?,
            files: _filesIn(p['releases']),
          ),
    ];
  }

  /// Null when the project shows its releases to members only.
  static List<List<String>>? _filesIn(Object? releases) => releases is! Map
      ? null
      : [
          for (final r in releases['nodes']! as List)
            if (r case {
              'upcomingRelease': != true,
              'assets': {'links': {'nodes': final List<Object?> links}},
            })
              [
                for (final l in links.cast<Map<Object?, Object?>>())
                  _linkFileName(
                    l['name']! as String,
                    l['url'] as String? ?? '',
                  ),
              ],
        ];

  static const _searchQuery = r'''
query($words: String!) {
  projects(search: $words, sort: "stars_desc", first: 20) {
    nodes {
      fullPath
      starCount
      archived
      description
      avatarUrl
      releases(first: 3) {
        nodes {
          upcomingRelease
          assets { links { nodes { name url } } }
        }
      }
    }
  }
}''';

  @override
  Future<RepoInfo> load(RepoRef ref, bool allReleases) async {
    final id = _projectId(ref);
    final base = '$home/api/v4/projects/$id';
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
