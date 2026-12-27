import '../models/project.dart';

/// Where a repository lives: host plus path.
class RepoRef {
  const RepoRef(this.host, this.owner, this.name, {this.server});

  final Host host;

  /// The self-hosted server's domain (with any port), for [Host.forgejo].
  final String? server;

  /// Owner, or a group path on GitLab (`group/subgroup`).
  final String owner;
  final String name;

  String get id =>
      '${host.name}:${server == null ? '' : '$server/'}$owner/$name';

  @override
  bool operator ==(Object other) =>
      other is RepoRef &&
      other.host == host &&
      other.server == server &&
      other.owner.toLowerCase() == owner.toLowerCase() &&
      other.name.toLowerCase() == name.toLowerCase();

  @override
  int get hashCode =>
      Object.hash(host, server, owner.toLowerCase(), name.toLowerCase());

  @override
  String toString() => id;
}

/// A user, organization or group whose repositories become one folder.
/// [stars] means the user's starred repositories, and
/// [list] the slug of one of the user's GitHub star lists.
class GroupRef {
  const GroupRef(this.host, this.name, {this.stars = false, this.list});

  final Host host;

  /// User or organization, or a group path on GitLab (`group/subgroup`).
  final String name;
  final bool stars;
  final String? list;

  /// Used when the host does not name the group itself.
  String get folderName => stars ? '$name stars' : name;

  @override
  bool operator ==(Object other) =>
      other is GroupRef &&
      other.host == host &&
      other.name.toLowerCase() == name.toLowerCase() &&
      other.stars == stars &&
      other.list == list;

  @override
  int get hashCode => Object.hash(host, name.toLowerCase(), stars, list);
}

/// The links in [text], one per line or separated by spaces or commas.
List<String> splitLinks(String text) =>
    text.split(RegExp(r'[\s,]+')).where((t) => t.isNotEmpty).toList();

/// The repository, user and group links in text another app shared, such as
/// a title followed by a link. The words around them are dropped: as pasted
/// text, each would be tried as `owner/repo` shorthand.
List<String> sharedLinks(String text) => splitLinks(text)
    // A link may be glued to what comes before it, as in `[name](https://…)`.
    .map((t) => RegExp(r'https?://.*').stringMatch(t) ?? t)
    .map((t) => t.replaceAll(RegExp(r'''^[(<\["'“]+|[.;:!?)>\]"'”]+$'''), ''))
    .where(
      (t) => _looksLikeUrl(t) && (parseGroupRef(t) ?? parseRepoRef(t)) != null,
    )
    .toSet()
    .toList();

const _hosts = {
  'github.com': Host.github,
  'gitlab.com': Host.gitlab,
  'codeberg.org': Host.codeberg,
};

/// Old GitLab page names that may follow a project path without `/-/`.
const _gitlabPages = {
  'tree',
  'blob',
  'tags',
  'issues',
  'merge_requests',
  'releases',
  'wikis',
  'commits',
};

/// Parses a repo link or `owner/repo` shorthand (assumed GitHub). Extra path
/// after the repo (`/releases`, `/pull/5`, `/tree/main`) is ignored. Returns
/// null for anything that is not a repository link.
RepoRef? parseRepoRef(String input) {
  var text = input.trim();
  if (text.endsWith('/')) text = text.substring(0, text.length - 1);
  if (text.endsWith('.git')) text = text.substring(0, text.length - 4);
  if (text.isEmpty) return null;

  if (!_looksLikeUrl(text)) {
    final m = RegExp(r'^([\w.-]+)/([\w.-]+)$').firstMatch(text);
    return m == null ? null : RepoRef(Host.github, m[1]!, m[2]!);
  }

  final link = _parseLink(text);
  if (link == null) return null;
  final (host, uri) = link;
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();

  // The characters a host allows in a name, as in the shorthand above.
  final named = RegExp(r'^[\w.-]+$').hasMatch;
  if (host != Host.gitlab) {
    // GitHub and Forgejo repos are always exactly owner/name.
    return segments.length < 2 || !segments.take(2).every(named)
        ? null
        : RepoRef(host, segments[0], segments[1], server: _server(host, uri));
  }
  final path = <String>[];
  for (final (i, s) in segments.indexed) {
    if (s == '-' || (i >= 2 && _gitlabPages.contains(s))) break;
    path.add(s);
  }
  if (path.length < 2 || !path.every(named)) return null;
  return RepoRef(host, path.sublist(0, path.length - 1).join('/'), path.last);
}

/// Parses a link to a user, organization or group, or a GitHub stars page or
/// star list. Returns null for anything else. `gitlab.com/a/b` stays a repo link; a
/// GitLab subgroup needs its `gitlab.com/groups/a/b` form.
GroupRef? parseGroupRef(String input) {
  final text = input.trim();
  if (!_looksLikeUrl(text)) return null;
  final link = _parseLink(text);
  if (link == null) return null;
  final (host, uri) = link;
  // No group import from self-hosted servers yet.
  if (host == Host.forgejo) return null;
  final s = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (host == Host.github &&
      s.length >= 4 &&
      s.first == 'stars' &&
      s[2] == 'lists') {
    return GroupRef(host, s[1], list: s[3]);
  }
  if (host == Host.github && s.length == 2 && s.first == 'stars') {
    return GroupRef(host, s[1], stars: true);
  }
  if (host == Host.github && s.length >= 2 && s.first == 'orgs') {
    return GroupRef(host, s[1]);
  }
  if (host == Host.gitlab && s.length >= 2 && s.first == 'groups') {
    return GroupRef(host, s.skip(1).takeWhile((x) => x != '-').join('/'));
  }
  if (s.length != 1) return null;
  return GroupRef(
    host,
    s.single,
    stars: host == Host.github && uri.queryParameters['tab'] == 'stars',
  );
}

bool _looksLikeUrl(String text) =>
    text.contains('://') || text.split('/').first.contains('.');

/// The host and URL of a link. A full link (with `://`) to a domain the app
/// does not know is taken as a self-hosted Forgejo or Gitea server; adding it
/// asks that server, which rejects anything else. Bare `x.y/a/b` text stays
/// limited to known hosts, so pasted prose doesn't reach random servers.
(Host, Uri)? _parseLink(String text) {
  final full = text.contains('://');
  final uri = Uri.tryParse(full ? text : 'https://$text');
  if (uri == null || uri.host.isEmpty) return null;
  final host = _hosts[_domain(uri)] ?? (full ? Host.forgejo : null);
  return host == null ? null : (host, uri);
}

String _domain(Uri uri) => uri.host.replaceFirst(RegExp(r'^www\.'), '');

// Always https; store the scheme if a plain-http server needs it.
String? _server(Host host, Uri uri) => host != Host.forgejo
    ? null
    : uri.hasPort
    ? '${_domain(uri)}:${uri.port}'
    : _domain(uri);

/// Where [p] lives on its host.
RepoRef refOf(Project p) => RepoRef(p.host, p.owner, p.name, server: p.server);

/// The project's page on its host.
String repoUrl(Project p) {
  final domain =
      p.server ?? _hosts.entries.firstWhere((e) => e.value == p.host).key;
  return 'https://$domain/${p.owner}/${p.name}';
}
