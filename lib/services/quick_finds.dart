import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show AssetBundle;
import 'package:http/http.dart' as http;

import '../models/project.dart';
import 'app_state.dart';
import 'asset_picker.dart';
import 'hosts.dart' show HostError, HostErrorKind, RepoHit;
import 'repo_ref.dart';
import 'self_update.dart' show selfRepo;
import 'settings.dart';

/// The OS ids a list may name, in the order the script writes them.
const quickFindPlatforms = [Os.windows, Os.linux, Os.macos, Os.android];

/// The OS ids a repository has files for, from the file names of each of its
/// newest releases.
List<String> platformsIn(List<List<String>> releases) => [
  for (final os in quickFindPlatforms)
    if (releases.any(
      (files) =>
          pickAsset([
            for (final f in files) Asset(fileName: f, sizeBytes: 0),
          ], targetFor(os)).candidates.any(
            (a) =>
                _isFor(os, a.fileName) &&
                // Beside an APK, an archive that names no OS is not an app.
                !(os == Os.windows &&
                    files.any((f) => f.toLowerCase().endsWith('.apk')) &&
                    _namesNone(a.fileName)),
          ),
    ))
      os,
];

bool _namesNone(String fileName) =>
    archiveTypes.any(fileName.toLowerCase().endsWith) &&
    assetOs(fileName) == null;

/// The picker takes an archive that names no OS for any of them. Most are
/// Windows builds or plain source, so Linux and macOS want to be named.
bool _isFor(String os, String fileName) {
  final name = fileName.toLowerCase();
  if (os == Os.windows || os == Os.android) return true;
  if (!archiveTypes.any(name.endsWith)) return true;
  // As a .zip, or a tar that names no OS would count as Linux.
  final tar = tarTypes.where(name.endsWith).firstOrNull;
  return assetOs(
        tar == null
            ? name
            : '${name.substring(0, name.length - tar.length)}.zip',
      ) ==
      os;
}

/// A project's own description on one line, without `:emoji:` codes.
String plainDescription(String? text) => (text ?? '')
    .replaceAll(RegExp(r':[a-z][a-z0-9_+-]*:'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// One repository in a group.
class QuickFind {
  const QuickFind({
    required this.link,
    required this.ref,
    required this.name,
    required this.about,
    required this.platforms,
    this.description = '',
    this.stars,
    this.found = false,
    this.archived = false,
    this.picture,
    this.checked = true,
  });

  QuickFind.found(RepoHit hit)
    : this(
        link: switch ((hit.ref.host, '${hit.ref.owner}/${hit.ref.name}')) {
          (Host.gitlab, final path) => 'https://gitlab.com/$path',
          (Host.codeberg, final path) => 'https://codeberg.org/$path',
          (_, final path) => path,
        },
        ref: hit.ref,
        name: hit.ref.name,
        about: plainDescription(hit.description),
        description: plainDescription(hit.description),
        platforms: platformsIn(hit.files ?? const []),
        stars: hit.stars,
        found: true,
        archived: hit.archived,
        picture: hit.picture,
        checked: hit.files != null,
      );

  /// As written in the file: `owner/repo` on GitHub, or a full link.
  final String link;
  final RepoRef ref;
  final String name;

  /// What its tile says: [description], or our own words when that is long.
  final String about;

  /// All of what the project says about itself.
  final String description;

  /// The OS ids it has files for.
  final List<String> platforms;

  /// As of the last run of the script for one of ours. Null when not known.
  final int? stars;

  /// A search found it. The rest below is only known for those.
  final bool found;
  final bool archived;
  final String? picture;

  /// Its files were read, so [platforms] says what there is.
  final bool checked;

  /// Whether it may have something for [os], or for any with null.
  bool fits(String? os) =>
      !checked || (os == null ? platforms.isNotEmpty : platforms.contains(os));

  /// Where it lives: a well-known host's name, or a server's own address.
  String get source => ref.server ?? hostName(ref.host);

  /// The file its logo would be in, were it a project with one.
  String get logo => 'quick-finds/logos/${ref.owner.toLowerCase()}.webp';

  String get url => link.contains('://') ? link : 'https://github.com/$link';
}

/// Repositories shown together. Picked ones go into a folder of its [name].
class QuickGroup {
  const QuickGroup({
    required this.id,
    required this.name,
    required this.about,
    required this.platforms,
    required this.finds,
  });

  final String id;
  final String name;
  final String about;

  /// The OS ids it is meant for: a PC game with an Android file doesn't put
  /// its group on a phone.
  final List<String> platforms;
  final List<QuickFind> finds;

  /// Reads a group's file, or null when it isn't one. Entries it can't read
  /// are skipped, so an older app copes with a newer file.
  static QuickGroup? parse(String id, String? text) {
    if (text == null) return null;
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      return null;
    }
    if (json is! Map) return null;
    final name = json['name'];
    final platforms = _platforms(json['platforms']);
    final repos = json['repos'];
    if (name is! String || name.trim().isEmpty || repos is! List) return null;
    final seen = <RepoRef>{};
    final finds = [
      for (final find in repos.map(_find).nonNulls)
        if (seen.add(find.ref)) find,
    ];
    if (platforms.isEmpty || finds.isEmpty) return null;
    return QuickGroup(
      id: id,
      name: name.trim(),
      about: _text(json['about']),
      platforms: platforms,
      finds: finds,
    );
  }

  static QuickFind? _find(Object? json) {
    if (json is! Map) return null;
    final link = json['repo'];
    final platforms = _platforms(json['platforms']);
    if (link is! String || platforms.isEmpty) return null;
    // Whitespace would split it into several links when it is added.
    final ref = link.contains(RegExp(r'[\s,]')) ? null : parseRepoRef(link);
    if (ref == null) return null;
    final name = _text(json['name']);
    final stars = json['stars'];
    final ours = _text(json['about']);
    final theirs = plainDescription(_text(json['description']));
    return QuickFind(
      link: link,
      ref: ref,
      name: name.isEmpty ? ref.name : name,
      about: theirs.isNotEmpty && (theirs.length <= _long || ours.isEmpty)
          ? theirs
          : ours,
      description: theirs,
      platforms: platforms,
      stars: stars is int ? stars : null,
    );
  }

  /// More characters than this don't fit a tile.
  static const _long = 60;

  static String _text(Object? v) => v is String ? v.trim() : '';

  static List<String> _platforms(Object? v) => [
    for (final os in quickFindPlatforms)
      if (v is List && v.contains(os)) os,
  ];
}

/// The groups' ids, from the index that sets their order. Empty when it can't
/// be read. A name becomes part of an address, so only plain ones count.
List<String> parseQuickIndex(String? text) {
  try {
    final json = text == null ? null : jsonDecode(text);
    final files = json is Map ? json['groups'] : null;
    return [
      if (files is List)
        for (final f in files.toSet())
          if (f is String)
            ?RegExp(r'^([a-z0-9-]+)\.json$').firstMatch(f)?.group(1),
    ];
  } on FormatException {
    return const [];
  }
}

/// The groups, and whether they are the copy that came with the app.
typedef QuickList = ({List<QuickGroup> groups, bool builtIn});

const _folder = 'quick-finds';

/// Reads the lists from the project's own repository. That address has no
/// hourly limit and needs no sign-in. [bundle] holds the copy the app was built
/// with, which stands in for whatever could not be read within [wait].
Future<QuickList> loadQuickFinds(
  http.Client client,
  AssetBundle bundle, {
  Duration wait = const Duration(seconds: 5),
}) async {
  final tooLate = Future<String?>.delayed(wait);
  Future<String?> online(String file) => Future.any([
    tooLate,
    () async {
      try {
        final res = await client.get(
          Uri.parse(
            'https://raw.githubusercontent.com/${selfRepo.owner}/'
            '${selfRepo.name}/main/$_folder/$file',
          ),
        );
        return res.statusCode == 200 ? utf8.decode(res.bodyBytes) : null;
      } on Object {
        return null;
      }
    }(),
  ]);
  Future<String?> shipped(String file) async {
    try {
      return await bundle.loadString('$_folder/$file');
    } on Object {
      return null;
    }
  }

  final ids = parseQuickIndex(await online('index.json'));
  if (ids.isNotEmpty) {
    var fresh = false;
    final groups = await Future.wait(
      ids.map((id) async {
        final now = QuickGroup.parse(id, await online('$id.json'));
        if (now != null) fresh = true;
        return now ?? QuickGroup.parse(id, await shipped('$id.json'));
      }),
    );
    if (fresh) return (groups: [...groups.nonNulls], builtIn: false);
  }
  final groups = await Future.wait(
    parseQuickIndex(
      await shipped('index.json'),
    ).map((id) async => QuickGroup.parse(id, await shipped('$id.json'))),
  );
  return (groups: [...groups.nonNulls], builtIn: true);
}

/// How one picked repository came out of an add.
enum FindOutcome { added, later, failed }

/// Discover's groups, what is picked in them, and adding that. [AppState]
/// owns it, so picks and a running add survive leaving the screen, and setup
/// shares them.
class QuickFinds extends ChangeNotifier {
  QuickFinds(this._state, this._fetch);

  /// GitHub answers 60 requests an hour without a sign-in, and adding a repo
  /// takes at least two.
  static const signedOutAnHour = 30;

  final AppState _state;
  final Future<QuickList> Function()? _fetch;

  /// Null until the first load is done.
  List<QuickGroup>? groups;

  /// The groups are the copy that came with the app.
  bool builtIn = false;
  bool loading = false;

  /// The id of the group that is open, or null while all are shown.
  String? openId;

  /// The hosts a search asks, in the order their results show.
  static const searchedHosts = [Host.github, Host.gitlab, Host.codeberg];

  /// What was last searched for, or null when nothing was.
  String? asked;

  /// The hosts that have not answered yet, and what the others said.
  final _asking = <Host>{};
  final _answers = <Host, ({List<QuickFind> hits, HostError? error})>{};

  bool searching([Host? host]) =>
      host == null ? _asking.isNotEmpty : _asking.contains(host);
  HostError? errorOn(Host host) => _answers[host]?.error;
  List<QuickFind> hitsOn(Host host) => _answers[host]?.hits ?? const [];

  /// Picked from an earlier search.
  List<QuickFind> _earlier = const [];
  int _searches = 0;

  /// Not an id a file can have.
  static const _foundId = 'found:';

  /// What searches found, as a group with no name: it has no folder.
  QuickGroup get found => QuickGroup(
    id: _foundId,
    name: '',
    about: '',
    platforms: quickFindPlatforms,
    finds: _unique([...searchedHosts.map(hitsOn), _earlier]),
  );

  /// The group [f] is picked in or else belongs to: one of ours that a
  /// search found too keeps its folder and its tick.
  QuickGroup groupOf(QuickFind f) {
    final mine = [
      for (final g in groups ?? const <QuickGroup>[])
        if (g.finds.any((x) => x.ref == f.ref)) g,
    ];
    return mine.where((g) => picked(g, f)).firstOrNull ??
        mine.firstOrNull ??
        found;
  }

  /// GitHub answered, but its hourly limit left no request for the files.
  bool get filesUnread {
    final hits = hitsOn(Host.github);
    return signedOut && hits.isNotEmpty && hits.every((f) => !f.checked);
  }

  /// Group id and repository, in no order.
  final _picks = <(String, RepoRef)>{};

  /// The OS of this device.
  String device = currentTarget().os;

  /// The OS whose apps are listed, or null for every one. Setup lists this
  /// device's. Discover starts with all.
  late String? os = device;

  bool busy = false;
  bool stopping = false;
  (int, int) progress = (0, 0);

  /// The repositories of the running add, or the last one until [dismiss].
  List<QuickFind> batch = const [];

  /// The folders the last add put something in, and the library for what has
  /// none.
  List<String> folders = const [];

  bool get allInFolders => !folders.contains(_library);

  /// What the last add did. Null while none ran, or one is running.
  AddReport? report;

  /// Reads the lists again. The ones on screen stay until the answer is in.
  Future<void> load() async {
    final fetch = _fetch;
    if (loading || fetch == null) return;
    loading = true;
    notifyListeners();
    final got = await fetch();
    loading = false;
    // The copy in the app may be older than what was read before.
    if (groups == null || !got.builtIn) {
      groups = got.groups;
      builtIn = got.builtIn;
      _picks.removeWhere(
        (p) =>
            p.$1 != _foundId &&
            !got.groups.any(
              (g) => g.id == p.$1 && g.finds.any((f) => f.ref == p.$2),
            ),
      );
    }
    notifyListeners();
  }

  /// Lists the apps for [os], or for every one with null.
  void showOs(String? os) {
    this.os = os;
    openId = null;
    notifyListeners();
  }

  /// Discover was left: setup opens for this device.
  void leave() {
    os = device;
    openId = null;
    _forgetSearch();
  }

  /// The picks of a search outlive its results.
  void _keepPicks() => _earlier = [
    for (final f in found.finds)
      if (picked(found, f)) f,
  ];

  void _forgetSearch() {
    _searches++;
    _keepPicks();
    asked = null;
    _asking.clear();
    _answers.clear();
  }

  /// Searches every host for [words], each at its own pace. The same words
  /// again ask only the hosts that gave no full answer. What was picked from
  /// the last search stays picked.
  Future<void> search(String words) async {
    if (words.isEmpty) return;
    if (words != asked) _forgetSearch();
    asked = words;
    final run = _searches;
    await Future.wait([
      for (final host in searchedHosts)
        if (!_asking.contains(host) && !_answered(host)) _ask(host, words, run),
    ]);
  }

  bool _answered(Host host) =>
      _answers.containsKey(host) &&
      errorOn(host) == null &&
      (hitsOn(host).isEmpty || hitsOn(host).any((f) => f.checked));

  Future<void> _ask(Host host, String words, int run) async {
    _keepPicks();
    _answers.remove(host);
    _asking.add(host);
    notifyListeners();
    final got = await _state.searchHost(host, words);
    // Another search has started, or the page was left.
    if (run != _searches) return;
    _asking.remove(host);
    _answers[host] = (
      hits: [for (final h in got.hits) QuickFind.found(h)],
      error: got.error,
    );
    notifyListeners();
  }

  /// [group]'s repositories for [os] that match every word of [query].
  List<QuickFind> shown(QuickGroup group, [String query = '']) {
    if (os != null && !group.platforms.contains(os)) return const [];
    final words = query.toLowerCase().split(RegExp(r'\s+'));
    return [
      for (final f in group.finds)
        if (os == null || f.platforms.contains(os))
          if ('${f.name} ${f.link} ${f.about} ${f.description}'.toLowerCase()
              case final text when words.every(text.contains))
            f,
    ];
  }

  /// The open group, or null while all are shown.
  QuickGroup? get open => groups?.where((g) => g.id == openId).firstOrNull;

  /// Opens a group's own page, or goes back to all of them with null.
  void show(QuickGroup? group) {
    openId = group?.id;
    notifyListeners();
  }

  bool inLibrary(QuickFind f) => _state.byId(f.ref.id) != null;

  bool picked(QuickGroup group, QuickFind f) =>
      _picks.contains((group.id, f.ref)) && !inLibrary(f);

  void pick(QuickGroup group, Iterable<QuickFind> finds, {required bool on}) {
    for (final f in finds) {
      final key = (group.id, f.ref);
      on && !inLibrary(f) ? _picks.add(key) : _picks.remove(key);
    }
    notifyListeners();
  }

  /// The groups with picks, and those picks, in list order.
  Map<QuickGroup, List<QuickFind>> get _waiting => {
    for (final g in [...?groups, found])
      if (g.finds.where((f) => picked(g, f)).toList() case final finds
          when finds.isNotEmpty)
        g: finds,
  };

  static const _library = 'your library';

  /// Where the picks go: the names of their groups, then the library.
  List<String> get pickedGroups => _placesOf(_waiting.keys);

  static List<String> _placesOf(Iterable<QuickGroup> groups) =>
      {for (final g in groups) g.name.isEmpty ? _library : g.name}.toList();

  /// The picked repositories. One picked in two groups is here once.
  List<QuickFind> get picks => _unique(_waiting.values);

  int get count => picks.length;

  static List<QuickFind> _unique(Iterable<List<QuickFind>> lists) {
    final seen = <RepoRef>{};
    return [
      for (final finds in lists)
        for (final f in finds)
          if (seen.add(f.ref)) f,
    ];
  }

  void clear() {
    _picks.clear();
    notifyListeners();
  }

  /// GitHub is asked without a sign-in.
  bool get signedOut =>
      _state.accounts.tokenFor(Host.github) == null &&
      !((_state.cliReady ?? false) &&
          _state.settings.githubSource != GitHubSource.api);

  /// More is picked than GitHub answers for in an hour without a sign-in.
  bool get overLimit =>
      signedOut &&
      picks.where((f) => f.ref.host == Host.github).length > signedOutAnHour;

  /// Adds what is picked, each group's into the folder of its name. What a
  /// Stop kept back stays picked.
  Future<void> add() async {
    final waiting = _waiting;
    if (busy || waiting.isEmpty) return;
    busy = true;
    stopping = false;
    report = null;
    openId = null;
    batch = _unique(waiting.values);
    folders = const [];
    progress = (0, batch.length);
    notifyListeners();
    try {
      // Two groups of one name share its folder.
      final links = <String, List<String>>{};
      for (final MapEntry(key: g, value: finds) in waiting.entries) {
        (links[g.name] ??= []).addAll(finds.map((f) => f.link));
      }
      final r = await _state.addToFolders(
        links,
        onProgress: (done) {
          progress = (done, batch.length);
          notifyListeners();
        },
        stop: () => stopping,
      );
      final untried = r.untried.toSet();
      _picks.removeWhere(
        (p) => batch.any((f) => f.ref == p.$2 && !untried.contains(f.link)),
      );
      batch = [
        for (final f in batch)
          if (!untried.contains(f.link)) f,
      ];
      folders = _placesOf([
        for (final MapEntry(key: g, value: finds) in waiting.entries)
          if (finds.any(inLibrary)) g,
      ]);
      // Stopped before the first one: nothing to report.
      if (batch.isNotEmpty) report = r;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  void stop() {
    stopping = true;
    notifyListeners();
  }

  /// Puts the last add's result away.
  void dismiss() {
    report = null;
    batch = const [];
    folders = const [];
    notifyListeners();
  }

  /// Null for one not reached yet, or removed from the library since.
  FindOutcome? outcomeOf(QuickFind f) {
    // They are gone through in order, and [progress] is the one that is due.
    if (whyFailed(f) != null ||
        busy && !inLibrary(f) && batch.indexOf(f) < progress.$1 - 1) {
      return FindOutcome.failed;
    }
    if (_state.byId(f.ref.id) case final p?) {
      return _state.errorFor(p.id) == null
          ? FindOutcome.added
          : FindOutcome.later;
    }
    return null;
  }

  /// Whether [f] is the one a running add is at.
  bool checking(QuickFind f) => batch.indexOf(f) == progress.$1 - 1;

  String? whyFailed(QuickFind f) => report?.failed[f.link];

  /// What went wrong with [f] and what happens next, for the user.
  String? noteOf(QuickFind f) {
    if (whyFailed(f) case final why?) return why;
    final e = _state.errorFor(f.ref.id);
    return e?.kind == HostErrorKind.rateLimited
        ? '${hostName(f.ref.host)}\'s limit was reached'
        : e?.plain;
  }

  /// The batch's projects with a file that can be fetched now.
  List<Project> get downloadable => [
    for (final f in batch)
      if (_state.byId(f.ref.id) case final p?)
        if (p.downloadedTag != p.latestRelease?.tag &&
            _state.canDownload(p) &&
            _fileOf(p) != null)
          p,
  ];

  /// The file to fetch for [p]. Where several fit, the one the app recommends:
  /// a question for each would bury the user.
  Asset? _fileOf(Project p) {
    final asset = _state.pickFor(p).recommended;
    return asset == null || asset.url.isEmpty ? null : asset;
  }

  /// Fetches the latest release of every [downloadable] one and puts the result
  /// away.
  void download() {
    for (final p in downloadable) {
      _state.download(p, p.latestRelease!, _fileOf(p)!);
    }
    dismiss();
  }

  /// How many of [batch] are in the library.
  int get landed => batch.where(inLibrary).length;

  /// "PC tools, Media and Emulators"
  String get into => folders.length < 2
      ? folders.join()
      : '${folders.take(folders.length - 1).join(', ')} and ${folders.last}';

  /// What a Stop kept back, or null when it kept nothing.
  String? get kept => switch (report?.untried.toSet().length ?? 0) {
    0 => null,
    1 => 'Stopped before 1 app. It is still picked.',
    final n => 'Stopped before $n apps. They are still picked.',
  };

  /// "11 added to PC tools and Media. 1 could not be added." Null when there
  /// is nothing to report.
  String? get summary => switch (report) {
    null => null,
    final r => [
      landed == 0 ? 'Nothing was added.' : '$landed added to $into.',
      if (r.failed.isNotEmpty) '${r.failed.length} could not be added.',
      ?kept,
    ].join(' '),
  };
}
