// Fills in `stars` and `description` in quick-finds/*.json, and `platforms` from what each
// repo's releases hold, picked the way the app does. It also fetches missing
// logos and lists repos that need a look.
//
// It is a script, run by hand with a signed-in GitHub CLI and FFmpeg:
//   flutter test tool/quick_finds.dart
// `flutter test` because the app's file picker needs Flutter to load.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:repo_updater/models/project.dart';
import 'package:repo_updater/services/hosts.dart';
import 'package:repo_updater/services/quick_finds.dart';
import 'package:repo_updater/services/repo_ref.dart';

const _batch = 15;

void main() {
  test('the lists are up to date', () async {
    final files = [
      for (final f in Directory('quick-finds').listSync().whereType<File>())
        if (!f.path.endsWith('index.json')) f,
    ];
    final groups = {
      for (final f in files)
        f: jsonDecode(f.readAsStringSync()) as Map<String, Object?>,
    };
    List<Map<String, Object?>> reposOf(Map<String, Object?> g) =>
        (g['repos']! as List).cast();
    final names = {
      for (final g in groups.values)
        for (final r in reposOf(g))
          if (!(r['repo']! as String).contains('://')) r['repo']! as String,
    }.toList();
    final batches = [
      for (var i = 0; i < names.length; i += _batch)
        names.skip(i).take(_batch).toList(),
    ];
    final found = {for (final m in await Future.wait(batches.map(_ask))) ...m};

    // Other hosts are asked one at a time: they stop a client that hurries.
    for (final g in groups.values) {
      for (final r in reposOf(g)) {
        final link = r['repo']! as String;
        if (link.contains('://')) found[link] ??= await _askOther(link);
      }
    }

    final look = await _logos(found);
    for (final MapEntry(key: file, value: group) in groups.entries) {
      final offered = (group['platforms']! as List).cast<String>();
      for (final r in reposOf(group)) {
        final name = r['repo']! as String;
        final info = found[name];
        if (info == null) {
          look.add('$name: gone or private');
          continue;
        }
        if (info['isArchived'] == true) look.add('$name: archived');
        if ((info['nameWithOwner']! as String).toLowerCase() != _path(name)) {
          look.add('$name: moved to ${info['nameWithOwner']}');
        }
        final platforms = _platforms(info);
        if (!platforms.any(offered.contains)) {
          look.add('$name: no file for ${group['name']}');
        }
        // An empty answer may be a release still being uploaded.
        if (platforms.isNotEmpty) r['platforms'] = platforms;
        r['stars'] = info['stargazerCount'];
        r['description'] = plainDescription(info['description'] as String?);
      }
      file.writeAsStringSync(_write(group));
    }
    // A script's report.
    // ignore: avoid_print
    print(look.isEmpty ? 'Nothing needs a look.' : look.join('\n'));
  }, timeout: const Timeout(Duration(minutes: 5)));
}

/// Asks GitHub for the newest releases of [names], as many as the app reads,
/// and the latest stable one.
Future<Map<String, Map<String, Object?>?>> _ask(List<String> names) async {
  const release = 'tagName releaseAssets(first: 100) { nodes { name } }';
  final fields = [
    for (final (i, name) in names.indexed)
      'r$i: repository(owner: "${name.split('/').first}", '
          'name: "${name.split('/').last}") { nameWithOwner isArchived stargazerCount '
          'description '
          'owner { __typename avatarUrl(size: 96) } '
          'latestRelease { $release } releases(first: 20, '
          'orderBy: {field: CREATED_AT, direction: DESC}) '
          '{ nodes { isDraft $release } } }',
  ];
  final result = await Process.run(
    'gh',
    ['api', 'graphql', '-f', 'query={ ${fields.join(' ')} }'],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  final Object? json;
  try {
    json = jsonDecode(result.stdout as String);
  } on FormatException {
    fail('GitHub CLI gave no answer: ${result.stderr}');
  }
  // One missing repo is an error beside the others' data.
  final data = (json! as Map)['data'] as Map?;
  if (data == null) fail('GitHub refused: ${result.stdout}');
  return {
    for (final (i, name) in names.indexed)
      name: (data['r$i'] as Map?)?.cast<String, Object?>(),
  };
}

/// `owner/name` in lower case, for a GitHub name or any host's link.
String _path(String link) {
  final ref = parseRepoRef(link)!;
  return '${ref.owner}/${ref.name}'.toLowerCase();
}

/// What [_ask] gives for one repo, from another host and read by the app's own
/// code. Null when it can't be read.
Future<Map<String, Object?>?> _askOther(String link) async {
  final ref = parseRepoRef(link)!;
  final client = http.Client();
  try {
    final api = ref.host == Host.gitlab
        ? GitLabApi(client)
        : ForgejoApi(client);
    final result = await api.fetch(ref);
    if (result is! Fetched) return null;
    final base = ref.host == Host.gitlab
        ? 'https://gitlab.com/api/v4/projects/'
              '${Uri.encodeComponent('${ref.owner}/${ref.name}')}'
        : 'https://${ref.server ?? 'codeberg.org'}/api/v1/repos/'
              '${ref.owner}/${ref.name}';
    final logo = ((await _json(api, base))! as Map)['avatar_url'];
    return {
      'nameWithOwner': '${result.info.owner ?? ref.owner}/${ref.name}',
      'isArchived': result.info.archived,
      'stargazerCount': result.info.stars,
      'description': result.info.description,
      // Here a project can have a picture, which is a logo.
      if (logo is String && logo.isNotEmpty)
        'owner': {'__typename': 'Organization', 'avatarUrl': logo},
      'releases': {
        'nodes': [
          for (final r in result.info.releases)
            {
              'releaseAssets': {
                'nodes': [
                  for (final a in r.assets) {'name': a.fileName},
                ],
              },
            },
        ],
      },
    };
  } finally {
    client.close();
  }
}

Future<Object?> _json(HostApi api, String url) => switch (api) {
  final GitLabApi a => a.getJson(Uri.parse(url)),
  final ForgejoApi a => a.getJson(Uri.parse(url)),
  _ => Future.value(),
};

/// Keeps one picture for each organization in the lists. A person's own picture
/// is not a logo, so theirs show a letter. Returns the ones that failed.
Future<List<String>> _logos(Map<String, Map<String, Object?>?> repos) async {
  final wanted = {
    for (final MapEntry(key: name, value: info) in repos.entries)
      if (info?['owner'] case {
        '__typename': 'Organization',
        'avatarUrl': final String url,
      })
        parseRepoRef(name)!.owner.toLowerCase(): url,
  };
  final folder = Directory('quick-finds/logos')..createSync();
  for (final f in folder.listSync()) {
    final owner = f.uri.pathSegments.last.replaceAll('.webp', '');
    if (!wanted.containsKey(owner)) f.deleteSync();
  }
  final failed = <String>[];
  for (final MapEntry(key: name, value: url) in wanted.entries) {
    final file = '${folder.path}/$name.webp';
    if (File(file).existsSync()) continue;
    final run = await Process.run('ffmpeg', [
      ...['-v', 'error', '-i', url, '-frames:v', '1', '-vf', 'scale=96:96'],
      ...['-c:v', 'libwebp', '-quality', '80', file],
    ]);
    if (run.exitCode != 0) failed.add('$name: no logo, ${run.stderr}');
  }
  return failed;
}

List<String> _platforms(Map<String, Object?> repo) {
  final releases = [
    ?repo['latestRelease'],
    for (final r in ((repo['releases']! as Map)['nodes'] as List))
      if ((r as Map)['isDraft'] != true) r,
  ].cast<Map<Object?, Object?>>();
  return platformsIn([
    for (final r in releases)
      [
        for (final a in ((r['releaseAssets']! as Map)['nodes'] as List))
          (a as Map)['name']! as String,
      ],
  ]);
}

/// One repo a line, so a list stays easy to edit by hand.
String _write(Map<String, Object?> group) {
  String line(Map<String, Object?> r) => [
    for (final MapEntry(:key, :value) in r.entries) '"$key": ${_inline(value)}',
  ].join(', ');
  final repos = (group['repos']! as List).cast<Map<String, Object?>>();
  return [
    '{',
    for (final MapEntry(:key, :value) in group.entries)
      if (key != 'repos') '  "$key": ${_inline(value)},',
    '  "repos": [',
    repos.map((r) => '    { ${line(r)} }').join(',\n'),
    '  ]',
    '}\n',
  ].join('\n');
}

String _inline(Object? value) =>
    value is List ? '[${value.map(jsonEncode).join(', ')}]' : jsonEncode(value);
